// Wire regression test, against an in-process fixture server (no T3 daemon), for:
//  - helper methods that call T3 Code's copy helpers (thread title seed, thread links, snooze
//    presets). T3 Code v0.1.17 made these read gt-i18n and throw until it is initialized;
//  - plain-HTTP connections, which need an explicit opt-in unless the origin is loopback.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import http from "node:http";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const ENVIRONMENT_ID = "env-copy-fixture";
const PROJECT_ID = "proj-copy-fixture";
const SCRATCH_PROJECT_ID = "proj-copy-scratch";
const THREAD_ID = "th-copy-fixture";
const THREAD_TITLE = "Fixture Thread Title";
const WORKSPACE_ROOT = "/tmp/t3-copy-fixture";
const TOKEN = "fixture-copy-token";
const TICKET = "fixture-copy-ws-ticket";
const NOW = "2026-12-08T00:00:00.000Z";

function wsSend(socket, value) {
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

function attachWsReader(socket, onMessage) {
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

const environment = {
  environmentId: ENVIRONMENT_ID,
  label: "Copy Fixture",
  platform: { os: "darwin", arch: "arm64" },
  serverVersion: "0.1.17",
  orchestrationProtocolVersion: 2,
  capabilities: { repositoryIdentity: false },
};

const thread = {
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

const project = {
  id: PROJECT_ID,
  title: "Copy Repo",
  repositoryIdentity: null,
  workspaceRoot: WORKSPACE_ROOT,
  defaultModelSelection: null,
  scripts: [],
  createdAt: NOW,
  updatedAt: NOW,
};

const serverConfig = {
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

const sockets = new Set();
const launches = [];
const unhandled = [];
let connections = 0;

function exit(socket, frame, exit) {
  wsSend(socket, { _tag: "Exit", requestId: frame.id, exit });
}

const server = http.createServer((req, res) => {
  if (req.method === "GET" && req.url === "/.well-known/t3/environment") {
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify(environment));
    return;
  }
  if (req.method === "POST" && req.url === "/api/auth/websocket-ticket/rpc") {
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ ticket: TICKET, expiresAt: "2026-12-08T01:00:00.000Z" }));
    return;
  }
  res.writeHead(404).end();
});

server.on("connection", (socket) => {
  connections += 1;
  sockets.add(socket);
  socket.on("close", () => sockets.delete(socket));
});

server.on("upgrade", (req, socket) => {
  const url = new URL(req.url, "http://127.0.0.1");
  if (url.pathname !== "/ws" || url.searchParams.get("wsTicket") !== TICKET) {
    socket.write("HTTP/1.1 401 Unauthorized\r\n\r\n");
    socket.destroy();
    return;
  }
  const accept = createHash("sha1")
    .update(`${req.headers["sec-websocket-key"]}${WS_GUID}`)
    .digest("base64");
  socket.write(
    "HTTP/1.1 101 Switching Protocols\r\n" +
    "Upgrade: websocket\r\n" +
    "Connection: Upgrade\r\n" +
    `Sec-WebSocket-Accept: ${accept}\r\n\r\n`,
  );

  attachWsReader(socket, (frame) => {
    if (frame._tag === "Ping") {
      wsSend(socket, { _tag: "Pong" });
      return;
    }
    if (frame._tag !== "Request") return;
    switch (frame.tag) {
      case "orchestration.subscribeShell":
        wsSend(socket, {
          _tag: "Chunk",
          requestId: frame.id,
          values: [{
            kind: "snapshot",
            snapshot: { schemaVersion: 1, snapshotSequence: 1, threads: [thread], archivedThreads: [], projects: [project] },
          }],
        });
        break;
      case "subscribeServerConfig":
        wsSend(socket, { _tag: "Chunk", requestId: frame.id, values: [{ version: 1, type: "snapshot", config: serverConfig }] });
        break;
      case "server.getConfig":
        exit(socket, frame, { _tag: "Success", value: serverConfig });
        break;
      case "projects.ensureScratch":
        exit(socket, frame, { _tag: "Success", value: { projectId: SCRATCH_PROJECT_ID } });
        break;
      case "orchestration.launchThread":
        // The payload is what this test checks; refusing it keeps the fixture free of a full projection.
        launches.push(frame.payload);
        exit(socket, frame, {
          _tag: "Failure",
          cause: [{ _tag: "Fail", error: { _tag: "EnvironmentAuthorizationError", requiredScope: "orchestration:operate", message: "Fixture" } }],
        });
        break;
      default:
        // Fail fast instead of letting a missing handler look like a hung helper.
        unhandled.push(frame.tag);
        exit(socket, frame, { _tag: "Failure", cause: [{ _tag: "Die", defect: `unhandled ${frame.tag}` }] });
    }
  });
});

