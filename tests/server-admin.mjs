// Looking after a server through the built helper, against an in-process stand-in for one.
import assert from "node:assert/strict";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { environment, project, startHelper, startServer, TOKEN } from "./fixture-server.mjs";

const NOW = "2026-12-08T00:00:00.000Z";

// Run BODY connected to a server with OPTIONS that answers RPC with ANSWERS, a function of the payload per method.
async function scenario(name, answers, body, options = {}) {
  const calls = [];
  const server = await startServer({
    ...options,
    rpc(frame, send, reply, fail) {
      const answer = answers[frame.tag];
      if (!answer) return false;
      calls.push([frame.tag, frame.payload]);
      answer(frame.payload, { send, reply, fail });
      return true;
    },
  });
  const helper = startHelper();
  try {
    const connected = await helper.request("connect", { url: server.origin, token: TOKEN });
    assert.equal(connected.error, undefined);
    await body({ helper, server, calls, connected: connected.result,
      async ask(method, params) {
        const { result, error } = await helper.request(method, params);
        assert.equal(error, undefined, `${method}: ${error}`);
        return result;
      } });
    console.log(name);
  } finally {
    helper.stop();
    await server.stop();
  }
}

const SECRET = "hook-secret-token";
const task = { id: "hook", createdBy: "user", creationSource: "web", title: "On push", prompt: "Look at {{body}}", projectId: project.id,
  schedule: { type: "webhook", signature: null }, enabled: true, threadId: null, threadMode: "new_thread",
  workspaceStrategy: { type: "root" }, modelSelection: { instanceId: "codex", model: "gpt-5" }, runtimeMode: "approval-required",
  interactionMode: "default", createdAt: NOW, updatedAt: NOW, lastRunAt: null, nextRunAt: null, lastRunStatus: "never", lastRunError: null, runCount: 0,
  webhook: { path: `/api/hooks/${SECRET}`, url: null, hasSecret: false } };
const delivery = { id: "d1", taskId: "hook", receivedAt: NOW, method: "POST", contentType: "application/json", bodyBytes: 12,
  outcome: "accepted", signatureVerified: false, missingFields: ["body.ref"], error: null };

await scenario("A webhook's address is read only when asked for, can be renewed, and its requests can be read.", {
  "scheduledTasks.subscribe": (_, { send }) => send({ tasks: [task], timeZone: "UTC" }),
  "scheduledTasks.rotateWebhookToken": (_, { reply }) => reply({ task: { ...task, webhook: { ...task.webhook, url: "https://relay.invalid/new" } } }),
  "scheduledTasks.listWebhookDeliveries": (_, { reply }) => reply({ deliveries: [delivery,
    { ...delivery, id: "d2", outcome: "rejected_signature", error: "No signature" }, { ...delivery, id: "d3", outcome: "brand_new" }] }),
  "scheduledTasks.getWebhookDelivery": (_, { reply }) => reply({ delivery: { ...delivery, query: "a=1", headers: { "x-event": "push" },
    body: "{}", bodyTruncated: false, renderedPrompt: "Look at {}" } }),
}, async ({ ask, helper, server, calls }) => {
  const list = await ask("scheduled-tasks");
  assert.equal(list.tasks[0].webhook, true);
  assert.ok(!JSON.stringify(list).includes(SECRET), "the list leaves the address out");
  const { url, note } = await ask("webhook-url", { id: "hook" });
  assert.equal(url, `${server.origin}/api/hooks/${SECRET}`);
  assert.match(note, /Only this computer/);
  assert.equal((await ask("webhook-renew", { id: "hook" })).url, "https://relay.invalid/new");
  const deliveries = await ask("webhook-deliveries", { id: "hook" });
  assert.deepEqual(deliveries.map(({ label }) => label), ["Ran", "Bad signature", "brand new"]);
  const one = await ask("webhook-delivery", { id: "hook", deliveryId: "d1" });
  assert.equal(one.label, "Ran");
  assert.equal(one.renderedPrompt, "Look at {}");
  assert.deepEqual(calls.filter(([tag]) => tag.includes("ebhook")).map(([, payload]) => payload), [{ id: "hook" },
    { id: "hook", acceptAnyOutcome: true }, { id: "hook", deliveryId: "d1", acceptAnyOutcome: true }]);
  assert.match((await helper.request("webhook-url", { id: "gone" })).error, /no webhook/);
});

const catalog = (instanceId, fields = {}) => ({ instanceId, driver: instanceId, displayName: instanceId.toUpperCase(), enabled: true, installed: true,
  version: "1.0.0", status: "ready", auth: { status: "authenticated" }, checkedAt: NOW, models: [], slashCommands: [], skills: [], ...fields });
