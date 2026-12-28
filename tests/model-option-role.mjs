// Deterministic regression test for model option descriptor roles across
// server.getConfig, subscribeServerConfig, and server.refreshProviders.
import assert from "node:assert/strict";
import { rewindFixture } from "./rewind-protocol-fixture.mjs";
const rewind = rewindFixture();
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import http from "node:http";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const ENVIRONMENT_ID = "env-role-fixture";
const PROJECT_ID = "proj-role-fixture";
const WORKSPACE_ROOT = "/tmp/t3-role-fixture";
const TOKEN = "fixture-role-token";
const TICKET = "fixture-ws-ticket";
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
  label: "Role Fixture",
  platform: { os: "darwin", arch: "arm64" },
  serverVersion: "0.1.18",
  orchestrationProtocolVersion: 2,
  capabilities: { repositoryIdentity: false, shellOlderSettled: true, threadGroups: true, pullRequests: true, issues: true },
};

function baseProvider(index, driver, overrides = {}) {
  return {
    instanceId: driver,
    driver,
    displayName: `Provider ${index}`,
    enabled: false,
    installed: false,
    version: null,
    status: "disabled",
    auth: { status: "unknown" },
    checkedAt: NOW,
    models: [],
    slashCommands: [],
    skills: [],
    ...overrides,
  };
}

let activeSelectRole = "mode";
let legacyRolesOnly = true;
let extraBannerEnabled = false;

function buildProviders(legacy = legacyRolesOnly) {
  const stubs = [
    baseProvider(0, "codex", {
      displayName: "Codex",
      enabled: true,
      installed: false,
      status: "error",
      auth: { status: "unauthenticated" },
      message: "Codex binary missing in fixture.",
    }),
    baseProvider(1, "claudeAgent", {
      displayName: "Claude",
      enabled: true,
      installed: true,
      status: "ready",
      auth: { status: "authenticated" },
      usageLimits: { checkedAt: NOW, windows: [{ id: "day", kind: "other", label: "Daily", usedPercent: 20 }] },
      models: [{
        slug: "claude-opus-5-5",
        name: "Claude Opus 5.5",
        isCustom: false,
        isDefault: true,
        capabilities: {
          optionDescriptors: [{
            id: "effort",
            label: "Effort",
            type: "select",
            options: [{ id: "medium", label: "Medium", isDefault: true }],
          }],
        },
      }],
    }),
    baseProvider(2, "cursor", extraBannerEnabled ? {
      displayName: "Cursor",
      enabled: true,
      installed: false,
      status: "error",
      auth: { status: "unauthenticated" },
      message: "Cursor unauthenticated in fixture.",
    } : {}),
    baseProvider(3, "opencode"),
    baseProvider(4, "grok"),
    baseProvider(5, "fx"),
    baseProvider(6, "kiro"),
    // Index 7 reproduces value.providers[7].models[0].capabilities.optionDescriptors[0].role.
    baseProvider(7, "antigravity", {
      displayName: "Antigravity",
      setup: { canAuthenticate: true, canInstall: false },
      enabled: true,
      installed: true,
      status: "ready",
      auth: { status: "authenticated" },
      models: [{
        slug: "gemini-4-carbon",
        name: "Gemini 4 Carbon",
        isCustom: false,
        isDefault: true,
        capabilities: {
          optionDescriptors: [
            {
              id: "_t3/session-mode",
              label: "Mode",
              type: "select",
              ...(legacy ? {} : { role: activeSelectRole }),
              currentValue: "code",
              options: [
                { id: "code", label: "Code", isDefault: true },
                { id: "architect", label: "Architect" },
              ],
            },
            {
              id: "thought_level",
              label: "Thinking",
              type: "select",
              role: "reasoning",
              currentValue: "high",
              options: [
                { id: "low", label: "Low" },
                { id: "high", label: "High", isDefault: true },
              ],
            },
            {
              id: "auto_approve_mode",
              label: "Auto approve",
              type: "boolean",
              ...(legacy ? {} : { role: "mode" }),
              currentValue: false,
            },
            {
              id: "sandbox_policy",
              label: "Sandbox",
              type: "select",
              ...(legacy ? {} : { role: "sandbox" }),
              options: [{ id: "strict", label: "Strict", isDefault: true }],
            },
            {
              id: "fastMode",
              label: "Fast",
              type: "boolean",
            },
          ],
        },
      }, {
        // Two models can go by one name.
        slug: "gemini-4-carbon-preview", name: "Gemini 4 Carbon", isCustom: false, capabilities: { optionDescriptors: [] },
      }],
      workspaceSnapshots: [{
        cwd: WORKSPACE_ROOT,
        checkedAt: NOW,
        slashCommands: [{ name: "review", description: "Review code" }],
        skills: [{
          name: "audit",
          description: "Audit helper",
          path: `${WORKSPACE_ROOT}/SKILL.md`,
          enabled: true,
        }],
        optionDescriptors: [{
          id: "_t3/session-mode",
          label: "Mode",
          type: "select",
          ...(legacy ? {} : { role: activeSelectRole }),
          options: [{ id: "code", label: "Code", isDefault: true }],
        }],
      }],
      mcpStartupFailures: [
        { name: "wiki", canDisable: true, definedBy: "agent", projectId: null, signIn: { threadId: "th", providerThreadId: "pt" } },
        { name: "tracker", canDisable: false, definedBy: "project", projectId: PROJECT_ID },
        { name: "turned-off", canDisable: true, definedBy: "agent", projectId: null }],
      ...(!legacy && { supportedRuntimeModes: ["approval-required", "future-runtime"] }),
    }),
  ];
  return stubs;
}

