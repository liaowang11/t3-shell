#!/usr/bin/env node
// An `ssh` for tests: the "host" is this machine with another home directory.  A setup links it
// as `ssh` in a directory on PATH.  $FAKE_SSH_DIR has the host's state:
//   home/      the home directory remote commands see, with its own programs in bin/
//   refuse     when present, every login ends with this text on stderr
//   control    when present, the configured ControlMaster is signed in: only ControlPath=none is refused
//   log        one JSON array of arguments for each call
//   tunnel     the process id of the last call that forwards a port
import { spawn } from "node:child_process";
import { appendFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { connect, createServer } from "node:net";
import { join } from "node:path";

const dir = process.env.FAKE_SSH_DIR;
const args = process.argv.slice(2);
appendFileSync(join(dir, "log"), `${JSON.stringify(args)}\n`);

const flags = new Set(), options = {}, forwards = [];
let index = 0, port = "22", control;
for (; index < args.length && args[index] !== "--"; index += 1) {
  const arg = args[index];
  if (arg === "-o") { const [key, ...value] = args[++index].split("="); options[key] = value.join("="); }
  else if (arg === "-L") forwards.push(args[++index]);
  else if (arg === "-p") port = args[++index];
  else if (arg === "-O") control = args[++index];
  else if (arg === "-F") index += 1;
  else flags.add(arg);
}
const [target, ...command] = args.slice(index + 1);
const [user, name] = target.includes("@") ? target.split("@") : ["tester", target];
const master = existsSync(join(dir, "control")) && options.ControlPath !== "none";

if (flags.has("-G")) {
  console.log(`user ${user}\nhostname ${name}\nport ${port}\ncontrolpath ${existsSync(join(dir, "control")) ? join(dir, "control") : "none"}`);
  process.exit(0);
}
if (control) process.exit(master ? 0 : 255);
if (existsSync(join(dir, "refuse")) && !master) {
  process.stderr.write(readFileSync(join(dir, "refuse")));
  process.exit(255);
}
if (forwards.length) writeFileSync(join(dir, "tunnel"), String(process.pid));
for (const forward of forwards) {
  const [, bind, local, host, remote] = /^([^:]+):(\d+):(\[.*\]|[^:]+):(\d+)$/.exec(forward);
  createServer((client) => {
    const upstream = connect({ host: host.replace(/^\[|\]$/g, ""), port: Number(remote) });
    client.pipe(upstream).pipe(client);
    for (const socket of [client, upstream]) socket.on("error", () => { client.destroy(); upstream.destroy(); });
  }).on("error", (error) => {
    process.stderr.write(`bind [${bind}]:${local}: ${error.message}\nchannel_setup_fwd_listener_tcpip: cannot listen to port: ${local}\n`);
  }).listen(Number(local), bind);
}
// This machine's own t3 must not serve as the host's, so the login shell reads no profile.
const shell = join(dir, "bash");
if (!existsSync(shell)) writeFileSync(shell, '#!/bin/sh\nshift\nexec /bin/sh "$@"\n', { mode: 0o755 });
const child = spawn("/bin/sh", ["-c", command.join(" ")], {
  stdio: "inherit",
  // As sshd: each login is a session of its own, which the end of the local program does not kill.
  detached: true,
  env: { ...process.env, HOME: join(dir, "home"), SHELL: shell, PATH: `${join(dir, "home", "bin")}:/usr/bin:/bin:/usr/sbin:/sbin` },
});
child.on("exit", (code, signal) => process.exit(signal ? 255 : code));
for (const signal of ["SIGTERM", "SIGHUP"]) process.on(signal, () => { child.kill(signal); process.exit(255); });