const behind = (canUpdate) => ({ versionAdvisory: { status: "behind_latest", currentVersion: "1.0.0", latestVersion: "2.0.0",
  updateCommand: "npm install -g fixture@latest", canUpdate, checkedAt: NOW, message: null } });
const install = (fields = {}) => ({ driver: "antigravity", operationId: null, phase: "idle", downloadedBytes: 0, totalBytes: 50_000_000, version: "3.0.0",
  installedVersion: null, canRemove: false, message: null, ...fields });
const providers = [catalog("codex", behind(true)), catalog("grok", behind(false)),
  catalog("antigravity", { installed: false, version: null, setup: { canAuthenticate: true, canInstall: true } }), catalog("claudeAgent")];
{
  const permissions = ["providers:manage"];
  let watch, state = install();
  await scenario("A provider says that it is behind, is updated, installed, cancelled and removed.", {
    "provider.install.subscribe": (_, { send }) => { watch = send; send(state); },
    "provider.install.start": (_, { reply }) => reply(state = install({ phase: "downloading", operationId: "op1", downloadedBytes: 25_000_000 })),
    "provider.install.cancel": ({ operationId }, { reply }) => { assert.equal(operationId, "op1"); reply(state = install({ phase: "cancelled" })); },
    "provider.install.remove": (_, { reply }) => reply(state = install()),
    "server.updateProvider": ({ provider }, { reply, fail }) => provider === "codex" ? reply({ providers })
      : fail({ _tag: "ServerProviderUpdateError", provider, reason: "This provider does not support one-click updates." }),
  }, async ({ ask, helper, server, calls }) => {
    const program = async (id) => (await ask("preferences")).providers.find(({ instanceId }) => instanceId === id).program;
    const { update } = await program("codex");
    assert.deepEqual([update.label, update.does, update.title, update.detail],
      ["Update to v2.0.0", { kind: "update" }, "Update available", "v1.0.0 → v2.0.0"]);
    assert.deepEqual((await program("grok")).update.does, { kind: "copy", command: "npm install -g fixture@latest" });
    assert.equal(await program("claudeAgent"), null);
    assert.deepEqual((await program("antigravity")).install.offer, { isUpdate: false, label: "Install ANTIGRAVITY",
      note: "Runs Google's installer, which may also change your shell profile." });

    await ask("provider-update", { instanceId: "codex" });
    assert.deepEqual(calls.at(-1), ["server.updateProvider", { provider: "codex", instanceId: "codex" }]);
    assert.match((await helper.request("provider-update", { instanceId: "grok" })).error, /one-click updates/);

    const started = await ask("provider-install", { instanceId: "antigravity", action: "start" });
    assert.deepEqual([started.running, started.percent, started.operationId], [true, 50, "op1"]);
    const waiting = ask("provider-install", { instanceId: "antigravity", action: "wait", seen: started.seen });
    while (!calls.some(([tag], i) => tag === "provider.install.subscribe" && i > calls.findLastIndex(([name]) => name === "provider.install.start")))
      await new Promise((resolve) => setTimeout(resolve, 5));
    watch(state = install({ phase: "verifying", operationId: "op1" }));
    assert.equal((await waiting).phase, "verifying");
    assert.equal((await ask("provider-install", { instanceId: "antigravity", action: "cancel", operationId: "op1" })).phase, "cancelled");
    state = install({ canRemove: true, installedVersion: "3.0.0", phase: "succeeded" });
    assert.equal((await program("antigravity")).install.canRemove, true);
    await ask("provider-install", { instanceId: "antigravity", action: "remove" });
    assert.equal(calls.at(-1)[0], "provider.install.remove");

    const mark = helper.events.length;
    server.config({ version: 1, type: "providerStatuses", payload: { providers: providers.map((provider) => ({ ...provider,
      updateState: { status: "running", startedAt: NOW, finishedAt: null, message: "Installing", output: null } })) } });
    await helper.event((event) => event.event === "providers-changed", mark);

    permissions.length = 0;
    assert.equal((await program("codex")).update.does.kind, "explain", "a session that may not manage providers is told only that one exists");
    assert.equal((await program("antigravity")), null);
  }, { providers, permissions });
}

