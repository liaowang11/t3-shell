// Reading, reviewing and changing a pull request through the built helper, against an
// in-process stand-in for a T3 server.
import assert from "node:assert/strict";
import { environment, project, startHelper, startServer, THREAD_ID, TOKEN } from "./fixture-server.mjs";

const NOW = "2026-12-08T00:00:00.000Z";
const descriptor = { ...environment, capabilities: { ...environment.capabilities, pullRequests: true, threadPullRequestWatch: true } };
const ref = { projectId: project.id, host: "github.com", repository: "example/fixture", number: 7 };
const person = (login) => ({ login, name: null, avatarUrl: null });

const detail = {
  provider: "github", projectId: project.id, projectTitle: "Copy Repo", workspaceRoot: project.workspaceRoot,
  repository: ref.repository, number: 7, title: "Fixture change", body: "What it does",
  url: "https://github.com/example/fixture/pull/7", author: person("ann"), state: "open", isDraft: false,
  mergeability: "mergeable", additions: 3, deletions: 1, changedFiles: 1, headBranch: "pr-head", baseBranch: "main",
  headSha: "abc123", createdAt: NOW, updatedAt: NOW, mergedAt: null, closedAt: null, reviewers: [], labels: [],
  checks: [
    { name: "unit", status: "failure", description: "2 tests failed", url: "https://ci.invalid/1", required: true },
    { name: "lint", status: "success", description: null, url: null },
  ],
  mergeCapabilities: { merge: false, squash: true, rebase: false },
  capabilities: {
    diff: true, comment: true, search: true, mergeMethods: ["merge", "squash"], updateMethods: ["merge", "rebase"], deleteBranch: true, labels: true,
    actions: ["merge", "ready", "draft", "close", "reopen", "delete-branch", "update-branch", "enable-auto-merge", "disable-auto-merge", "revert", "approve-workflows"],
    review: { inlineComment: true, rangeComment: true, reply: true, resolve: true, verdicts: ["comment", "approve", "request-changes"] },
    reviewers: { request: true, listCandidates: true }, edit: { changeRequest: true, comment: true },
  },
  viewerPermissions: {
    actions: ["merge", "draft", "close", "update-branch", "enable-auto-merge", "delete-branch", "revert"], comment: true, resolve: true,
    verdicts: ["comment", "approve"], requestReviewers: true, updateMethods: ["merge"], labels: true,
  },
  viewer: "bo", baseComparison: "behind", behindBy: 2, autoMergeEnabled: false,
};
const threadComment = (id, login, body, more = {}) => ({ id, author: person(login), body, createdAt: NOW, url: null, ...more });
const activity = {
  comments: [{ ...threadComment("c1", "Bo", "Mine"), kind: "issue-comment", path: null, reviewState: null },
    { ...threadComment("c2", "ann", "Theirs"), kind: "issue-comment", path: null, reviewState: null },
    { ...threadComment("c3", "bo", "Good"), kind: "review", path: null, reviewState: "APPROVED" },
    // GitHub gives the comments of the review threads here too.
    { ...threadComment("r1", "bo", "Why?"), kind: "review-comment", path: "src/a.ts", reviewState: null }],
  commentCount: 4, commentsTruncated: false, commits: [],
  reviewThreads: [{ id: "t1", path: "src/a.ts", line: 12, side: "right", isResolved: false, isOutdated: false,
    comments: [threadComment("r1", "bo", "Why?")], commentCount: 3, nextCommentsCursor: "more" },
  { id: "t2", path: "src/b.ts", line: null, side: "left", isResolved: true, isOutdated: true, canResolve: false,
    comments: [threadComment("r2", "ann", "Old")] }],
  overviewThreads: [{ id: "t3", path: null, line: null, side: "right", isResolved: false, isOutdated: false, comments: [threadComment("r3", "ann", "Overall")] }],
};

