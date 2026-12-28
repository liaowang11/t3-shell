// A T3 server on a host that only SSH reaches, as the desktop app's SSH environments:
// find or start the server there, forward a local port to it, and get a pairing code.
// The system `ssh` does all of it, so ~/.ssh/config, agents and jump hosts work as usual.
import { buildRemoteLaunchScript } from "@t3tools/ssh/tunnel";
import { compareSemverVersions, parseSemver } from "@t3tools/shared/semver";
import { type ChildProcess, spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { connect as connectSocket, createServer } from "node:net";
import { homedir, hostname } from "node:os";
import { setTimeout as delay } from "node:timers/promises";

export type SshErrorCode = "ssh_sign_in" | "ssh_host_key" | "ssh_not_installed" | "ssh_no_program";

export class SshError extends Error {
  constructor(text: string, readonly code?: SshErrorCode) { super(text); }
}

export interface SshHost {
  /** What ~/.ssh/config calls it: an alias or a host name. */
  readonly name: string;
  readonly user?: string;
  readonly port?: number;
}

const ADDRESS = /^ssh:\/\/(?:([\w.+-]+)@)?(\[[0-9a-f:.]+\]|[a-z0-9_][\w.-]*)(?::(\d{1,5}))?\/?$/iu;

/** The host an address such as ssh://build-box or ssh://me@host:2222 names, or undefined. */
export function sshHost(address: string): SshHost | undefined {
  const [, user, name, port] = ADDRESS.exec(address.trim()) ?? [];
  if (!name || user?.startsWith("-")) return undefined;
  return { name: name.replace(/^\[|\]$/gu, ""), ...(user ? { user } : {}), ...(port ? { port: Number(port) } : {}) };
}

export const sshAddress = (host: SshHost): string =>
  `ssh://${host.user ? `${host.user}@` : ""}${host.name.includes(":") ? `[${host.name}]` : host.name}${host.port ? `:${host.port}` : ""}`;

const destination = (host: SshHost) => (host.user ? `${host.user}@${host.name}` : host.name);
/** The command a user would type, for messages. */
const typed = (host: SshHost) => `ssh ${host.port ? `-p ${host.port} ` : ""}${destination(host)}`;
const quoted = (text: string) => `'${text.replaceAll("'", "'\\''")}'`;

function baseArgs(host: SshHost): string[] {
  return ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-o", "RemoteCommand=none", "-o", "RequestTTY=no",
    "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", ...(host.port ? ["-p", String(host.port)] : [])];
}