{
  const permissions = ["environment:maintain"];
  const capabilities = { ...environment.capabilities, npmReleaseLookup: true, serverSelfUpdate: "respawn", serverSelfUpdateProgress: true,
    serverUpdateThreadContinuation: true };
  const descriptor = { ...environment, serverVersion: "0.1.18", capabilities };
  let latest = "0.1.19", finish;
  const answers = {
    "server.getNpmRelease": ({ spec }, { reply }) => reply(spec === "latest" ? { version: latest } : null),
    "server.updateServerWithProgress": ({ targetVersion }, { send, reply, fail }) => {
      if (targetVersion !== "0.1.19") return fail({ _tag: "ServerSelfUpdateError", reason: "That release does not exist." });
      send({ type: "progress", stage: "downloading" });
      send({ type: "progress", stage: "installing" });
      finish = () => { send({ type: "complete", result: { targetVersion, method: "respawn" } }); reply(null); };
    },
    "server.updateServer": ({ targetVersion }, { reply }) => reply({ targetVersion, method: "desktop-app", desktopUpdateToken: "token" }),
    "server.commitDesktopUpdate": (_, { reply }) => reply({ targetVersion: "0.1.19", method: "desktop-app" }),
  };
  await scenario("A server says which release is newer, and updates itself with progress.", answers, async ({ ask, helper, server, calls }) => {
    assert.deepEqual(await ask("server-release"), { version: "0.1.19", how: "update", resumes: true });
    const mark = helper.events.length;
    const updating = ask("server-update", { version: "0.1.19" });
    await helper.event((event) => event.event === "server-update" && event.stage === "installing", mark);
    assert.deepEqual(helper.events.slice(mark).filter(({ event }) => event === "server-update").map(({ stage }) => stage), ["downloading", "installing"]);
    finish();
    assert.deepEqual(await updating, { version: "0.1.19" });
    assert.match((await helper.request("server-update", { version: "0.1.99" })).error, /That release does not exist/);
    latest = "0.1.18";
    assert.equal(await ask("server-release"), null, "a current server has no update");
    latest = "0.1.19";
    permissions.length = 0;
    const { how, text } = await ask("server-release");
    assert.equal(how, "explain");
    assert.match(text, /permission/);
    const last = helper.events.length;
    const cut = ask("server-update", { version: "0.1.19" });
    await helper.event((event) => event.event === "server-update" && event.stage === "installing", last);
    server.drop();
    assert.deepEqual(await cut, { version: "0.1.19" }, "the connection that a restart cuts is no failure");
  }, { descriptor, permissions, settings: { continueThreadsAfterServerUpdate: true } });

  const scenarios = [
    [{ serverSelfUpdate: "desktop-managed", desktopAppUpdate: true }, { how: "desktop" }],
    [{ serverSelfUpdate: "desktop-managed" }, { how: "explain", text: "Update the desktop app on that machine to update this server." }],
    [{ serverInstallation: { kind: "npm-global", prefix: "/opt/it's" } }, { how: "copy",
      command: "npm install --global --prefix '/opt/it'\\''s' t3@0.1.19" }],
    [{}, { how: "copy", command: "npx t3@0.1.19" }]];
  for (const [fields, expected] of scenarios) {
    await scenario(`Another kind of server is updated its own way: ${expected.how}.`, answers, async ({ ask, calls }) => {
      assert.deepEqual(await ask("server-release"), { version: "0.1.19", resumes: false, ...expected });
      if (expected.how !== "desktop") return;
      await ask("server-update", { version: "0.1.19" });
      assert.deepEqual(calls.slice(-2), [["server.updateServer", { targetVersion: "0.1.19" }], ["server.commitDesktopUpdate", { requestId: "token" }]]);
    }, { permissions: ["environment:maintain"], descriptor: { ...descriptor, capabilities: { ...environment.capabilities, npmReleaseLookup: true, ...fields } } });
  }
}

