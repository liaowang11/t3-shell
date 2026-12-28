// How the helper's streams behave when a connection drops and while a thread runs, against an
// in-process fixture server (no T3 daemon).  tests/reconnect.mjs checks replay on a stock server.
import assert from "node:assert/strict";
import { setTimeout as sleep } from "node:timers/promises";
import { TOKEN, environment, startHelper, startServer, thread, threadProjection } from "./fixture-server.mjs";

const lost = (event) => event.event === "connection" && event.state === "disconnected";
const subscribed = (server) => server.calls.filter((call) => call.tag === "orchestration.subscribeThread").map((call) => call.payload);

async function scenario(name, options, run) {
  const server = await startServer(options);
  const helper = startHelper();
  const connect = async (to = server) => {
    const reply = await helper.request("connect", { url: to.origin, token: TOKEN });
    assert.equal(reply.error, undefined, `${name}: ${reply.error}`);
    return reply.result;
  };
  try {
    await connect();
    await run({ server, helper, connect });
    console.log(name);
  } finally {
    helper.stop();
    await server.stop();
  }
}

// T3 Shell opens every thread with `keep'.
const whole = threadProjection("a", 20);
await scenario("A kept thread keeps its loaded history across a reconnect.", {
  history: { snapshotSequence: 1, items: whole.visibleTurnItems.slice(0, 10), nextCursor: null, hasMoreHistory: false },
  rpc(frame, send) {
    if (frame.tag !== "orchestration.subscribeThread") return false;
    if (frame.payload.afterSequence !== undefined) send({ kind: "synchronized" });
    else send({ kind: "snapshot", snapshotSequence: 7, historyCursor: "c1", hasMoreHistory: true, latestLocalTurnOrdinal: 20,
      projection: { ...whole, turnItems: whole.turnItems.slice(10), visibleTurnItems: whole.visibleTurnItems.slice(10) } },
    { kind: "synchronized" });
    return true;
  },
}, async ({ server, helper, connect }) => {
  await helper.request("open", { threadId: "a", keep: true });
  assert.equal((await helper.request("history", { threadId: "a" })).error, undefined);
  const before = helper.events.findLast((event) => event.event === "thread");
  assert.equal(before.projection.visibleTurnItems.length, 20);
  const mark = helper.events.length;
  server.drop();
  await helper.event(lost, mark);
  assert.equal((await connect()).sync, "replay");
  const after = await helper.event((event) => event.event === "thread", mark);
  assert.equal(subscribed(server).at(-1).afterSequence, 7);
  assert.equal(after.projection.visibleTurnItems.length, 20);
  assert.equal(after.history.hasMoreHistory, false);
  // The connection failed, not the thread.
  assert.deepEqual(helper.events.slice(mark).filter((event) => event.event === "thread-failed"), []);
});

let stalled;
await scenario("A drop during replay keeps every thread's cursor.", {
  // Leave one replay unanswered.
  rpc: (frame) => frame.tag === "orchestration.subscribeThread" && frame.payload.afterSequence !== undefined &&
    frame.payload.threadId === stalled,
}, async ({ server, helper, connect }) => {
  for (const threadId of ["a", "b", "c"]) await helper.request("open", { threadId, keep: true });
  let mark = helper.events.length;
  server.drop();
  await helper.event(lost, mark);
  stalled = "b";
  mark = helper.events.length;
  const second = helper.request("connect", { url: server.origin, token: TOKEN });
  while (!subscribed(server).slice(3).some((call) => call.threadId === "b")) await sleep(5);
  await sleep(50);
  server.drop();
  assert.ok((await second).error);
  stalled = undefined;
  const calls = subscribed(server).length;
  await connect();
  assert.deepEqual(subscribed(server).slice(calls).map((call) => [call.threadId, call.afterSequence]).sort(),
    [["a", 1], ["b", 1], ["c", 1]]);
  assert.deepEqual(helper.events.slice(mark).filter((event) => event.event === "thread-failed"), []);
});

await scenario("A new environment at the same address is connected, not refused.", {}, async ({ server, helper, connect }) => {
  await helper.request("open", { threadId: "a", keep: true });
  const mark = helper.events.length;
  await server.stop();
  await helper.event(lost, mark);
  const other = await startServer({ port: server.port, descriptor: { ...environment, environmentId: "env-other" } });
  try {
    assert.equal((await connect(other)).environmentId, "env-other");
    assert.deepEqual(subscribed(other), []);
  } finally {
    await other.stop();
  }
});

