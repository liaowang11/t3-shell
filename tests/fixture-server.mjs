// An in-process stand-in for a T3 server, and the built helper to run against it (no T3 daemon).
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import http from "node:http";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
export const ENVIRONMENT_ID = "env-copy-fixture";
const PROJECT_ID = "proj-copy-fixture";
export const THREAD_ID = "th-copy-fixture";
export const THREAD_TITLE = "Fixture Thread Title";
export const WORKSPACE_ROOT = "/tmp/t3-copy-fixture";
export const TOKEN = "fixture-copy-token";
export const TICKET = "fixture-copy-ws-ticket";
const NOW = "2026-12-08T00:00:00.000Z";

export function wsSend(socket, value) {
  const payload = Buffer.from(JSON.stringify(value), "utf8");
  let header;
  if (payload.length < 126) {
    header = Buffer.from([0x81, payload.length]);
  } else if (payload.length < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x81;
    header[1] = 126;
    header.writeUInt16BE(payload.length, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x81;
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(payload.length), 2);
  }
  socket.write(Buffer.concat([header, payload]));
}

/** One binary message, as the browser stream sends a picture. */
export function wsSendBinary(socket, data) {
  const header = Buffer.alloc(10);
  header[0] = 0x82;
  header[1] = 127;
  header.writeBigUInt64BE(BigInt(data.length), 2);
  socket.write(Buffer.concat([header, data]));
}

export function wsClose(socket, code, reason = "") {
  const payload = Buffer.concat([Buffer.from([code >> 8, code & 0xff]), Buffer.from(reason)]);
  socket.end(Buffer.concat([Buffer.from([0x88, payload.length]), payload]));
}

export function attachWsReader(socket, onMessage) {
  let buffer = Buffer.alloc(0);
  socket.on("data", (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    while (buffer.length >= 2) {
      const opcode = buffer[0] & 0x0f;
      const masked = (buffer[1] & 0x80) !== 0;
      let length = buffer[1] & 0x7f;
      let offset = 2;
      if (length === 126) {
        if (buffer.length < 4) return;
        length = buffer.readUInt16BE(2);
        offset = 4;
      } else if (length === 127) {
        if (buffer.length < 10) return;
        length = Number(buffer.readBigUInt64BE(2));
        offset = 10;
      }
      const maskOffset = offset;
      if (masked) offset += 4;
      if (buffer.length < offset + length) return;
      const data = Buffer.from(buffer.subarray(offset, offset + length));
      if (masked) {
        for (let i = 0; i < length; i++) data[i] ^= buffer[maskOffset + (i & 3)];
      }
      buffer = buffer.subarray(offset + length);
      if (opcode === 0x08) {
        socket.end();
        return;
      }
      if (opcode === 0x09) {
        socket.write(Buffer.concat([Buffer.from([0x8a, data.length]), data]));
        continue;
      }
      if (opcode === 0x01) onMessage(JSON.parse(data.toString("utf8")));
    }
  });
}

export const environment = {
  environmentId: ENVIRONMENT_ID,
  label: "Copy Fixture",
  platform: { os: "darwin", arch: "arm64" },
  serverVersion: "0.1.18",
  orchestrationProtocolVersion: 2,
  capabilities: { repositoryIdentity: false },
};

export const thread = {
  createdBy: "user",
  creationSource: "web",
  id: THREAD_ID,
  projectId: PROJECT_ID,
  title: THREAD_TITLE,
  providerInstanceId: "codex",
  modelSelection: { instanceId: "codex", model: "gpt-5" },
  runtimeMode: "approval-required",
  interactionMode: "default",
  branch: null,
  worktreePath: null,
  lineage: { parentThreadId: null, relationshipToParent: null, rootThreadId: THREAD_ID },
  forkedFrom: null,
  activeProviderThreadId: null,
  latestRunId: null,
  activeRunId: null,
  status: "idle",
  pendingRuntimeRequest: null,
  latestVisibleMessage: null,
  latestUserMessageAt: null,
  hasActionableProposedPlan: false,
  itemCount: 0,
  visibleItemCount: 0,
  createdAt: NOW,
  updatedAt: NOW,
  archivedAt: null,
  settledOverride: null,
  settledAt: null,
  deletedAt: null,
};

export const project = {
  id: PROJECT_ID,
  title: "Copy Repo",
  repositoryIdentity: null,
  workspaceRoot: WORKSPACE_ROOT,
  defaultModelSelection: null,
  scripts: [],
  createdAt: NOW,
  updatedAt: NOW,
};

