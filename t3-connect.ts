// The user's T3 Connect account: sign in with a device code and list its machines.
// T3's own clients then trade their sign-in for a relay token.  The relay refuses that trade for
// a device-code sign-in, so a machine from this list is paired with a code like any other server.
import { RelayListEnvironmentsResponse } from "@t3tools/contracts";
import { CONNECT_OAUTH_SCOPES } from "@t3tools/shared/connectAuth";
import * as Schema from "effect/Schema";
import { randomUUID } from "node:crypto";
import { unlink } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { assertAllowedOrigin, readAuthRecord, readPrivateFile, replacePrivateFile, withPrivateFileLock } from "./dpop-auth.ts";

const DEVICE_GRANT = "urn:ietf:params:oauth:grant-type:device_code";
const REQUEST_MS = 10_000;
// A renewal runs under the file's lock: the server hands out each refresh token once.
const LOCK_MS = REQUEST_MS + 5_000;
const RENEW_EARLY_MS = 5 * 60_000;
const SLOWER_S = 5;
const AGAIN = "Sign in again with M-x t3-shell-t3-connect-sign-in.";

type Params = Readonly<Record<string, unknown>>;
type Fail = (text: string, code?: string) => Error;
interface Settings { readonly issuer: string; readonly relayUrl: string; readonly clientId: string }

const Account = Schema.Struct({
  // SIGN-IN tells one sign-in from the next; a renewal keeps it.
  version: Schema.Literal(1), signIn: Schema.String, issuer: Schema.String, relayUrl: Schema.String, clientId: Schema.String,
  accessToken: Schema.String, refreshToken: Schema.NullOr(Schema.String), expiresAtEpochMs: Schema.Number, identity: Schema.NullOr(Schema.String),
});
type Account = typeof Account.Type;
const decodeAccount = Schema.decodeUnknownSync(Schema.fromJsonString(Account));
const decodeCode = Schema.decodeUnknownSync(Schema.Struct({ device_code: Schema.NonEmptyString, user_code: Schema.NonEmptyString,
  verification_uri: Schema.String, verification_uri_complete: Schema.optional(Schema.String), expires_in: Schema.Number, interval: Schema.optional(Schema.Number) }));
const decodeTokens = Schema.decodeUnknownSync(Schema.Struct({ access_token: Schema.NonEmptyString, refresh_token: Schema.optional(Schema.NonEmptyString),
  id_token: Schema.optional(Schema.String), expires_in: Schema.Number }));
const decodeMachines = Schema.decodeUnknownSync(Schema.toCodecJson(RelayListEnvironmentsResponse));

let signingIn: { readonly settings: Settings; readonly deviceCode: string; interval: number; readonly until: number; readonly ended: AbortController } | undefined;
// The last sign-in begun, also while its code is not here yet.
let attempt: AbortController | undefined;
export const endConnectSignIn = () => {
  attempt?.abort();
  attempt = signingIn = undefined;
};
// The listings under way, which a sign-out ends.
const listings = new Set<AbortController>();

const text = (params: Params, name: string) => typeof params[name] === "string" ? params[name].trim() : "";

function readSettings(params: Params, fail: Fail): Settings {
  const clientId = text(params, "clientId");
  if (!clientId) {
    throw fail("T3 Connect needs an OAuth client id that T3 agreed to; set t3-shell-t3-connect-client-id. See https://github.com/pingdotgg/t3code/discussions/67603", "other-settings");
  }
  const address = (name: string, option: string) => {
    try {
      return assertAllowedOrigin(text(params, name), false);
    } catch {
      throw fail(`${option} must be an HTTPS address without a path.`, "other-settings");
    }
  };
  return { clientId, issuer: address("issuer", "t3-shell-t3-connect-issuer"), relayUrl: address("relayUrl", "t3-shell-t3-connect-relay-url") };
}

const sameSettings = (a: Settings, b: Settings) => a.issuer === b.issuer && a.relayUrl === b.relayUrl && a.clientId === b.clientId;

/** The answer's status and JSON, or undefined without one.  An address may hold a code: show no error of it. */
async function call(url: string, init: RequestInit, ended: AbortSignal): Promise<{ readonly status: number; readonly body: unknown } | undefined> {
  try {
    const response = await fetch(url, { ...init, redirect: "error", signal: AbortSignal.any([ended, AbortSignal.timeout(REQUEST_MS)]) });
    const body = await response.text();
    try {
      return { status: response.status, body: JSON.parse(body) };
    } catch {
      return { status: response.status, body: undefined };
    }
  } catch {
    return undefined;
  }
}

const post = (settings: Settings, path: string, form: Record<string, string>, ended: AbortSignal) =>
  call(`${settings.issuer}${path}`, { method: "POST", body: new URLSearchParams({ client_id: settings.clientId, ...form }) }, ended);

