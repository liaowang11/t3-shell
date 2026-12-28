// The helper reaches a T3 server over SSH: a fake `ssh` runs the remote commands on this machine,
// a fake `t3` stands for the one installed there, and the fixture server answers the forwarded port.
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import http from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { environment, startHelper, startServer, THREAD_ID } from "./fixture-server.mjs";

const root = mkdtempSync(join(tmpdir(), "t3-ssh-host-"));
const dir = join(root, "ssh"), home = join(dir, "home"), bin = join(root, "bin"), authDir = join(root, "auth");
mkdirSync(join(home, "bin"), { recursive: true });
mkdirSync(join(home, ".t3/userdata"), { recursive: true });
mkdirSync(bin);
symlinkSync(fileURLToPath(new URL("stock/fake-ssh.mjs", import.meta.url)), join(bin, "ssh"));
process.env.PATH = `${bin}:${process.env.PATH}`;
process.env.FAKE_SSH_DIR = dir;


let codes = 0;
const server = await startServer({
  descriptor: { ...environment, capabilities: { ...environment.capabilities, accessTokenRenewal: true } },
  http: (req, res) => {
    if (req.url !== "/oauth/token") return false;
    codes += 1;
    res.writeHead(200, { "Content-Type": "application/json" }).end(JSON.stringify({
      access_token: `token-${codes}`, issued_token_type: "urn:ietf:params:oauth:token-type:access_token",
      token_type: "DPoP", expires_in: 3600, scope: "orchestration:read orchestration:operate" }));
    return true;
  },
});

const runtimeFile = join(home, ".t3/userdata/server-runtime.json");
const running = (version = "0.1.18", port = server.port) => writeFileSync(runtimeFile, `${JSON.stringify({ version: 1, pid: process.pid,
  port, origin: `http://127.0.0.1:${port}`, startedAt: "2026-12-08T00:00:00.000Z", serverVersion: version })}\n`);
const calls = () => (existsSync(join(home, "calls")) ? readFileSync(join(home, "calls"), "utf8").trim().split("\n") : []);
/** The process that forwarded a port last, and whether it ends soon. */
const forwarder = () => Number(readFileSync(join(dir, "tunnel"), "utf8"));
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };
async function ends(pid) {
  for (let waited = 0; waited < 100 && alive(pid); waited += 1) await new Promise((resolve) => setTimeout(resolve, 50));
  return !alive(pid);
}
const logins = () => readFileSync(join(dir, "log"), "utf8").trim().split("\n").map((line) => JSON.parse(line));
/** The program the host has: it notes what it is asked and answers as t3 does. */
function install(version = "0.1.18") {
  const file = join(home, "bin/t3");
  writeFileSync(file, `#!/bin/sh
printf '%s\\n' "$*" >> "$HOME/calls"
case "$1 $2" in
  "--version ") echo "t3 v${version}" ;;
  "auth pairing") printf '{\\n  "id": "p1",\\n  "credential": "code-from-host"\\n}\\n' ;;
  "__ssh-helper pick-port") printf ${server.port} ;;
  "__ssh-helper runtime-port") cat "$HOME/serving" ;;
  "__ssh-helper home-owned"|"__ssh-helper owner-elsewhere"|"__ssh-helper keep-server") exit 1 ;;
  "__ssh-helper "*) ;;
  # It ends with the test's directory at the latest.
  "serve "*) echo "$$ ${server.port} 127.0.0.1" > "$HOME/serving"; while [ -d "$HOME" ]; do sleep 1; done ;;
esac
`);
  chmodSync(file, 0o755);
}
function noServer() { rmSync(runtimeFile, { force: true }); }

const helper = startHelper();
const url = "ssh://me@build-box:2222";
const connect = (params = {}) => helper.request("connect", { url, authMode: "pairing", authDir, ...params });

