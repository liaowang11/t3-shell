// Looking after a server through the built helper, against an in-process stand-in for one.
import assert from "node:assert/strict";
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