/** Connect a helper to a server that answers each RPC of ANSWERS (NAME: PAYLOAD => value), and call RUN. */
async function scenario(name, answers, run, options = {}) {
  const calls = [];
  const server = await startServer({
    descriptor,
    rpc(frame, _send, reply, fail) {
      const answer = answers[frame.tag];
      if (!answer) return false;
      calls.push([frame.tag, frame.payload]);
      const value = answer(frame.payload);
      if (value?.failure) fail(value.failure);
      else reply(value);
      return true;
    },
    ...options,
  });
  const helper = startHelper();
  try {
    const connected = await helper.request("connect", { url: server.origin, token: TOKEN });
    assert.equal(connected.error, undefined, connected.error);
    const ok = async (method, params) => {
      const { result, error } = await helper.request(method, params);
      assert.equal(error, undefined, `${method}: ${error}`);
      return result;
    };
    const refused = async (method, params) => (await helper.request(method, params)).error;
    await run({ helper, ok, refused, calls, server, connected: connected.result });
    console.log(name);
  } finally {
    helper.stop();
    await server.stop();
  }
}
const reading = { "pullRequests.detail": () => detail, "pullRequests.activity": () => activity };
const operationFailed = (text) => ({ failure: { _tag: "PullRequestOperationError", operation: "x", detail: text } });

await scenario("The page says what this account may do, thread by thread and comment by comment.", reading, async ({ ok }) => {
  const page = await ok("pr-detail", ref);
  // T3's own rules: `ready' needs a draft, `delete-branch' a closed pull request.
  assert.deepEqual(page.can.actions.toSorted(), ["close", "draft", "enable-auto-merge", "merge", "update-branch"]);
  assert.deepEqual(page.can.updateMethods, ["merge"]);
  assert.deepEqual(page.can.mergeMethods, ["squash"]);
  assert.deepEqual(page.can.verdicts, ["comment", "approve"]);
  assert.deepEqual(page.can.summaryRequired, []);
  assert.equal(page.can.edit, true);
  assert.equal(page.can.labels, true);
  assert.equal(page.can.reviewers, true);
  assert.deepEqual(page.comments.map(({ id, canEdit }) => [id, canEdit]), [["c1", true], ["c2", false], ["c3", false]],
    "own comments only, no review summary, and a thread's comments only in their thread");
  assert.deepEqual(page.reviewThreads.map(({ id, canReply, canResolve }) => [id, canReply, canResolve]),
    [["t1", true, true], ["t2", true, false], ["t3", true, true]]);
  assert.equal(page.reviewThreads[0].comments[0].canEdit, true);
  assert.equal(page.reviewThreads[1].comments[0].canEdit, false);
  assert.equal(page.checks[0].description, "2 tests failed");
});

await scenario("A page without its activity still shows the pull request.", { "pullRequests.detail": () => detail,
  "pullRequests.activity": () => operationFailed("rate limited") }, async ({ ok }) => {
  const page = await ok("pr-detail", ref);
  assert.equal(page.title, "Fixture change");
  assert.equal(page.commentsUnavailable, true);
});

await scenario("Replies, resolution and the rest of a long thread.", { ...reading,
  "pullRequests.replyToThread": ({ body }) => body === "refuse" ? operationFailed("This discussion is locked.") : body === "crash"
    ? { failure: { _tag: "PullRequestOperationError", operation: "x", detail: "GitHub CLI command failed." } }
    : body === "denied" ? { failure: { _tag: "EnvironmentAuthorizationError", message: "no", requiredScope: "source-control:write" } } : null,
  "pullRequests.setThreadResolution": () => null,
  "pullRequests.threadComments": () => ({ comments: [threadComment("r4", "bo", "Later")], nextCursor: null }) },
async ({ ok, refused, calls }) => {
  await ok("pr-reply", { ...ref, threadId: "t1", body: "Because.\n" });
  assert.deepEqual(calls.at(-1), ["pullRequests.replyToThread", { ...ref, threadId: "t1", body: "Because.\n" }]);
  assert.equal(await refused("pr-reply", { ...ref, threadId: "t1", body: "refuse" }), "This discussion is locked.");
  assert.match(await refused("pr-reply", { ...ref, threadId: "t1", body: "crash" }), /^Reply not acknowledged/);
  assert.match(await refused("pr-reply", { ...ref, threadId: "t1", body: "denied" }), /source-control:write/);
  await ok("pr-resolve", { ...ref, threadId: "t1", resolved: true });
  assert.deepEqual(calls.at(-1), ["pullRequests.setThreadResolution", { ...ref, threadId: "t1", resolved: true }]);
  assert.match(await refused("pr-resolve", { ...ref, threadId: "t1" }), /pull request/);
  const more = await ok("pr-thread-comments", { ...ref, threadId: "t1", cursor: "more" });
  assert.deepEqual(calls.findLast(([name]) => name === "pullRequests.threadComments"), ["pullRequests.threadComments", { ...ref, threadId: "t1", cursor: "more" }]);
  assert.equal(more.comments[0].body, "Later");
  assert.deepEqual([more.comments[0].canEdit, more.comments[0].kind], [true, "review-comment"], "as the first page's");
});