const update = (item, sequence, fields) => ({ kind: "event", sequence, event: { id: `event-${sequence}`, threadId: item.threadId,
  type: "turn-item.updated", occurredAt: item.updatedAt, payload: { ...item, ...fields } } });
let streamed;
await scenario("A slow reader gets the newest transcript, not every step to it.", {
  rpc(frame, send) {
    if (frame.tag !== "orchestration.subscribeThread") return false;
    streamed = send;
    send({ kind: "snapshot", snapshotSequence: 1, projection: threadProjection("a", 20, 20_000) }, { kind: "synchronized" });
    return true;
  },
}, async ({ helper }) => {
  await helper.request("open", { threadId: "a", keep: true });
  const shown = helper.events.findLast((event) => event.event === "thread").projection;
  assert.equal(shown.turnItems, undefined, "The transcript is sent once, as visibleTurnItems");
  const item = shown.visibleTurnItems.at(-1).item;
  const mark = helper.events.length;
  helper.child.stdout.pause();
  for (let i = 1; i <= 50; i++) streamed(update(item, 1 + i, { status: "running", completedAt: null, text: `step ${i}` }));
  await sleep(500);
  helper.child.stdout.resume();
  await helper.event((event) => event.event === "thread" && event.projection.visibleTurnItems.at(-1).item.text === "step 50", mark);
  const frames = helper.events.slice(mark).filter((event) => event.event === "thread").length;
  assert.ok(frames <= 5, `${frames} frames for 50 steps`);
});

const configReads = (server) => server.calls.filter((call) => call.tag === "server.getConfig").length;
const rowsReloads = (events) => events.filter((event) => event.event === "rows-changed" || event.event === "project-navigation-changed").length;
await scenario("A running thread does not reload the rows for each step.", {}, async ({ server, helper }) => {
  await helper.request("watch-rows", { enabled: true });
  let sequence = 1;
  let row = { ...thread, status: "running", activeRunId: "run-1", latestRunId: "run-1" };
  const push = (fields) => {
    row = { ...row, ...fields, updatedAt: new Date().toISOString() };
    server.shell({ kind: "thread.updated", sequence: ++sequence, location: "active", thread: row });
  };
  push({});
  await helper.event((event) => event.event === "rows-changed");
  let mark = helper.events.length;
  for (let i = 1; i <= 20; i++) {
    push({ itemCount: i, visibleItemCount: i });
    await sleep(50);
  }
  await helper.event((event) => event.event === "rows-changed", mark);
  await sleep(450);
  const reloads = rowsReloads(helper.events.slice(mark));
  assert.ok(reloads <= 3, `${reloads} reloads in one second of streaming`);
  // What the user did or must see is not held back by it.
  push({ itemCount: 21 });
  mark = helper.events.length;
  push({ interactionMode: "plan" });
  await sleep(200);
  assert.equal(rowsReloads(helper.events.slice(mark)), 1);
});

await scenario("Projects re-read the server configuration only after it changed.", {}, async ({ server, helper }) => {
  for (let i = 0; i < 3; i++) assert.equal((await helper.request("projects")).error, undefined);
  assert.ok(configReads(server) <= 1, `${configReads(server)} configuration reads`);
  const before = configReads(server);
  server.config({ version: 1, type: "settingsUpdated", payload: { settings: {} } });
  await sleep(100);
  for (let i = 0; i < 3; i++) await helper.request("projects");
  assert.equal(configReads(server), before + 1);
});

const run = (id, ordinal, status) => ({ id, threadId: "a", ordinal, providerInstanceId: "codex", modelSelection: thread.modelSelection,
  providerThreadId: null, userMessageId: `${id}-m`, rootNodeId: null, activeAttemptId: null, status, requestedAt: "2026-12-08T01:00:00.000Z",
  startedAt: "2026-12-08T01:00:00.000Z", completedAt: status === "running" ? null : "2026-12-08T01:00:00.000Z", checkpointId: null, contextHandoffId: null });
