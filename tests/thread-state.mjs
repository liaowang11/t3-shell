// What the helper says of a thread beside its transcript, and the commands behind it.
import assert from "node:assert/strict";
import { TOKEN, startHelper, startServer, thread, threadProjection } from "./fixture-server.mjs";

const AT = "2026-12-08T01:00:00.000Z";
const provider = (fields = {}) => ({ id: "p1", driver: "codex", providerInstanceId: "codex", providerSessionId: "s1", appThreadId: "a",
  ownerNodeId: null, nativeThreadRef: null, nativeConversationHeadRef: null, status: "idle", firstRunOrdinal: 1, lastRunOrdinal: 1,
  handoffIds: [], forkedFrom: null, contextUsage: null, createdAt: AT, updatedAt: AT, ...fields });
const run = (id, ordinal, status, fields = {}) => ({ id, threadId: "a", ordinal, providerInstanceId: "codex", modelSelection: thread.modelSelection,
  providerThreadId: "p1", userMessageId: `${id}-m`, rootNodeId: null, activeAttemptId: null, status, requestedAt: AT,
  startedAt: status === "queued" ? null : AT, completedAt: status === "running" || status === "queued" ? null : AT, checkpointId: null,
  contextHandoffId: null, ...fields });

// Open thread "a" with PROJECTION on a server that takes every command; RUN gets the parts and SEND, which streams.
async function scenario(name, projection, body) {
  const base = threadProjection("a", 2);
  const commands = [];
  let live;
  let sequence = 1;
  const server = await startServer({
    rpc(frame, send, reply) {
      if (frame.tag === "orchestration.dispatchCommand") { commands.push(frame.payload); reply({ sequence }); return true; }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      live = send;
      send({ kind: "snapshot", snapshotSequence: 1, projection: { ...base, thread: { ...base.thread, activeProviderThreadId: "p1" }, ...projection } },
        { kind: "synchronized" });
      return true;
    },
  });
  const helper = startHelper();
  try {
    assert.equal((await helper.request("connect", { url: server.origin, token: TOKEN })).error, undefined);
    await helper.request("open", { threadId: "a", keep: true });
    await body({
      helper, server, commands,
      shown: async (mark = 0) => (await helper.event((event) => event.event === "thread", mark)).projection,
      change(type, payload) {
        const mark = helper.events.length;
        sequence++;
        live({ kind: "event", sequence, event: { id: `e${sequence}`, threadId: "a", type, occurredAt: AT, payload } });
        return mark;
      },
    });
    console.log(name);
  } finally {
    helper.stop();
    await server.stop();
  }
}

{
  const goal = { objective: "Ship the release", status: "paused", tokensUsed: 12_000, tokenBudget: 50_000, timeUsedSeconds: 300, checks: 3 };
  await scenario("A thread says how its goal stands.", { providerThreads: [provider({ goal })] }, async ({ shown, change }) => {
    assert.deepEqual((await shown()).goal, { title: "Goal paused", objective: "Ship the release",
      usage: "12k / 50k tokens · 5m 0s · 3 checks", canClear: true, canResume: true });
    let mark = change("provider-thread.updated", provider({ goal: { objective: "Ship the release", status: "active" } }));
    assert.deepEqual((await shown(mark)).goal, { title: "Goal set", objective: "Ship the release", usage: null, canClear: true, canResume: false });
    mark = change("run.created", run("r1", 1, "running"));
    assert.equal((await shown(mark)).goal.title, "Pursuing goal");
    mark = change("provider-thread.updated", provider({ goal: null }));
    assert.equal((await shown(mark)).goal, undefined);
  });
  await scenario("Only what the provider takes is offered for a goal.", { providerThreads: [provider({ driver: "claudeAgent", goal })] },
    async ({ shown }) => {
      const { canClear, canResume } = (await shown()).goal;
      assert.deepEqual([canClear, canResume], [true, false]);
    });
}