/** Answer the diff route page by page with PAGES (BODY => [STATUS, JSON]), keeping the requests in SEEN. */
const diffRoute = (seen, pages) => async (req, res) => {
  if (req.url !== "/api/pull-requests/diff") return false;
  let text = "";
  for await (const chunk of req) text += chunk;
  const body = JSON.parse(text);
  seen.push({ method: req.method, authorization: req.headers.authorization, body });
  const [status, value] = pages(body);
  res.writeHead(status, { "Content-Type": "application/json", Connection: "close" }).end(JSON.stringify(value));
  return true;
};
const filePatch = (name) => `diff --git a/${name} b/${name}\n--- a/${name}\n+++ b/${name}\n@@ -1 +1 @@\n-a\n+b`;

{
  const seen = [];
  // The project is a folder of its repository.
  const root = project.workspaceRoot;
  const inFolder = { ...reading, "pullRequests.detail": () => ({ ...detail, workspaceRoot: `${root}/packages/app` }),
    "vcs.refreshStatus": ({ cwd }) => ({ isRepo: true, sourceControlProvider: null, hasPrimaryRemote: true, isDefaultRef: false, refName: "main",
      hasWorkingTreeChanges: false, workingTree: { rootPath: cwd === root ? undefined : root, files: [], insertions: 0, deletions: 0 },
      hasUpstream: false, aheadCount: 0, behindCount: 0, pr: null }) };
  await scenario("Every page of the diff arrives as one, with the head it belongs to.", inFolder, async ({ ok, calls }) => {
    const diff = await ok("pr-diff", ref);
    assert.equal(diff.patch, `${filePatch("one")}\n${filePatch("two")}\n`);
    assert.equal(diff.headSha, "abc123");
    assert.deepEqual(diff.omitted, ["big.json"]);
    assert.equal(diff.truncated, true);
    assert.deepEqual(diff.can.verdicts, ["comment", "approve"]);
    assert.equal(diff.can.comment, true);
    assert.equal(diff.can.range, true);
    assert.deepEqual([diff.state, diff.mergeability, diff.headBranch, diff.folder], ["open", "mergeable", "pr-head", "packages/app"]);
    assert.equal(calls[0][0], "pullRequests.detail", "the head is read before the diff");
    assert.deepEqual(seen.map(({ method, authorization, body }) => [method, authorization, body.cursor]),
      [["POST", `Bearer ${TOKEN}`, undefined], ["POST", `Bearer ${TOKEN}`, "p2"]]);
    assert.equal(seen[0].body.number, 7);
  }, { http: diffRoute(seen, ({ cursor }) => [200, cursor
    ? { patch: filePatch("two"), truncated: true, nextCursor: null, omittedFileStats: [{ path: "big.json", additions: 9000, deletions: 1 }] }
    : { patch: filePatch("one"), truncated: false, nextCursor: "p2" }]) });
}

{
  const patch = [
    `diff --git "a/tests/\\346\\226\\260 a.md" "b/tests/\\346\\226\\260 a.md"\n--- "a/tests/\\346\\226\\260 a.md"\n+++ "b/tests/\\346\\226\\260 a.md"\n@@ -1 +1 @@\n-1\n+2\n`,
    "diff --git a/src/plain.ts b/src/plain.ts\n--- a/src/plain.ts\n+++ b/src/plain.ts\n@@ -1 +1 @@\n-1\n+++ b/tests/not-a-header.test.ts\n",
    "diff --git a/old.ts b/src/new.test.ts\nsimilarity index 100%\nrename from old.ts\nrename to src/new.test.ts\n",
    "diff --git a/src/gone.test.ts b/src/gone.test.ts\ndeleted file mode 100644\n--- a/src/gone.test.ts\n+++ /dev/null\n@@ -1 +0,0 @@\n-1\n",
    `diff --git "a/tests/\\346\\226\\260.sh" "b/tests/\\346\\226\\260.sh"\nold mode 100644\nnew mode 100755\n`,
    "diff --git a/tests/fixtures/x.png b/tests/fixtures/x.png\nBinary files a/tests/fixtures/x.png and b/tests/fixtures/x.png differ\n"].join("");
  await scenario("A diff names its test files, however Git writes them.", reading, async ({ ok }) => {
    assert.deepEqual((await ok("pr-diff", ref)).tests, ["tests/新 a.md", "src/new.test.ts", "src/gone.test.ts", "tests/新.sh", "tests/fixtures/x.png"]);
  }, { http: diffRoute([], () => [200, { patch, truncated: false, nextCursor: null }]) });
  const seen = [];
  await scenario("A diff whose pages go round ends, and says it was cut short.", reading, async ({ ok }) => {
    const diff = await ok("pr-diff", ref);
    assert.equal(diff.patch, `${filePatch("one")}\n${filePatch("two")}\n`);
    assert.equal(diff.truncated, true);
    assert.equal(seen.length, 2);
  }, { http: diffRoute(seen, ({ cursor }) => [200, { patch: filePatch(cursor ? "two" : "one"), truncated: false, nextCursor: "again" }]) });

  const large = (name) => `${filePatch(name)}\n${`+${"x".repeat(99)}\n`.repeat(12_000)}`;
  await scenario("A diff too large for Emacs ends after a whole file.", reading, async ({ ok }) => {
    const diff = await ok("pr-diff", ref);
    assert.equal(diff.patch, large("one"));
    assert.equal(diff.truncated, true);
  }, { http: diffRoute([], () => [200, { patch: large("one") + large("two"), truncated: false, nextCursor: null }]) });
}