{
  const variable = (name, fields) => ({ name, value: "", sensitive: true, valueRedacted: true, ...fields });
  const mcpServers = {
    files: { enabled: true, transport: { type: "stdio", command: "npx", args: ["-y", "files server"], env: [variable("TOKEN"),
      { name: "LEVEL", value: "debug", sensitive: false }] } },
    linear: { enabled: true, transport: { type: "http", url: "https://linear.invalid/mcp", headers: [] } },
    notion: { enabled: false, transport: { type: "http", url: "https://notion.invalid/mcp", headers: [] } } };
  const found = { name: "My Browser", transport: { type: "stdio", command: "browser-mcp", args: [], env: [{ name: "KEY", value: "", sensitive: true }] },
    valuesToEnter: ["KEY"], dropped: ["timeout"], sources: [{ agent: "Claude", driver: "claudeAgent", file: "~/.claude.json" }] };
  const settings = { mcpServers };
  await scenario("MCP servers are listed without secrets, added, changed, imported, signed in and out, and removed.", {
    "mcpGateway.servers": (_, { reply }) => reply({ enabled: true, servers: [
      { name: "files", summary: "npx", unavailable: "runs-locally", signIn: "no-sign-in" },
      { name: "linear", summary: "https://linear.invalid/mcp", signIn: "signed-out" },
      { name: "notion", summary: "https://notion.invalid/mcp", unavailable: "turned-off", signIn: "signed-in" }] }),
    "tools.agentMcpServers": (_, { reply }) => reply({ servers: [found, { name: "old", unsupported: "sse", valuesToEnter: [], dropped: [], sources: found.sources }] }),
    "server.updateSettings": (_, { reply }) => reply({ projectSettingsOverrides: {} }),
    "mcpGateway.signIn.start": (_, { reply }) => reply({ authorizationUrl: "https://linear.invalid/authorize" }),
    "mcpGateway.signIn.complete": (_, { fail }) => fail({ _tag: "ProviderMcpSignInError", server: "linear", detail: "The address has no code." }),
    "mcpGateway.signOut": (_, { reply }) => reply(null),
  }, async ({ ask, helper, calls }) => {
    const saved = () => calls.findLast(([tag]) => tag === "server.updateSettings")[1].patch;
    const { servers, agents } = await ask("mcp-servers");
    assert.deepEqual(servers.map(({ name, group, note, signIn, enabled }) => [name, group, note, signIn, enabled]), [
      ["notion", "Signed in", "Turned off", "in", false], ["linear", "Needs sign-in", null, "offered", true], ["files", "Other servers", "Local", null, true]]);
    const files = servers[2];
    assert.deepEqual(files.command, ["npx", "-y", "files server"]);
    assert.deepEqual(files.variables, [{ name: "TOKEN", secret: true }, { name: "LEVEL", secret: false, value: "debug" }]);
    assert.deepEqual(agents.map(({ name, as, added, supported, from, enter }) => [name, as, added, supported, from, enter]),
      [["My Browser", "my-browser", false, true, "Claude (~/.claude.json)", ["KEY"]], ["old", "old", false, false, "Claude (~/.claude.json)", []]]);

    await ask("mcp-server-save", { name: "web", add: true, changes: { url: "https://web.invalid/mcp", variables: [{ name: "Authorization", value: "Bearer x", secret: true }] } });
    assert.deepEqual(saved(), { mcpServers: { web: { enabled: true, transport: { type: "http", url: "https://web.invalid/mcp",
      headers: [{ name: "Authorization", value: "Bearer x", sensitive: true }] } } } });
    assert.match((await helper.request("mcp-server-save", { name: "files", add: true, changes: { command: ["x"] } })).error, /already has a server with this name/);
    assert.match((await helper.request("mcp-server-save", { name: "other", add: true, changes: { url: "ftp://x" } })).error, /http:\/\/ or https/);

    await ask("mcp-server-save", { name: "files", changes: { command: ["uvx", "files"], variables: [{ name: "LEVEL", value: "info", secret: false }] } });
    assert.deepEqual(saved().mcpServers.files, { enabled: true, transport: { type: "stdio", command: "uvx", args: ["files"],
      env: [variable("TOKEN"), { name: "LEVEL", value: "info", sensitive: false }] } }, "a saved secret stays");
    await ask("mcp-server-save", { name: "files", changes: { remove: "TOKEN", eager: true } });
    assert.deepEqual(saved().mcpServers.files.transport.env, [{ name: "LEVEL", value: "debug", sensitive: false }]);
    assert.deepEqual(saved().setMcpServerEager, { name: "files", eager: true });
    await ask("mcp-server-save", { name: "linear", changes: { oauth: { clientId: "me", clientSecret: "hush", issuer: "", tokenEndpoint: "" } } });
    assert.deepEqual(saved().mcpServers.linear.transport.oauth, { clientId: "me", clientSecret: { value: "hush", sensitive: true } });
    await ask("mcp-server-save", { name: "linear", changes: { url: "https://new.invalid/mcp" } });
    assert.deepEqual(calls.slice(-2).map(([tag]) => tag), ["mcpGateway.signOut", "server.updateSettings"],
      "a new address first signs out of the old one");

    await ask("mcp-server-save", { name: "browser", import: agents[0].key, changes: { variables: [{ name: "KEY", value: "k", secret: true }] } });
    assert.deepEqual(saved().mcpServers.browser, { enabled: true, transport: { type: "stdio", command: "browser-mcp", args: [],
      env: [{ name: "KEY", value: "k", sensitive: true }] } });
    await ask("mcp-server-enable", { name: "notion", enabled: true });
    assert.deepEqual(saved(), { mcpServers: { notion: { ...mcpServers.notion, enabled: true } } });

    assert.deepEqual(await ask("mcp-server-sign-in", { name: "linear" }), { url: "https://linear.invalid/authorize" });
    assert.match((await helper.request("mcp-server-sign-in-complete", { name: "linear", callbackUrl: "http://localhost/" })).error, /no code/);
    await ask("mcp-server-remove", { name: "linear" });
    assert.deepEqual(calls.slice(-2), [["mcpGateway.signOut", { server: "linear", removingFrom: null }],
      ["server.updateSettings", { patch: { mcpServers: { linear: null } } }]]);
  }, { settings });
  // T3 has servers of its own since 0.1.14: before, an empty list would offer to add what the server ignores.
  await scenario("MCP servers are refused on a T3 without them.", {}, async ({ helper }) => {
    assert.match((await helper.request("mcp-servers", {})).error, /runs T3 Code 0\.1\.13.*needs 0\.1\.14 or later/);
  }, { descriptor: { ...environment, serverVersion: "0.1.13" } });
}