await new Promise((resolve, reject) => {
  server.once("error", reject);
  server.listen(0, "127.0.0.1", resolve);
});
const port = server.address().port;
const origin = `http://127.0.0.1:${port}`;

const helper = spawn(
  process.execPath,
  [fileURLToPath(new URL("../dist/helper.mjs", import.meta.url))],
  { stdio: ["pipe", "pipe", "inherit"] },
);
const pending = new Map();
let seq = 0;

createInterface({ input: helper.stdout }).on("line", (line) => {
  const msg = JSON.parse(line);
  const done = pending.get(msg.id);
  if (done) {
    pending.delete(msg.id);
    done(msg);
  }
});

function request(method, params = {}) {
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
    helper.stdin.write(`${JSON.stringify({ id, method, params })}\n`);
  });
}

try {
  // 1. Plain HTTP to an origin the helper does not treat as loopback needs allowHttp.
  // "localhost." (trailing dot) resolves to this fixture but is not a loopback name to the helper.
  const remoteLooking = `http://localhost.:${port}`;
  connections = 0;
  for (const params of [{ url: remoteLooking, token: TOKEN }, { url: remoteLooking, token: TOKEN, allowHttp: "true" }]) {
    assert.match((await request("connect", params)).error, /Use HTTPS/);
  }
  assert.match((await request("connect", { url: `${remoteLooking}/path`, token: TOKEN, allowHttp: true })).error,
    /must be an HTTP\(S\) origin/);
  assert.equal(connections, 0, "A refused HTTP origin must not reach the server");
  const optedIn = await request("connect", { url: remoteLooking, token: TOKEN, allowHttp: true });
  assert.equal(optedIn.error, undefined, optedIn.error);
  assert.equal(optedIn.result.environmentId, ENVIRONMENT_ID);
  assert.ok(connections > 0, "The opted-in connection must reach the server");
  // The opt-in belongs to that one connect call, not to the origin.
  assert.match((await request("connect", { url: remoteLooking, token: TOKEN })).error, /Use HTTPS/);

  // 2. Loopback HTTP works without the opt-in.
  const connected = await request("connect", { url: origin, token: TOKEN });
  assert.equal(connected.error, undefined, connected.error);
  assert.equal(connected.result.environmentId, ENVIRONMENT_ID);

  // 3. Copy helpers run in the helper process without a browser-side i18n setup.
  const presets = await request("thread-snooze-presets");
  assert.equal(presets.error, undefined, presets.error);
  assert.ok(presets.result.length > 0, "Default snooze presets must not be empty");
  for (const preset of presets.result) {
    assert.equal(typeof preset.id, "string");
    assert.ok(typeof preset.label === "string" && preset.label.trim() !== "", `Preset ${preset.id} needs a label`);
    assert.ok(!Number.isNaN(Date.parse(preset.snoozedUntil)), `Preset ${preset.id} needs a wake time`);
  }
  // Rendered English copy, not message keys or empty strings.
  assert.ok(presets.result.some((preset) => preset.id === "after:60" && preset.label === "In 1 hour" && preset.minutes === 60),
    JSON.stringify(presets.result));

  const link = await request("thread-link", { threadId: THREAD_ID });
  assert.equal(link.error, undefined, link.error);
  assert.equal(link.result.text, `https://app.t3.codes/threads/${ENVIRONMENT_ID}/${THREAD_ID}`);
  // The HTML flavour carries the thread chip (with its title) for pasting into a T3 composer.
  assert.ok(decodeURIComponent(link.result.html).includes(THREAD_TITLE), link.result.html);
  const resolved = await request("resolve-thread-link", { link: link.result.text });
  assert.equal(resolved.error, undefined, resolved.error);
  assert.equal(resolved.result.threadId, THREAD_ID);
  assert.equal(resolved.result.environmentId, ENVIRONMENT_ID);

  // A launch with neither a title nor a prompt gets the stock "New thread" title seed, which is
  // translated copy (plain prompt text is used as is and would not exercise it).
  const launched = await request("launch", {
    modelSelection: { instanceId: "codex", model: "gpt-5" },
    runtimeMode: "approval-required",
    interactionMode: "default",
  });
  assert.equal(launches.length, 1, `Launch never reached the server: ${launched.error}`);
  assert.equal(launched.error, "The T3 session does not permit thread creation.");
  const sent = launches[0];
  assert.equal(sent.projectId, SCRATCH_PROJECT_ID);
  assert.equal(sent.title, "New thread");
  assert.equal(sent.generateTitle, false);
  assert.equal(sent.initialMessage, undefined);

  assert.deepEqual(unhandled, []);
  console.log("Copy helpers and the HTTP opt-in work against the fixture server.");
} finally {
  helper.stdin.end();
  helper.kill();
  for (const s of sockets) s.destroy();
  server.close();
}
