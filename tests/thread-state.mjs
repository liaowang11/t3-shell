// What the helper says of a thread beside its transcript, and the commands behind it.
import assert from "node:assert/strict";
import { TOKEN, WORKSPACE_ROOT, serverConfig, startHelper, startServer, thread, threadProjection } from "./fixture-server.mjs";

const AT = "2026-12-08T01:00:00.000Z";
const provider = (fields = {}) => ({ id: "p1", driver: "codex", providerInstanceId: "codex", providerSessionId: "s1", appThreadId: "a",
  ownerNodeId: null, nativeThreadRef: null, nativeConversationHeadRef: null, status: "idle", firstRunOrdinal: 1, lastRunOrdinal: 1,
  handoffIds: [], forkedFrom: null, contextUsage: null, createdAt: AT, updatedAt: AT, ...fields });
const run = (id, ordinal, status, fields = {}) => ({ id, threadId: "a", ordinal, providerInstanceId: "codex", modelSelection: thread.modelSelection,
  providerThreadId: "p1", userMessageId: `${id}-m`, rootNodeId: null, activeAttemptId: null, status, requestedAt: AT,
  startedAt: status === "queued" ? null : AT, completedAt: status === "running" || status === "queued" ? null : AT, checkpointId: null,
  contextHandoffId: null, ...fields });

const flags = (value, names) => Object.fromEntries(names.split(" ").map((name) => [name, value]));
const CAPABILITIES = {
  sessions: flags(true, "supportsMultipleProviderThreadsPerSession supportsModelSwitchInSession supportsProviderSwitchingViaHandoff supportsRuntimeModeSwitchInSession pendingRequestsSurviveRestart"),
  threads: flags(true, "canCreateEmptyThread canReadThreadSnapshot canRollbackThread canForkThread canForkFromTurn canForkFromSubagentThread exposesNativeThreadId"),
  turns: { ...flags(true, "exposesNativeTurnId emitsTurnStarted emitsTurnCompleted supportsInterrupt supportsActiveSteering supportsSteeringByInterruptRestart supportsQueuedMessages"),
    terminalStatusQuality: "strong" },
  streaming: flags(true, "streamsAssistantText streamsReasoning streamsToolOutput streamsPlanText emitsMessageCompleted"),
  tools: flags(true, "exposesToolItemIds emitsToolStarted emitsToolCompleted emitsToolOutput supportsMcpTools supportsDynamicToolCallbacks"),
  approvals: flags(true, "supportsCommandApproval supportsFileReadApproval supportsFileChangeApproval supportsApplyPatchApproval approvalsHaveNativeRequestIds approvalCallbacksAreLiveOnly approvalsCanOriginateFromSubagents"),
  planning: flags(true, "emitsPlanUpdated emitsTodoList emitsProposedPlan supportsStructuredQuestions planDeltasHaveItemIds"),
  subagents: flags(true, "supportsSubagents exposesSubagentThreadIds emitsSubagentLifecycle canWaitForSubagents canCloseSubagents canForkSubagentThread"),
  context: { ...flags(true, "acceptsSystemContext acceptsDeveloperContext acceptsSyntheticUserContext canGenerateSummaries canConsumeHandoffSummaries supportsDeltaHandoff supportsFullThreadHandoff"),
    maxRecommendedHandoffChars: null },
  checkpointing: flags(true, "appCanCheckpointFilesystem supportsNestedCheckpointScopes providerCanRollbackConversation providerRollbackReturnsSnapshot providerCanReadConversationSnapshot"),
  identity: flags("strong", "nativeThreadIds nativeTurnIds nativeItemIds nativeRequestIds"),
};

