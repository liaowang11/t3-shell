// Reading, reviewing and changing a pull request through the built helper, against an
// in-process stand-in for a T3 server.
import assert from "node:assert/strict";
import { environment, project, startHelper, startServer, TOKEN } from "./fixture-server.mjs";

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
    { ...threadComment("c3", "bo", "Good"), kind: "review", path: null, reviewState: "APPROVED" }],
  commentCount: 3, commentsTruncated: false, commits: [],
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
  assert.equal(page.can.edit, true);
  assert.equal(page.can.labels, true);
  assert.equal(page.can.reviewers, true);
  assert.deepEqual(page.comments.map(({ canEdit }) => canEdit), [true, false, false], "own comments only, and no review summary");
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
  assert.deepEqual(calls.at(-1), ["pullRequests.threadComments", { ...ref, threadId: "t1", cursor: "more" }]);
  assert.equal(more.comments[0].body, "Later");
});
