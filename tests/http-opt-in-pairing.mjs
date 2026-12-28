// Non-loopback HTTP opt-in verification for pairing mode against a disposable stock T3 server.
//   T3_BIN=t3 node tests/http-opt-in-pairing.mjs
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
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

const workDir = mkdtempSync(join(tmpdir(), "t3-http-optin-pair-"));
const baseDir = join(workDir, "t3-home");
const authDir = join(workDir, "auth");
const port = await freePort();
const targetOrigin = `http://127.0.0.1:${port}`;
const cleanEnv = Object.fromEntries(
  Object.entries(process.env).filter(([k]) => !k.startsWith("CLAUDE") && !k.startsWith("ANTHROPIC")),
);

// Its own process group: stopping `npx` alone would leave T3 running.
const serverProc = spawn(
  t3Bin,
  [...t3PrefixArgs, "--no-browser", "--host", "127.0.0.1", "--port", String(port), "--base-dir", baseDir],
  { env: cleanEnv, detached: true, stdio: ["ignore", "pipe", "pipe"] },
);

const proxySockets = new Set();
let proxyConnections = 0;
const proxy = net.createServer((client) => {
  proxyConnections++;
  const upstream = net.connect(port, "127.0.0.1");
  for (const [s, p] of [[client, upstream], [upstream, client]]) {
    proxySockets.add(s);
    s.on("error", () => p.destroy());
    s.on("close", () => { proxySockets.delete(s); p.destroy(); });
  }
  client.pipe(upstream).pipe(client);
});
await new Promise((resolve) => proxy.listen(0, "127.0.0.1", resolve));
const proxyUrl = `http://localhost.:${proxy.address().port}`;

let helper;
try {
  const deadline = Date.now() + 60_000;
  let ready = false;
  while (Date.now() < deadline) {
    try {
      const r = await fetch(`${targetOrigin}/.well-known/t3/environment`, { signal: AbortSignal.timeout(1_000) });
      if (r.ok) { ready = true; break; }
    } catch {}
    await new Promise((r) => setTimeout(r, 250));
  }
  assert.ok(ready, "Disposable T3 server did not start in time");

  const pairing = JSON.parse(
    execFileSync(t3Bin, [...t3PrefixArgs, "auth", "pairing", "create", "--base-dir", baseDir, "--json"], {
      env: cleanEnv,
      encoding: "utf8",
    }),
  );
  assert.ok(pairing.credential, "Expected one-time pairing credential");

  helper = spawn(process.execPath, [fileURLToPath(new URL("../dist/helper.mjs", import.meta.url))], {
    stdio: ["pipe", "pipe", "inherit"],
    timeout: 35_000,
  });
  const lines = createInterface({ input: helper.stdout })[Symbol.asyncIterator]();
  let id = 0;
  async function request(method, params = {}) {
    helper.stdin.write(`${JSON.stringify({ id: ++id, method, params })}\n`);
    for (;;) {
      const { done, value } = await lines.next();
      assert.ok(!done, `Helper closed before completing ${method}`);
      const reply = JSON.parse(value);
      if (reply.id === id) return reply;
    }
  }

  for (const params of [
    { url: proxyUrl, code: pairing.credential, authDir },
    { pairingUrl: `${proxyUrl}/pair#token=${pairing.credential}`, authDir, allowHttp: "true" },
  ]) {
    assert.match((await request("pair", params)).error, /Use HTTPS/);
  }
  assert.match(
    (await request("pair", { url: `${proxyUrl}/path`, code: pairing.credential, authDir, allowHttp: true })).error,
    /must be an HTTP\(S\) origin/,
  );
  assert.equal(proxyConnections, 0, "Rejected pair requests must not reach the server");

  const paired = await request("pair", {
    pairingUrl: `${proxyUrl}/pair#token=${pairing.credential}`,
    authDir,
    allowHttp: true,
  });
  assert.equal(paired.error, undefined, paired.error);
  assert.ok(proxyConnections > 0, "Opted-in pairing must reach the server");

  const beforeDeniedConnect = proxyConnections;
  assert.match(
    (await request("connect", { url: proxyUrl, authMode: "pairing", authDir })).error,
    /Use HTTPS/,
  );
  assert.equal(proxyConnections, beforeDeniedConnect, "Connect without allowHttp must not hit server");

  const connected = await request("connect", {
    url: proxyUrl,
    authMode: "pairing",
    authDir,
    allowHttp: true,
  });
  assert.equal(connected.error, undefined, connected.error);
  assert.equal(connected.result.environmentId, paired.result.environmentId);

  console.log(`Pairing HTTP opt-in passed against ${t3CmdParts.join(" ")}.`);
} finally {
  if (helper) { helper.stdin.end(); helper.kill(); }
  for (const s of proxySockets) s.destroy();
  proxy.close();
  process.kill(-serverProc.pid, "SIGTERM");
  await new Promise((r) => serverProc.once("exit", r)).catch(() => {});
  rmSync(workDir, { recursive: true, force: true });
}