export const serverConfig = {
  environment,
  scratchWorkspaceRoot: "/tmp/t3-scratch",
  newProjectsRoot: "/tmp",
  auth: { policy: "loopback-browser", bootstrapMethods: ["one-time-token"], sessionMethods: ["bearer-access-token"], sessionCookieName: "t3_session" },
  cwd: WORKSPACE_ROOT,
  keybindingsConfigPath: `${WORKSPACE_ROOT}/keybindings.json`,
  keybindings: [],
  issues: [],
  providers: [],
  availableEditors: [],
  observability: { logsDirectoryPath: `${WORKSPACE_ROOT}/logs`, localTracingEnabled: false, otlpTracesEnabled: false, otlpMetricsEnabled: false, otlpLogsEnabled: false },
  settings: {
    defaultRuntimeMode: "approval-required",
    defaultThreadEnvMode: "local",
    newWorktreesStartFromOrigin: false,
  },
};

export function acceptUpgrade(req, socket) {
  const accept = createHash("sha1")
    .update(`${req.headers["sec-websocket-key"]}${WS_GUID}`)
    .digest("base64");
  socket.write(
    "HTTP/1.1 101 Switching Protocols\r\n" +
    "Upgrade: websocket\r\n" +
    "Connection: Upgrade\r\n" +
    `Sec-WebSocket-Accept: ${accept}\r\n\r\n`,
  );
}

// A thread of COUNT assistant messages of SIZE characters each.
export function threadProjection(id, count, size = 60) {
  const turnItems = Array.from({ length: count }, (_, i) => ({
    createdBy: "agent", creationSource: "provider", id: `${id}-item-${i}`, threadId: id, runId: `${id}-run`, nodeId: null,
    providerThreadId: null, providerTurnId: null, nativeItemRef: null, parentItemId: null, ordinal: i + 1,
    status: "completed", title: null, startedAt: NOW, completedAt: NOW, updatedAt: NOW,
    type: "assistant_message", messageId: `${id}-message-${i}`, text: "word ".repeat(size / 5), streaming: false,
  }));
  return {
    thread: {
      createdBy: "user", creationSource: "web", id, projectId: PROJECT_ID, title: THREAD_TITLE,
      providerInstanceId: "codex", modelSelection: { instanceId: "codex", model: "gpt-5" },
      runtimeMode: "full-access", interactionMode: "default", branch: null, worktreePath: null,
      activeProviderThreadId: null, forkedFrom: null, lineage: { ...thread.lineage, rootThreadId: id },
      createdAt: NOW, updatedAt: NOW, archivedAt: null, lastVisitedAt: null, deletedAt: null,
    },
    visibleTurnItems: turnItems.map((item, position) =>
      ({ position, visibility: "local", sourceThreadId: id, sourceItemId: item.id, item })),
    turnItems, runs: [], attempts: [], nodes: [], subagents: [], providerSessions: [], providerThreads: [],
    providerTurns: [], runtimeRequests: [], messages: [], plans: [], checkpointScopes: [], checkpoints: [],
    contextHandoffs: [], contextTransfers: [], updatedAt: NOW,
  };
}

