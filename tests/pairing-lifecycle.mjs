// End-to-end lifecycle test against a disposable stock T3 server (v0.1.11 or v0.1.14).
// Tests bearer + pairing co-existence, DPoP HTTP & WS calls, live renewal,
// persisted reconnect (including expired-token renewal), revocation, and re-pairing.
//   T3_BIN="t3" node tests/pairing-lifecycle.mjs
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import net from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const t3CmdParts = (process.env.T3_BIN || "npx --yes t3@0.1.11").trim().split(/\s+/);
const [t3Bin, ...t3PrefixArgs] = t3CmdParts;

async function freePort() {
  const srv = net.createServer();
  await new Promise((resolve) => srv.listen(0, "127.0.0.1", resolve));
  const { port } = srv.address();
  await new Promise((resolve) => srv.close(resolve));
  return port;
}

const workDir = mkdtempSync(join(tmpdir(), "t3-pairing-lifecycle-"));
const baseDir = join(workDir, "t3-home");
const authDir = join(workDir, "auth");
const port = await freePort();
const origin = `http://127.0.0.1:${port}`;
const cleanEnv = Object.fromEntries(
  Object.entries(process.env).filter(([k]) => !k.startsWith("CLAUDE") && !k.startsWith("ANTHROPIC")),
);

function t3Cli(...args) {
  return execFileSync(t3Bin, [...t3PrefixArgs, ...args], {
    env: cleanEnv,
    encoding: "utf8",
  });
}

// Its own process group: stopping `npx` alone would leave T3 running.
const serverProc = spawn(
  t3Bin,
  [...t3PrefixArgs, "--no-browser", "--host", "127.0.0.1", "--port", String(port), "--base-dir", baseDir],
  { env: cleanEnv, detached: true, stdio: ["ignore", "pipe", "pipe"] },
);

function spawnHelper() {
  const proc = spawn(process.execPath, [fileURLToPath(new URL("../dist/helper.mjs", import.meta.url))], {
    stdio: ["pipe", "pipe", "inherit"],
    timeout: 45_000,
  });
  const pending = new Map();
  const waiters = new Set();
  const connectionEvents = [];
  let seq = 0;
  createInterface({ input: proc.stdout }).on("line", (line) => {
    const msg = JSON.parse(line);
    if (msg.event === "connection") {
      connectionEvents.push(msg);
      for (const check of [...waiters]) check();
    }
    const done = pending.get(msg.id);
    if (!done) return;
    pending.delete(msg.id);
    done(msg);
  });
  return {
    request(method, params = {}) {
      const id = ++seq;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(new Error(`Timed out waiting for ${method}`));
        }, 20_000);
        pending.set(id, (msg) => { clearTimeout(timer); resolve(msg); });
        proc.stdin.write(`${JSON.stringify({ id, method, params })}\n`);
      });
    },
    waitConnection(predicate, label) {
      const existing = connectionEvents.find(predicate);
      if (existing) return Promise.resolve(existing);
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          waiters.delete(check);
          reject(new Error(`Timed out waiting for connection event: ${label}`));
        }, 15_000);
        const check = () => {
          const match = connectionEvents.find(predicate);
          if (!match) return;
          clearTimeout(timer);
          waiters.delete(check);
          resolve(match);
        };
        waiters.add(check);
      });
    },
    clearEvents() {
      connectionEvents.length = 0;
    },
    close() {
      proc.stdin.end();
      proc.kill();
    },
  };
}