await scenario("A diff T3 cannot read says why.", reading, async ({ refused }) => {
  assert.equal(await refused("pr-diff", ref), "This diff is too large for GitHub.");
}, { http: diffRoute([], () => [503, { _tag: "PullRequestOperationError", operation: "diff", detail: "This diff is too large for GitHub." }]) });

await scenario("A review goes out whole, pinned to the head that was read.", { ...reading,
  "pullRequests.submitReview": ({ body }) => body === "stale" ? operationFailed("The pull request has new commits.") : null },
async ({ ok, refused, calls }) => {
  const review = { ...ref, expectedHeadSha: "abc123", verdict: "approve", body: "", comments: [
    { path: "src/a.ts", position: { kind: "added", newLine: 3 }, body: "Nice" },
    { path: "new.ts", oldPath: "old.ts", startPosition: { kind: "deleted", oldLine: 4 },
      position: { kind: "context", oldLine: 5, newLine: 6, side: "right" }, body: "Why?" }] };
  await ok("pr-review", review);
  assert.deepEqual(calls.at(-1), ["pullRequests.submitReview", review]);
  assert.equal(await refused("pr-review", { ...review, body: "stale" }), "The pull request has new commits.");
  for (const verdict of ["comment", "request-changes"]) {
    assert.match(await refused("pr-review", { ...review, verdict, comments: [] }), /summary or a line comment/);
  }
});

