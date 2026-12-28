// Review stays read-only. Git writes go only to the loopback RPC peer, in
// the checkout and on the branch confirmed for this open thread.
import assert from "node:assert/strict";

export function reviewCheckoutFixture(template) {
  const threadId = "review-worktree", checkout = "/remote/worktrees/feature";
  const projection = { ...template, thread: { ...template.thread, id: threadId, worktreePath: checkout } };
  let state, reads;
  const branchReads = [];
  const writes = [];
  const file = { path: "a, b.txt", insertions: 3, deletions: 1 };
  const git = { isRepo: true, isDefaultRef: false, hasPrimaryRemote: true, refName: "feature",
    hasWorkingTreeChanges: true, workingTree: { rootPath: checkout, files: [file], insertions: 3, deletions: 1 },
    hasUpstream: true, aheadCount: 2, behindCount: 0, pr: null };
  return {
    respond(frame, emit, reply) {
      if (frame.tag === "orchestration.subscribeThread" && frame.payload.threadId === threadId) {
        emit({ _tag: "Chunk", requestId: frame.id, values: [
          { kind: "snapshot", snapshotSequence: 3, projection }, { kind: "synchronized" }] });
        return true;
      }
      // The thread's own streams, not requests about its checkout.
      if (!state || frame.tag === "orchestration.subscribePromptSuggestion" || frame.tag === "subscribeWorktreeSetup") return false;
      reads.push(frame.tag);
      switch (frame.tag) {
        case "orchestration.getWorktreeThreadIds":
          assert.equal(frame.payload.worktreePath, checkout);
          reply({ threadIds: state === "shared" ? [threadId, "side-chat"] : [threadId] });
          break;
        case "orchestration.getArchivedShellSnapshot":
          reply({ snapshotSequence: 1, schemaVersion: 1, projects: [], threads: [] });
          break;
        case "git.runStackedAction": {
          const { action, actionId, cwd } = frame.payload;
          assert.match(state, /^git/);
          writes.push(frame.payload);
          const base = { actionId, cwd, action };
          const result = { action, branch: { status: "skipped_not_requested" },
            commit: action.startsWith("commit") ? { status: "created", commitSha: "1234abcd" } : { status: "skipped_not_requested" },
            push: { status: action === "commit" ? "skipped_not_requested" : "pushed" },
            pr: { status: "skipped_not_requested" }, toast: { title: "Done", cta: { kind: "none" } } };
          const end = state === "git-failed" ? { ...base, kind: "action_failed", phase: "push", message: "private raw diagnostic" }
            : { ...base, kind: "action_finished", result };
          emit({ _tag: "Chunk", requestId: frame.id, values: [{ ...base, kind: "action_started", phases: ["push"] },
            ...(state === "git-interrupted" ? [] : [end])] });
          reply(null);
          break;
        }
        case "vcs.pull":
          assert.equal(state, "git");
          writes.push(frame.payload);
          reply({ status: "pulled", refName: "feature", upstreamRef: "origin/feature" });
          break;
        case "vcs.refreshStatus":
          if (state.startsWith("git")) {
            assert.deepEqual(frame.payload, { cwd: checkout });
            reply(git);
            break;
          }
          assert.deepEqual(frame.payload, { cwd: checkout, localOnly: true });
          reply({ isRepo: true, isDefaultRef: false, hasPrimaryRemote: false, refName: "feature",
            hasWorkingTreeChanges: state === "dirty", workingTree: { rootPath: state === "unknown" ? "/wrong/root" : state === "trailing" ? `${checkout}/` : state === "nested" ? "/remote/" : checkout,
              insertions: 0, deletions: 0, files: [] }, hasUpstream: false, aheadCount: 0, behindCount: 0, pr: null });
          break;
        case "review.getBranchCommits":
          branchReads.push(frame.payload);
          reply({ commits: [{ sha: "abc1234def", subject: "Fix it", committedAt: "2026-12-07T00:00:00.000Z" }], truncated: false });
          break;
        case "review.getDiffPreview":
          if (state === "chosen") {
            const { commitSha, baseRef } = frame.payload, kind = commitSha ? "commit" : frame.payload.sourceKind;
            branchReads.push(frame.payload);
            const patch = ["src/a.ts", "tests/b.test.ts"].map((f) => `diff --git a/${f} b/${f}\n--- a/${f}\n+++ b/${f}\n@@ -1 +1 @@\n-1\n+2\n`).join("");
            reply({ cwd: checkout, generatedAt: "2026-12-08T00:00:00.000Z", sources: [{ id: "x", title: "X", kind, baseRef: baseRef ?? "origin/main",
              headRef: "feature", diff: patch, diffHash: "test", truncated: false, ...(commitSha ? { commitSubject: "Fix it" } : {}) }] });
            break;
          }
          if (frame.payload.sourceKind === "branch-range") {
            assert.deepEqual(frame.payload, { cwd: checkout, sourceKind: "branch-range" });
            reply({ cwd: checkout, generatedAt: "2026-12-08T00:00:00.000Z", sources: [{ id: "range", title: "Branch",
              kind: "branch-range", baseRef: "origin/main", headRef: "feature", diff: "since main", diffHash: "test", truncated: false }] });
            break;
          }
          assert.deepEqual(frame.payload, { cwd: checkout, sourceKind: "working-tree" });
          reply({ cwd: checkout, generatedAt: "2026-12-08T00:00:00.000Z", sources: [{ id: "work", title: "Uncommitted",
            kind: "working-tree", baseRef: "HEAD", headRef: null, diff: "X".repeat(512 * 1024 - 1) + "🙂" + "Y".repeat(50), diffHash: "test", truncated: false }] });
          break;
        default: throw new Error("Unexpected RPC in read-only review: " + frame.tag);
      }
      return true;
    },
    async verify(request) {
      const call = (method, path = checkout) => request(method, { threadId, checkout: path });
      state = "git";
      reads = [];
      const [opened, early] = await Promise.all([request("open", { threadId, keep: true }), call("git-status")]);
      assert.equal(opened.error, undefined, opened.error);
      assert.equal(early.result?.refName, "feature", early.error);
      reads = [];
      state = "dirty";
      try {
        assert.match((await call("review-checkout-diff", "/wrong/host/checkout")).error, /checkout changed/i);
        assert.deepEqual(reads, []);
        const diff = await call("review-checkout-diff");
        assert.equal(diff.error, undefined, diff.error);
        assert.equal(diff.result.diff.length, 512 * 1024 - 1, "do not cut through a Unicode character");
        assert.equal(diff.result.partial, true);
        assert.equal(diff.result.base, undefined);
        const range = await request("review-checkout-diff", { threadId, checkout, base: true });
        assert.deepEqual(range.result, { diff: "since main", partial: false, base: "origin/main" }, range.error);
        state = "chosen";
        const read = async (params) => {
          const { result, error } = await request("review-checkout-diff", { threadId, checkout, ...params });
          assert.equal(error, undefined, error);
          return [branchReads.at(-1), result];
        };
        let [asked, shown] = await read({ base: true, baseRef: "dev", ignoreWhitespace: true });
        assert.deepEqual(asked, { cwd: checkout, sourceKind: "branch-range", baseRef: "dev", ignoreWhitespace: true });
        assert.equal(shown.base, "dev");
        assert.deepEqual(shown.tests, ["tests/b.test.ts"]);
        [asked] = await read({ ignoreWhitespace: true });
        assert.deepEqual(asked, { cwd: checkout, sourceKind: "working-tree", ignoreWhitespace: true });
        [asked, shown] = await read({ commit: "abc1234def" });
        assert.deepEqual(asked, { cwd: checkout, commitSha: "abc1234def" });
        assert.equal(shown.commit, "Fix it");
        const listed = await request("review-commits", { threadId, checkout, baseRef: "dev" });
        assert.deepEqual(branchReads.at(-1), { cwd: checkout, baseRef: "dev" });
        assert.equal(listed.result?.commits[0].subject, "Fix it", listed.error);
        assert.match((await request("review-commits", { threadId, checkout: "/elsewhere" })).error, /checkout changed/i);
        state = "nested";
        const nested = await call("review-checkout-diff");
        assert.equal(nested.result?.folder, "worktrees/feature", "the diff's paths start at the repository's root");
        state = "dirty";
        assert.deepEqual((await call("checkout-branch")).result, { refName: "feature", dirty: true });
        for (state of ["shared", "dirty", "unknown", "clean"]) {
          reads = [];
          const checked = await call("review-worktree-cleanup");
          assert.equal(checked.error, undefined, checked.error);
          assert.equal(checked.result.status, state);
          assert.equal(reads.includes("vcs.refreshStatus"), state !== "shared");
        }
        state = "trailing";
        assert.equal((await call("review-worktree-cleanup")).result?.status, "clean", "a trailing slash names the same root");
        state = "git";
        const operate = (info, action, extra = {}) => request("git-action", { threadId, checkout, action,
          revision: info.revision, expectedBranch: info.refName, ...extra });
        const first = await call("git-status");
        assert.equal(first.error, undefined, first.error);
        assert.equal(first.result.refName, "feature");
        assert.ok(first.result.actions.includes("push"));
        assert.match((await call("git-status", "/unrelated")).error, /checkout changed/i);
        git.refName = "replaced";
        assert.match((await operate(first.result, "push")).error, /changed/i);
        git.refName = "feature";
        const selection = { filePaths: [file.path], commitMessage: "Save selected file" };
        assert.match((await operate(first.result, "commit", { ...selection, filePaths: [] })).error, /select/i);
        assert.match((await operate(first.result, "commit", { ...selection, filePaths: ["other"] })).error, /select/i);
        assert.match((await operate(first.result, "push", selection)).error, /commit/i);
        assert.equal(writes.length, 0);
        const pushed = await operate(first.result, "push");
        assert.equal(pushed.error, undefined, pushed.error);
        assert.equal(pushed.result.push.status, "pushed");
        assert.equal(writes[0].action, "push");
        assert.equal(writes[0].cwd, checkout);
        assert.equal(writes[0].filePaths, undefined);
        assert.equal(writes[0].commitMessage, undefined);
        if (writes[0].expectedBranch !== undefined) assert.equal(writes[0].expectedBranch, "feature");
        assert.equal((await operate(first.result, "commit", selection)).result.commit.commitSha, "1234abcd");
        assert.deepEqual(writes[1].filePaths, [file.path]);
        assert.equal(writes[1].commitMessage, selection.commitMessage);
        state = "git-interrupted";
        assert.match((await operate(first.result, "push")).error, /confirm/i);
        state = "git-failed";
        const failed = await operate(first.result, "commit_push", selection);
        assert.match(failed.error, /push/i);
        assert.doesNotMatch(failed.error, /private raw diagnostic/);
        assert.equal(writes.length, 4, "never retry an uncertain Git write");
        state = "git";
        git.aheadCount = 0;
        git.behindCount = 2;
        git.hasWorkingTreeChanges = false;
        git.workingTree = { rootPath: checkout, files: [], insertions: 0, deletions: 0 };
        const behind = (await call("git-status")).result;
        assert.deepEqual(behind.actions, ["pull"]);
        assert.equal((await operate(behind, "pull")).result.status, "pulled");
        assert.deepEqual(writes[4], { cwd: checkout });
      } finally {
        state = null;
        await request("close", { threadId });
      }
    },
  };
}
