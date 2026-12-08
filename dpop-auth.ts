import {
  AuthAccessTokenResult,
  AuthAccessTokenType,
  AuthEnvironmentBootstrapTokenType,
  AuthTokenExchangeGrantType,
} from "@t3tools/contracts";
import { normalizeDpopHtu } from "@t3tools/shared/dpopCommon";
import { readPairingAppLink, resolveRemotePairingTarget } from "@t3tools/shared/remote";
import {
  createHash,
  createPrivateKey,
  createPublicKey,
  generateKeyPairSync,
  type KeyObject,
  randomUUID,
  sign,
} from "node:crypto";
import { constants as fsConstants } from "node:fs";
import { chmod, lstat, mkdir, open, rename, unlink } from "node:fs/promises";
import { hostname } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import * as Schema from "effect/Schema";

export const DPOP_ACCESS_TOKEN_REFRESH_SKEW_MS = 60_000;
export const DPOP_PROACTIVE_FLOOR_LIVE_MS = 5_000;
export const DPOP_PROACTIVE_FLOOR_EXPIRED_MS = 60_000;

export type DpopAuthErrorCode =
  | "auth"
  | "re-pair"
  | "unpaired"
  | "env_mismatch"
  | "clock_skew"
  | "unsupported_server";

export class DpopAuthError extends Error {
  readonly code?: DpopAuthErrorCode;
  constructor(message: string, code?: DpopAuthErrorCode) {
    super(message);
    this.name = "DpopAuthError";
    if (code !== undefined) this.code = code;
  }
}

export interface DpopPublicJwk {
  readonly kty: "EC";
  readonly crv: "P-256";
  readonly x: string;
  readonly y: string;
}

export interface PairedAuthRecord {
  readonly version: 1;
  readonly origin: string;
  readonly environmentId: string;
  readonly thumbprint: string;
  readonly privateKeyPem: string;
  readonly publicJwk: DpopPublicJwk;
  readonly accessToken: string | null;
  readonly expiresAtEpochMs: number;
  readonly pairedAt: string;
  readonly lastRenewedAt: string;
}

export interface GeneratedDpopKeyPair {
  readonly privateKey: KeyObject;
  readonly privateKeyPem: string;
  readonly publicJwk: DpopPublicJwk;
  readonly thumbprint: string;
}

export interface DpopServerErrorDetails {
  readonly code?: string;
  readonly reason?: string;
  readonly dpopFailureReason?: string;
}

const decodeAccessTokenResult = Schema.decodeUnknownSync(Schema.toCodecJson(AuthAccessTokenResult));

function base64UrlJson(value: unknown): string {
  return Buffer.from(JSON.stringify(value), "utf8").toString("base64url");
}

function asPublicJwk(raw: unknown): DpopPublicJwk | null {
  if (raw === null || typeof raw !== "object" || Array.isArray(raw)) return null;
  const record = raw as Record<string, unknown>;
  if (
    record.kty !== "EC" ||
    record.crv !== "P-256" ||
    typeof record.x !== "string" ||
    record.x.length === 0 ||
    typeof record.y !== "string" ||
    record.y.length === 0
  ) {
    return null;
  }
  return { kty: "EC", crv: "P-256", x: record.x, y: record.y };
}

/** RFC 7638 JWK thumbprint over the required EC P-256 members in lexicographic order. */
export function computeJwkThumbprint(jwk: DpopPublicJwk): string {
  return createHash("sha256")
    .update(JSON.stringify({ crv: jwk.crv, kty: jwk.kty, x: jwk.x, y: jwk.y }), "utf8")
    .digest("base64url");
}

export function computeAccessTokenHash(value: string): string {
  return createHash("sha256").update(value, "utf8").digest("base64url");
}

export function generateDpopKeyPair(): GeneratedDpopKeyPair {
  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const privateKeyPem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();
  const publicJwk = asPublicJwk(publicKey.export({ format: "jwk" }));
  if (publicJwk === null) {
    throw new DpopAuthError("Could not export generated P-256 public key.");
  }
  return {
    privateKey,
    privateKeyPem,
    publicJwk,
    thumbprint: computeJwkThumbprint(publicJwk),
  };
}

