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