/** SSH's own complaint in STDERR in words that say what to do, or undefined when it is not SSH's. */
function sshFailure(host: SshHost, stderr: string): SshError | undefined {
  if (/REMOTE HOST IDENTIFICATION HAS CHANGED/u.test(stderr)) {
    return new SshError(`The host key of ${host.name} has changed since you trusted it. Run "${typed(host)}" in a terminal and check it before you connect again.`, "ssh_host_key");
  }
  if (/Host key verification failed/u.test(stderr)) {
    return new SshError(`SSH does not know the host key of ${host.name} yet. Run "${typed(host)}" in a terminal, check the key and accept it, then connect again.`, "ssh_host_key");
  }
  if (/permission denied \(|authentication failed|too many authentication failures/iu.test(stderr)) {
    return new SshError(`${host.name} did not accept a key. T3 Shell never asks for an SSH password: load your key with ssh-add, or install one with ssh-copy-id. For a host that needs a second factor, turn on ControlMaster in ~/.ssh/config and sign in once in a terminal.`, "ssh_sign_in");
  }
  if (/Could not resolve hostname/u.test(stderr)) return new SshError(`SSH does not know a host named ${host.name}.`);
  const reach = /(Connection refused|Connection timed out|Operation timed out|No route to host|Network is unreachable|Connection closed|Connection reset|Broken pipe)/u.exec(stderr);
  return reach ? new SshError(`SSH could not reach ${host.name}: ${reach[1]!.toLowerCase()}.`) : undefined;
}

interface Output { readonly code: number | null; readonly stdout: string; readonly stderr: string }

function start(args: readonly string[], onError: (error: SshError) => void): ChildProcess {
  const child = spawn("ssh", args, { stdio: ["pipe", "pipe", "pipe"] });
  child.on("error", (error: NodeJS.ErrnoException) => onError(error.code === "ENOENT"
    ? new SshError("There is no ssh program in PATH. Install OpenSSH.", "ssh_no_program")
    : new SshError("The ssh program could not be started.")));
  // ssh may exit before it read everything.
  child.stdin!.on("error", () => {});
  return child;
}

function run(args: readonly string[], input: string, timeoutMs: number, signal: AbortSignal): Promise<Output> {
  return new Promise((resolve, reject) => {
    const child = start(args, reject);
    let stdout = "", stderr = "";
    child.stdout!.setEncoding("utf8").on("data", (chunk) => { stdout += chunk; });
    child.stderr!.setEncoding("utf8").on("data", (chunk) => { stderr += chunk; });
    const stop = AbortSignal.any([signal, AbortSignal.timeout(timeoutMs)]);
    const abort = () => {
      child.kill();
      reject(signal.aborted ? new SshError("The connection attempt was cancelled.") : new SshError("The host took too long to answer over SSH."));
    };
    if (stop.aborted) return abort();
    stop.addEventListener("abort", abort, { once: true });
    child.on("close", (code) => {
      stop.removeEventListener("abort", abort);
      resolve({ code, stdout, stderr });
    });
    child.stdin!.end(input);
  });
}

// Shells that take `-l -c` read their own profile first; the desktop app does the same.
const LOGIN_SHELL = `sh -c ${quoted('case "${SHELL##*/}" in bash|zsh|ksh|fish|nu) exec "$SHELL" -l -c "exec sh -s" ;; *) exec sh -l -s ;; esac')}`;

/** Run SCRIPT on HOST with ARGS, in the login shell's environment, where t3 and the agents are on PATH. */
async function runScript(host: SshHost, script: string, args: readonly string[], timeoutMs: number, signal: AbortSignal): Promise<string> {
  // The user's own forwards for this host belong to the user's own sessions.
  const output = await run([...baseArgs(host), "-o", "ClearAllForwardings=yes", "--", destination(host), LOGIN_SHELL],
    `set -- ${args.map(quoted).join(" ")}\n${script}`, timeoutMs, signal);
  if (output.code === 0) return output.stdout;
  const failure = sshFailure(host, output.stderr);
  if (output.code === 255 && failure) throw failure;
  // T3's scripts end with a plain sentence; a profile or the server's log may surround it.
  const sentence = output.stderr.split(/\r?\n/u).map((line) => line.trim())
    .find((line) => /^(?:Remote (?:host|T3)|The |A T3 |Another |Could not |Cannot |Checksum |Failed |T3 Shell )/u.test(line));
  throw new SshError(sentence ? `${host.name}: ${sentence}` : `T3 could not be started on ${host.name}. Run "${typed(host)}" and look at the newest log under ~/.t3/ssh-launch.`);
}

const REPORT = "t3-shell-report";
// Prints what is there and changes nothing.
const LOOK_SCRIPT = `set -u
T3_HOME="$HOME/.t3"
RUNTIME="$T3_HOME/userdata/server-runtime.json"
if [ -r "$RUNTIME" ]; then
  SERVER_PID="$(tr -d '\\n' <"$RUNTIME" | sed -n 's/.*"pid"[: ]*\\([0-9][0-9]*\\).*/\\1/p')"
  if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
    printf '\\n${REPORT} server %s\\n' "$(tr -d '\\n' <"$RUNTIME")"
  fi
fi
SYSTEM_T3="$(command -v t3 2>/dev/null || true)"
if [ -n "$SYSTEM_T3" ]; then
  printf '\\n${REPORT} program %s %s\\n' "$("$SYSTEM_T3" --version </dev/null 2>/dev/null | tail -n 1)" "$SYSTEM_T3"
fi
for DIR in "$T3_HOME"/runtime/versions/*; do
  if [ -x "$DIR/t3" ] && [ -f "$DIR/.install-complete" ]; then
    printf '\\n${REPORT} program t3 v%s %s\\n' "$(cat "$DIR/.install-complete")" "$DIR/t3"
  fi
done
exit 0
`;

export interface RemoteServer { readonly host: string; readonly port: number; readonly version?: string }
interface Program { readonly version: string; readonly path: string }

/** What the host has: a server that runs, and the t3 programs that are installed. */
async function look(host: SshHost, signal: AbortSignal): Promise<{ server?: RemoteServer; programs: Program[] }> {
  const lines = (await runScript(host, LOOK_SCRIPT, [], 60_000, signal)).split(/\r?\n/u)
    .flatMap((line) => line.startsWith(`${REPORT} `) ? [line.slice(REPORT.length + 1)] : []);
  let server: RemoteServer | undefined;
  const programs: Program[] = [];
  for (const line of lines) {
    const [, version, path] = /^program t3 v(\S+) (\/.+)$/u.exec(line) ?? [];
    if (version && path && parseSemver(version)) programs.push({ version, path });
    if (!line.startsWith("server ")) continue;
    try {
      const state = JSON.parse(line.slice("server ".length)) as { port?: unknown; origin?: unknown; serverVersion?: unknown };
      const origin = new URL(String(state.origin));
      if (origin.protocol === "http:" && Number.isInteger(state.port)) {
        server = { host: origin.hostname, port: state.port as number,
          ...(typeof state.serverVersion === "string" ? { version: state.serverVersion } : {}) };
      }
    } catch { /* A record this version cannot read counts as no server. */ }
  }
  return { ...(server ? { server } : {}), programs };
}

// The desktop's launch script asks the t3 program for help that older ones do not give.
const LAUNCHABLE = "0.1.17";

const stateKey = (host: SshHost, resolved: ReadonlyMap<string, string>) =>
  // As the desktop names the same connection, so both find one server's record.
  createHash("sha256").update([host.name, resolved.get("hostname") ?? host.name, host.user ?? resolved.get("user") ?? "",
    String(host.port ?? resolved.get("port") ?? "")].join("\0")).digest("hex").slice(0, 16);

/** Who started a server, so that neither the desktop app nor T3 Shell stops the other's. */
const launcherId = () => createHash("sha256").update(`t3-shell\0${hostname()}\0${homedir()}`).digest("hex").slice(0, 32);

/** What ~/.ssh/config makes of HOST. */
async function resolveHost(host: SshHost, signal: AbortSignal): Promise<Map<string, string>> {
  const output = await run([...baseArgs(host), "-G", "--", destination(host)], "", 15_000, signal);
  const values = new Map<string, string>();
  for (const line of output.stdout.split(/\r?\n/u)) {
    const [key, ...rest] = line.trim().split(/\s+/u);
    if (key && rest.length && !values.has(key)) values.set(key, rest.join(" "));
  }
  return values;
}

function lastJson(stdout: string): Record<string, unknown> | undefined {
  for (const line of stdout.trim().split(/\r?\n/u).reverse()) {
    try {
      const value: unknown = JSON.parse(line);
      if (value !== null && typeof value === "object") return value as Record<string, unknown>;
    } catch { /* The profile's output, not T3's. */ }
  }
  const [text] = /\{[^]*\}/u.exec(stdout) ?? [];
  try { return text ? JSON.parse(text) as Record<string, unknown> : undefined; } catch { return undefined; }
}

/** Start the server on HOST with t3 VERSION, or find the one that holds its T3 home; downloads VERSION if it is missing. */
async function launch(host: SshHost, version: string, key: string, signal: AbortSignal): Promise<RemoteServer> {
  const releaseBaseUrl = process.env.T3CODE_RELEASE_BASE_URL?.trim();
  const script = buildRemoteLaunchScript({ archiveVersion: version, ...(releaseBaseUrl ? { releaseBaseUrl } : {}) });
  const result = lastJson(await runScript(host, script, [key, launcherId()], 1_140_000, signal));
  if (!Number.isInteger(result?.remotePort)) throw new SshError(`T3 started on ${host.name}, but did not say on which port.`);
  return { host: result!.remoteHost === "::1" ? "[::1]" : "127.0.0.1", port: result!.remotePort as number, version };
}

const PAIR_SCRIPT = `set -eu
case "$1" in "~/"*) set -- "$HOME/\${1#??}" "$2" ;; esac
exec "$1" auth pairing create --base-dir "$HOME/.t3" --label "$2" --json </dev/null
`;

async function pairingCode(host: SshHost, program: string, signal: AbortSignal): Promise<string> {
  const result = lastJson(await runScript(host, PAIR_SCRIPT, [program, "T3 Shell"], 60_000, signal));
  const credential = result?.credential;
  if (typeof credential !== "string" || !credential.trim()) throw new SshError(`T3 on ${host.name} did not give a pairing code.`);
  return credential.trim();
}

// T3's own test of a server it started, which @t3tools/ssh does not export: the process belongs to
// this account, really and effectively, is no zombie, and runs the serve command.  Where ps cannot
// show the command T3 goes without; here /proc has to.
const RUNNING_SCRIPT = `pid_ours() {
  [ -n "$1" ] && kill -0 "$1" 2>/dev/null || return 1
  OWN_UID="$(id -u 2>/dev/null || true)"
  [ -n "$OWN_UID" ] || return 1
  if OWNER_STAT="$(ps -o stat= -p "$1" 2>/dev/null)" &&
    OWNER_UID="$(ps -o ruid= -o uid= -p "$1" 2>/dev/null)"; then
    case "$OWNER_STAT" in
      "" | *Z*) return 1 ;;
    esac
  elif [ -r "/proc/$1/status" ]; then
    OWNER_STAT="$(sed -n 's/^State:[[:space:]]*\\([A-Za-z]\\).*/\\1/p' "/proc/$1/status" 2>/dev/null || true)"
    OWNER_UID="$(sed -n 's/^Uid:[[:space:]]*\\([0-9]*\\)[[:space:]]*\\([0-9]*\\).*/\\1 \\2/p' "/proc/$1/status" 2>/dev/null || true)"
    # A thread has a status file too, under its process's Tgid.
    [ "$(sed -n 's/^Tgid:[[:space:]]*//p' "/proc/$1/status" 2>/dev/null || true)" = "$1" ] || return 1
    case "$OWNER_STAT" in
      "" | Z | X) return 1 ;;
    esac
  else
    return 1
  fi
  [ "$(printf '%s' "$OWNER_UID" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//')" = "$OWN_UID $OWN_UID" ]
}
managed_server_running() {
  pid_ours "$1" || return 1
  MANAGED_ARGS="$(ps -ww -o args= -p "$1" 2>/dev/null)" ||
    MANAGED_ARGS="$(tr '\\0' ' ' 2>/dev/null <"/proc/$1/cmdline" || true)"
  case "$MANAGED_ARGS" in
    *" serve --host 127.0.0.1 --port "[0-9]*) return 0 ;;
  esac
  return 1
}`;

/** Stop the server that T3 Shell started on HOST; one that somebody else started stays. */
const STOP_SCRIPT = `set -eu
STATE_DIR="$HOME/.t3/ssh-launch/$1"
SERVER_PID="$(cat "$STATE_DIR/pid" 2>/dev/null || true)"
if [ -z "$SERVER_PID" ] || [ "$(cat "$STATE_DIR/managed" 2>/dev/null || true)" != managed ] || [ "$(cat "$STATE_DIR/launcher" 2>/dev/null || true)" != "$2" ]; then
  printf 'T3 Shell did not start the server that runs there, so it does not stop it.\\n' >&2
  exit 1
fi
${RUNNING_SCRIPT}
if managed_server_running "$SERVER_PID"; then
  kill "$SERVER_PID" 2>/dev/null || true
  WAITED=0
  while managed_server_running "$SERVER_PID" && [ "$WAITED" -lt 100 ]; do WAITED=$((WAITED + 1)); sleep 0.1; done
  if managed_server_running "$SERVER_PID"; then
    printf 'The server is still shutting down. Try again in a moment.\\n' >&2
    exit 1
  fi
elif kill -0 "$SERVER_PID" 2>/dev/null; then
  printf 'The server that T3 Shell started could not be told from other processes, so process %s was left alone.\\n' "$SERVER_PID" >&2
  exit 1
elif pid_ours "$(cat "$HOME/.t3/userdata/server-runtime.json" 2>/dev/null | tr -d '\\n' | sed -n 's/.*"pid"[: ]*\\([0-9][0-9]*\\).*/\\1/p')"; then
  printf 'The server that runs there is not the one that T3 Shell started, so it was left alone.\\n' >&2
  exit 1
fi
# A connection made meanwhile may have started another.
if [ "$(cat "$STATE_DIR/pid" 2>/dev/null || true)" = "$SERVER_PID" ]; then
  rm -f "$STATE_DIR/pid" "$STATE_DIR/port" "$STATE_DIR/managed"
fi
`;

export async function stopRemoteServer(host: SshHost, signal: AbortSignal): Promise<void> {
  await runScript(host, STOP_SCRIPT, [stateKey(host, await resolveHost(host, signal)), launcherId()], 60_000, signal);
}

/** A port of this machine that ssh forwards to HOST. */
export interface Forward {
  readonly port: number;
  readonly open: () => boolean;
  readonly close: () => void;
}

/** A port nothing on this machine uses: PREFERRED when it is one. */
function freePort(preferred = 0): Promise<number> {
  return new Promise((resolve, reject) => {
    const server = createServer();
    server.once("error", (error) => preferred ? resolve(freePort()) : reject(error));
    server.listen(preferred, "127.0.0.1", () => {
      const address = server.address();
      server.close(() => resolve(typeof address === "object" && address ? address.port : preferred));
    });
  });
}

/** Whether something accepts connections on PORT of this machine. */
const listening = (port: number) => new Promise<boolean>((resolve) => {
  const socket = connectSocket({ port, host: "127.0.0.1" });
  socket.once("connect", () => { socket.destroy(); resolve(true); });
  socket.once("error", () => resolve(false));
});

/** Forward a local port, PREFERRED if it is free, to PORT of TARGET as HOST sees it. */
export async function forwardPort(host: SshHost, target: string, port: number, signal: AbortSignal, preferred?: number): Promise<Forward> {
  try {
    return await openForward(host, target, port, signal, preferred, []);
  } catch (error) {
    if (!(error instanceof SshError) || error.code !== "ssh_sign_in") throw error;
    // The user may have answered a second factor in a terminal: go through that session.
    const controlPath = (await resolveHost(host, signal)).get("controlpath");
    if (!controlPath || controlPath === "none") throw error;
    const master = ["-F", "none", "-o", `ControlPath=${controlPath}`, "-o", "ProxyCommand=false"];
    if ((await run([...baseArgs(host), ...master, "-O", "check", "--", destination(host)], "", 15_000, signal)).code !== 0) throw error;
    return openForward(host, target, port, signal, preferred, master);
  }
}

async function openForward(host: SshHost, target: string, port: number, signal: AbortSignal, preferred: number | undefined, master: string[]): Promise<Forward> {
  const local = await freePort(preferred);
  const forward = ["-L", `127.0.0.1:${local}:${target}:${port}`];
  let failure: SshError | undefined, stderr = "";
  // The session reads its input until this process ends, however that comes about, and the forward ends with it.
  // Not every login shell takes this redirection, so sh runs it.
  const child = start([...baseArgs(host), ...(master.length ? master : ["-o", "ControlPath=none", "-o", "ControlPersist=no"]), "-o", "ControlMaster=no",
    "-T", ...forward, "--", destination(host), "sh -c 'exec cat >/dev/null'"], (error) => { failure = error; });
  child.stdout!.resume();
  child.stderr!.setEncoding("utf8").on("data", (chunk) => { stderr = (stderr + chunk).slice(-16_384); });
  const open = () => !failure && child.exitCode === null && child.signalCode === null;
  const close = () => {
    child.stdin!.end();
    child.kill();
    // A master keeps a forward that one of its sessions asked for.
    if (master.length) spawnSync("ssh", [...baseArgs(host), ...master, "-O", "cancel", ...forward, "--", destination(host)], { stdio: "ignore", timeout: 2_000 });
  };
  const deadline = Date.now() + 60_000;
  while (open()) {
    // Another program may have taken the port since.
    if (new RegExp(`cannot listen to port: ${local}\\b`, "u").test(stderr)) failure = new SshError("SSH could not listen on a port of this machine. Try again.");
    else if (await listening(local)) return { port: local, open, close };
    else if (signal.aborted) failure = new SshError("The connection attempt was cancelled.");
    else if (Date.now() > deadline) failure = new SshError(`SSH could not reach ${host.name} in time.`);
    else await delay(50);
  }
  close();
  throw failure ?? sshFailure(host, stderr) ?? new SshError(`The SSH connection to ${host.name} ended before it was ready.`);
}

export interface ReachOptions {
  /** Download t3 when the host has none, which only the user may decide. */
  readonly install: boolean;
  /** The t3 version to download then. */
  readonly version: string;
  /** Whether a pairing code is wanted. */
  readonly pair: boolean;
  readonly preferredPort?: number;
  readonly signal: AbortSignal;
  readonly progress: (text: string) => void;
  /** Whether a T3 server answers on this local port. */
  readonly answers: (port: number) => Promise<boolean>;
}

/** Find or start the T3 server on HOST and forward a local port to it. */
export async function reachServer(host: SshHost, options: ReachOptions): Promise<Forward & { readonly code?: string }> {
  const { signal, progress } = options;
  progress(`Looking for T3 on ${host.name}`);
  const { server: running, programs } = await look(host, signal);
  const newest = programs.filter(({ version }) => compareSemverVersions(version, LAUNCHABLE) >= 0)
    .sort((left, right) => compareSemverVersions(right.version, left.version))[0];
  // Only the program of the server's own version may open its database.
  let program = programs.find(({ version }) => version === running?.version);
  const starting = async () => {
    if (!newest && !options.install) {
      throw new SshError(`T3 Code is not installed on ${host.name}${programs[0] ? `, or too old there (${programs[0].version})` : ""}.`, "ssh_not_installed");
    }
    const version = newest?.version ?? options.version;
    progress(newest ? `Starting T3 on ${host.name}` : `Installing T3 ${version} on ${host.name}`);
    const key = stateKey(host, await resolveHost(host, signal));
    const server = await launch(host, version, key, signal);
    program = { version, path: `~/.t3/ssh-launch/${key}/run-t3.sh` };
    return server;
  };
  const reach = async (server: RemoteServer) => {
    const forward = await forwardPort(host, server.host, server.port, signal, options.preferredPort);
    try {
      if (await options.answers(forward.port)) return forward;
    } catch (error) { forward.close(); throw error; }
    forward.close();
    return undefined;
  };
  // A record may outlive its server; the launch script then sorts it out.
  const forward = (running && await reach(running)) ?? await reach(await starting());
  if (!forward) throw new SshError(`The T3 server on ${host.name} does not answer.`);
  if (!options.pair) return forward;
  try {
    if (!program) {
      const version = running?.version;
      if (!version || !options.install) {
        throw new SshError(`A T3 server runs on ${host.name}, but its program, T3 ${version ?? "of an unknown version"}, was not found there.`, version ? "ssh_not_installed" : undefined);
      }
      progress(`Installing T3 ${version} on ${host.name}`);
      const key = stateKey(host, await resolveHost(host, signal));
      await launch(host, version, key, signal);
      program = { version, path: `~/.t3/ssh-launch/${key}/run-t3.sh` };
    }
    progress(`Pairing with T3 on ${host.name}`);
    return { ...forward, code: await pairingCode(host, program.path, signal) };
  } catch (error) { forward.close(); throw error; }
}
