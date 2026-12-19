// Wire regression test for T3 terminal PTY bridge RPCs in helper.ts.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import http from "node:http";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const ENVIRONMENT_ID = "env-terminal-fixture";
const PROJECT_ID = "proj-terminal-fixture";
const THREAD_ID = "th-terminal-fixture";
const WORKSPACE_ROOT = "/tmp/t3-terminal-fixture";
const TOKEN = "fixture-terminal-token";
const TICKET = "fixture-terminal-ws-ticket";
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
      const first = buffer[0];
      const second = buffer[1];
      const opcode = first & 0x0f;
      const masked = (second & 0x80) !== 0;
      let length = second & 0x7f;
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
  label: "Terminal Fixture",
  platform: { os: "darwin", arch: "arm64" },
  serverVersion: "0.1.16",
  orchestrationProtocolVersion: 2,
  capabilities: { repositoryIdentity: false },
};

const sockets = new Set();
const terminalWrites = [];
const terminalResizes = [];
const terminalClears = [];
const terminalCloses = [];
const terminalAttaches = [];
let terminalInterrupts = 0;
let activeAttachSocket;
let activeAttachRequestId;
let holdFirstWrite = false;
let releaseFirstWrite;
let failNextWrite = false;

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
  sockets.add(socket);
  socket.on("close", () => sockets.delete(socket));

  attachWsReader(socket, (frame) => {
    if (frame._tag === "Ping") {
      wsSend(socket, { _tag: "Pong" });
      return;
    }
    if (frame._tag === "Interrupt" && frame.requestId === activeAttachRequestId) {
      terminalInterrupts += 1;
      wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: null } });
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
            snapshot: {
              schemaVersion: 1,
              snapshotSequence: 1,
              threads: [],
              archivedThreads: [],
              projects: [{
                id: PROJECT_ID,
                title: "Terminal Repo",
                repositoryIdentity: null,
                workspaceRoot: WORKSPACE_ROOT,
                defaultModelSelection: null,
                scripts: [],
                createdAt: NOW,
                updatedAt: NOW,
              }],
            },
          }],
        });
        break;
      case "subscribeServerConfig":
        wsSend(socket, {
          _tag: "Chunk",
          requestId: frame.id,
          values: [{
            version: 1,
            type: "snapshot",
            config: {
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
            },
          }],
        });
        break;
      case "subscribeTerminalMetadata":
        wsSend(socket, {
          _tag: "Chunk",
          requestId: frame.id,
          values: [{
            type: "snapshot",
            terminals: [
              {
                threadId: THREAD_ID,
                terminalId: "term-1",
                cwd: WORKSPACE_ROOT,
                worktreePath: null,
                status: "running",
                pid: 4242,
                exitCode: null,
                exitSignal: null,
                hasRunningSubprocess: false,
                label: "zsh",
                updatedAt: NOW,
              },
              {
                threadId: "other-thread",
                terminalId: "term-1",
                cwd: WORKSPACE_ROOT,
                worktreePath: null,
                status: "exited",
                pid: null,
                exitCode: 0,
                exitSignal: null,
                hasRunningSubprocess: false,
                label: "bash",
                updatedAt: NOW,
              },
            ],
          }],
        });
        break;
      case "terminal.attach":
        terminalAttaches.push(frame.payload);
        activeAttachSocket = socket;
        activeAttachRequestId = frame.id;
        wsSend(socket, {
          _tag: "Chunk",
          requestId: frame.id,
          values: [{
            type: "snapshot",
            snapshot: {
              threadId: frame.payload.threadId,
              terminalId: frame.payload.terminalId,
              cwd: frame.payload.cwd ?? WORKSPACE_ROOT,
              worktreePath: frame.payload.worktreePath ?? null,
              status: "running",
              pid: 4242,
              history: "welcome\r\n",
              exitCode: null,
              exitSignal: null,
              label: "zsh",
              updatedAt: NOW,
              sequence: 10,
              sessionGeneration: "gen-1",
              incremental: false,
              cols: frame.payload.cols ?? 80,
              rows: frame.payload.rows ?? 24,
            },
          }],
        });
        break;
      case "terminal.write": {
        terminalWrites.push(frame.payload);
        if (failNextWrite) {
          failNextWrite = false;
          wsSend(socket, {
            _tag: "Exit",
            requestId: frame.id,
            exit: {
              _tag: "Failure",
              cause: [{ _tag: "Fail", error: { _tag: "EnvironmentAuthorizationError", requiredScope: "terminal:write", message: "Forbidden" } }],
            },
          });
          break;
        }
        const respond = () => wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: null } });
        if (holdFirstWrite) {
          holdFirstWrite = false;
          releaseFirstWrite = respond;
        } else {
          respond();
        }
        break;
      }
      case "terminal.resize":
        terminalResizes.push(frame.payload);
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: null } });
        break;
      case "terminal.clear":
        terminalClears.push(frame.payload);
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: null } });
        break;
      case "orchestration.subscribeCommandOutput":
        // Stays open, like a running command.
        wsSend(socket, { _tag: "Chunk", requestId: frame.id,
          values: [{ kind: "replace", text: "running", truncated: false, running: true }] });
        break;
      case "terminal.close":
        terminalCloses.push(frame.payload);
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: null } });
        break;
    }
  });
});