for (const enabled of [true, false]) {
  let suggest;
  let live;
  await scenario(enabled ? "A suggested prompt is offered while its run is the latest one." : "No suggestion is asked for when the server has them off.", {
    settings: { promptSuggestionsEnabled: enabled },
    rpc(frame, send) {
      if (frame.tag === "orchestration.subscribePromptSuggestion") { suggest = send; send(null); return true; }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      live = send;
      send({ kind: "snapshot", snapshotSequence: 1, projection: { ...threadProjection("a", 2), runs: [run("run-1", 1, "completed")] } },
        { kind: "synchronized" });
      return true;
    },
  }, async ({ server, helper }) => {
    await helper.request("open", { threadId: "a", keep: true });
    if (!enabled) {
      await sleep(100);
      assert.equal(server.calls.some((call) => call.tag === "orchestration.subscribePromptSuggestion"), false);
      return;
    }
    for (let i = 0; suggest === undefined && i < 200; i++) await sleep(5);
    assert.ok(suggest, "The helper never asked for suggestions");
    const offered = (event) => event.event === "prompt-suggestion";
    let mark = helper.events.length;
    suggest({ runId: "run-0", text: "from an older run" });
    suggest({ runId: "run-1", text: "Run the tests" });
    assert.deepEqual(await helper.event(offered, mark), { event: "prompt-suggestion", threadId: "a", text: "Run the tests" });
    mark = helper.events.length;
    live({ kind: "event", sequence: 2, event: { id: "e2", threadId: "a", type: "run.created", occurredAt: "2026-12-08T01:00:00.000Z",
      payload: run("run-2", 2, "running") } });
    assert.equal((await helper.event(offered, mark)).text, null);
  });
}

{
  // The history page has the rows but not the runs, so every check of the target reads the whole thread.
  const base = threadProjection("a", 2);
  const at = "2026-12-08T01:00:00.000Z";
  const [prompt] = base.turnItems;
  const item = { ...prompt, type: "user_message", messageId: "run-1-m", runId: "run-1", inputIntent: "turn_start", text: "again", attachments: [] };
  const rows = { turnItems: [item], visibleTurnItems: [{ ...base.visibleTurnItems[0], item }] };
  const provider = { id: "p1", driver: "codex", providerInstanceId: "codex", providerSessionId: "s1", appThreadId: "a", ownerNodeId: null,
    nativeThreadRef: null, nativeConversationHeadRef: null, status: "idle", firstRunOrdinal: 1, lastRunOrdinal: 1, handoffIds: [],
    forkedFrom: null, contextUsage: null, createdAt: at, updatedAt: at };
  const whole = { ...base, ...rows, thread: { ...base.thread, activeProviderThreadId: "p1" }, runs: [run("run-1", 1, "completed")],
    providerThreads: [provider], checkpoints: [{ id: "baseline", threadId: "a", scopeId: "scope", runId: "run-1", nodeId: "node",
      parentCheckpointId: null, ordinalWithinScope: 0, appRunOrdinal: null, ref: "refs/t3/a", status: "ready", files: [], capturedAt: at }] };
  let live, sequence = 1, runs = whole.runs;
  // What T3 records when T3 Shell reports the thread as read: nothing that a rewind depends on.
  const visit = () => { sequence++; live({ kind: "event", sequence, event: { id: `v${sequence}`, threadId: "a", type: "thread.visit-recorded",
    occurredAt: at, payload: { lastVisitedAt: at } } }); };
  const commands = [];
  let complete = false;
  await scenario("A read marker does not refuse a rewind; a new turn does.", {
    readThread: async () => { visit(); await sleep(30); return { snapshotSequence: sequence, projection: { ...whole, runs } }; },
    rpc(frame, send, reply) {
      if (frame.tag === "orchestration.dispatchCommand") {
        commands.push(frame.payload);
        if (!complete) return false;
        reply({ sequence });
        live({ kind: "snapshot", snapshotSequence: ++sequence, projection: { ...whole, runs: [run("run-1", 1, "rolled_back")],
          thread: { ...whole.thread, rollbackUnrestored: { requestId: frame.payload.commandId, repositories: ["docs"] } },
          providerThreads: [{ ...provider, lastRunOrdinal: null }] } });
        return true;
      }
      if (frame.tag === "orchestration.getTurnItem") { visit(); setTimeout(reply, 30, { item }); return true; }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      live = send;
      send({ kind: "snapshot", snapshotSequence: 1, historyCursor: "c1", hasMoreHistory: true, latestLocalTurnOrdinal: 1,
        projection: { ...base, ...rows, thread: whole.thread } }, { kind: "synchronized" });
      return true;
    },
  }, async ({ helper }) => {
    await helper.request("open", { threadId: "a", keep: true });
    const target = { threadId: "a", sourceItemId: item.id };
    const planned = await helper.request("rewind-plan", target);
    assert.equal(planned.error, undefined, planned.error);
    const prepare = () => helper.request("rewind-prepare", { ...target, plan: planned.result, attachmentCount: 0, directory: "/tmp" });
    let prepared = await prepare();
    assert.equal(prepared.error, undefined, prepared.error);
    assert.equal(prepared.result.text, "again");
    visit();
    await sleep(30);
    runs = [...whole.runs, run("run-2", 2, "completed")];
    assert.match((await helper.request("rewind-commit", { threadId: "a", nonce: prepared.result.nonce })).error, /changed.*Nothing was rewound/);
    assert.deepEqual(commands, []);
    runs = whole.runs;
    prepared = await prepare();
    visit();
    await sleep(30);
    await helper.request("rewind-commit", { threadId: "a", nonce: prepared.result.nonce });
    assert.deepEqual(commands.map(({ type, checkpointId }) => [type, checkpointId]), [["checkpoint.rollback", "baseline"]]);
    // T3 names the repositories it had no snapshot of; their files keep the changes.
    prepared = await prepare();
    complete = true;
    assert.deepEqual((await helper.request("rewind-commit", { threadId: "a", nonce: prepared.result.nonce })).result,
      { confirmed: true, unrestored: ["docs"] });
  });
}