export function signDpopProof(input: {
  readonly privateKey: KeyObject | string;
  readonly publicJwk: DpopPublicJwk;
  readonly method: string;
  readonly url: string;
  readonly accessToken?: string;
  readonly nowMs?: number;
  readonly jti?: string;
}): string {
  const htu = normalizeDpopHtu(input.url);
  if (htu === null) {
    throw new DpopAuthError("DPoP target URL is invalid.");
  }
  const jwk: DpopPublicJwk = {
    kty: input.publicJwk.kty,
    crv: input.publicJwk.crv,
    x: input.publicJwk.x,
    y: input.publicJwk.y,
  };
  const header = base64UrlJson({ typ: "dpop+jwt", alg: "ES256", jwk });
  const payload = base64UrlJson({
    htm: input.method.toUpperCase(),
    htu,
    jti: input.jti ?? randomUUID(),
    iat: Math.floor((input.nowMs ?? Date.now()) / 1000),
    ...(input.accessToken ? { ath: computeAccessTokenHash(input.accessToken) } : {}),
  });
  // T3's verifier expects IEEE P1363 raw 64-byte r||s ECDSA signatures, not DER.
  const key =
    typeof input.privateKey === "string" ? createPrivateKey(input.privateKey) : input.privateKey;
  const signature = sign("sha256", Buffer.from(`${header}.${payload}`, "utf8"), {
    key,
    dsaEncoding: "ieee-p1363",
  });
  return `${header}.${payload}.${signature.toString("base64url")}`;
}

export function createWsUpgradeDpopProof(input: {
  readonly privateKey: KeyObject | string;
  readonly publicJwk: DpopPublicJwk;
  readonly wsUrl: URL;
  readonly wsTicket: string;
  readonly nowMs?: number;
}): string {
  const protocol =
    input.wsUrl.protocol === "wss:"
      ? "https:"
      : input.wsUrl.protocol === "ws:"
        ? "http:"
        : input.wsUrl.protocol;
  const htuUrl = `${protocol}//${input.wsUrl.host}${input.wsUrl.pathname}`;
  // Socket upgrades bind the proof's `ath` to the one-time wsTicket, not the access token.
  return signDpopProof({
    privateKey: input.privateKey,
    publicJwk: input.publicJwk,
    method: "GET",
    url: htuUrl,
    accessToken: input.wsTicket,
    ...(input.nowMs !== undefined ? { nowMs: input.nowMs } : {}),
  });
}

export function assertAllowedOrigin(text: string, allowHttp: boolean): string {
  let url: URL;
  try {
    url = new URL(text);
  } catch {
    throw new DpopAuthError("Enter a T3 server origin such as http://127.0.0.1:3773.");
  }
  if (
    (url.protocol !== "http:" && url.protocol !== "https:") ||
    url.username ||
    url.password ||
    url.pathname !== "/" ||
    url.search ||
    url.hash
  ) {
    throw new DpopAuthError("The T3 server URL must be an HTTP(S) origin without credentials or a path.");
  }
  if (
    url.protocol === "http:" &&
    !allowHttp &&
    !["localhost", "127.0.0.1", "[::1]"].includes(url.hostname)
  ) {
    throw new DpopAuthError(
      "Use HTTPS for a non-loopback T3 server; the session credential must not travel over HTTP.",
    );
  }
  return url.origin;
}

