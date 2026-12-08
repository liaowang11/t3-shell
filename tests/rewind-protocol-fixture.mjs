// Ordinary thread at rest, served by model-option-role's in-process RPC fixture.
// No T3 daemon, provider, credentials or filesystem mutations.
import assert from "node:assert/strict";

const threadId = "thread-rewind", runId = "run-rewind", messageId = "msg-rewind", provider = "pt-rewind";
const itemId = "item-rewind", now = "2026-12-08T00:00:00.000Z";
const model = { instanceId: "codex", model: "fixture" };
const created = { createdBy: "user", creationSource: "web" };
const times = { createdAt: now, updatedAt: now };
const item = { ...created, id: itemId, threadId, runId, nodeId: null, providerThreadId: provider, providerTurnId: null,
  nativeItemRef: null, parentItemId: null, ordinal: 1, status: "completed", title: null,
  startedAt: now, completedAt: now, updatedAt: now, type: "user_message", messageId,
  inputIntent: "turn_start", text: "Ordinary example", attachments: [] };
const projection = {
  thread: { ...times, ...created, id: threadId, projectId: "proj-role-fixture", title: "Rewind fixture",
    providerInstanceId: "codex", modelSelection: model, runtimeMode: "full-access", interactionMode: "default",
    branch: null, worktreePath: null, activeProviderThreadId: provider, forkedFrom: null, archivedAt: null,
    lastVisitedAt: null, deletedAt: null, lineage: { rootThreadId: threadId, parentThreadId: null, relationshipToParent: null } },
  runs: [{ id: runId, threadId, ordinal: 1, providerInstanceId: "codex", modelSelection: model,
    providerThreadId: provider, userMessageId: messageId, rootNodeId: null, activeAttemptId: null,
    status: "completed", requestedAt: now, startedAt: now, completedAt: now, checkpointId: null, contextHandoffId: null }],
  providerThreads: [{ ...times, id: provider, driver: "codex", providerInstanceId: "codex",
    providerSessionId: "ps-rewind", appThreadId: threadId, ownerNodeId: null, nativeThreadRef: null,
    nativeConversationHeadRef: null, status: "idle", firstRunOrdinal: 1, lastRunOrdinal: 1, handoffIds: [], forkedFrom: null }],
  checkpoints: [{ id: "baseline", threadId, scopeId: "scope", runId, nodeId: "node", parentCheckpointId: null,
    ordinalWithinScope: 0, appRunOrdinal: null, ref: "refs/t3/fixture", status: "ready", files: [], capturedAt: now }],
  visibleTurnItems: [{ position: 0, visibility: "local", sourceThreadId: threadId, sourceItemId: itemId, item }],
  turnItems: [item], attempts: [], nodes: [], subagents: [], providerSessions: [], providerTurns: [], runtimeRequests: [],
  messages: [], plans: [], checkpointScopes: [], contextHandoffs: [], contextTransfers: [], updatedAt: now,
};

export function rewindFixture() {
  let dispatchCount = 0;
  return {
    respond(frame, emit) {
      const reply = (value) => emit({ _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value } });
      if (frame.tag === "orchestration.subscribeThread" && frame.payload.threadId === threadId) {
        emit({ _tag: "Chunk", requestId: frame.id, values: [{ kind: "snapshot", snapshotSequence: 1, projection }, { kind: "synchronized" }] });
      } else if (frame.tag === "orchestration.getTurnItem" && frame.payload.threadId === threadId) {
        reply({ item });
      } else if (frame.tag === "orchestration.dispatchCommand") {
        dispatchCount++;
        reply({ sequence: dispatchCount + 1 });
      } else return false;
      return true;
    },
    async verify(request) {
      const call = (method, params) => request(method, { threadId, ...params });
      const opened = await call("open", { keep: true });
      assert.equal(opened.error, undefined, opened.error);
      const planned = await call("rewind-plan", { sourceItemId: itemId });
      assert.equal(planned.error, undefined, planned.error);
      const prepared = await call("rewind-prepare", { plan: planned.result, sourceItemId: itemId, attachmentCount: 0, directory: "/tmp" });
      assert.equal(prepared.error, undefined, prepared.error);
      assert.equal(prepared.result.text, item.text);
      assert.equal(typeof prepared.result.nonce, "string");
      const calls = [["send", { text: "not yet" }], ["send", { text: "queued", mode: "queue" }],
        ["promote-queued-prompt", { runId }], ["start-queued-prompt", { runId }], ["save-queued-prompt", { runId }]];
      for (const [method, params] of calls) assert.match((await call(method, params)).error, /rewind/i);
      assert.equal(dispatchCount, 0, "no mutating command reached the RPC server while prepared");
      const cancelled = await call("rewind-cancel", { nonce: prepared.result.nonce });
      assert.equal(cancelled.result?.cancelled, true);
      assert.match((await call("rewind-commit", { nonce: prepared.result.nonce })).error, /no matching/i);
      const sent = await call("send", { text: "send after cancel" });
      assert.equal(sent.error, undefined, sent.error);
      assert.equal(dispatchCount, 1);
      await call("close");
    },
  };
}