// Open thread "a" with PROJECTION on a server that takes every command; RUN gets the parts and SEND, which streams.
// OTHER (FRAME, REPLY, FAIL), when given, may answer the remaining requests and return true.
async function scenario(name, projection, body, other) {
  const base = threadProjection("a", 2);
  const commands = [];
  let live;
  let sequence = 1;
  const server = await startServer({
    rpc(frame, send, reply, fail) {
      if (other?.(frame, reply, fail)) return true;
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
    assert.deepEqual(commands[0].modelSelection, thread.modelSelection);
    const mark = change("run.created", run("r3", 3, "running", { manualContinuationOfRunId: "r1" }));
    assert.equal((await shown(mark)).resumableRunId, undefined);
  });
  await scenario("A resumed turn goes on like a new prompt: on this branch and in the default mode.", { providerThreads: [provider()],
    thread: { ...thread, branch: "topic", interactionMode: "plan" }, runs: [run("r1", 1, "interrupted")] },
  async ({ helper, commands }) => {
    assert.equal((await helper.request("resume-turn", { threadId: "a", runId: "r1", branch: "main" })).error, undefined);
    assert.deepEqual(commands.map(({ type, branch, interactionMode }) => [type, branch ?? interactionMode]),
      [["thread.metadata.update", "main"], ["thread.interaction-mode.set", "default"], ["message.dispatch", undefined]]);
    // The model that shows, when the stored one is gone.
    const shown = { instanceId: "codex", model: "newer" };
    assert.equal((await helper.request("resume-turn", { threadId: "a", runId: "r1", modelSelection: shown })).error, undefined);
    assert.deepEqual(commands.at(-1).modelSelection, shown);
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

{
  const model = (slug, fields = {}) => ({ slug, name: slug.toUpperCase(), isCustom: false, capabilities: null, ...fields });
  const catalog = (instanceId, models) => ({ instanceId, driver: instanceId, displayName: instanceId, enabled: true, installed: true,
    version: null, status: "ready", auth: { status: "authenticated" }, checkedAt: AT, models, slashCommands: [], skills: [] });
  const providers = [
    catalog("codex", [model("g1", { isDefault: true }), model("g2"), model("g3"), model("g4", { isLegacy: true }), model("own", { isCustom: true })]),
    catalog("claudeAgent", [model("c1"), model("c2", { aliases: ["best"] })]),
  ];
  const settings = { favorites: [{ provider: "claudeAgent", model: "best" }, { provider: "codex", model: "gone" }],
    providerModelPreferences: { codex: { hiddenModels: ["g2", "own"], modelOrder: ["g3"] } } };
  const permissions = ["settings:write"];
  const updates = [];
  const server = await startServer({ settings, providers, permissions, rpc(frame, send, reply) {
    if (frame.tag !== "server.updateSettings") return false;
    updates.push(frame.payload);
    reply({ ...serverConfig.settings, ...settings });
    return true;
  } });
  const helper = startHelper();
  try {
    assert.equal((await helper.request("connect", { url: server.origin, token: TOKEN })).error, undefined);
    const { result, error } = await helper.request("launch-options");
    assert.equal(error, undefined);
    // The catalog keeps its order: the first model stands in for one that is gone.
    assert.deepEqual(result.models.map(({ model }) => model), ["g1", "g2", "g3", "g4", "own", "c1", "c2"]);
    const picked = (models) => models.toSorted((a, b) => a.rank - b.rank)
      .map(({ model, favorite, hidden }) => model + (favorite ? "*" : "") + (hidden ? "-" : ""));
    assert.deepEqual(picked(result.models), ["c2*", "g3", "g1", "g2-", "g4-", "own", "c1"]);
    const shown = (await helper.request("preferences")).result.providers;
    assert.deepEqual(picked(shown.flatMap(({ models }) => models)), ["c2*", "g3", "g1", "g2-", "g4-", "own", "c1"]);
    console.log("Models carry T3's favorites, hidden ones and order.");

    const favorite = (instanceId, slug, on) => helper.request("model-favorite", { instanceId, model: slug, favorite: on });
    assert.equal((await favorite("codex", "g1", true)).error, undefined);
    assert.equal((await favorite("claudeAgent", "c2", false)).error, undefined);
    assert.deepEqual(updates, [{ patch: { setModelFavorites: [{ provider: "codex", model: "g1", favorite: true }] } },
      { patch: { setModelFavorites: ["c2", "best"].map((slug) => ({ provider: "claudeAgent", model: slug, favorite: false })) } }]);
    permissions.length = 0;
    assert.match((await favorite("codex", "g1", true)).error, /permission/);
    assert.equal(updates.length, 2);
    const mark = helper.events.length;
    server.config({ version: 1, type: "settingsUpdated", payload: { settings: {} } });
    await helper.event((event) => event.event === "settings-changed", mark);
    console.log("A model becomes a favorite or stops being one.");
  } finally {
    helper.stop();
    await server.stop();
  }
}

{
  const session = (id) => ({ id, driver: "codex", providerInstanceId: "codex", status: "ready", cwd: "/tmp", model: null,
    capabilities: CAPABILITIES, createdAt: AT, updatedAt: AT, lastError: null });
  for (const fails of [false, true]) {
    await scenario(fails ? "A restart that cannot read the skills again says so." : "Restarting the agent ends its sessions and reads its skills again.",
      { providerSessions: [session("s1"), session("s2")], providerThreads: [provider()] }, async ({ helper, commands, server }) => {
        const reply = await helper.request("restart-agent", { threadId: "a" });
        assert.equal(reply.error, undefined);
        assert.equal(reply.result.refreshed, !fails);
        assert.deepEqual(commands.map(({ type, providerSessionId, reason }) => [type, providerSessionId, reason]),
          ["s1", "s2"].map((id) => ["provider-session.detach", id, "client-requested"]));
        assert.deepEqual(server.calls.filter(({ tag }) => tag === "server.refreshProviders").map(({ payload }) => payload),
          [{ instanceId: "codex", cwd: WORKSPACE_ROOT, fresh: true }]);
      }, (frame, reply, fail) => frame.tag === "server.refreshProviders" && (fails ? fail({ _tag: "none" }) : reply({ providers: [] }), true));
  }
  await scenario("A restart does not stop work that began after the question.", { runs: [run("r1", 1, "running")], providerSessions: [session("s1")],
    providerThreads: [provider()] }, async ({ helper, commands }) => {
    assert.match((await helper.request("restart-agent", { threadId: "a" })).error, /started to work/);
    assert.deepEqual(commands, []);
    assert.equal((await helper.request("restart-agent", { threadId: "a", runs: ["r0"] })).error !== undefined, true);
    assert.deepEqual(commands, []);
    assert.equal((await helper.request("restart-agent", { threadId: "a", runs: ["r1"] })).error, undefined);
    assert.equal(commands[0].type, "provider-session.detach");
  }, (frame, reply) => frame.tag === "server.refreshProviders" && (reply({ providers: [] }), true));
}

await scenario("A prompt keeps the message id it is sent with.", {}, async ({ helper, commands }) => {
  assert.equal((await helper.request("send", { threadId: "a", text: "one", messageId: "mine-1" })).error, undefined);
  assert.equal((await helper.request("side-chat-create", { threadId: "a", text: "two", messageId: "mine-2" })).error, undefined);
  assert.equal((await helper.request("send", { threadId: "a", text: "three" })).error, undefined);
  const ids = commands.filter(({ type }) => type === "message.dispatch").map(({ messageId }) => messageId);
  assert.deepEqual(ids.slice(0, 2), ["mine-1", "mine-2"]);
  assert.match(ids[2], /^[0-9a-f-]{36}$/);
});

{
  const file = { type: "file", id: "f1", name: "plan.pdf", mimeType: "application/pdf", sizeBytes: 12 };
  const guestShare = (...messages) => ({ id: "share-1", host: "machine.invalid", createdAt: AT, expiresAt: "2026-12-09T01:00:00.000Z", guestName: "Ana",
    messages: messages.map((fields) => ({ status: "pending", submittedAt: AT, ...fields })) });
  const base = threadProjection("a", 2).thread;
  const shared = (...messages) => ({ thread: { ...base, guestShare: guestShare(...messages) } });
  const answer = (helper, decision, fields = {}) => helper.request("answer-guest-message",
    { threadId: "a", guestMessageId: "g1", decision, text: "Try tabs", attachmentIds: [], ...fields });
  const first = { id: "g1", text: "Try tabs" };
  const second = { id: "g2", text: "", attachments: [file] };

  await scenario("A guest's message goes to the agent or is dismissed.", shared(first, second), async ({ helper, shown, commands }) => {
    const { messages, guestName } = (await shown()).thread.guestShare;
    assert.deepEqual([guestName, ...messages.map(({ id }) => id)], ["Ana", "g1", "g2"]);
    assert.equal((await answer(helper, "send")).error, undefined);
    assert.equal((await answer(helper, "dismiss", { guestMessageId: "g2", text: "", attachmentIds: ["f1"] })).error, undefined);
    const [send, dismiss] = commands;
    // The server supplies the guest's words, so a client cannot pass off others as theirs.
    assert.deepEqual([send.type, send.guestMessageId, send.text, send.attachments, send.dispatchMode, send.createdBy],
      ["message.dispatch", "g1", "", [], { type: "queue_after_active" }, "user"]);
    assert.deepEqual([dismiss.type, dismiss.threadId, dismiss.guestMessageId], ["thread.guest-message.dismiss", "a", "g2"]);
  });
  await scenario("A guest's message that is not as it was shown is not answered.", shared(first), async ({ helper, change, commands, shown }) => {
    assert.match((await answer(helper, "send", { text: "Try spaces" })).error, /changed/);
    assert.match((await answer(helper, "dismiss", { attachmentIds: ["f1"] })).error, /changed/);
    assert.match((await answer(helper, "approve")).error, /Unknown/);
    const mark = change("thread.guest-share-updated", { ...base, ...shared({ ...first, status: "sent" }).thread });
    await shown(mark);
    assert.match((await answer(helper, "dismiss")).error, /answered already/);
    assert.match((await answer(helper, "send", { guestMessageId: "g9" })).error, /answered already/);
    assert.deepEqual(commands, []);
  });
  await scenario("A thread without a guest link has no guest's message.", {}, async ({ helper }) => {
    assert.match((await answer(helper, "send")).error, /answered already/);
  });
  for (const [name, error, expected] of [
    ["T3 may know first that a guest's message was answered.", { _tag: "OrchestrationV2DispatchCommandError", commandId: "c", commandType: "message.dispatch", message: "no" }, /answered already/],
    ["Answering a guest's message needs permission.", { _tag: "EnvironmentAuthorizationError", message: "no", requiredScope: "orchestration:operate" }, /permission/],
  ]) {
    await scenario(name, shared(first), async ({ helper }) => {
      for (const decision of ["send", "dismiss"]) assert.match((await answer(helper, decision)).error, expected);
    }, (frame, reply, fail) => frame.tag === "orchestration.dispatchCommand" && (fail(error), true));
  }
}

{
  const server = await startServer({ threads: [{ ...thread, pendingGuestMessageCount: 1 }] });
  const helper = startHelper();
  try {
    assert.equal((await helper.request("connect", { url: server.origin, token: TOKEN })).error, undefined);
    const row = (await helper.request("threads", { archived: false })).result.find(({ id }) => id === thread.id);
    // What the agent and its subagents ask is told apart from what a guest wants.
    assert.deepEqual([row.pendingGuestMessageCount, row.attention, row.projectActivity], [1, null, 4]);
    console.log("A thread's row says that a guest's message waits.");
  } finally {
    helper.stop();
    await server.stop();
  }
}