await new Promise((resolve, reject) => {
  server.once("error", reject);
  server.listen(0, "127.0.0.1", resolve);
});
const origin = `http://127.0.0.1:${server.address().port}`;
const meta = JSON.parse(readFileSync(fileURLToPath(new URL("../dist/helper.meta.json", import.meta.url)), "utf8"));

const helper = spawn(
  process.execPath,
  [fileURLToPath(new URL("../dist/helper.mjs", import.meta.url))],
  { stdio: ["pipe", "pipe", "inherit"] },
);
const pending = new Map();
const terminalEvents = [];
const commandOutputEvents = [];
const waiters = new Set();
let seq = 0;

createInterface({ input: helper.stdout }).on("line", (line) => {
  const msg = JSON.parse(line);
  if (msg.event === "command-output") {
    commandOutputEvents.push(msg);
    for (const check of waiters) check();
  }
  if (msg.event === "terminal") {
    terminalEvents.push(msg);
    for (const check of waiters) check();
  }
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

function waitForEvent(predicate, label) {
  if (predicate()) return Promise.resolve();
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      waiters.delete(check);
      reject(new Error(`Timed out waiting for ${label}; got ${JSON.stringify(terminalEvents)}`));
    }, 5_000);
    function check() {
      if (predicate()) {
        clearTimeout(timer);
        waiters.delete(check);
        resolve();
      }
    }
    waiters.add(check);
  });
}