function buildServerConfig(legacy = legacyRolesOnly) {
  return {
    environment,
    auth: {
      policy: "loopback-browser",
      bootstrapMethods: ["one-time-token"],
      sessionMethods: ["bearer-access-token"],
      sessionCookieName: "t3_session",
    },
    cwd: WORKSPACE_ROOT,
    keybindingsConfigPath: `${WORKSPACE_ROOT}/keybindings.json`,
    keybindings: [{ key: "mod+k", command: "future.unknownCommand" }],
    issues: [],
    providers: buildProviders(legacy),
    availableEditors: legacy ? [] : ["future-editor"],
    observability: {
      logsDirectoryPath: `${WORKSPACE_ROOT}/logs`,
      localTracingEnabled: false,
      otlpTracesEnabled: false,
      otlpMetricsEnabled: false,
      otlpLogsEnabled: false,
    },
    settings: {
      ...(!legacy && { usageLimitSources: {
        fixture: { kind: "http", label: "Fixture", url: "http://127.0.0.1:9/usage", enabled: false },
      } }),
      threadGroupsEnabled: true,
      disabledAgentMcpServers: ["turned-off"],
      projectSettingsOverrides: { [PROJECT_ID]: { defaultProjectScripts: [
        { id: "check", name: "Check", command: "npm run check", icon: "test", runOnWorktreeCreate: false },
      ] } },
      defaultRuntimeMode: "approval-required",
      defaultThreadEnvMode: "worktree",
      newWorktreesStartFromOrigin: false,
      providerInstances: {
        antigravity: { driver: "antigravity", enabled: true, config: { binaryPath: "/private/provider/path" },
          environment: [{ name: "SENSITIVE", value: "", valueRedacted: true, sensitive: true }] },
      },
    },
  };
}

const scheduled = { id: "task-fixture", title: "Daily job", prompt: "Check changes", enabled: false,
  schedule: { type: "fixed_time", timeOfDay: "08:15", weekdays: [1, 2] }, projectId: PROJECT_ID, threadId: null,
  workspaceStrategy: { type: "root" }, modelSelection: { instanceId: "codex", model: "fixture" },
  runtimeMode: "approval-required", interactionMode: "default", createdBy: "user", creationSource: "web",
  createdAt: NOW, updatedAt: NOW, nextRunAt: null, lastRunAt: null, lastRunStatus: "never", lastRunError: null, runCount: 0 };
let rewindContext;
let groupCommand;
let configStreamSocket;
let configStreamRequestId;
const sockets = new Set();
let descriptorStatus = 200;
let replayDelayMs = 0;
let permissions = ["settings:write", "providers:manage"];
const settingWrites = [];