export function parsePairingInput(input: {
  readonly pairingUrl?: string;
  readonly url?: string;
  readonly code?: string;
}): { readonly origin: string; readonly credential: string } {
  const rawPairingUrl = input.pairingUrl?.trim() ?? "";
  if (rawPairingUrl.length > 0) {
    const unwrapped = readPairingAppLink(rawPairingUrl) ?? rawPairingUrl;
    try {
      const resolved = resolveRemotePairingTarget({ pairingUrl: unwrapped });
      const parsed = new URL(resolved.httpBaseUrl);
      if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
        throw new DpopAuthError("Pairing URL must point to an HTTP(S) T3 server.");
      }
      return { origin: parsed.origin, credential: resolved.credential };
    } catch (error) {
      if (error instanceof DpopAuthError) throw error;
      const reason = error instanceof Error ? error.message : "Pairing URL is invalid.";
      throw new DpopAuthError(reason);
    }
  }

  const rawUrl = input.url?.trim() ?? "";
  if (!rawUrl) {
    throw new DpopAuthError("Enter a T3 server URL.");
  }
  // Reject bogus paths on explicit server origins while accepting http(s) origin syntax.
  const origin = assertAllowedOrigin(rawUrl, true);
  const credential = input.code?.trim() ?? "";
  if (!credential) {
    throw new DpopAuthError("Enter a pairing code.");
  }
  return { origin, credential };
}

export function authRecordPath(authDir: string, origin: string): string {
  const digest = createHash("sha256").update(origin, "utf8").digest("hex").slice(0, 24);
  return join(authDir, `env-${digest}.json`);
}

function isEnoent(error: unknown): boolean {
  return (
    error !== null &&
    typeof error === "object" &&
    "code" in error &&
    (error as { code?: unknown }).code === "ENOENT"
  );
}

async function ensureAuthDir(authDir: string): Promise<void> {
  await mkdir(authDir, { recursive: true, mode: 0o700 });
  const dirStat = await lstat(authDir);
  if (!dirStat.isDirectory()) {
    throw new DpopAuthError("T3 Shell auth storage path must be a non-symlink directory.", "re-pair");
  }
  await chmod(authDir, 0o700);
}

function parseStoredAuthRecord(raw: unknown, expectedOrigin: string): PairedAuthRecord {
  if (raw === null || typeof raw !== "object" || Array.isArray(raw)) {
    throw new DpopAuthError("Stored T3 pairing data is invalid. Re-pair with M-x t3-shell-pair.", "re-pair");
  }
  const obj = raw as Record<string, unknown>;
  const publicJwk = asPublicJwk(obj.publicJwk);
  if (
    obj.version !== 1 ||
    obj.origin !== expectedOrigin ||
    typeof obj.environmentId !== "string" ||
    obj.environmentId.trim() === "" ||
    typeof obj.thumbprint !== "string" ||
    obj.thumbprint.trim() === "" ||
    typeof obj.privateKeyPem !== "string" ||
    obj.privateKeyPem.trim() === "" ||
    publicJwk === null ||
    computeJwkThumbprint(publicJwk) !== obj.thumbprint ||
    (obj.accessToken !== null && (typeof obj.accessToken !== "string" || obj.accessToken.trim() === "")) ||
    typeof obj.expiresAtEpochMs !== "number" ||
    !Number.isFinite(obj.expiresAtEpochMs) ||
    typeof obj.pairedAt !== "string" ||
    typeof obj.lastRenewedAt !== "string"
  ) {
    throw new DpopAuthError("Stored T3 pairing data is invalid. Re-pair with M-x t3-shell-pair.", "re-pair");
  }
  try {
    const privateKey = createPrivateKey(obj.privateKeyPem);
    const derived = asPublicJwk(createPublicKey(privateKey).export({ format: "jwk" }));
    if (
      derived === null ||
      derived.x !== publicJwk.x ||
      derived.y !== publicJwk.y
    ) {
      throw new Error("Key mismatch");
    }
  } catch {
    throw new DpopAuthError("Stored T3 pairing key is invalid. Re-pair with M-x t3-shell-pair.", "re-pair");
  }
  return {
    version: 1,
    origin: obj.origin,
    environmentId: obj.environmentId,
    thumbprint: obj.thumbprint,
    privateKeyPem: obj.privateKeyPem,
    publicJwk,
    accessToken: obj.accessToken,
    expiresAtEpochMs: obj.expiresAtEpochMs,
    pairedAt: obj.pairedAt,
    lastRenewedAt: obj.lastRenewedAt,
  };
}