const oauthError = (body: unknown) => {
  const code = body !== null && typeof body === "object" && "error" in body ? body.error : undefined;
  return typeof code === "string" && /^[a-z_]{1,40}$/.test(code) ? code : undefined;
};
const refusal = (status: number, body: unknown) => `T3 Connect did not accept the sign-in (${oauthError(body) ?? `HTTP ${status}`}).`;

/** Who signed in, as the ID token says, on one line. */
function identity(idToken: string | undefined): string | null {
  try {
    const claims = JSON.parse(Buffer.from(idToken!.split(".")[1]!, "base64url").toString("utf8"));
    const name = [claims.email, claims.preferred_username, claims.sub].find((value) => typeof value === "string" && value !== "");
    return name === undefined ? null : name.replace(/[\p{C}\p{Z}]+/gu, " ").slice(0, 200);
  } catch {
    return null;
  }
}

function account(settings: Settings, body: unknown, before?: Account): Account {
  const tokens = decodeTokens(body);
  return { version: 1, signIn: before?.signIn ?? randomUUID(), ...settings, accessToken: tokens.access_token, refreshToken: tokens.refresh_token ?? before?.refreshToken ?? null,
    expiresAtEpochMs: Date.now() + tokens.expires_in * 1_000, identity: identity(tokens.id_token) ?? before?.identity ?? null };
}

const signedOut = (fail: Fail) => fail(`You are signed out of T3 Connect. ${AGAIN}`, "signed-out");

export const isConnectMethod = (method: unknown): method is string => typeof method === "string" && method.startsWith("t3-connect-");