{
  const projection = threadProjection("a", 4);
  const [question, answer, queued, reply] = projection.visibleTurnItems.map((row) => row.item);
  const asked = { ...question, type: "user_input_request", requestId: "q1", questions: [],
    questionAnswer: { requestId: "q1", questionTextById: { a: "Which?" }, answers: { a: "Beta" }, attachmentsByQuestionId: {} } };
  const user = { ...answer, type: "user_message", inputIntent: "steer", text: "Which?\nBeta", attachments: [] };
  const show = (messageId, runId) => ({ ...projection, visibleTurnItems: projection.visibleTurnItems.map((row, i) =>
    ({ ...row, item: [asked, { ...user, messageId, runId }, { ...user, id: queued.id, messageId: "m2", inputIntent: "queued_turn", status: "pending" }, reply][i] })) });
  for (const [name, messageId, runId, shown] of [
    ["An answer that repeats its question's row is left out, as is a prompt still in the queue.", "async-answer:q1", question.runId, false],
    ["An answer that started a later run stays a message.", "async-answer:q1", "a-run-2", true],
  ]) {
    await scenario(name, {
      rpc(frame, send) {
        if (frame.tag !== "orchestration.subscribeThread") return false;
        send({ kind: "snapshot", snapshotSequence: 1, projection: show(messageId, runId) }, { kind: "synchronized" });
        return true;
      },
    }, async ({ helper }) => {
      await helper.request("open", { threadId: "a", keep: true });
      const thread = await helper.event((event) => event.event === "thread");
      assert.deepEqual(thread.projection.visibleTurnItems.map((row) => row.item.id),
        shown ? [question.id, answer.id, reply.id] : [question.id, reply.id]);
    });
  }
}

// An old server can end every request of the connection at an unknown method.
await scenario("A method the server lacks is refused before it is sent.", {
  descriptor: { ...environment, serverVersion: "0.1.11" },
}, async ({ server, helper, connect }) => {
  const support = await connect();
  assert.equal(support.serverVersion, "0.1.11");
  assert.equal(support.missingMethods.includes("threadHandoff.options"), true);
  await helper.request("open", { threadId: "a", keep: true });
  const reply = await helper.request("handoff-options", { threadId: "a" });
  assert.equal(reply.error, "This T3 server runs T3 Code 0.1.11. This needs 0.1.14 or later; update the server.");
  assert.equal(reply.errorCode, "unsupported");
  assert.equal(server.calls.some((frame) => frame.tag === "threadHandoff.options"), false);
});

