// Ordinary thread at rest, served by model-option-role's in-process RPC fixture.
// No T3 daemon or provider. A small synthetic upload lives only in an ephemeral directory.
import { reviewCheckoutFixture } from "./review-checkout-fixture.mjs";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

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
    contextUsage: { usedTokens: 24000, maxTokens: 96000 },
    providerSessionId: "ps-rewind", appThreadId: threadId, ownerNodeId: null, nativeThreadRef: null,
    nativeConversationHeadRef: null, status: "idle", firstRunOrdinal: 1, lastRunOrdinal: 1, handoffIds: [], forkedFrom: null }],
  checkpoints: [{ id: "baseline", threadId, scopeId: "scope", runId, nodeId: "node", parentCheckpointId: null,
    ordinalWithinScope: 0, appRunOrdinal: null, ref: "refs/t3/fixture", status: "ready", files: [], capturedAt: now }],
  visibleTurnItems: [{ position: 0, visibility: "local", sourceThreadId: threadId, sourceItemId: itemId, item }],
  turnItems: [item], attempts: [], nodes: [], subagents: [], providerSessions: [], providerTurns: [], runtimeRequests: [],
  messages: [], plans: [], checkpointScopes: [], contextHandoffs: [], contextTransfers: [], updatedAt: now,
};

// A second, independent thread for a queued edit with a new attachment.
const queueThread = "thread-queue-edit";
const queued = { ...projection, thread: { ...projection.thread, id: queueThread },
  runs: [{ ...projection.runs[0], threadId: queueThread, status: "queued" }],
  messages: [{ ...created, ...times, id: messageId, role: "user", text: "edit me", attachments: [],
    streaming: false, threadId: queueThread, runId, nodeId: null }],
  turnItems: [], visibleTurnItems: [], checkpoints: [], providerThreads: [] };

export function rewindFixture() {
  const review = reviewCheckoutFixture(projection);
  let dispatchCount = 0, lastCommand;
  const commands = [];
  const deleted = [];
  return {
    respond(frame, emit) {
      const reply = (value) => emit({ _tag: "Exit", requestId: frame.id, exit: { _tag: "Success", value } });
      if (review.respond(frame, emit, reply)) return true;
      if (frame.tag === "orchestration.subscribeThread" && frame.payload.threadId === threadId) {
        emit({ _tag: "Chunk", requestId: frame.id, values: [{ kind: "snapshot", snapshotSequence: 1, projection }, { kind: "synchronized" }] });
      } else if (frame.tag === "orchestration.subscribeThread" && frame.payload.threadId === queueThread) {
        emit({ _tag: "Chunk", requestId: frame.id, values: [{ kind: "snapshot", snapshotSequence: 2, projection: queued }, { kind: "synchronized" }] });
      } else if (frame.tag === "attachments.createUploadUrl") {
        const attachmentId = /^(slow|hang)-/.test(frame.payload.name) ? frame.payload.name.replace(/\.txt$/, "") : "note";
        reply({ attachmentId, relativeUrl: `/api/attachments/upload/${attachmentId}`, expiresAt: Date.now() + 60_000 });
      } else if (frame.tag === "attachments.delete") {
        deleted.push(frame.payload.attachmentId);
        reply(null);
      } else if (frame.tag === "orchestration.getTurnItem" && frame.payload.threadId === threadId) {
        reply({ item });
      } else if (frame.tag === "orchestration.dispatchCommand") {
        dispatchCount++;
        lastCommand = frame.payload;
        commands.push(lastCommand);
        reply({ sequence: dispatchCount + 1 });
      } else return false;
      return true;
    },
    async verify(request) {
      await review.verify(request);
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

      const directory = mkdtempSync(join(tmpdir(), "t3-edit-fixture-"));
      try {
        const path = join(directory, "note.txt");
        writeFileSync(path, "offline test note");
        assert.equal((await request("open", { threadId: queueThread })).error, undefined);
        const edit = await request("queued-prompt-edit", { threadId: queueThread, runId });
        assert.equal(edit.error, undefined, edit.error);
        const saved = await request("save-queued-prompt", { threadId: queueThread, runId, updatedAt: edit.result.updatedAt,
          text: "with a file", files: [{ path, mimeType: "text/plain" }] });
        assert.equal(saved.error, undefined, saved.error);
        assert.equal(lastCommand.type, "queued-run.edit");
        assert.equal(lastCommand.attachments?.[0]?.id, "note");
        assert.equal(lastCommand.context?.records?.[0]?.attachmentId, "note", "queued edit must preserve the file reference");
        await request("close", { threadId: queueThread });

        // An attachment with only file mentions sends just the mentions, as launch and send do.
        assert.equal((await request("open", { threadId })).error, undefined);
        const workspace = "/tmp/t3-role-fixture"; // model-option-role's project root
        const side = await request("side-chat-create", { threadId, text: "", files: [{ path, mimeType: "text/plain" }],
          mentions: ["src/app.ts"], mentionWorkspace: workspace });
        assert.equal(side.error, undefined, side.error);
        assert.equal(lastCommand.type, "message.dispatch");
        assert.match(lastCommand.text, /^\[app\.ts\]\(t3-context:/);
        assert.doesNotMatch(lastCommand.text, /without additional text/);
        assert.deepEqual(commands.slice(-2).map(({ type }) => type), ["thread.fork", "message.dispatch"]);

        // Settings chosen for the side chat reach it, and not its parent, before its first message.
        const set = { modelSelection: { instanceId: "codex", model: "other" }, runtimeMode: "approval-required", interactionMode: "plan" };
        const chosen = await request("side-chat-create", { threadId, text: "why?", ...set });
        assert.equal(chosen.error, undefined, chosen.error);
        const sent = commands.slice(-5);
        assert.deepEqual(sent.map(({ type }) => type), ["thread.fork", "thread.model-selection.set",
          "thread.runtime-mode.set", "thread.interaction-mode.set", "message.dispatch"]);
        assert.ok(sent.slice(1).every((command) => command.threadId === chosen.result.threadId));
        assert.deepEqual([sent[1].modelSelection.model, sent[2].runtimeMode, sent[3].interactionMode],
          ["other", "approval-required", "plan"]);
        const count = dispatchCount;
        assert.match((await request("side-chat-create", { threadId, text: "why?", runtimeMode: "none" })).error, /runtime mode/);
        assert.equal(dispatchCount, count, "a bad setting must not leave a forked thread behind");
        await request("close", { threadId });

        // Each file gets its own upload deadline, and a timed-out upload still releases its slot.
        for (const name of ["slow-a.txt", "slow-b.txt", "hang-c.txt"]) writeFileSync(join(directory, name), name);
        const file = (name) => ({ path: join(directory, name), mimeType: "text/plain" });
        assert.equal((await request("open", { threadId, keep: true })).error, undefined);
        const before = dispatchCount;
        const [slow, hung] = await Promise.all([
          request("send", { threadId, text: "two slow files", files: [file("slow-a.txt"), file("slow-b.txt")] }, 50_000),
          request("send", { threadId, text: "one hung file", files: [file("hang-c.txt")] }, 50_000),
        ]);
        assert.equal(slow.error, undefined, slow.error);
        assert.deepEqual(lastCommand.attachments.map(({ id }) => id), ["slow-a", "slow-b"]);
        assert.match(hung.error, /could not upload/i);
        assert.equal(dispatchCount, before + 1);
        assert.deepEqual(deleted, ["hang-c"]);
        await request("close", { threadId });
      } finally {
        rmSync(directory, { recursive: true, force: true });
      }
    },
  };
}