{
  const HOUR = 3_600_000, at = (ms) => new Date(Date.now() + ms).toISOString();
  const client = (sessionId, fields) => ({ sessionId, subject: "owner", scopes: [], permissions: ["orchestration:read"], method: "bearer-access-token",
    client: { label: sessionId, deviceType: "desktop" }, issuedAt: at(-HOUR), expiresAt: at(HOUR), lastConnectedAt: null, connected: false, current: false, ...fields });
  const link = { id: "l1", scopes: [], permissions: ["orchestration:read"], subject: "one-time-token", label: "Phone", createdAt: at(-1000), expiresAt: at(HOUR) };
  const peer = (environmentId, fields) => ({ environmentId, label: environmentId, urls: ["https://peer.invalid"], access: "full-access", linkedAt: NOW,
    expiresAt: at(80 * 24 * HOUR), lastReachedAt: NOW, lastError: null, status: "reachable", ...fields });
  const posts = [];
  const http = async (req, res) => {
    if (req.method !== "POST" || req.url.startsWith("/api/auth/websocket-ticket")) return false;
    let body = "";
    for await (const chunk of req) body += chunk;
    posts.push([req.url, body ? JSON.parse(body) : null]);
    const [status, value] = req.url === "/api/auth/pairing-token" ? [200, { id: "l2", credential: "PAIRCODE", expiresAt: at(HOUR) }]
      : req.url.endsWith("/revoke-others") ? [200, { revokedCount: 2 }]
      : req.url === "/api/auth/clients/revoke" && JSON.parse(body).sessionId === "mine"
        ? [403, { _tag: "EnvironmentOperationForbiddenError", code: "operation_forbidden", reason: "current_session_revoke_not_allowed", traceId: "t" }]
        : [200, { revoked: true }];
    res.writeHead(status, { "Content-Type": "application/json", Connection: "close" }).end(JSON.stringify(value));
    return true;
  };
  const permissions = ["orchestration:read", "filesystem:read", "access:read", "access:write"];
  let other;
  await scenario("Who can connect is listed and changed, and machines are linked.", {
    "subscribeAuthAccess": (_, { send }) => send({ version: 1, revision: 1, type: "snapshot", payload: { pairingLinks: [link],
      clientSessions: [client("tablet"), client("mine", { current: true, connected: true, method: "dpop-access-token" }), client("web", { connected: true })] } }),
    "peerLinks.list": (_, { reply }) => reply({ links: [peer("office"), peer("attic", { status: "unreachable", lastError: "Timed out" })] }),
    "peerLinks.link": ({ url }, { reply, fail }) => url === "https://new.invalid" ? reply(peer("new"))
      : fail({ _tag: "PeerLinkError", reason: "pairing_rejected", message: "That code was refused." }),
    "peerLinks.unlink": (_, { reply }) => reply({ removed: true, endedThere: false }),
    "peerLinks.pairClient": ({ environmentId }, { reply }) => reply(environmentId === "office"
      ? { type: "credential", environmentId, label: "Office", urls: ["http://127.0.0.1:1", other.origin], credential: "ONCE", expiresAt: at(HOUR) }
      : { type: "unsupported", environmentId, label: "Attic", urls: ["https://attic.invalid"], reason: "link_access" }),
  }, async ({ ask, helper, server, calls }) => {
    const { clients, links, scopes, presets, unavailable, machines, canLink } = await ask("access");
    assert.equal(canLink, true);
    assert.equal(unavailable, null);
    assert.deepEqual(clients.map(({ id, name, current, live, permissions: count }) => [id, name, current, live, count]),
      [["mine", "mine", true, true, "1 scope"], ["web", "web", false, true, "1 scope"], ["tablet", "tablet", false, false, "1 scope"]]);
    assert.match(clients[1].consequence, /new pairing link/);
    assert.deepEqual(links.map(({ id, name }) => [id, name]), [["l1", "Phone"]]);
    assert.deepEqual(scopes.map(({ scope }) => scope), permissions, "only what this session may hand on");
    assert.deepEqual(presets.map(({ label, scopes: granted }) => [label, granted]), [["Standard", permissions], ["Read-only", ["orchestration:read", "filesystem:read"]]]);
    assert.deepEqual(machines.map(({ id, status, access, problem }) => [id, status, access, problem]),
      [["office", "reachable", "full-access", null], ["attic", "unreachable", "full-access", "Timed out"]]);

    const created = await ask("access-create-link", { name: "Phone", scopes: ["orchestration:read"] });
    assert.equal(created.url, `${server.origin}/pair#token=PAIRCODE`);
    assert.equal(created.local, true);
    assert.deepEqual(posts.at(-1), ["/api/auth/pairing-token", { label: "Phone", scopes: ["orchestration:read"] }]);
    await ask("access-revoke-link", { id: "l1" });
    assert.deepEqual(posts.at(-1), ["/api/auth/pairing-links/revoke", { id: "l1" }]);
    await ask("access-revoke-client", { id: "web" });
    assert.deepEqual(posts.at(-1), ["/api/auth/clients/revoke", { sessionId: "web" }]);
    assert.match((await helper.request("access-revoke-client", { id: "mine" })).error, /keeps the session you are using/);
    assert.deepEqual(await ask("access-revoke-others"), { text: "Revoked 2 clients" });

    assert.deepEqual(await ask("machine-link", { address: "https://new.invalid/pair#token=ABC", access: "auto" }), { label: "new" });
    assert.deepEqual(calls.at(-1), ["peerLinks.link", { url: "https://new.invalid", pairingCode: "ABC", access: "auto" }]);
    assert.match((await helper.request("machine-link", { address: "https://bad.invalid", code: "X", access: "auto" })).error, /That code was refused/);
    assert.deepEqual(await ask("machine-unlink", { id: "office" }), { endedThere: false });

    other = await startServer({ descriptor: { ...environment, environmentId: "office" } });
    try {
      assert.deepEqual(await ask("machine-pair", { id: "office" }), { label: "Office", url: other.origin, code: "ONCE" }, "the address that answers as that machine");
      const { label, url, text } = await ask("machine-pair", { id: "attic" });
      assert.deepEqual([label, url], ["Attic", "https://attic.invalid"]);
      assert.match(text, /full access/);
    } finally { await other.stop(); }

    permissions.length = 0;
    assert.match((await ask("access")).unavailable, /does not have permission/);
  }, { permissions, http, descriptor: { ...environment, capabilities: { ...environment.capabilities, peerLinks: true } } });
}