export async function readAuthRecord(
  authDir: string,
  origin: string,
): Promise<PairedAuthRecord | null> {
  let dirStat;
  try {
    dirStat = await lstat(authDir);
  } catch (error) {
    if (isEnoent(error)) return null;
    throw error;
  }
  if (!dirStat.isDirectory()) {
    throw new DpopAuthError("T3 Shell auth storage path must be a non-symlink directory.", "re-pair");
  }

  const filePath = authRecordPath(authDir, origin);
  let fileStat;
  try {
    fileStat = await lstat(filePath);
  } catch (error) {
    if (isEnoent(error)) return null;
    throw error;
  }
  if (!fileStat.isFile()) {
    throw new DpopAuthError("Stored T3 pairing file must be a regular file.", "re-pair");
  }

  const flags = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0);
  const handle = await open(filePath, flags);
  let text: string;
  try {
    text = await handle.readFile({ encoding: "utf8" });
  } finally {
    await handle.close();
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new DpopAuthError("Stored T3 pairing data is corrupted. Re-pair with M-x t3-shell-pair.", "re-pair");
  }
  return parseStoredAuthRecord(parsed, origin);
}

// Atomic rename prevents partial reads, but cannot serialize a read/compare/write
// across Emacs processes. Use SQLite only for its crash-released OS file lock.
// The empty sidecar contains no credentials; never unlink it while another
// process could still hold the old inode. No network request runs under this lock.
async function withOriginLock<T>(authDir: string, origin: string, action: () => Promise<T>): Promise<T> {
  await ensureAuthDir(authDir);
  const path = authRecordPath(authDir, origin) + ".lock";
  const handle = await open(path, fsConstants.O_RDWR | fsConstants.O_CREAT | fsConstants.O_NOFOLLOW, 0o600);
  try {
    if (!(await handle.stat()).isFile()) throw new Error("Invalid pairing lock file.");
  } finally {
    await handle.close();
  }
  // Keep sqlite lazy so bearer-only clients do not initialize it.
  const { DatabaseSync } = await import("node:sqlite");
  const db = new DatabaseSync(path);
  try {
    const deadline = Date.now() + 5_000;
    for (;;) {
      try {
        db.exec("BEGIN IMMEDIATE");
        break;
      } catch (e) {
        if (typeof e !== "object" || e === null || !("errcode" in e) || e.errcode !== 5) throw e;
        if (Date.now() >= deadline) throw new DpopAuthError("T3 pairing storage is busy. Try again.");
        await sleep(25);
      }
    }
    return await action();
  } finally {
    db.close(); // rolls back the empty transaction and releases the file lock
  }
}

async function replaceAuthRecord(authDir: string, record: PairedAuthRecord): Promise<void> {
  const targetPath = authRecordPath(authDir, record.origin);
  const tmpPath = join(authDir, `.env-${randomUUID()}.tmp`);
  const payload = `${JSON.stringify(record, null, 2)}\n`;
  let handle;
  try {
    handle = await open(tmpPath, "wx", 0o600);
    await handle.writeFile(payload, "utf8");
    await handle.sync();
    await handle.close();
    handle = undefined;
    await chmod(tmpPath, 0o600);
    await rename(tmpPath, targetPath);
  } catch (error) {
    if (handle !== undefined) await handle.close().catch(() => {});
    await unlink(tmpPath).catch(() => {});
    throw error;
  }
}

export function writeAuthRecord(authDir: string, record: PairedAuthRecord): Promise<void> {
  return withOriginLock(authDir, record.origin, () => replaceAuthRecord(authDir, record));
}