let helper;
try {
  const deadline = Date.now() + 60_000;
  let descriptor = null;
  while (Date.now() < deadline) {
    try {
      const r = await fetch(`${origin}/.well-known/t3/environment`, { signal: AbortSignal.timeout(1_000) });
      if (r.ok) { descriptor = await r.json(); break; }
    } catch {}
    await new Promise((r) => setTimeout(r, 250));
  }
  assert.ok(descriptor, "Disposable T3 server did not become ready");
  assert.equal(descriptor.capabilities.accessTokenRenewal, true);

  // 1. Bearer token auth still connects cleanly on the same server.
  const bearerToken = t3Cli(
    "auth", "session", "issue", "--base-dir", baseDir,
    "--scope", "orchestration:read", "--scope", "orchestration:operate", "--ttl", "1h", "--token-only",
  ).trim();
  helper = spawnHelper();
  const bearerConn = await helper.request("connect", { url: origin, token: bearerToken });
  assert.equal(bearerConn.error, undefined, bearerConn.error);
  assert.equal(bearerConn.result.environmentId, descriptor.environmentId);
  assert.equal((await helper.request("project-group-preflight", {})).error, undefined);
  await helper.request("detach", {});

  // 2. Pair using a one-time pairing link and exercise WS RPC + DPoP HTTP (/api/auth/session).
  const pairing1 = JSON.parse(
    t3Cli("auth", "pairing", "create", "--base-dir", baseDir, "--base-url", origin, "--json"),
  );
  assert.ok(pairing1.pairUrl && pairing1.credential);
  const paired = await helper.request("pair", {
    pairingUrl: pairing1.pairUrl,
    authDir,
    clientLabel: "Lifecycle Test",
  });
  assert.equal(paired.error, undefined, paired.error);
  assert.equal(paired.result.environmentId, descriptor.environmentId);

  const authDigest = createHash("sha256").update(origin, "utf8").digest("hex").slice(0, 24);
  const recordPath = join(authDir, `env-${authDigest}.json`);
  const record1 = JSON.parse(readFileSync(recordPath, "utf8"));
  assert.equal(record1.thumbprint, paired.result.thumbprint);
  assert.ok(record1.accessToken);

  const pairConn = await helper.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(pairConn.error, undefined, pairConn.error);
  assert.equal((await helper.request("projects", {})).error, undefined);
  // Exercises DPoP HTTP GET /api/auth/session.
  assert.equal((await helper.request("project-group-preflight", {})).error, undefined);

  // 3. Live renewal keeps WebSocket open and rotates the persisted access token.
  const renewed = await helper.request("renew-auth", {});
  assert.equal(renewed.error, undefined, renewed.error);
  assert.equal(renewed.result.thumbprint, record1.thumbprint);
  const record2 = JSON.parse(readFileSync(recordPath, "utf8"));
  assert.ok(record2.accessToken);
  assert.notEqual(record2.accessToken, record1.accessToken);
  assert.equal((await helper.request("projects", {})).error, undefined);
  assert.equal((await helper.request("project-group-preflight", {})).error, undefined);

  // 4. Restart helper + simulate expired local token (<30d sliding window): reconnects & renews transparently.
  helper.close();
  writeFileSync(recordPath, `${JSON.stringify({ ...record2, expiresAtEpochMs: Date.now() - 10_000 }, null, 2)}\n`);
  helper = spawnHelper();
  const reconnectConn = await helper.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(reconnectConn.error, undefined, reconnectConn.error);
  const record3 = JSON.parse(readFileSync(recordPath, "utf8"));
  assert.notEqual(record3.accessToken, record2.accessToken, "Expired token must renew transparently on reconnect");
  assert.ok(record3.expiresAtEpochMs > Date.now() + 60_000);
  assert.equal((await helper.request("project-group-preflight", {})).error, undefined);

  // 5. Revoking the server session drops the live WebSocket immediately and returns re-pair.
  const sessions = JSON.parse(t3Cli("auth", "session", "list", "--base-dir", baseDir, "--json"));
  const dpopSessions = sessions.filter((s) => s.method === "dpop-access-token");
  assert.equal(dpopSessions.length, 1, `Expected 1 DPoP session, saw ${JSON.stringify(sessions)}`);
  helper.clearEvents();
  t3Cli("auth", "session", "revoke", "--base-dir", baseDir, dpopSessions[0].sessionId);
  await helper.waitConnection((ev) => ev.state === "disconnected", "WS closed on revocation");

  const rejected = await helper.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(rejected.errorCode, "re-pair");
  assert.equal(JSON.parse(readFileSync(recordPath, "utf8")).accessToken, null);

  // 6. Re-pair with a fresh link rotates the proof key thumbprint and recovers cleanly.
  const pairing2 = JSON.parse(
    t3Cli("auth", "pairing", "create", "--base-dir", baseDir, "--json"),
  );
  const rePaired = await helper.request("pair", { url: origin, code: pairing2.credential, authDir });
  assert.equal(rePaired.error, undefined, rePaired.error);
  assert.notEqual(rePaired.result.thumbprint, record1.thumbprint);
  const recovered = await helper.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(recovered.error, undefined, recovered.error);
  assert.equal((await helper.request("projects", {})).error, undefined);

  console.log(`Pairing lifecycle passed (${descriptor.serverVersion}, ${t3CmdParts.join(" ")}).`);
} finally {
  helper?.close();
  process.kill(-serverProc.pid, "SIGTERM");
  await new Promise((r) => serverProc.once("exit", r)).catch(() => {});
  rmSync(workDir, { recursive: true, force: true });
}