// Requests a thread puts to the user beside approvals, sent as stock sends them.
{
  const sent = () => server.calls.at(-1);
  let server;
  const replies = {
    "orchestration.forceStopThread": { outcome: "killed", sharedWithThreadIds: [] },
    "provider.mcpSignIn.start": { authorizationUrl: "https://auth.example/x", signedInAt: null },
    "provider.mcpSignIn.complete": { signedInAt: "2026-12-08T00:00:00.000Z" },
    "threadHandoff.options": { options: [{ environmentId: "env-2", label: "Laptop", projectId: "p", reason: null }] },
    "threadHandoff.cancel": {},
    "threadHandoff.adopt": {},
  };
  await scenario("Thread requests reach T3 as stock sends them.", {
    rpc(frame, send, reply, fail) {
      if (frame.tag === "agentFeedback.answerRequest") {
        if (frame.payload.answer === "send") fail({ _tag: "AgentFeedbackRequestError", reason: "feedback_off" });
        else reply(null);
        return true;
      }
      if (!(frame.tag in replies)) return false;
      reply(replies[frame.tag]);
      return true;
    },
  }, async ({ server: started, helper }) => {
    server = started;
    await helper.request("open", { threadId: "a", keep: true });
    const call = async (method, params) => {
      const reply = await helper.request(method, { threadId: "a", ...params });
      assert.equal(reply.error, undefined, `${method}: ${reply.error}`);
      return reply.result;
    };
    assert.equal((await call("force-stop", { runId: "r" })).outcome, "killed");
    assert.deepEqual(sent().payload, { threadId: "a", runId: "r" });
    const target = { providerThreadId: "pt", server: "linear" };
    assert.equal((await call("mcp-sign-in", target)).authorizationUrl, "https://auth.example/x");
    assert.deepEqual(sent().payload, { threadId: "a", ...target });
    await call("mcp-sign-in-complete", { ...target, callbackUrl: " http://localhost:9/cb?code=1 " });
    assert.deepEqual(sent().payload, { threadId: "a", ...target, callbackUrl: "http://localhost:9/cb?code=1" });
    // A fork also shows the notices of its source; that thread has the agent session.
    await call("mcp-sign-in", { ...target, itemThreadId: "source" });
    assert.deepEqual(sent().payload, { threadId: "source", ...target });
    assert.equal((await call("handoff-options", {})).options[0].label, "Laptop");
    await call("cancel-handoff", { itemId: "h" });
    assert.deepEqual(sent().payload, { threadId: "a", turnItemId: "h" });
    await call("cancel-handoff", { handoffId: "move-1" });
    assert.deepEqual(sent().payload, { threadId: "a", handoffId: "move-1" });
    await call("adopt-handoff", {});
    assert.deepEqual([sent().tag, sent().payload], ["threadHandoff.adopt", { threadId: "a" }]);
    await call("answer-feedback-request", { itemId: "f", answer: "decline", includeConversation: false });
    assert.deepEqual(sent().payload, { threadId: "a", turnItemId: "f", answer: "decline", includeConversation: false });
    // T3's own words for a refusal, and no call for an answer it does not know.
    assert.equal((await helper.request("answer-feedback-request", { threadId: "a", itemId: "f", answer: "send" })).error,
      "Agent feedback is off, so this report was not sent.");
    const calls = server.calls.length;
    assert.match((await helper.request("answer-feedback-request", { threadId: "a", itemId: "f", answer: "maybe" })).error, /Unknown/);
    assert.equal(server.calls.length, calls);
  });
}