try {
  const info = await request("helper-info");
  assert.equal(info.error, undefined, info.error);
  assert.equal(info.result.helperCapabilities.terminalBridge, true);
  assert.equal(info.result.helperProtocol, meta.helperProtocol);
  assert.equal(info.result.helperSourceHash, meta.helperSourceHash);

  const connected = await request("connect", { url: origin, token: TOKEN });
  assert.equal(connected.error, undefined, connected.error);

  const listAll = await request("terminal-list");
  assert.equal(listAll.error, undefined, listAll.error);
  assert.equal(listAll.result.length, 2);

  const listFiltered = await request("terminal-list", { threadId: THREAD_ID });
  assert.equal(listFiltered.error, undefined, listFiltered.error);
  assert.deepEqual(listFiltered.result.map((t) => t.terminalId), ["term-1"]);

  const attach = await request("terminal-attach", {
    subscriptionId: "term-sub-1",
    threadId: THREAD_ID,
    terminalId: "term-1",
    cwd: WORKSPACE_ROOT,
    cols: 120,
    rows: 40,
    resume: true,
    afterSequence: 5,
    sessionGeneration: "gen-0",
  });
  assert.equal(attach.error, undefined, attach.error);
  // The helper replies before its attach frame reaches the server; the snapshot proves it arrived.
  await waitForEvent(
    () => terminalEvents.some((e) => e.subscriptionId === "term-sub-1" && e.type === "snapshot"),
    "terminal snapshot event",
  );
  assert.equal(terminalAttaches[0].cols, 120);
  assert.equal(terminalAttaches[0].rows, 40);
  if (meta.t3CodeTag === "v0.1.16") {
    assert.equal(terminalAttaches[0].afterSequence, 5);
    assert.equal(terminalAttaches[0].sessionGeneration, "gen-0");
  }

  await waitForEvent(
    () => terminalEvents.some((e) => e.subscriptionId === "term-sub-1" && e.type === "snapshot"),
    "terminal snapshot event",
  );
  const snapEvent = terminalEvents.find((e) => e.type === "snapshot");
  assert.equal(Buffer.from(snapEvent.historyBase64, "base64").toString("utf8"), "welcome\r\n");

  wsSend(activeAttachSocket, {
    _tag: "Chunk",
    requestId: activeAttachRequestId,
    values: [
      { type: "output", threadId: THREAD_ID, terminalId: "term-1", sequence: 11, data: "prompt$ " },
      { type: "activity", threadId: THREAD_ID, terminalId: "term-1", sequence: 12, hasRunningSubprocess: true, label: "npm test", cols: 132, rows: 42 },
      { type: "cleared", threadId: THREAD_ID, terminalId: "term-1", sequence: 13, pendingControlSequence: "\u001b[?2004h" },
    ],
  });
  await waitForEvent(
    () => terminalEvents.some((e) => e.type === "cleared"),
    "terminal output, activity, cleared events",
  );
  assert.equal(
    Buffer.from(terminalEvents.find((e) => e.type === "output").dataBase64, "base64").toString("utf8"),
    "prompt$ ",
  );
  const clearedEvent = terminalEvents.find((e) => e.type === "cleared");
  assert.equal(clearedEvent.type, "cleared");

  // FIFO write ordering, raw non-UTF-8 binary, reply flag, and >65536 chunking.
  holdFirstWrite = true;
  const firstWrite = request("terminal-write", {
    threadId: THREAD_ID,
    terminalId: "term-1",
    dataBase64: Buffer.from("first", "utf8").toString("base64"),
  });
  const secondWrite = request("terminal-write", {
    threadId: THREAD_ID,
    terminalId: "term-1",
    dataBase64: Buffer.from([0xff, 0x00, 0xfe]).toString("base64"),
    reply: true,
  });
  await waitForEvent(() => true, "noop").catch(() => {});
  await new Promise((r) => setTimeout(r, 40));
  assert.equal(terminalWrites.length, 1, "second write must wait in FIFO queue behind first");
  releaseFirstWrite();
  assert.equal((await firstWrite).error, undefined);
  assert.equal((await secondWrite).error, undefined);
  assert.equal(terminalWrites[0].data, "first");
  assert.equal(terminalWrites[0].binary, undefined);
  assert.equal(terminalWrites[0].reply, undefined);
  assert.equal(terminalWrites[1].binary, true);
  assert.equal(terminalWrites[1].reply, true);
  assert.deepEqual(Buffer.from(terminalWrites[1].data, "latin1"), Buffer.from([0xff, 0x00, 0xfe]));

  const big = "A".repeat(70000);
  const bigReply = await request("terminal-write", {
    threadId: THREAD_ID,
    terminalId: "term-1",
    dataBase64: Buffer.from(big, "utf8").toString("base64"),
  });
  assert.equal(bigReply.error, undefined);
  assert.equal(terminalWrites.length, 4);
  assert.equal(terminalWrites[2].data.length, 65536);
  assert.equal(terminalWrites[3].data.length, 70000 - 65536);

  // Empty data is safely ignored (v0.1.11 rejects empty data on the wire).
  const emptyReply = await request("terminal-write", {
    threadId: THREAD_ID,
    terminalId: "term-1",
    dataBase64: "",
  });
  assert.equal(emptyReply.error, undefined);
  assert.equal(terminalWrites.length, 4);

  // A rejected write reports its error to the caller and leaves the helper running.
  failNextWrite = true;
  const failedWrite = await request("terminal-write", {
    threadId: THREAD_ID,
    terminalId: "term-1",
    dataBase64: Buffer.from("rejected", "utf8").toString("base64"),
  });
  assert.ok(failedWrite.error, "a rejected terminal write must report an error");
  await new Promise((r) => setTimeout(r, 100));
  assert.equal(helper.exitCode, null, "a rejected terminal write must not end the helper");

  assert.equal((await request("terminal-resize", { threadId: THREAD_ID, terminalId: "term-1", cols: 2000, rows: 0 })).error, undefined);
  assert.deepEqual(terminalResizes[0], { threadId: THREAD_ID, terminalId: "term-1", cols: 1000, rows: 1 });

  assert.equal((await request("terminal-clear", { threadId: THREAD_ID, terminalId: "term-1" })).error, undefined);
  assert.equal(terminalClears.length, 1);

  assert.equal((await request("terminal-detach", { subscriptionId: "term-sub-1" })).error, undefined);
  assert.equal(terminalCloses.length, 0);

  assert.equal((await request("terminal-close", { threadId: THREAD_ID, terminalId: "term-1", deleteHistory: true })).error, undefined);
  assert.deepEqual(terminalCloses[0], { threadId: THREAD_ID, terminalId: "term-1", deleteHistory: true });

  // Closing the connection ends command-output watches without telling Emacs the output vanished.
  assert.equal((await request("watch-command-output", { subscriptionId: "out-1", threadId: THREAD_ID, itemId: "item-1" })).error, undefined);
  await waitForEvent(() => commandOutputEvents.some((e) => e.text === "running"), "command output");
  assert.equal((await request("detach")).error, undefined);
  await new Promise((r) => setTimeout(r, 100));
  assert.equal((await request("helper-info")).error, undefined);
  assert.deepEqual(commandOutputEvents.filter((e) => e.error !== undefined), [], "detach is not a command-output failure");

  console.log("Terminal bridge wire suite passed.");
} finally {
  helper.stdin.end();
  helper.kill();
  for (const s of sockets) s.destroy();
  server.close();
}