const server = http.createServer((req, res) => {
  if (req.method === "GET" && req.url === "/api/auth/session") {
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ authenticated: true, auth: buildServerConfig().auth, permissions }));
    return;
  }
  if (req.method === "POST" && req.url === "/api/attachments/upload/note") {
    req.resume();
    req.on("end", () => res.writeHead(204).end());
    return;
  }
  // Slow uploads take 16 s each; a hung one never answers.
  if (req.method === "POST" && /^\/api\/attachments\/upload\/(slow|hang)-/.test(req.url)) {
    req.resume();
    if (req.url.includes("/slow-")) req.on("end", () => setTimeout(() => res.writeHead(204).end(), 16_000));
    return;
  }
  if (req.method === "GET" && req.url === "/.well-known/t3/environment") {
    assert.equal(req.headers.authorization, undefined);
    res.writeHead(descriptorStatus, { "Content-Type": "application/json" });
    res.end(descriptorStatus === 200 ? JSON.stringify(environment) : "");
    return;
  }
  if (req.method === "POST" && req.url === "/api/auth/websocket-ticket/rpc") {
    if (req.headers.authorization !== `Bearer ${TOKEN}`) {
      res.writeHead(401, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ error: "unauthorized" }));
      return;
    }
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
    if (frame.tag === "orchestration.dispatchCommand" && frame.payload.type === "thread.group.set") {
      groupCommand = frame.payload;
      wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: { sequence: 5 } } });
      return;
    }
    if (replayDelayMs && frame.tag === "orchestration.subscribeThread") {
      setTimeout(() => rewind.respond(frame, (value) => wsSend(socket, value)), replayDelayMs);
      return;
    }
    if (rewind.respond(frame, (value) => wsSend(socket, value))) return;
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
              olderSettled: { before: NOW, asOfSequence: 1, counts: [{ projectId: PROJECT_ID, count: 31 }] },
              threads: [],
              archivedThreads: [],
              projects: [{
                id: PROJECT_ID,
                title: "Role Fixture Repo",
                repositoryIdentity: {
                  canonicalKey: "github.com/fixture/known",
                  locator: { source: "git-remote", remoteName: "origin", remoteUrl: "https://github.com/fixture/known.git" },
                },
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
        configStreamSocket = socket;
        configStreamRequestId = frame.id;
        // The newer server sends the role even before the helper asks for launch options.
        wsSend(socket, {
          _tag: "Chunk",
          requestId: frame.id,
          values: [{ version: 1, type: "snapshot", config: buildServerConfig(false) }],
        });
        break;
      case "subscribeDiscoveredLocalServers": {
        wsSend(socket, { _tag: "Chunk", requestId: frame.id, values: [{ scannedAt: NOW, servers: [
          { host: "localhost", port: 3000, url: "http://localhost:3000", processName: "vite", pid: 15,
            terminal: { threadId: "th", terminalId: "term" } },
          { host: "localhost", port: 3001, url: "http://localhost:3001", processName: "vite", pid: 16,
            terminal: { threadId: "other", terminalId: "term" } },
        ] }] });
        break;
      }
      case "scheduledTasks.subscribe": {
        wsSend(socket, { _tag: "Chunk", requestId: frame.id, values: [{ timeZone: "Asia/Hong_Kong", tasks: [scheduled] }] });
        break;
      }
      case "scheduledTasks.upsert":
        assert.equal(frame.payload.requireExisting, true);
        assert.equal(frame.payload.title, "Updated job");
        assert.equal(frame.payload.id, scheduled.id);
        assert.equal(frame.payload.enabled, false);
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: { task: { ...scheduled, title: frame.payload.title } } } });
        break;
      case "issues.list": {
        assert.equal(frame.payload.involvement, "assigned");
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: {
          viewers: {}, trackers: [], nextCursors: {}, errors: [], entries: [{ projectId: PROJECT_ID,
            projectTitle: "Sample", tracker: "jira", scope: "ENG", key: "12019", displayKey: "ENG-44",
            host: "jira.invalid", title: "Build", url: "https://jira.invalid/ENG-44", author: null,
            state: { category: "open", name: "Open" }, createdAt: NOW, updatedAt: NOW, closedAt: null,
            labels: [], assignees: [], commentCount: 0 }],
        } } });
        break;
      }
      case "issues.setState":
        assert.equal(frame.payload.key, "12019");
        assert.equal(frame.payload.state, "In review");
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: null } });
        break;
      case "pullRequests.list": {
        assert.equal(frame.payload.state, "open");
        assert.equal(frame.payload.query, "sample");
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: {
          providers: [], viewers: {}, errors: [], truncated: true, nextCursors: { "github.com org/repo": "next" },
          entries: [{ projectId: PROJECT_ID, projectTitle: "Example", provider: "github", host: "github.com",
            repository: "org/repo", number: 12, title: "Sample", url: "https://github.com/org/repo/pull/12",
            author: null, headBranch: "feature", baseBranch: "main", state: "open", isDraft: false,
            mergeability: "mergeable", additions: 2, deletions: 3, createdAt: NOW, updatedAt: NOW,
            viewerReviewRequested: true, labels: [] }],
        } } });
        break;
      }
      case "pullRequests.runAction":
        assert.equal(frame.payload.expectedHeadSha, "reviewed");
        assert.equal(frame.payload.number, 12);
        assert.equal(frame.payload.mergeMethod, "squash");
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: null } });
        break;
      case "server.getUsageSummary": {
        assert.equal(frame.payload.timeZone, "UTC");
        const { sinceDay, untilDay } = frame.payload;
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: {
          contractVersion: 6, readAt: NOW, sinceDay, untilDay, timeZone: "UTC", scanDurationMs: 10,
          pricing: { status: "fresh", source: "test", fetchedAt: NOW, knownModels: 1 }, sources: [],
          buckets: [{ day: sinceDay, provider: "codex", model: "sample", costSource: "modelPriced",
            totals: { uncachedInputTokens: 12, cachedInputTokens: 7, cacheCreationTokens: 1,
                      outputTokens: 10, reasoningTokens: 9 }, costUsd: 0.12, cacheSavingsUsd: 0.02,
            records: 4, unpricedRecords: 0, sessions: 2 }],
        } } });
        break;
      }
      case "server.updateSettings":
        settingWrites.push(frame.payload);
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value: buildServerConfig().settings } });
        break;
      case "server.getConfig":
        wsSend(socket, {
          _tag: "Exit",
          requestId: frame.id,
          exit: { _tag: "Success", value: buildServerConfig() },
        });
        break;
      case "projects.readFile":
        wsSend(socket, {
          _tag: "Exit",
          requestId: frame.id,
          exit: {
            _tag: "Success",
            value: {
              relativePath: frame.payload.relativePath,
              contents: "",
              byteLength: 0,
              truncated: false,
              exists: false,
            },
          },
        });
        break;
      case "vcs.listRefs":
        wsSend(socket, {
          _tag: "Exit",
          requestId: frame.id,
          exit: {
            _tag: "Success",
            value: {
              refs: [{ name: "main", current: true, isDefault: true, worktreePath: null }],
              isRepo: true,
              hasPrimaryRemote: false,
              nextCursor: null,
              totalCount: 1,
            },
          },
        });
        break;
      case "provider.auth.start": case "provider.auth.respond": case "provider.auth.complete":
      case "provider.auth.cancel": case "provider.auth.logout":
        authCalls.push([frame.tag, frame.payload]);
        wsSend(socket, { _tag: "Exit", requestId: frame.id, exit: frame.payload.flowId === "gone"
          ? { _tag: "Failure", cause: [{ _tag: "Fail", error: { _tag: "ProviderSetupError", instanceId: "antigravity", operation: "respond", detail: "This sign-in is no longer active in this client." } }] }
          : { _tag: "Success", value: authStates[0] } });
        break;
      case "provider.auth.subscribe":
        wsSend(socket, { _tag: "Chunk", requestId: frame.id, values: authStates });
        break;
      case "server.refreshProviders":
        wsSend(socket, {
          _tag: "Exit",
          requestId: frame.id,
          exit: { _tag: "Success", value: { providers: buildProviders() } },
        });
        break;
    }
  });
});