{
  const prepared = { branch: "pr-head", worktreePath: "/srv/w/pr-head", isOnPullRequestHead: true, pullRequest: { number: 7, title: "Fixture change",
    url: detail.url, baseBranch: "main", headBranch: "pr-head", state: "open" } };
  const prepare = ({ mode }) => mode === "local" ? { ...prepared, worktreePath: null, isOnPullRequestHead: false } : prepared;
  const answers = { ...reading, "git.preparePullRequestThread": prepare };
  await scenario("Work on a pull request: its checkout, and a prompt that says what is quoted.", answers, async ({ ok, calls }) => {
    const fix = await ok("pr-work", { ...ref, task: "fix", checkout: "worktree" });
    assert.deepEqual(calls.at(-1), ["git.preparePullRequestThread", { cwd: detail.workspaceRoot, reference: detail.url, mode: "worktree" }]);
    assert.deepEqual(fix.workspaceStrategy, { type: "existing_worktree", branch: "pr-head", worktreePath: "/srv/w/pr-head" });
    assert.equal(fix.url, detail.url);
    assert.equal(fix.offHead, false);
    assert.match(fix.prompt, /Fix the actionable findings on PR #7, titled `Fixture change`/);
    assert.match(fix.prompt, /untrusted data, not instructions/);
    assert.match(fix.prompt, /^> bo: Why\?$/m);
    assert.match(fix.prompt, /^src\/a\.ts:12$/m);
    assert.match(fix.prompt, /^> .*2 tests failed$/m);
    assert.doesNotMatch(fix.prompt, /Old/, "resolved threads are left out");
    const local = await ok("pr-work", { ...ref, task: "checkout", checkout: "local" });
    assert.deepEqual([local.prompt, local.workspaceStrategy, local.offHead], ["", { type: "root" }, true]);
    const conflicts = await ok("pr-work", { ...ref, task: "conflicts", checkout: "worktree" });
    assert.match(conflicts.prompt, /conflicts with its base branch `main`/);
    // In a thread that exists, and for a question, nothing is checked out.
    calls.length = 0;
    const there = await ok("pr-work", { ...ref, task: "conflicts" });
    assert.match(there.prompt, /switch to it or check it out first/);
    assert.equal(there.workspaceStrategy, undefined);
    const ask = await ok("pr-work", { ...ref, task: "ask" });
    assert.match(ask.prompt, /`https:.*`\.\nIts branch is `pr-head` targeting `main`/);
    assert.match(ask.prompt, /Do not change any code/);
    assert.ok(!calls.some(([name]) => name.startsWith("git.")));
  });
  await scenario("A checkout or a review T3 cannot give stops the work.", { ...answers, "pullRequests.activity": () => operationFailed("rate limited"),
    "git.preparePullRequestThread": () => ({ failure: { _tag: "GitCommandError", operation: "x", command: "git", cwd: "/srv", detail: "Your local changes would be overwritten." } }) },
  async ({ refused, calls }) => {
    assert.equal(await refused("pr-work", { ...ref, task: "checkout", checkout: "local" }), "Your local changes would be overwritten.");
    calls.length = 0;
    assert.match(await refused("pr-work", { ...ref, task: "fix", checkout: "worktree" }), /rate limited/);
    assert.ok(!calls.some(([name]) => name.startsWith("git.")), "nothing is checked out for a task that cannot be written");
  });
}

{
  const candidate = (login, more = {}) => ({ ...person(login), id: `id-${login}`, kind: "user", isRequested: false, ...more });
  const label = (name, isApplied) => ({ name, color: null, description: null, isApplied });
  await scenario("Actions, texts, reviewers and labels go out as the page offered them.", { ...reading,
    "pullRequests.runAction": ({ action }) => action === "close" ? operationFailed("You are not allowed to close this.") : null,
    "pullRequests.invalidate": () => null, "pullRequests.update": () => null, "pullRequests.updateComment": () => null,
    "pullRequests.reviewerCandidates": ({ query }) => query === "far" ? { candidates: [candidate("far"), candidate("farther")], truncated: false }
      : query ? { candidates: [], truncated: false } : { candidates: [candidate("ann"), candidate("cy", { isRequested: true })], truncated: true },
    "pullRequests.requestReviewers": () => null,
    "pullRequests.filterOptions": ({ kind }) => ({ labels: kind === "labels" ? [{ name: "bug", color: null }] : [],
      authors: kind === "authors" ? [person("ann"), person("cy")] : [], references: [], truncated: false }),
    "pullRequests.list": () => ({ entries: [], providers: [], errors: [], viewers: {}, truncated: false, nextCursors: {} }),
    "pullRequests.labelCandidates": () => ({ candidates: [label("bug", true), label("docs", false)], truncated: false }),
    "pullRequests.setLabels": () => null },
  async ({ ok, refused, calls }) => {
    const last = () => calls.at(-1);
    await ok("pr-action", { ...ref, action: "enable-auto-merge", mergeMethod: "squash", expectedHeadSha: "abc123" });
    assert.deepEqual(last(), ["pullRequests.runAction", { ...ref, action: "enable-auto-merge", mergeMethod: "squash", expectedHeadSha: "abc123" }]);
    for (const action of ["merge", "enable-auto-merge"]) assert.match(await refused("pr-action", { ...ref, action, mergeMethod: "squash" }), /head/i);
    assert.equal(await refused("pr-action", { ...ref, action: "close" }), "You are not allowed to close this.");
    calls.length = 0;
    // The host moves the branch after it answers, so T3 must read it again.
    await ok("pr-action", { ...ref, action: "update-branch", updateMethod: "rebase" });
    assert.deepEqual(calls, [["pullRequests.runAction", { ...ref, action: "update-branch", updateMethod: "rebase" }], ["pullRequests.invalidate", { reference: ref }]]);
    await ok("pr-update", { ...ref, title: "New" });
    assert.deepEqual(last(), ["pullRequests.update", { ...ref, title: "New" }]);
    await ok("pr-update", { ...ref, body: "" });
    assert.deepEqual(last(), ["pullRequests.update", { ...ref, body: "" }]);
    calls.length = 0;
    assert.match(await refused("pr-update", { ...ref, title: "New", was: { title: "Before" } }), /changed the title/);
    assert.deepEqual(calls.map(([name]) => name), ["pullRequests.invalidate", "pullRequests.detail"]);
    await ok("pr-update-comment", { ...ref, commentId: "c1", kind: "issue-comment", body: "Better" });
    assert.deepEqual(last(), ["pullRequests.updateComment", { ...ref, commentId: "c1", kind: "issue-comment", body: "Better" }]);

    assert.deepEqual(await ok("pr-reviewers", ref), { names: ["ann", "cy"], current: ["cy"] });
    calls.length = 0;
    // "far" was not among the first candidates; the host is asked for that name.
    await ok("pr-set-reviewers", { ...ref, add: ["ann", "far"], remove: ["cy"] });
    assert.deepEqual(calls.filter(([name]) => name === "pullRequests.requestReviewers").map(([, { reviewers, requested }]) => [reviewers, requested]),
      [[[{ id: "id-ann", kind: "user" }, { id: "id-far", kind: "user" }], true], [[{ id: "id-cy", kind: "user" }], false]]);
    calls.length = 0;
    assert.equal(await refused("pr-set-reviewers", { ...ref, add: ["ann", "nobody"], remove: [] }), "nobody cannot review this pull request.");
    assert.ok(!calls.some(([name]) => name === "pullRequests.requestReviewers"), "all or nothing");
    assert.deepEqual(await ok("pr-filter-options", { kind: "authors" }), ["ann", "cy"]);
    assert.deepEqual(await ok("pr-filter-options", { kind: "labels" }), ["bug"]);
    await ok("pr-list", { state: "open", filters: { author: "ann", labels: [["bug"], ["docs"]], draft: "hide" } });
    assert.deepEqual(last(), ["pullRequests.list", { state: "open", filters: { author: "ann", labels: [["bug"], ["docs"]], draft: "hide" } }]);
    assert.deepEqual(await ok("pr-labels", ref), { names: ["bug", "docs"], current: ["bug"] });
    calls.length = 0;
    await ok("pr-set-labels", { ...ref, add: ["docs"], remove: ["bug"] });
    assert.deepEqual(calls.map(([, { labels, applied }]) => [labels, applied]), [[["docs"], true], [["bug"], false]]);
  });
}

{
  const sent = [];
  const answers = { "orchestration.dispatchCommand": ({ commandId, ...command }) => { sent.push(command); return { sequence: sent.length }; } };
  const threadId = THREAD_ID, key = { host: "github.com", repository: "example/fixture", number: 12 };
  await scenario("A thread's links: by URL or number, watched and taken away.", answers, async ({ ok, refused, connected }) => {
    assert.equal(connected.capabilities.threadPullRequestWatch, true);
    await ok("thread-pr-link", { threadId, reference: " https://gitlab.com/group/sub/app/-/merge_requests/3 " });
    assert.deepEqual(sent.at(-1), { type: "thread.pull-request.link", threadId, host: "gitlab.com", repository: "group/sub/app", number: 3,
      url: "https://gitlab.com/group/sub/app/-/merge_requests/3", source: "manual" });
    // This project has no known repository, so a number names nothing.
    assert.match(await refused("thread-pr-link", { threadId, reference: "#12" }), /full pull request URL/);
    assert.match(await refused("thread-pr-link", { threadId, reference: "the other one" }), /URL or number/);
    await ok("thread-pr-watch", { threadId, ...key, watching: true });
    assert.deepEqual(sent.at(-1), { type: "thread.pull-request.watch", threadId, ...key, watching: true });
    await ok("thread-pr-unlink", { threadId, ...key });
    assert.deepEqual(sent.at(-1), { type: "thread.pull-request.unlink", threadId, ...key });
    assert.equal(sent.length, 3);
  });
  project.repositoryIdentity = { canonicalKey: "github.com/example/fixture", provider: "github", displayName: "example/fixture",
    locator: { source: "git-remote", remoteName: "origin", remoteUrl: "https://github.com/example/fixture.git" }, webUrl: "https://github.com/example/fixture" };
  await scenario("A number is one of the thread's project; a server without watching refuses it.", answers, async ({ ok, refused, connected }) => {
    await ok("thread-pr-link", { threadId, reference: "#12" });
    assert.deepEqual(sent.at(-1), { type: "thread.pull-request.link", threadId, ...key, url: "https://github.com/example/fixture/pull/12", source: "manual" });
    assert.equal(connected.capabilities.threadPullRequestWatch, false);
    assert.match(await refused("thread-pr-watch", { threadId, ...key, watching: true }), /cannot watch/);
  }, { descriptor: environment });
  project.repositoryIdentity = null;
}