// An optional choice left open is not in the answers; one that needs an answer is refused.
{
  const projection = threadProjection("a", 1);
  const questions = [{ id: "one", header: "H", question: "One?", options: [{ label: "A", description: "a" }] },
    { id: "two", header: "H", question: "Two?", options: [{ label: "B", description: "b" }], required: false }];
  const item = { ...projection.turnItems[0], type: "user_input_request", status: "waiting", requestId: "q", questions };
  const commands = [];
  await scenario("An optional question may be skipped.", {
    rpc(frame, send, reply) {
      if (frame.tag === "orchestration.dispatchCommand") {
        commands.push(frame.payload);
        reply({ sequence: 2 });
        return true;
      }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      send({ kind: "snapshot", snapshotSequence: 1, projection: { ...projection, turnItems: [item],
        visibleTurnItems: [{ ...projection.visibleTurnItems[0], item }],
        runtimeRequests: [{ id: "q", nodeId: "n", providerTurnId: null, nativeRequestRef: null,
          kind: "user_input", status: "pending", responseCapability: { type: "live", providerSessionId: "s" }, createdAt: item.updatedAt, resolvedAt: null }] } },
      { kind: "synchronized" });
      return true;
    },
  }, async ({ helper }) => {
    await helper.request("open", { threadId: "a", keep: true });
    assert.match((await helper.request("answer-questions", { threadId: "a", requestId: "q", answers: { two: "B" } })).error, /requires an answer/);
    assert.equal((await helper.request("answer-questions", { threadId: "a", requestId: "q", answers: { one: "A" } })).error, undefined);
    assert.deepEqual(commands.map((command) => command.answers), [{ one: "A" }]);
  });
}

// T3 cuts some texts by length, which can split an emoji.  Emacs refuses JSON with half of one.
await scenario("Half an emoji does not make a frame unreadable.", {
  rpc(frame, send) {
    if (frame.tag !== "orchestration.subscribeThread") return false;
    const projection = threadProjection("a", 1);
    const item = { ...projection.turnItems[0], text: "cut \ud83d, whole \u{1f33f}, written \\ud83d" };
    send({ kind: "snapshot", snapshotSequence: 1, projection: { ...projection, turnItems: [item],
      visibleTurnItems: [{ ...projection.visibleTurnItems[0], item }] } }, { kind: "synchronized" });
    return true;
  },
}, async ({ helper }) => {
  await helper.request("open", { threadId: "a", keep: true });
  const shown = helper.events.findLast((event) => event.event === "thread").projection.visibleTurnItems[0].item.text;
  assert.equal(shown, "cut \ufffd, whole \u{1f33f}, written \\ud83d");
});

// A prompt sent while its thread is still opening, as just after a reconnect, waits for it.
{
  const projection = threadProjection("a", 1);
  const sent = [];
  let release;
  await scenario("A prompt waits for its thread to open, and is sent once.", {
    rpc(frame, send, reply) {
      if (frame.tag === "orchestration.dispatchCommand") {
        sent.push(frame.payload.text);
        reply({ sequence: 2 });
        return true;
      }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      release = () => send({ kind: "snapshot", snapshotSequence: 1, projection }, { kind: "synchronized" });
      return true;
    },
  }, async ({ server, helper, connect }) => {
    const open = async () => {
      release = undefined;
      const opened = helper.request("open", { threadId: "a", keep: true });
      while (release === undefined) await sleep(5);
      return opened;
    };
    const opening = open();
    while (release === undefined) await sleep(5);
    const send = helper.request("send", { threadId: "a", text: "early" });
    await sleep(100);
    assert.deepEqual(sent, []);
    release();
    assert.equal((await send).error, undefined);
    assert.equal((await opening).error, undefined);
    assert.deepEqual(sent, ["early"]);
    // The only open thread is still not a guess for a call that names none.
    assert.match((await helper.request("send", { text: "whose?" })).error, /names no T3 thread/);
    // A connection lost meanwhile refuses the prompt; the caller keeps the text.
    await helper.request("close", { threadId: "a" });
    const mark = helper.events.length;
    void open();
    while (release === undefined) await sleep(5);
    const lostSend = helper.request("send", { threadId: "a", text: "lost" });
    await sleep(50);
    server.drop();
    assert.ok((await lostSend).error);
    await helper.event(lost, mark);
    await connect();
    await sleep(50);
    assert.deepEqual(sent, ["early"]);
  });
}