const authState = (state) => ({ instanceId: "antigravity", phase: "waiting", flowId: "flow", authorizationUrl: null, expiresAt: null, message: null, ...state });
let authCalls = [], authStates = [];

await new Promise((resolve, reject) => {
  server.once("error", reject);
  server.listen(0, "127.0.0.1", resolve);
});
const origin = `http://127.0.0.1:${server.address().port}`;

const helper = spawn(
  process.execPath,
  [fileURLToPath(new URL("../dist/helper.mjs", import.meta.url))],
  { stdio: ["pipe", "pipe", "inherit"] },
);
const pending = new Map();
const waiters = new Set();
let latestBanners = [];
let statusError;
let sequence = 0;

createInterface({ input: helper.stdout }).on("line", (line) => {
  const message = JSON.parse(line);
  if (message.event === "thread" && message.threadId === "thread-rewind") rewindContext = message.projection.contextWindow;
  if (message.event === "provider-banners") {
    latestBanners = message.banners;
  }
  if (message.event === "provider-status-error") statusError = message.message;
  if (message.event) for (const check of waiters) check();
  const complete = pending.get(message.id);
  if (complete) {
    pending.delete(message.id);
    complete(message);
  }
});

function request(method, params = {}, timeout = 10_000) {
  const id = ++sequence;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`Timed out waiting for ${method}`));
    }, timeout);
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
      reject(new Error(`Timed out waiting for ${label}; got ${JSON.stringify(latestBanners)}`));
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
  // Wrong endpoint vs. temporary descriptor errors, through the public helper RPC.
  for (const status of [404, 410, 408, 429, 503]) {
    descriptorStatus = status;
    const failure = await request("connect", { url: origin, token: TOKEN });
    assert.match(failure.error, new RegExp(`HTTP ${status}`));
    assert.equal(failure.errorCode, [404, 410].includes(status) ? "incompatible_descriptor" : undefined);
  }
  descriptorStatus = 200;
  const connected = await request("connect", { url: origin, token: TOKEN });
  assert.equal(connected.result?.environmentId, ENVIRONMENT_ID, connected.error);

  const prefs = await request("preferences");
  assert.equal(prefs.error, undefined, prefs.error);
  assert.doesNotMatch(JSON.stringify(prefs.result), /private\/provider|SENSITIVE|projectSettingsOverrides/);
  const instance = prefs.result.providers.find(p => p.instanceId === "antigravity");
  assert.equal(instance.auth, "authenticated");
  assert.deepEqual(instance.mcpFailures, [
    { name: "wiki", projectId: null, signIn: { threadId: "th", providerThreadId: "pt" } }, { name: "tracker", projectId: PROJECT_ID }]);
  assert.ok(instance.models.some(m => m.model === "gemini-4-carbon"));
  const workspace = prefs.result.settings.find(s => s.key === "defaultThreadEnvMode");
  assert.equal(workspace.value, "worktree");
  const preference = { key: workspace.key, revision: workspace.revision, value: "local" };
  assert.match((await request("preference-save", { ...preference, revision: "stale" })).error, /changed/i);
  assert.match((await request("preference-save", { ...preference, key: "secretProviders" })).error, /unsupported/i);
  assert.match((await request("preference-save", { ...preference, value: "invalid" })).error, /invalid/i);
  const providerToggle = { instanceId: instance.instanceId, revision: instance.revision, enabled: false };
  permissions = [];
  assert.match((await request("preference-save", preference)).error, /permission/i);
  assert.match((await request("provider-enable", providerToggle)).error, /permission/i);
  permissions = ["settings:write", "providers:manage"];
  assert.match((await request("provider-enable", { ...providerToggle, revision: "stale" })).error, /changed/i);
  assert.equal(settingWrites.length, 0);
  assert.equal((await request("preference-save", preference)).error, undefined);
  assert.deepEqual(settingWrites[0], { patch: { defaultThreadEnvMode: "local" } });
  assert.equal((await request("provider-enable", providerToggle)).error, undefined);
  assert.deepEqual(settingWrites[1], { patch: {}, providerInstanceMutation: { operation: "upsert",
    instanceId: "antigravity", instance: { ...buildServerConfig().settings.providerInstances.antigravity, enabled: false } } });

  // Signing in to a provider: each reply is one state, and "wait" answers once it is another.
  assert.equal(instance.canSignIn, true);
  assert.equal(prefs.result.providers.find(p => p.instanceId === "cursor").canSignIn, false);
  authStates = [authState({ phase: "starting", flowId: "flow", message: "Starting." })];
  const started = await request("provider-auth", { instanceId: "antigravity", action: "start", callbackMode: "client", methodId: "google" });
  assert.equal(started.error, undefined, started.error);
  assert.equal(started.result.phase, "starting");
  assert.deepEqual(authCalls.at(-1), ["provider.auth.start", { instanceId: "antigravity", callbackMode: "client", methodId: "google" }]);
  authStates.push(authState({ interaction: { type: "credentials", id: "i", fields: [{ name: "key", label: "API key", secret: true }] },
    methods: [{ id: "google", name: "Google", description: null, type: "agent" }] }));
  const waited = await request("provider-auth", { instanceId: "antigravity", action: "wait", seen: started.result.revision });
  assert.equal(waited.result.interaction.fields[0].name, "key", waited.error);
  assert.equal(waited.result.methods[0].name, "Google");
  const target = { instanceId: "antigravity", flowId: "flow" };
  await request("provider-auth", { ...target, action: "respond", interactionId: "i", response: { type: "credentials", values: { key: "k" } } });
  assert.deepEqual(authCalls.at(-1), ["provider.auth.respond", { ...target, interactionId: "i", response: { type: "credentials", values: { key: "k" } } }]);
  authStates = [authState({ authorizationUrl: "https://accounts.invalid/o" })];
  assert.equal((await request("provider-auth", { ...target, action: "wait" })).result.url, "https://accounts.invalid/o");
  await request("provider-auth", { ...target, action: "complete", callbackUrl: " code " });
  assert.deepEqual(authCalls.at(-1), ["provider.auth.complete", { ...target, callbackUrl: "code" }]);
  await request("provider-auth", { ...target, action: "cancel" });
  assert.equal(authCalls.at(-1)[0], "provider.auth.cancel");
  await request("provider-auth", { instanceId: "antigravity", action: "logout" });
  assert.deepEqual(authCalls.at(-1), ["provider.auth.logout", { instanceId: "antigravity" }]);
  // T3's own words reach the user, and nothing else does.
  assert.match((await request("provider-auth", { ...target, flowId: "gone", action: "cancel" })).error, /no longer active/);
  assert.match((await request("provider-auth", { ...target, action: "other" })).error, /Unknown/);

  const previews = await request("previews", { threadId: "th", projectId: PROJECT_ID });
  assert.equal(previews.error, undefined, previews.error);
  assert.deepEqual(previews.result.map(p => p.url), ["http://localhost:3000"]);
  const scripts = await request("project-scripts", { projectId: PROJECT_ID });
  assert.equal(scripts.error, undefined, scripts.error);
  assert.equal(scripts.result.scripts[0].command, "npm run check");
  assert.match((await request("project-scripts-save", { projectId: PROJECT_ID, revision: "old", value: [] })).error, /changed/i);
  const tasks = await request("scheduled-tasks");
  assert.equal(tasks.error, undefined, tasks.error);
  assert.equal(tasks.result.timeZone, "Asia/Hong_Kong");
  const job = tasks.result.tasks[0];
  assert.equal(job.title, "Daily job");
  const update = { id: job.id, revision: job.updatedAt, value: { ...JSON.parse(job.edit), title: "Updated job" } };
  assert.match((await request("scheduled-save", { ...update, revision: "stale" })).error, /changed/i);
  assert.equal((await request("scheduled-save", update)).result.title, "Updated job");
  const issues = await request("issue-list", { state: "open", involvement: "assigned" });
  assert.equal(issues.error, undefined, issues.error);
  assert.equal(issues.result.entries[0].displayKey, "ENG-44");
  const movedIssue = await request("issue-state", { tracker: "jira", scope: "ENG", host: "jira.invalid",
    projectId: PROJECT_ID, key: issues.result.entries[0].key, state: "In review" });
  assert.equal(movedIssue.error, undefined, movedIssue.error);
  const pulls = await request("pr-list", { state: "open", query: "sample" });
  assert.equal(pulls.error, undefined, pulls.error);
  assert.equal(pulls.result.entries[0].title, "Sample");
  assert.equal(pulls.result.nextCursors["github.com org/repo"], "next");
  const merge = { projectId: PROJECT_ID, host: "github.com", repository: "org/repo", number: 12, action: "merge", mergeMethod: "squash" };
  assert.match((await request("pr-action", merge)).error, /head/i);
  assert.equal((await request("pr-action", { ...merge, expectedHeadSha: "reviewed" })).error, undefined);
  const usage = await request("usage", { sinceDay: "2026-12-01", untilDay: "2026-12-08", timeZone: "UTC" });
  assert.equal(usage.error, undefined, usage.error);
  assert.equal(usage.result.buckets[0].totals.cachedInputTokens, 7);
  assert.equal(usage.result.buckets[0].costUsd, 0.12);
  const live = await request("threads", { archived: false, olderPages: 0 });
  assert.equal(live.error, undefined, live.error);
  assert.equal(live.result.more, true);
  assert.deepEqual(live.result.olderSettled.counts, [{ projectId: PROJECT_ID, count: 31 }]);

  // Exercise actual bundled prompt-link parsing on every supported source API.
  // The fixture does not clone, host a repository, or contact GitHub.
  const built = await request("build-prompt-link", { text: "review", projectId: PROJECT_ID, withContext: true });
  assert.equal(built.error, undefined, built.error);
  assert.equal(new URL(built.result).searchParams.get("repo"), "fixture/known");
  const roundTrip = await request("prepare-prompt-link", { link: built.result });
  assert.equal(roundTrip.error, undefined, roundTrip.error);
  assert.equal(roundTrip.result.project.id, PROJECT_ID);
  for (const search of ["prompt=review&repo=acme%2Fsample", "pr=acme%2Fsample%2F42"]) {
    const decoded = await request("prepare-prompt-link", { link: `https://app.t3.codes/new?${search}` });
    assert.equal(decoded.error, undefined, decoded.error);
    assert.equal(decoded.result.missingRepository, "acme/sample");
  }
  const prPrompt = await request("prepare-prompt-link", {
    link: "https://app.t3.codes/new?pr=acme%2Fsample%2F42", withoutProject: true,
  });
  assert.equal(prPrompt.error, undefined, prPrompt.error);
  assert.equal(prPrompt.result.prompt.text, "https://github.com/acme/sample/pull/42");

  permissions = ["source-control:write", "orchestration:read"];
  await rewind.verify(request);
  assert.equal(rewindContext?.usedTokens, 24000);
  assert.equal(rewindContext?.usedPercentage, 25);
  const stopped = await request("stop-subagent", { threadId: "thread-rewind", subagentId: "gone", runId: "old" });
  assert.match(stopped.error, /not open|no longer running/i);
  const previous = { id: "g1", name: "Inbox" };
  const group = { id: "g2", name: "Documentation" };
  const moved = await request("thread-organize", { action: "group", threadId: "thread-rewind", group, expectedGroup: previous });
  if (connected.result.capabilities.threadGroups) {
    assert.equal(moved.error, undefined, moved.error);
    assert.deepEqual(groupCommand.expectedGroup, previous);
    assert.deepEqual(groupCommand.group, group);
    assert.equal(groupCommand.threadId, "thread-rewind");
    assert.equal((await request("thread-organize", { action: "group", threadId: "thread-rewind", group: null, expectedGroup: group })).error, undefined);
    assert.equal(groupCommand.group, null);
  } else {
    assert.match(moved.error, /does not support thread groups/i);
    assert.equal(groupCommand, undefined);
  }

  const legacyOptions = await request("launch-options", { projectId: PROJECT_ID });
  assert.equal(legacyOptions.error, undefined, "Legacy descriptors must still decode");
  const legacyDescriptors = legacyOptions.result.models.find((entry) => entry.instanceId === "antigravity")
    .capabilities.optionDescriptors;
  assert.equal(legacyDescriptors[0].role, undefined);
  assert.equal(legacyDescriptors[1].role, "reasoning");
  legacyRolesOnly = false;

  const projects = await request("projects");
  assert.equal(projects.error, undefined, `projects failed: ${projects.error}`);
  assert.equal(projects.result?.length, 1);
  assert.equal(projects.result[0].id, PROJECT_ID);

  const options = await request("launch-options", { projectId: PROJECT_ID });
  assert.equal(options.error, undefined, `launch-options failed: ${options.error}`);
  assert.equal(options.result.defaults.runtimeMode, "approval-required");
  assert.equal(options.result.defaults.workspaceMode, "worktree");
  assert.equal(options.result.defaults.startFromOrigin, false);
  assert.deepEqual(options.result.usageLimitInstances, ["claudeAgent"]);
  const antigravityModel = options.result.models.find(
    (entry) => entry.instanceId === "antigravity" && entry.model === "gemini-4-carbon",
  );
  assert.ok(antigravityModel, "Antigravity model with mode option must remain in catalog");
  assert.deepEqual(options.result.models.filter(({ instanceId }) => instanceId === "antigravity").map(({ label }) => label),
    ["Antigravity / Gemini 4 Carbon (antigravity, gemini-4-carbon)", "Antigravity / Gemini 4 Carbon (antigravity, gemini-4-carbon-preview)"]);
  assert.deepEqual(antigravityModel.supportedRuntimeModes, ["approval-required"]);
  const descriptors = antigravityModel.capabilities.optionDescriptors;
  assert.equal(descriptors[0].role, "mode");
  assert.equal(descriptors[1].role, "reasoning");
  assert.equal(descriptors[2].role, "mode");
  assert.equal(descriptors[3].role, "sandbox");
  assert.equal(descriptors[4].role, undefined);

  await waitForEvent(
    () => latestBanners.some((banner) => banner.instanceId === "codex"),
    "initial provider-banners from subscribeServerConfig snapshot",
  );
  wsSend(configStreamSocket, {
    _tag: "Chunk",
    requestId: configStreamRequestId,
    values: [{ version: 1, type: "settingsUpdated", payload: { settings: buildServerConfig().settings } }],
  });

  // Verify live providerStatuses and providerStatusDeltas stream updates carrying role: "mode".
  wsSend(configStreamSocket, {
    _tag: "Chunk",
    requestId: configStreamRequestId,
    values: [{
      version: 1,
      type: "providerStatusDeltas",
      payload: {
        providers: buildProviders().map(({ slashCommands: _c, skills: _s, ...delta }) => delta),
      },
    }],
  });
  extraBannerEnabled = true;
  wsSend(configStreamSocket, {
    _tag: "Chunk",
    requestId: configStreamRequestId,
    values: [{ version: 1, type: "providerStatuses", payload: { providers: buildProviders() } }],
  });
  await waitForEvent(
    () => latestBanners.some((banner) => banner.instanceId === "cursor"),
    "updated provider-banners from subscribeServerConfig providerStatuses",
  );
  assert.equal(statusError, undefined, "Forward-compatible data must not stop the stream");

  // Verify server.refreshProviders consumers (composer-commands and refresh-provider-status).
  const commands = await request("composer-commands", {
    projectId: PROJECT_ID,
    instanceId: "antigravity",
  });
  assert.equal(commands.error, undefined, `composer-commands failed: ${commands.error}`);
  assert.deepEqual(
    commands.result.slashCommands.map((entry) => entry.name),
    ["review"],
  );
  assert.deepEqual(
    commands.result.skills.map((entry) => entry.name),
    ["audit"],
  );

  const refreshed = await request("refresh-provider-status", { instanceId: "antigravity" });
  assert.equal(refreshed.error, undefined, `refresh-provider-status failed: ${refreshed.error}`);

  // Effect Schema.optional decodes JSON null to undefined, matching stock optional fields.
  activeSelectRole = null;
  const nullRoleOptions = await request("launch-options", { projectId: PROJECT_ID });
  assert.equal(nullRoleOptions.error, undefined, nullRoleOptions.error);
  assert.equal(
    nullRoleOptions.result.models.find((entry) => entry.instanceId === "antigravity")
      .capabilities.optionDescriptors[0].role,
    undefined,
  );

  // Meaningful validation: malformed role values must still be rejected.
  for (const invalidRole of ["", "   ", "bad role", "Mode", "123", "__proto__", "a".repeat(65), 123, true, {}, []]) {
    activeSelectRole = invalidRole;
    const badProjects = await request("projects");
    assert.equal(
      badProjects.error,
      "Could not read the T3 environment configuration.",
      `Expected projects to reject invalid role ${JSON.stringify(invalidRole)}`,
    );
    const badRefresh = await request("refresh-provider-status", { instanceId: "antigravity" });
    assert.equal(
      badRefresh.error,
      "T3 could not refresh the selected provider.",
      `Expected refresh-provider-status to reject invalid role ${JSON.stringify(invalidRole)}`,
    );
  }

  activeSelectRole = "mode";
  const invalidProviders = buildProviders();
  invalidProviders[0].status = "invalid-status";
  wsSend(configStreamSocket, {
    _tag: "Chunk",
    requestId: configStreamRequestId,
    values: [{ version: 1, type: "providerStatuses", payload: { providers: invalidProviders } }],
  });
  await waitForEvent(() => statusError, "provider status error");
  assert.match(statusError, /Provider status updates stopped/);
  assert.equal((await request("projects")).result?.[0]?.id, PROJECT_ID,
    "A failed provider status stream must leave configuration requests available");

  // Each replayed thread has its own deadline; together they may outlast the connect deadline.
  for (const threadId of ["thread-rewind", "thread-queue-edit"]) {
    assert.equal((await request("open", { threadId, keep: true })).error, undefined);
  }
  replayDelayMs = 16_000;
  const replayed = await request("connect", { url: origin, token: TOKEN }, 50_000);
  replayDelayMs = 0;
  assert.equal(replayed.error, undefined, replayed.error);
  console.log("Configuration and provider RPCs accept newer fields, reject malformed roles, and report stream failure.");
} finally {
  helper.stdin.end();
  helper.kill();
  for (const socket of sockets) socket.destroy();
  server.close();
}
