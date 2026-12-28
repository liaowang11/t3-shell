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

{
  const request = { id: "q1", nodeId: "n1", providerTurnId: null, nativeRequestRef: null, kind: "user_input", status: "pending",
    responseCapability: { type: "message" }, createdAt: AT, resolvedAt: null };
  await scenario("A stopped turn can go on, and the queue behind it.", { providerThreads: [provider()],
    runs: [run("r1", 1, "interrupted"), run("r2", 2, "queued", { queueHeld: true, queuePosition: 1 })] },
  async ({ helper, shown, change, commands }) => {
    assert.equal((await shown()).resumableRunId, "r1");
    assert.match((await helper.request("resume-turn", { threadId: "a", runId: "r0" })).error, /no longer be resumed/);
    assert.deepEqual(commands, []);
    assert.equal((await helper.request("resume-turn", { threadId: "a", runId: "r1" })).error, undefined);
    assert.deepEqual(commands.map(({ type, manualContinuationOfRunId, text, dispatchMode }) => [type, manualContinuationOfRunId, text, dispatchMode?.type]),
      [["message.dispatch", "r1", "Continue where you left off.", "start_immediately"], ["queue.resume", undefined, undefined, undefined]]);
    const mark = change("run.created", run("r3", 3, "running", { manualContinuationOfRunId: "r1" }));
    assert.equal((await shown(mark)).resumableRunId, undefined);
  });
  for (const [name, projection] of [
    ["A finished turn has nothing to resume.", { runs: [run("r1", 1, "completed")] }],
    ["A turn that waits for an answer is not resumed.", { runs: [run("r1", 1, "interrupted")], runtimeRequests: [request] }],
  ]) {
    await scenario(name, projection, async ({ shown }) => assert.equal((await shown()).resumableRunId, undefined));
  }
}

await scenario("A queued prompt moves before another or to the end.", {
  runs: [run("r1", 1, "running"), ...["r2", "r3", "r4"].map((id, i) => run(id, i + 2, "queued", { queuePosition: i + 1 }))],
}, async ({ helper, commands }) => {
  const move = (runId, beforeRunId) => helper.request("reorder-queued-prompt", { threadId: "a", runId, beforeRunId });
  assert.equal((await move("r4", "r2")).error, undefined);
  assert.equal((await move("r2", null)).error, undefined);
  assert.deepEqual(commands.map(({ type, runId, beforeRunId }) => [type, runId, beforeRunId]),
    [["queued-run.reorder", "r4", "r2"], ["queued-run.reorder", "r2", null]]);
  // A prompt that started meanwhile is neither moved nor a place to move to.
  assert.match((await move("r1", "r2")).error, /no longer queued/);
  assert.match((await move("r2", "r1")).error, /queue changed/);
  assert.equal(commands.length, 2);
});