await scenario("Settings have the web's headings and words, and only what the server supports.", {
  "server.updateSettings": (_, { reply }) => reply({ settings: {} }),
}, async ({ ask, helper, calls }) => {
  const read = async () => (await ask("preferences")).settings;
  const rows = await read();
  const row = (key, from = rows) => from.find((item) => item.key === key);
  assert.deepEqual([...new Set(rows.map(({ section }) => section))],
    ["Providers", "Threads", "Source control & issues", "Worktrees", "Environments", "Maintenance", "Labs"]);
  assert.equal(row("workflowsEnabled").section, "Labs");
  assert.equal(row("deleteOldToolCalls"), undefined, "this server does not know it");
  assert.equal(row("fastWorktreeCheckout").label, "Fast worktree checkout");
  assert.deepEqual(row("branchNamingMode").choices, [{ value: "static", label: "Static prefix" },
    { value: "semantic", label: "Semantic prefix" }, { value: "custom", label: "Custom instructions" }]);
  assert.equal(row("branchNamePrefix").kind, "text");
  assert.equal(row("branchNameInstructions"), undefined, "only custom naming reads instructions");
  assert.equal(row("compactIdleThreads").value, "onReturn");
  const age = row("storageCleanup.worktreeSettledAfterDays");
  assert.deepEqual([age.kind, age.minimum, age.maximum, age.value], ["days", 0, 3650, 14]);
  const save = async (key, value) => {
    await ask("preference-save", { key, value, revision: row(key).revision });
    return calls.at(-1)[1].patch;
  };
  assert.deepEqual(await save("storageCleanup.worktreeSettledAfterDays", null), { storageCleanup: { worktreeSettledAfterDays: null } });
  assert.deepEqual(await save("storageCleanup.worktreeKeepWhen", "tracked-changes"), { storageCleanup: { worktreeKeepWhen: "tracked-changes" } });
  assert.deepEqual(await save("compactIdleThreads", "off"), { idleCompaction: "off" });
  assert.deepEqual(await save("environmentName", "Build box"), { environmentName: "Build box" });
  assert.deepEqual(await save("autoUpdateProviders", true), { autoUpdateProviders: true });
  const refused = await helper.request("preference-save", { key: "storageCleanup.logsAfterDays", value: 9999,
    revision: row("storageCleanup.logsAfterDays").revision });
  assert.equal(refused.error, "Invalid value for Delete old rotated logs.");
}, { permissions: ["settings:write", "providers:manage"],
  descriptor: { ...environment, capabilities: { ...environment.capabilities, environmentName: true, fastWorktreeCheckout: true,
    worktreesDirectory: true, storageCleanup: true, storageCleanupRun: true, settledWorktreeCleanup: true } },
  settings: { idleCompaction: "onReturn", storageCleanup: { worktreeSettledAfterDays: 14 } } });