try {
  // A host without T3 is not changed until the user agrees.
  noServer();
  let reply = await connect();
  assert.equal(reply.errorCode, "ssh_not_installed", JSON.stringify(reply));
  assert.match(reply.error, /not installed on build-box/);
  assert.ok(!existsSync(join(home, ".t3/ssh-launch")), "something was started or written");
  console.log("A host without T3 is left alone.");

  // Every login leaves passwords and host keys to the user, and says what to do.
  writeFileSync(join(dir, "refuse"), "me@build-box: Permission denied (publickey,password).\r\n");
  reply = await connect();
  assert.equal(reply.errorCode, "ssh_sign_in");
  assert.match(reply.error, /ssh-add/);
  writeFileSync(join(dir, "refuse"), "Host key verification failed.\r\n");
  reply = await connect();
  assert.equal(reply.errorCode, "ssh_host_key");
  assert.match(reply.error, /Run "ssh -p 2222 me@build-box"/);
  writeFileSync(join(dir, "refuse"), "ssh: connect to host build-box port 2222: Connection refused\r\n");
  reply = await connect();
  assert.equal(reply.errorCode, undefined);
  assert.match(reply.error, /could not reach build-box: connection refused/);
  rmSync(join(dir, "refuse"));
  assert.ok(logins().every((args) => args.includes("BatchMode=yes")), "a login could ask for a password");
  console.log("A refused login is told with what to do about it.");

  // A running server is found, paired with and used.
  install();
  running();
  const connected = await connect({ clientLabel: "Emacs" });
  assert.equal(connected.error, undefined, connected.error);
  assert.equal(connected.result.environmentId, environment.environmentId);
  assert.match(connected.result.webOrigin, /^http:\/\/127\.0\.0\.1:\d+$/);
  assert.notEqual(connected.result.webOrigin, server.origin);
  assert.equal(connected.result.peerPairingAddress, null);
  assert.ok(calls().some((call) => /^auth pairing create --base-dir .*\.t3 --label T3 Shell --json$/.test(call)), calls().join("\n"));
  assert.ok(!calls().some((call) => call.startsWith("serve")), "started a second server");
  console.log("A running server is found, paired with and reached through a forwarded port.");

  // A lost tunnel is replaced, on the same port, and the open thread goes on.
  assert.equal((await helper.request("open", { threadId: THREAD_ID, keep: true })).error, undefined);
  const pairings = codes, from = helper.events.length;
  process.kill(Number(readFileSync(join(dir, "tunnel"), "utf8")), "SIGKILL");
  await helper.event((event) => event.event === "connection" && event.state === "disconnected", from);
  const again = await connect();
  assert.equal(again.error, undefined, again.error);
  assert.equal(again.result.webOrigin, connected.result.webOrigin);
  assert.equal(codes, pairings, "paired again");
  assert.ok(server.calls.filter(({ tag, payload }) => tag === "orchestration.subscribeThread" && payload.afterSequence !== undefined).length, "the open thread was read again");
  console.log("A lost tunnel is replaced without pairing again.");

  // A reconnect whose tunnel still works does not log in again.
  const before = logins().length, drop = helper.events.length;
  server.drop();
  await helper.event((event) => event.event === "connection" && event.state === "disconnected", drop);
  assert.equal((await connect()).error, undefined);
  assert.equal(logins().length, before);
  console.log("A working tunnel is used again.");

  // A page the host serves to itself opens through a port of its own.
  const page = http.createServer((_req, res) => res.end("dev page"));
  await new Promise((resolve) => page.listen(0, "127.0.0.1", resolve));
  const { result: preview, error } = await helper.request("ssh-forward", { url, page: `http://127.0.0.1:${page.address().port}/app?x=1` });
  assert.equal(error, undefined, error);
  assert.equal(new URL(preview.url).pathname, "/app");
  assert.equal(await (await fetch(preview.url)).text(), "dev page");
  const second = await helper.request("ssh-forward", { url, page: `http://127.0.0.1:${page.address().port}/other` });
  assert.equal(new URL(second.result.url).port, new URL(preview.url).port);

  // With a new tunnel its other ports are opened anew: those of the lost connection may hang.
  const oldPreview = forwarder();
  await connect({ pair: true });
  assert.ok(await ends(oldPreview), "a preview kept the port of the connection before");
  const third = await helper.request("ssh-forward", { url, page: `http://127.0.0.1:${page.address().port}/again` });
  assert.equal(await (await fetch(third.result.url)).text(), "dev page");
  page.closeAllConnections();
  await new Promise((resolve) => page.close(resolve));
  console.log("A page of the host opens through a forwarded port.");

  // T3 Shell does not stop a server that it did not start.
  reply = await helper.request("ssh-stop", { url });
  assert.match(reply.error, /did not start the server/);

  // No server runs: the installed program starts one, and only then can it be stopped.
  noServer();
  const other = "ssh://build-box";
  reply = await helper.request("connect", { url: other, authMode: "pairing", authDir });
  assert.equal(reply.error, undefined, reply.error);
  assert.ok(calls().some((call) => /^serve --host 127\.0\.0\.1 --port \d+ --base-dir/.test(call)), calls().join("\n"));
  assert.ok(helper.events.some((event) => event.event === "connection" && event.message === "Starting T3 on build-box"));

  // Only what is surely that server is stopped, and "stopped" is said only then.
  const [state] = readdirSync(join(home, ".t3/ssh-launch")).map((name) => join(home, ".t3/ssh-launch", name)).filter((path) => existsSync(join(path, "pid")));
  const pidFile = join(state, "pid"), started = Number(readFileSync(pidFile, "utf8")), ps = join(home, "bin/ps");
  const stop = () => helper.request("ssh-stop", { url: other });
  const kept = async (what, pattern) => {
    assert.match((await stop()).error ?? "stopped", pattern, what);
    assert.ok(alive(started), `${what}: the process was stopped`);
    assert.ok(existsSync(pidFile), `${what}: the record is gone`);
  };
  writeFileSync(ps, `#!/bin/sh\ncase "$*" in *ruid*) echo "$(($(id -u) + 1)) $(id -u)" ;; *) exec /bin/ps "$@" ;; esac\n`, { mode: 0o755 });
  await kept("the process of another user", /left alone/);
  rmSync(ps);
  writeFileSync(pidFile, `${process.pid}\n`);
  await kept("a process that is no server", /left alone/);
  writeFileSync(pidFile, "99999999\n");
  writeFileSync(runtimeFile, JSON.stringify({ pid: started, port: server.port }));
  await kept("a server that another process runs now", /not the one that T3 Shell started/);
  noServer();
  writeFileSync(pidFile, `${started}\n`);
  // A ps that cannot name a process, as BusyBox's: /proc may tell, or nothing does.
  writeFileSync(ps, "#!/bin/sh\nexit 1\n", { mode: 0o755 });
  assert.equal((await stop()).error === undefined, !alive(started));
  rmSync(ps);
  if (alive(started)) assert.equal((await stop()).error, undefined);
  assert.ok(await ends(started), "the server goes on");
  console.log("A server is started where none runs, and stopped when asked.");

  // A login that needs a second factor goes through the session the user opened.
  running();
  writeFileSync(join(dir, "control"), "");
  writeFileSync(join(dir, "refuse"), "me@build-box: Permission denied (keyboard-interactive).\r\n");
  reply = await helper.request("connect", { url: "ssh://duo-box", authMode: "pairing", authDir });
  assert.equal(reply.error, undefined, reply.error);
  rmSync(join(dir, "refuse"));
  await connect();
  assert.ok(logins().some((args) => args.includes("cancel")), "the session kept the forward");
  console.log("A second factor given in a terminal is enough.");

  // Removing the pairing forgets this host's credentials.
  await connect();
  reply = await helper.request("unpair", { url, authDir });
  assert.deepEqual(reply.result, { origin: url, removed: true });
  assert.ok(await ends(forwarder()), "the tunnel stayed open");
  console.log("Unpairing removes the host's credentials.");

  // The login shell may read no POSIX syntax, as Nushell: only sh gets any.
  for (const command of logins().map((args) => args.slice(args.indexOf("--") + 2)).filter((rest) => rest.length)) {
    assert.match(command.join(" "), /^sh -c '/);
  }

  for (const bad of ["ssh://", "ssh://-oProxyCommand=x", "ssh://a b", "ssh://host/path", "ssh://-x@host"]) {
    assert.match((await helper.request("connect", { url: bad, authDir })).error, /Name the host as ssh does/, bad);
  }
  console.log("SSH host suite passed.");
} finally {
  helper.stop();
  await new Promise((resolve) => helper.child.exitCode !== null ? resolve() : helper.child.once("exit", resolve));
  await server.stop();
  rmSync(root, { recursive: true, force: true });
}
