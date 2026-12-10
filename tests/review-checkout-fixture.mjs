// The real helper connects to the existing loopback RPC peer. None of these
// operations may ask for a mutation or consult the Emacs machine's filesystem.
import assert from "node:assert/strict";

export function reviewCheckoutFixture(template) {
  const threadId = "review-worktree", checkout = "/remote/worktrees/feature";
  const projection = { ...template, thread: { ...template.thread, id: threadId, worktreePath: checkout } };
  let state, reads;
  return {
    respond(frame, emit, reply) {
      if (frame.tag === "orchestration.subscribeThread" && frame.payload.threadId === threadId) {
        emit({ _tag: "Chunk", requestId: frame.id, values: [
          { kind: "snapshot", snapshotSequence: 3, projection }, { kind: "synchronized" }] });
        return true;
      }
      if (!state) return false;
      reads.push(frame.tag);
      switch (frame.tag) {
        case "orchestration.getWorktreeThreadIds":
          assert.equal(frame.payload.worktreePath, checkout);
          reply({ threadIds: state === "shared" ? [threadId, "side-chat"] : [threadId] });
          break;
        case "orchestration.getArchivedShellSnapshot":
          reply({ snapshotSequence: 1, schemaVersion: 1, projects: [], threads: [] });
          break;
        case "vcs.refreshStatus":
          assert.deepEqual(frame.payload, { cwd: checkout, localOnly: true });
          reply({ isRepo: true, isDefaultRef: false, hasPrimaryRemote: false, refName: "feature",
            hasWorkingTreeChanges: state === "dirty", workingTree: { rootPath: state === "unknown" ? "/wrong/root" : checkout,
              insertions: 0, deletions: 0, files: [] }, hasUpstream: false, aheadCount: 0, behindCount: 0, pr: null });
          break;
        case "review.getDiffPreview":
          assert.deepEqual(frame.payload, { cwd: checkout, sourceKind: "working-tree" });
          reply({ cwd: checkout, generatedAt: "2026-12-08T00:00:00.000Z", sources: [{ id: "work", title: "Uncommitted",
            kind: "working-tree", baseRef: "HEAD", headRef: null, diff: "X".repeat(512 * 1024 - 1) + "🙂" + "Y".repeat(50), diffHash: "test", truncated: false }] });
          break;
        default: throw new Error("Unexpected RPC in read-only review: " + frame.tag);
      }
      return true;
    },
    async verify(request) {
      assert.equal((await request("open", { threadId, keep: true })).error, undefined);
      const call = (method, path = checkout) => request(method, { threadId, checkout: path });
      reads = [];
      state = "dirty";
      try {
        assert.match((await call("review-checkout-diff", "/wrong/host/checkout")).error, /checkout changed/i);
        assert.deepEqual(reads, []);
        const diff = await call("review-checkout-diff");
        assert.equal(diff.error, undefined, diff.error);
        assert.equal(diff.result.diff.length, 512 * 1024 - 1, "do not cut through a Unicode character");
        assert.equal(diff.result.partial, true);
        for (state of ["shared", "dirty", "unknown", "clean"]) {
          reads = [];
          const checked = await call("review-worktree-cleanup");
          assert.equal(checked.error, undefined, checked.error);
          assert.equal(checked.result.status, state);
          assert.equal(reads.includes("vcs.refreshStatus"), state !== "shared");
        }
      } finally {
        state = null;
        await request("close", { threadId });
      }
    },
  };
}