{
  const projection = threadProjection("a", 1);
  const commands = [];
  const agent = { threadId: "a", runId: "a-run-1", parentNodeId: "n", createdBy: "agent", driver: "claudeAgent",
    providerInstanceId: "claude", providerThreadId: null, childThreadId: null, nativeTaskRef: null, prompt: "work", title: "Child",
    model: null, status: "running", result: null, startedAt: null, completedAt: null, updatedAt: projection.updatedAt };
  // The server without `threadStop' also refuses the first command for a task that has its own thread.
  for (const threadStop of [true, false]) await scenario(`A subagent that has its own thread is stopped there${threadStop ? "" : ", also by an older server"}.`, {
    descriptor: { ...environment, capabilities: { ...environment.capabilities, threadStop } },
    rpc(frame, send, reply, fail) {
      if (frame.tag === "orchestration.dispatchCommand") {
        const { type, threadId, runId, subagentId } = frame.payload;
        commands.push([type, threadId, runId]);
        if (!threadStop && subagentId === "task") fail({ _tag: "OrchestrationV2DispatchCommandError", commandType: type, message: "no" });
        else reply({ sequence: 2 });
        return true;
      }
      if (frame.tag === "orchestration.getThreadProjection") {
        reply({ ...threadProjection("b", 1), runs: [run("b-run", 1, "running")] });
        return true;
      }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      send({ kind: "snapshot", snapshotSequence: 1, projection: { ...projection, subagents: [
        { ...agent, id: "native", origin: "provider_native" },
        { ...agent, id: "task", origin: "app_owned", childThreadId: "b" }] } }, { kind: "synchronized" });
      return true;
    },
  }, async ({ helper }) => {
    await helper.request("open", { threadId: "a", keep: true });
    const stop = (subagentId) => helper.request("stop-subagent", { threadId: "a", subagentId, runId: agent.runId });
    assert.equal((await stop("native")).error, undefined);
    assert.deepEqual(commands.splice(0), [["subagent.stop", "a", "a-run-1"]]);
    assert.equal((await stop("task")).error, undefined);
    assert.deepEqual(commands.splice(0), [["subagent.stop", "a", "a-run-1"],
      threadStop ? ["thread.stop", "b", undefined] : ["run.interrupt", "b", "b-run"]]);
  });
}

{
  const projection = threadProjection("a", 1);
  const agent = { threadId: "a", runId: "a-run-1", parentNodeId: "n", createdBy: "agent", driver: "claudeAgent", origin: "provider_native",
    providerInstanceId: "claude", providerThreadId: null, childThreadId: null, nativeTaskRef: null, prompt: "work", title: "Release",
    model: null, status: "running", result: null, startedAt: null, completedAt: null, updatedAt: projection.updatedAt };
  const asked = [];
  const children = [{ conversationId: "c", role: "Researcher", prompt: "Find it", truncated: false,
    steps: [{ index: 0, type: "MESSAGE", status: "DONE", text: "Found it", toolCalls: [] }] }];
  await scenario("A workflow stops as a whole, and a native subagent's steps are read.", {
    rpc(frame, send, reply, fail) {
      if (frame.tag === "orchestration.stopWorkflow") {
        asked.push(frame.payload);
        if (asked.length === 1) reply(null);
        else fail({ _tag: "OrchestrationV2StopWorkflowError", ...frame.payload, reason: "unavailable" });
        return true;
      }
      if (frame.tag === "orchestration.getNativeChildWork") { reply({ children }); return true; }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      send({ kind: "snapshot", snapshotSequence: 1, projection: { ...projection, subagents: [
        { ...agent, id: "flow", workflow: { phases: [], agents: [] } }, { ...agent, id: "plain" }] } }, { kind: "synchronized" });
      return true;
    },
  }, async ({ helper }) => {
    await helper.request("open", { threadId: "a", keep: true });
    const stop = (subagentId, runId = "a-run-1") => helper.request("stop-workflow", { threadId: "a", subagentId, runId });
    assert.equal((await stop("flow", "a-run-0")).error, "This workflow is no longer running.", "a later run of it goes on");
    assert.deepEqual(asked, []);
    assert.equal((await stop("flow")).error, undefined);
    assert.deepEqual(asked, [{ threadId: "a", subagentId: "flow" }]);
    assert.equal((await stop("flow")).error, "This workflow has no live provider task.");
    assert.equal((await stop("plain")).error, "This workflow is no longer running.");
    assert.equal(asked.length, 2);
    assert.deepEqual((await helper.request("native-child-work", { childThreadId: "b" })).result, { children });
  });
}