const LATER = new Date(Date.now() + 50 * 3_600_000).toISOString();
const weekly = (usedPercent) => ({ id: "week", kind: "weekly", label: "Weekly", usedPercent, resetsAt: LATER });
const usageProviders = [
  catalog("codex", { displayName: "Codex", auth: { status: "authenticated", email: "me@example.invalid" }, usageLimits: { checkedAt: NOW, windows: [weekly(40)],
    resetCredits: { availableCount: 2, nextExpiresAt: LATER } } }),
  catalog("claudeAgent", { displayName: "Claude", usageLimits: { checkedAt: NOW, windows: [], needsUsageAccess: true } })];
const hub = { id: "hub", kind: "cliproxy", label: "Pool", checkedAt: NOW, accounts: [
  { id: "a1", driver: "grok", email: "pool@example.invalid", plan: "Pro", usageLimits: { checkedAt: NOW, windows: [weekly(70)],
    resetCredits: { availableCount: 1, nextCreditId: "c9" } } }] };
const summary = { contractVersion: 6, readAt: NOW, sinceDay: "2026-12-01", untilDay: "2026-12-08", timeZone: "UTC", scanDurationMs: 1, buckets: [], sources: [],
  accessRequests: [{ instanceId: "claudeAgent", driver: "claudeAgent", provider: "claude", paths: ["/home/me/.claude/projects"] }],
  pricing: { status: "fresh", source: "test", fetchedAt: NOW, knownModels: 1 } };
await scenario("Usage lists the accounts of pooled sources, spends a reset credit and allows usage access.", {
  "server.getUsageSummary": (_, { reply }) => reply(summary),
  subscribeServerConfig: ({ usageLimitSources }, { send }) => send(usageLimitSources
    ? { version: 1, type: "usageLimitSourcesUpdated", payload: { sources: [hub, { id: "down", kind: "cliproxy", label: "Other", checkedAt: NOW,
      accounts: [], error: "Connection refused" }, { id: "q", kind: "http", label: "Gateway", checkedAt: NOW, accounts: [],
      quotaAccounts: [{ id: "k", label: "Team key", windows: [weekly(10)] }] }] } }
    : { version: 1, type: "hostPressureUpdated" }),
  "provider.consumeResetCredit": ({ creditId }, { reply, fail }) => creditId === "c9" ? reply({ outcome: "reset" })
    : fail({ _tag: "ProviderSetupError", instanceId: "codex", operation: "consume-reset-credit", detail: "The provider refused the credit." }),
  "server.updateSettings": (_, { reply }) => reply({ settings: {} }),
}, async ({ ask, helper, calls }) => {
  const { limits, notices } = await ask("usage", { sinceDay: "2026-12-01", untilDay: "2026-12-08" });
  assert.deepEqual(limits.map(({ name, via, windows }) => [name, via, windows.map(({ usedPercent }) => usedPercent)]),
    [["Codex", null, [40]], ["Claude", null, []], ["pool@example.invalid", "Pool", [70]], ["Team key", "Gateway", [10]]]);
  assert.deepEqual(notices, ["Other: Connection refused"]);
  const [own] = limits[0].credits;
  assert.match(own.summary, /^2 reset credits banked · next expires in 2d/);
  assert.match(own.description, /cannot be undone/);
  assert.equal(own.action, "Use reset");
  assert.equal(await ask("usage-reset", { input: limits[2].credits[0].input }), "Reset applied. Your windows have cleared.");
  assert.deepEqual(calls.at(-1), ["provider.consumeResetCredit", { sourceId: "hub", accountId: "a1", creditId: "c9" }]);
  assert.match((await helper.request("usage-reset", { input: own.input })).error, /refused the credit/);
  await ask("usage-allow", { instanceId: "claudeAgent" });
  assert.deepEqual(calls.at(-1)[1].providerInstanceMutation, { operation: "upsert", instanceId: "claudeAgent",
    instance: { driver: "claudeAgent", usageAccess: "allowed" } });
}, { providers: usageProviders, permissions: ["providers:manage"],
  descriptor: { ...environment, capabilities: { ...environment.capabilities, usageLimitSources: true } } });