export async function connectRequest(method: string, params: Params, fail: Fail) {
  const authDir = text(params, "authDir");
  if (!authDir) throw fail("Enter an auth storage directory.");
  const file = join(authDir, "t3-connect.json");
  const locked = <T>(action: () => Promise<T>) => withPrivateFileLock(authDir, file, action, LOCK_MS);
  const remove = () => unlink(file).then(() => true, (error) => { if (error?.code === "ENOENT") return false; throw error; });

  const read = async (settings: Settings): Promise<Account> => {
    const saved = await readPrivateFile(file);
    if (saved === null) throw signedOut(fail);
    let found: Account;
    try {
      found = decodeAccount(saved);
    } catch {
      throw fail(`The saved T3 Connect sign-in is damaged. ${AGAIN}`);
    }
    if (!sameSettings(found, settings)) throw fail(`The T3 Connect settings are not those you signed in with. ${AGAIN}`, "other-settings");
    return found;
  };

  /** The account with a token that still works, renewed if it is about to end or is the REFUSED one. */
  const current = (settings: Settings, ended: AbortSignal, refused?: string) => locked(async () => {
    const saved = await read(settings);
    if (saved.accessToken !== refused && saved.expiresAtEpochMs - RENEW_EARLY_MS > Date.now()) return saved;
    const over = async () => { await remove(); return fail(`T3 Connect ended this sign-in. ${AGAIN}`, "signed-out"); };
    if (saved.refreshToken === null) throw await over();
    const answer = await post(settings, "/oauth/token", { grant_type: "refresh_token", refresh_token: saved.refreshToken }, ended);
    if (ended.aborted) throw signedOut(fail);
    if (answer === undefined || answer.status >= 500 || answer.status === 408 || answer.status === 429) {
      throw fail("T3 Connect could not be reached to renew your sign-in.");
    }
    if (answer.status >= 400) throw await over();
    let renewed: Account;
    try {
      renewed = account(settings, answer.body, saved);
    } catch {
      throw fail("T3 Connect answered the renewal in a way T3 Shell does not know.");
    }
    await replacePrivateFile(authDir, file, renewed);
    return renewed;
  });

  switch (method) {
    case "t3-connect-sign-in": {
      const settings = readSettings(params, fail);
      endConnectSignIn();
      const ended = attempt = new AbortController();
      const answer = await post(settings, "/oauth/device_authorization", { scope: CONNECT_OAUTH_SCOPES.join(" ") }, ended.signal);
      if (ended.signal.aborted) throw fail("The sign-in to T3 Connect was cancelled.", "cancelled");
      if (answer === undefined || answer.status >= 500) throw fail("T3 Connect could not be reached. Check your connection.");
      if (answer.status >= 400) throw fail(refusal(answer.status, answer.body));
      let code: ReturnType<typeof decodeCode>;
      try {
        code = decodeCode(answer.body);
        for (const page of [code.verification_uri, code.verification_uri_complete ?? code.verification_uri]) assertAllowedOrigin(new URL(page).origin, false);
      } catch {
        throw fail("T3 Connect answered the sign-in in a way T3 Shell does not know.");
      }
      signingIn = { settings, deviceCode: code.device_code, interval: code.interval ?? SLOWER_S, until: Date.now() + code.expires_in * 1_000, ended };
      return { userCode: code.user_code, page: code.verification_uri, link: code.verification_uri_complete ?? code.verification_uri, expiresIn: code.expires_in };
    }
    case "t3-connect-wait": {
      const flow = signingIn;
      if (flow === undefined) throw fail("No sign-in to T3 Connect is under way.");
      const { settings, ended: { signal } } = flow;
      const cancelled = () => fail("The sign-in to T3 Connect was cancelled.", "cancelled");
      const expired = () => fail("The time to enter the code ran out. Start the sign-in again.", "expired");
      try {
        for (;;) {
          await sleep(Math.max(0, Math.min(flow.interval * 1_000, flow.until - Date.now())), undefined, { signal }).catch(() => { throw cancelled(); });
          if (Date.now() >= flow.until) throw expired();
          const answer = await post(settings, "/oauth/token", { grant_type: DEVICE_GRANT, device_code: flow.deviceCode }, signal);
          if (signal.aborted) throw cancelled();
          const problem = answer === undefined || answer.status >= 500 ? "slow_down" : answer.status < 400 ? undefined : oauthError(answer.body) ?? "";
          if (problem === "authorization_pending") continue;
          if (problem === "slow_down") {
            flow.interval += SLOWER_S;
            continue;
          }
          if (problem === "expired_token") throw expired();
          if (problem === "access_denied") throw fail("The sign-in to T3 Connect was refused in the browser.", "denied");
          if (problem !== undefined) throw fail(refusal(answer!.status, answer!.body));
          let signed: Account;
          try {
            signed = account(settings, answer!.body);
          } catch {
            throw fail("T3 Connect answered the sign-in in a way T3 Shell does not know.");
          }
          await locked(async () => {
            if (signal.aborted) throw cancelled();
            await replacePrivateFile(authDir, file, signed);
          });
          return { identity: signed.identity, signIn: signed.signIn };
        }
      } finally {
        if (signingIn === flow) signingIn = undefined;
      }
    }
    case "t3-connect-cancel":
      endConnectSignIn();
      return null;
    case "t3-connect-machines": {
      if (await readPrivateFile(file) === null) throw signedOut(fail);
      const settings = readSettings(params, fail);
      const ended = new AbortController();
      listings.add(ended);
      try {
        const list = ({ accessToken }: Account) =>
          call(`${settings.relayUrl}/v1/environments`, { headers: { authorization: `Bearer ${accessToken}` } }, ended.signal);
        let saved = await current(settings, ended.signal);
        let answer = await list(saved);
        if (answer?.status === 401 && !ended.signal.aborted) {
          saved = await current(settings, ended.signal, saved.accessToken);
          answer = await list(saved);
        }
        // Another Emacs may have signed out or in meanwhile.
        if (ended.signal.aborted) throw signedOut(fail);
        if ((await read(settings)).signIn !== saved.signIn) return await connectRequest(method, params, fail);
        if (answer === undefined) throw fail("T3 Connect could not be reached.");
        if (answer.status === 401 || answer.status === 403) throw fail("T3 Connect does not accept this sign-in for its list of machines.");
        if (answer.status >= 400) throw fail(`T3 Connect could not list your machines (HTTP ${answer.status}).`);
        let machines: ReturnType<typeof decodeMachines>["environments"];
        try {
          machines = decodeMachines(answer.body).environments;
        } catch {
          throw fail("T3 Connect answered in a way T3 Shell does not know.");
        }
        const paired = async (origin: string) => (await readAuthRecord(authDir, origin).catch(() => null))?.environmentId;
        const servers = await Promise.all((Array.isArray(params.servers) ? params.servers : []).filter((url) => typeof url === "string")
          .map(async (url: string) => ({ url, id: await paired(url) })));
        return { identity: saved.identity, signIn: saved.signIn, machines: await Promise.all(machines.map(async ({ environmentId: id, label, endpoint }) => {
          let url: string | null = null;
          try {
            url = assertAllowedOrigin(endpoint.httpBaseUrl, false);
          } catch { /* No address a pairing code may go to. */ }
          return { id, label, url, paired: url !== null && await paired(url) === id, server: servers.find((server) => server.id === id)?.url ?? null };
        })) };
      } finally {
        listings.delete(ended);
      }
    }
    case "t3-connect-sign-out": {
      endConnectSignIn();
      for (const ended of listings) ended.abort();
      const wanted = text(params, "signIn");
      return { signedOut: await locked(async () => {
        const saved = wanted ? await readPrivateFile(file) : null;
        let now: Account | undefined;
        try {
          now = saved === null ? undefined : decodeAccount(saved);
        } catch { /* A damaged one is nobody's. */ }
        if (now !== undefined && now.signIn !== wanted) throw fail("Another T3 Connect sign-in is saved now. Look at the list again.", "other-account");
        return remove();
      }) };
    }
    default:
      throw fail("Unknown helper method.");
  }
}