/** Only commit a renewal to the pairing generation and token snapshot it used. */
export function updateAuthRecord(
  authDir: string, expected: PairedAuthRecord, next: PairedAuthRecord,
): Promise<PairedAuthRecord> {
  return withOriginLock(authDir, expected.origin, async () => {
    const current = await readAuthRecord(authDir, expected.origin);
    if (!current) throw new DpopAuthError("This T3 pairing was removed. Pair again to connect.", "unpaired");
    if (current.thumbprint !== expected.thumbprint || current.environmentId !== expected.environmentId) {
      throw new DpopAuthError("The saved T3 pairing changed. Reconnect to use the current pairing.", "re-pair");
    }
    // An overlapping refresh (success or rejection) must not overwrite a peer's newer token.
    if (current.accessToken !== expected.accessToken || current.lastRenewedAt !== expected.lastRenewedAt ||
        current.expiresAtEpochMs !== expected.expiresAtEpochMs) return current;
    await replaceAuthRecord(authDir, next);
    return next;
  });
}

export async function deleteAuthRecord(authDir: string, origin: string, expectedThumbprint?: string): Promise<boolean> {
  let dirStat;
  try {
    dirStat = await lstat(authDir);
  } catch (error) {
    if (isEnoent(error)) return false;
    throw error;
  }
  if (!dirStat.isDirectory()) return false;
  return withOriginLock(authDir, origin, async () => {
    if (expectedThumbprint !== undefined) {
      const current = await readAuthRecord(authDir, origin);
      if (!current) return false;
      if (current.thumbprint !== expectedThumbprint) {
        throw new DpopAuthError("The saved T3 pairing changed. Reconnect before unpairing it.", "re-pair");
      }
    }
    try {
      await unlink(authRecordPath(authDir, origin));
      return true;
    } catch (error) {
      if (isEnoent(error)) return false;
      throw error;
    }
  });
}

export async function readDpopErrorDetails(response: Response): Promise<DpopServerErrorDetails> {
  try {
    const raw = await response.json();
    if (raw === null || typeof raw !== "object" || Array.isArray(raw)) return {};
    const record = raw as Record<string, unknown>;
    return {
      ...(typeof record.code === "string" ? { code: record.code } : {}),
      ...(typeof record.reason === "string" ? { reason: record.reason } : {}),
      ...(typeof record.dpopFailureReason === "string"
        ? { dpopFailureReason: record.dpopFailureReason }
        : {}),
    };
  } catch {
    await response.body?.cancel().catch(() => {});
    return {};
  }
}

export function classifyDpopAuthError(
  status: number,
  details: DpopServerErrorDetails,
  context: "pair" | "renew" | "resource",
): DpopAuthError {
  if (details.dpopFailureReason === "time_window") {
    return new DpopAuthError(
      "T3 rejected the DPoP proof due to clock skew. Check that the local and server clocks match.",
      "clock_skew",
    );
  }
  if (context === "pair") {
    if (status === 401 || status === 403 || details.code === "auth_invalid") {
      return new DpopAuthError(
        "T3 rejected the pairing link or code. Generate a new pairing link and try again.",
        "auth",
      );
    }
    return new DpopAuthError(`Could not pair with T3 (HTTP ${status}).`);
  }
  if (context === "renew") {
    if (status === 401 || status === 403 || details.code === "auth_invalid") {
      return new DpopAuthError(
        "The paired T3 session expired or was revoked. Re-pair with M-x t3-shell-pair.",
        "re-pair",
      );
    }
    return new DpopAuthError(`Could not renew the paired T3 session (HTTP ${status}).`);
  }
  if (status === 401 || status === 403) {
    return new DpopAuthError("T3 rejected the paired session credential.", "re-pair");
  }
  return new DpopAuthError(`T3 request failed (HTTP ${status}).`);
}

function resolveClientOs(): string {
  switch (process.platform) {
    case "darwin":
      return "macOS";
    case "win32":
      return "Windows";
    case "linux":
      return "Linux";
    default:
      return process.platform;
  }
}

function defaultClientLabel(): string {
  const host = hostname().trim();
  return host ? `T3 Shell (${host})` : "T3 Shell";
}