await scenario("Usage says which permission is missing.", {
  "server.getUsageSummary": ({ sinceDay }, { fail }) => fail(sinceDay === "2026-12-01"
    ? { _tag: "EnvironmentAuthorizationError", message: "raw detail", requiredScope: "diagnostics:read" }
    : { _tag: "UsageReadError", message: "raw detail" }),
}, async ({ helper }) => {
  assert.equal((await helper.request("usage", { sinceDay: "2026-12-01", untilDay: "2026-12-08" })).error,
    "This session lacks permission to read usage (diagnostics:read).");
  assert.doesNotMatch((await helper.request("usage", { sinceDay: "2026-12-02", untilDay: "2026-12-08" })).error, /permission|raw detail/);
}, { providers: usageProviders });

const recording = join(await mkdtemp(join(tmpdir(), "t3-voice-")), "recording.raw");
await writeFile(recording, Buffer.from(new Int16Array([0, 16384, -32768]).buffer));
const speech = { supported: true, state: "ready", modelId: "m", model: "Sample", size: 1, supportsStreaming: false, supportsTranslation: false,
  acceleration: "auto", benchmarkTier: "cpu", modelUnloadTimeout: "never", gpuDevices: [] };
for (const voicePcm16 of [true, false]) {
  const sent = [];
  let status = speech;
  let refusal;
  await scenario(`A recording is transcribed by the server, as ${voicePcm16 ? "16-bit" : "Float32"} samples.`, {}, async ({ ask, helper, connected }) => {
    assert.equal(connected.capabilities.voiceTranscription, true);
    assert.equal(await ask("voice-ready"), null);
    assert.equal(await ask("voice-transcribe", { path: recording, projectId: project.id }), "Hello there");
    assert.equal(sent[0].type, "application/octet-stream");
    // T3's own frame: the length of the options, whose top bit marks 16-bit samples, the options, the samples.
    const { body } = sent[0];
    const header = new DataView(body.buffer).getUint32(0, true);
    assert.equal(header >>> 31, voicePcm16 ? 1 : 0);
    const start = 4 + (header & 0x7fffffff);
    const options = JSON.parse(new TextDecoder().decode(body.slice(4, start)));
    const audio = body.slice(start).buffer;
    assert.deepEqual([...voicePcm16 ? new Int16Array(audio) : new Float32Array(audio)],
      voicePcm16 ? [0, 16384, -32768] : [0, 0.5, -1]);
    assert.deepEqual(options.speechCustomWords, [{ term: "Emacs", aliases: ["e max"] }]);
    refusal = [400, { _tag: "EnvironmentRequestInvalidError", reason: "speech_busy" }];
    assert.match((await helper.request("voice-transcribe", { path: recording })).error, /busy with another recording/);
    refusal = [500, { message: "/private/path" }];
    assert.equal((await helper.request("voice-transcribe", { path: recording })).error, "The server could not transcribe the recording.");
    status = { ...speech, state: "missing-model" };
    assert.match(await ask("voice-ready"), /no speech model yet/);
    status = { supported: false, reason: "linux-riscv" };
    assert.match(await ask("voice-ready"), /cannot transcribe/);
  }, { descriptor: { ...environment, capabilities: { ...environment.capabilities, voiceTranscription: true, voicePcm16 } },
    settings: { projectSettingsOverrides: { [project.id]: { speechProjectCustomWords: [{ term: "Emacs", aliases: ["e max"] }] } } },
    async http(req, res) {
      if (!req.url.startsWith("/api/voice/")) return false;
      const json = (code, body) => res.writeHead(code, { "Content-Type": "application/json", Connection: "close" }).end(JSON.stringify(body));
      if (req.url === "/api/voice/status") { json(200, status); return true; }
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      sent.push({ type: req.headers["content-type"], body: new Uint8Array(Buffer.concat(chunks)) });
      json(...refusal ?? [200, { text: " Hello there " }]);
      return true;
    } });
}
await rm(dirname(recording), { recursive: true });