// Serve one environment.  RPC, when given, may answer a frame itself (SEND streams, REPLY ends it, FAIL ends it with an
// error) and return true;
// HISTORY is the older-history page; READ-THREAD, when given, returns the body of a whole-thread read;
// SETTINGS add to the server settings, PROVIDERS are its catalog and PERMISSIONS what the session may do.  PREVIEW takes the upgrade requests of the browser stream, and
// TICKET (PATH) the requests for a ticket other than the RPC one; it returns a body, or nothing for a 404.
// HTTP (REQ, RES), when given, may answer a request itself and return true.
// THREADS and PROJECTS replace the listed ones.
export async function startServer({ rpc, history, readThread, preview, ticket, answer, http: answer, permissions = [], threads = [thread],
  projects = [project], settings = {}, providers = [], descriptor = environment, port = 0 } = {}) {
  const config = { ...serverConfig, providers, settings: { ...serverConfig.settings, ...settings } };
  const sockets = new Set();
  const state = { calls: [], interrupts: [], shell: undefined, config: undefined, threads: new Map() };
  const server = http.createServer(async (req, res) => {
    if (await answer?.(req, res)) return;
    if (answer?.(req, res)) return;
    const body = req.url === "/.well-known/t3/environment" ? descriptor
      : req.url === "/api/auth/websocket-ticket/rpc" ? { ticket: TICKET, expiresAt: "2027-12-08T01:00:00.000Z" }
      : req.url === "/api/auth/session" ? { authenticated: true, auth: serverConfig.auth, permissions }
      : req.url.startsWith("/api/auth/websocket-ticket") ? ticket?.(req.url)
      : req.url.includes("/history") ? history
      : /^\/api\/orchestration\/threads\/[^/]+$/.test(req.url) ? await readThread?.() : undefined;
    if (body === undefined) return res.writeHead(404).end();
    res.writeHead(200, { "Content-Type": "application/json", Connection: "close" }).end(JSON.stringify(body));
  });
  server.on("upgrade", (req, socket) => {
    sockets.add(socket);
    socket.on("error", () => {});
    socket.on("close", () => sockets.delete(socket));
    if (preview && req.url.startsWith("/api/preview-stream/")) return preview(req, socket);
    acceptUpgrade(req, socket);
    attachWsReader(socket, (frame) => {
      if (frame._tag === "Ping") return wsSend(socket, { _tag: "Pong" });
      if (frame._tag === "Interrupt") state.interrupts.push(frame.requestId);
      if (frame._tag !== "Request") return;
      state.calls.push(frame);
      const send = (...values) => wsSend(socket, { _tag: "Chunk", requestId: frame.id, values });
      const reply = (value) => wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value } });
      const fail = (error) => wsSend(socket, { _tag: "Exit", requestId: frame.id,
        exit: { _tag: "Failure", cause: [{ _tag: "Fail", error }] } });
      if (rpc?.(frame, send, reply, fail)) return;
      switch (frame.tag) {
        case "orchestration.subscribeShell":
          state.shell = send;
          return send({ kind: "snapshot",
            snapshot: { schemaVersion: 1, snapshotSequence: 1, threads, archivedThreads: [], projects } });
        case "subscribeServerConfig":
          state.config = send;
          return send({ version: 1, type: "snapshot", config });
        case "server.getConfig":
          return wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: config } });
        case "orchestration.subscribeThread":
          state.threads.set(frame.payload.threadId, send);
          return send(...(frame.payload.afterSequence !== undefined ? [] : [{ kind: "snapshot", snapshotSequence: 1,
            projection: threadProjection(frame.payload.threadId, 2) }]), { kind: "synchronized" });
        default:
          wsSend(socket, { _tag: "Exit", requestId: frame.id,
            exit: { _tag: "Failure", cause: [{ _tag: "Die", defect: `unhandled ${frame.tag}` }] } });
      }
    });
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, "127.0.0.1", resolve);
  });
  return Object.assign(state, {
    port: server.address().port,
    origin: `http://127.0.0.1:${server.address().port}`,
    // Cut the connections without a graceful close.
    drop() { for (const socket of sockets) socket.destroy(); },
    stop() {
      for (const socket of sockets) socket.destroy();
      return new Promise((resolve) => server.close(resolve));
    },
  });
}

export function startHelper() {
  const child = spawn(process.execPath, [fileURLToPath(new URL("../dist/helper.mjs", import.meta.url))],
    { stdio: ["pipe", "pipe", "inherit"] });
  const pending = new Map();
  const watchers = new Set();
  const events = [];
  let seq = 0;
  createInterface({ input: child.stdout }).on("line", (line) => {
    const msg = JSON.parse(line);
    if (msg.event) {
      events.push(msg);
      for (const watch of watchers) watch();
    }
    const done = pending.get(msg.id);
    if (done) {
      pending.delete(msg.id);
      done(msg);
    }
  });
  return {
    child,
    events,
    request(method, params = {}) {
      const id = ++seq;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(new Error(`Timed out waiting for ${method}`));
        }, 10_000);
        pending.set(id, (reply) => {
          clearTimeout(timer);
          resolve(reply);
        });
        child.stdin.write(`${JSON.stringify({ id, method, params })}\n`);
      });
    },
    // Wait until an event satisfies PREDICATE; events before index FROM do not count.
    event(predicate, from = 0) {
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          watchers.delete(watch);
          reject(new Error(`Timed out waiting for ${predicate}`));
        }, 10_000);
        const watch = () => {
          const found = events.slice(from).find(predicate);
          if (found === undefined) return;
          clearTimeout(timer);
          watchers.delete(watch);
          resolve(found);
        };
        watchers.add(watch);
        watch();
      });
    },
    stop() {
      child.stdin.end();
      child.kill();
    },
  };
}
