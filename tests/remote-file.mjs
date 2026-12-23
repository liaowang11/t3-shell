// Wire regression test for T3 remote file reading and asset URL RPCs in helper.ts.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import http from "node:http";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const ENVIRONMENT_ID = "env-file-fixture";
const PROJECT_ID = "proj-file-fixture";
const THREAD_ID = "th-file-fixture";
const WORKSPACE_ROOT = "/tmp/t3-file-fixture";
const WORKTREE_ROOT = "/tmp/t3-file-fixture-wt";
const TOKEN = "fixture-file-token";
const TICKET = "fixture-file-ws-ticket";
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

function rpcFailure(error) {
  return {
    _tag: "Failure",
    cause: [{ _tag: "Fail", error }],
  };
}

const environment = {
  environmentId: ENVIRONMENT_ID,
  label: "Remote File Fixture",
  platform: { os: "darwin", arch: "arm64" },
  serverVersion: "0.1.16",
  orchestrationProtocolVersion: 2,
  capabilities: { repositoryIdentity: false },
};

const sockets = new Set();
const readFileCalls = [];
const assetUrlCalls = [];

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
              threads: [{
                createdBy: "user",
                creationSource: "web",
                id: THREAD_ID,
                projectId: PROJECT_ID,
                title: "Remote Files",
                providerInstanceId: "codex",
                modelSelection: { instanceId: "codex", model: "gpt-5" },
                runtimeMode: "approval-required",
                interactionMode: "default",
                branch: "main",
                worktreePath: WORKTREE_ROOT,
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
              }],
              archivedThreads: [],
              projects: [{
                id: PROJECT_ID,
                title: "File Repo",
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
      case "projects.readFile": {
        readFileCalls.push(frame.payload);
        const rel = frame.payload.relativePath;
        if (rel === "/tmp/binary.png") {
          wsSend(socket, {
            _tag: "Exit",
            requestId: frame.id,
            exit: rpcFailure({
              _tag: "ProjectReadFileError",
              cwd: frame.payload.cwd,
              relativePath: rel,
              failure: "binary_file",
              message: "Binary file",
            }),
          });
          break;
        }
        if (rel === "/tmp/denied.txt") {
          wsSend(socket, {
            _tag: "Exit",
            requestId: frame.id,
            exit: rpcFailure({
              _tag: "EnvironmentAuthorizationError",
              requiredScope: "filesystem:read",
              message: "Forbidden",
            }),
          });
          break;
        }
        wsSend(socket, {
          _tag: "Exit",
          requestId: frame.id,
          exit: {
            _tag: "Success",
            value: {
              relativePath: rel,
              contents: `contents:${rel}`,
              byteLength: 1024,
              truncated: rel === "/tmp/huge.log",
              exists: true,
              readOnly: rel.startsWith("/"),
            },
          },
        });
        break;
      }
      case "assets.createUrl": {
        const resource = frame.payload.resource;
        assetUrlCalls.push(resource);
        if (resource._tag === "workspace-file" && resource.path === "photo.webp") {
          wsSend(socket, {
            _tag: "Exit",
            requestId: frame.id,
            exit: rpcFailure({
              _tag: "AssetPreviewTypeValidationError",
              resource,
            }),
          });
          break;
        }
        if (resource.path === "/tmp/bad-origin.html") {
          wsSend(socket, {
            _tag: "Exit",
            requestId: frame.id,
            exit: {
              _tag: "Success",
              value: {
                relativeUrl: "https://evil.invalid/steal",
                expiresAt: 1790000000000,
              },
            },
          });
          break;
        }
        wsSend(socket, {
          _tag: "Exit",
          requestId: frame.id,
          exit: {
            _tag: "Success",
            value: {
              relativeUrl: `/api/assets/tok123/${encodeURIComponent((resource.path ?? "").split("/").at(-1) || "file")}`,
              expiresAt: 1790000000000,
              sourcePath: resource.path,
            },
          },
        });
        break;
      }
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
  const info = await request("helper-info");
  assert.equal(info.error, undefined, info.error);
  assert.equal(info.result.helperCapabilities.remoteFileAccess, true);
  assert.equal(info.result.helperProtocol, 5);
  assert.equal(info.result.helperProtocol, meta.helperProtocol);

  const connected = await request("connect", { url: origin, token: TOKEN });
  assert.equal(connected.error, undefined, connected.error);

  // 1. file-read with workspace-relative path and explicit cwd.
  const relRead = await request("file-read", { path: "冬日看海.html", cwd: WORKSPACE_ROOT });
  assert.equal(relRead.error, undefined, relRead.error);
  assert.equal(relRead.result.contents, "contents:冬日看海.html");
  assert.equal(relRead.result.truncated, false);
  assert.deepEqual(readFileCalls.at(-1), {
    cwd: WORKSPACE_ROOT,
    relativePath: "冬日看海.html",
    allowMissing: false,
  });

  // 2. file-read deriving cwd from threadId + truncated out-of-workspace path.
  const absRead = await request("file-read", { path: "/tmp/huge.log", threadId: THREAD_ID });
  assert.equal(absRead.error, undefined, absRead.error);
  assert.equal(absRead.result.truncated, true);
  assert.equal(readFileCalls.at(-1).cwd, WORKTREE_ROOT);
  assert.equal(readFileCalls.at(-1).relativePath, "/tmp/huge.log");

  // 3. file-read typed errors (binary_file, auth, control chars, missing workspace).
  const binRead = await request("file-read", { path: "/tmp/binary.png", cwd: WORKSPACE_ROOT });
  assert.equal(binRead.errorCode, "binary_file");
  const authRead = await request("file-read", { path: "/tmp/denied.txt", cwd: WORKSPACE_ROOT });
  assert.equal(authRead.errorCode, "auth");
  const ctrlRead = await request("file-read", { path: "bad\npath", cwd: WORKSPACE_ROOT });
  assert.match(ctrlRead.error, /control characters/);
  const noCwdRead = await request("file-read", { path: "foo.txt" });
  assert.match(noCwdRead.error, /No workspace/);

  // 4. file-asset-url: workspace-file, fallback to media-file, out-of-workspace, download, draft, bad URL.
  const htmlUrl = await request("file-asset-url", {
    path: "冬日看海.html",
    threadId: THREAD_ID,
    insideWorkspace: true,
  });
  assert.equal(htmlUrl.error, undefined, htmlUrl.error);
  assert.ok(htmlUrl.result.url.startsWith(`${origin}/api/assets/`));
  assert.equal(assetUrlCalls.at(-1)._tag, "workspace-file");

  const fallbackUrl = await request("file-asset-url", {
    path: "photo.webp",
    threadId: THREAD_ID,
    insideWorkspace: true,
  });
  assert.equal(fallbackUrl.error, undefined, fallbackUrl.error);
  assert.equal(assetUrlCalls.at(-2)._tag, "workspace-file");
  assert.equal(assetUrlCalls.at(-1)._tag, "media-file");

  const outsideUrl = await request("file-asset-url", {
    path: "/tmp/report.pdf",
    threadId: THREAD_ID,
    insideWorkspace: false,
  });
  assert.equal(outsideUrl.error, undefined, outsideUrl.error);
  assert.equal(assetUrlCalls.at(-1)._tag, "media-file");
  assert.equal(assetUrlCalls.at(-1).disposition, undefined);

  const downloadUrl = await request("file-asset-url", {
    path: "archive.zip",
    threadId: THREAD_ID,
    insideWorkspace: true,
    download: true,
  });
  assert.equal(downloadUrl.error, undefined, downloadUrl.error);
  assert.equal(assetUrlCalls.at(-1)._tag, "media-file");
  assert.equal(assetUrlCalls.at(-1).disposition, "attachment");

  const draftUrl = await request("file-asset-url", {
    path: "draft.html",
    cwd: WORKSPACE_ROOT,
  });
  assert.equal(draftUrl.error, undefined, draftUrl.error);
  assert.equal(assetUrlCalls.at(-1)._tag, "draft-workspace-file");
  assert.equal(assetUrlCalls.at(-1).cwd, WORKSPACE_ROOT);

  const badUrl = await request("file-asset-url", {
    path: "/tmp/bad-origin.html",
    threadId: THREAD_ID,
    insideWorkspace: false,
  });
  assert.match(badUrl.error, /invalid asset URL|could not create a preview URL/);

  const attachmentUrl = await request("attachment-url", { attachmentId: "att-1" });
  assert.equal(attachmentUrl.error, undefined, attachmentUrl.error);
  assert.equal(attachmentUrl.result.url, `${origin}/api/assets/tok123/file`);
  assert.deepEqual(assetUrlCalls.at(-1), { _tag: "attachment", attachmentId: "att-1", disposition: "attachment" });

  const toolImage = await request("tool-image-url", { threadId: THREAD_ID, itemId: "item-1", index: 2 });
  assert.equal(toolImage.error, undefined, toolImage.error);
  assert.equal(toolImage.result.url, `${origin}/api/assets/tok123/file`);
  assert.deepEqual(assetUrlCalls.at(-1), { _tag: "tool-output-image", threadId: THREAD_ID, itemId: "item-1", index: 2 });
  assert.match((await request("tool-image-url", { threadId: THREAD_ID, itemId: "item-1" })).error, /index/);

  console.log("Remote file and asset URL wire suite passed.");
} finally {
  helper.stdin.end();
  helper.kill();
  for (const s of sockets) s.destroy();
  server.close();
}