export async function exchangePairingCredential(input: {
  readonly origin: string;
  readonly credential: string;
  readonly privateKey: KeyObject;
  readonly publicJwk: DpopPublicJwk;
  readonly clientLabel?: string;
  readonly signal?: AbortSignal;
}): Promise<{ readonly accessToken: string; readonly expiresAtEpochMs: number; readonly scope: string }> {
  const tokenUrl = new URL("/oauth/token", input.origin).toString();
  const body = new URLSearchParams({
    grant_type: AuthTokenExchangeGrantType,
    subject_token: input.credential,
    subject_token_type: AuthEnvironmentBootstrapTokenType,
    requested_token_type: AuthAccessTokenType,
    client_label: input.clientLabel?.trim() || defaultClientLabel(),
    client_device_type: "desktop",
    client_os: resolveClientOs(),
  });
  const dpop = signDpopProof({
    privateKey: input.privateKey,
    publicJwk: input.publicJwk,
    method: "POST",
    url: tokenUrl,
  });

  let response: Response;
  try {
    response = await fetch(tokenUrl, {
      method: "POST",
      headers: {
        "Content-Type": "application/x-www-form-urlencoded",
        DPoP: dpop,
      },
      body: body.toString(),
      redirect: "error",
      ...(input.signal ? { signal: input.signal } : {}),
    });
  } catch {
    throw new DpopAuthError("Could not reach the T3 server to complete pairing. Check connectivity.");
  }

  if (!response.ok) {
    const details = await readDpopErrorDetails(response);
    throw classifyDpopAuthError(response.status, details, "pair");
  }

  let result;
  try {
    result = decodeAccessTokenResult(await response.json());
  } catch {
    throw new DpopAuthError("T3 returned an invalid pairing token response.");
  }
  if (result.token_type !== "DPoP") {
    throw new DpopAuthError(
      "T3 did not issue a DPoP-bound pairing session. Check that the server supports renewable pairing.",
      "unsupported_server",
    );
  }
  return {
    accessToken: result.access_token,
    expiresAtEpochMs: Date.now() + result.expires_in * 1_000,
    scope: result.scope,
  };
}

export async function renewDpopAccessToken(input: {
  readonly origin: string;
  readonly accessToken: string;
  readonly privateKey: KeyObject;
  readonly publicJwk: DpopPublicJwk;
  readonly signal?: AbortSignal;
}): Promise<{ readonly accessToken: string; readonly expiresAtEpochMs: number }> {
  const tokenUrl = new URL("/oauth/token", input.origin).toString();
  // Never include `scope` when renewing at /oauth/token: the server rejects it with 400 invalid_scope.
  const body = new URLSearchParams({
    grant_type: AuthTokenExchangeGrantType,
    subject_token: input.accessToken,
    subject_token_type: AuthAccessTokenType,
    requested_token_type: AuthAccessTokenType,
  });
  const dpop = signDpopProof({
    privateKey: input.privateKey,
    publicJwk: input.publicJwk,
    method: "POST",
    url: tokenUrl,
  });

  let response: Response;
  try {
    response = await fetch(tokenUrl, {
      method: "POST",
      headers: {
        "Content-Type": "application/x-www-form-urlencoded",
        DPoP: dpop,
      },
      body: body.toString(),
      redirect: "error",
      ...(input.signal ? { signal: input.signal } : {}),
    });
  } catch {
    throw new DpopAuthError("Could not reach the T3 server to renew the paired session.");
  }

  if (!response.ok) {
    const details = await readDpopErrorDetails(response);
    throw classifyDpopAuthError(response.status, details, "renew");
  }

  let result;
  try {
    result = decodeAccessTokenResult(await response.json());
  } catch {
    throw new DpopAuthError("T3 returned an invalid renewal token response.");
  }
  if (result.token_type !== "DPoP") {
    throw new DpopAuthError(
      "The paired T3 session returned an unexpected credential type. Re-pair with M-x t3-shell-pair.",
      "re-pair",
    );
  }
  return {
    accessToken: result.access_token,
    expiresAtEpochMs: Date.now() + result.expires_in * 1_000,
  };
}
