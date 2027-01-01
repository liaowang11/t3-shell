// The pull request pages of fake-github.mjs: lists, the page, its talk, reviews and changes.
// Each answer is one object with every field any of T3's queries selects; the rest is ignored.
// A pull request of FIXTURE.json may add to { number, title, url, baseRefName, headRefName, headRefOid }:
//   body, state, isDraft, author, mergeable, behindBy, autoMerge, labels: [name...], reviewers: [login...],
//   checks: [{ name, conclusion, description?, url?, required? }], diff: "patch text",
//   comments: [{ id, author, body }], reviews: [{ id, author, body, state }], refuseReview: "message",
//   threads: [{ id, path, line, diffSide, isResolved, isOutdated, comments: [{ id, author, body }] }]
const actor = (login) => ({ __typename: "User", id: `U_${login}`, login, avatarUrl: "http://127.0.0.1:9/avatar.png", name: null });
const at = (i) => `2026-11-20T10:${String(i).padStart(2, "0")}:00Z`;
const page = (nodes, more = {}) => ({ totalCount: nodes.length, pageInfo: { hasNextPage: false, endCursor: null }, nodes, ...more });
const PEOPLE = ["fixture-bot", "contributor", "maintainer"];

function comment(pr, value, i) {
  return { id: value.id, author: actor(value.author), body: value.body, createdAt: at(i), lastEditedAt: null, submittedAt: at(i),
    url: `${pr.url}#${value.id}`, isMinimized: false, reactionGroups: [], pullRequest: { id: `PR_${pr.number}` },
    pullRequestReview: null, state: value.state };
}

function node(pr, repo, login, permission) {
  const checks = (pr.checks ?? []).map((check, i) => ({ __typename: "CheckRun", id: `CR_${pr.number}_${i}`, name: check.name, status: "COMPLETED", conclusion: check.conclusion,
    startedAt: at(0), completedAt: at(1), detailsUrl: check.url ?? null, checkSuite: { workflowRun: null }, isRequired: check.required ?? false, pendingDeploymentRequest: null }));
  const statuses = checks.length ? { state: checks.some((c) => c.conclusion === "FAILURE") ? "FAILURE" : "SUCCESS", contexts: page(checks) } : null;
  const threads = (pr.threads ?? []).map((thread) => ({ id: thread.id, isResolved: thread.isResolved ?? false, isOutdated: thread.isOutdated ?? false,
    path: thread.path, line: thread.line ?? null, diffSide: thread.diffSide ?? "RIGHT", pullRequest: { id: `PR_${pr.number}` },
    comments: page(thread.comments.map((value, i) => comment(pr, value, i))) }));
  const reviews = (pr.reviews ?? []).map((value, i) => comment(pr, value, i));
  const files = [...(pr.diff ?? "").matchAll(/^diff --git a\/(\S+)/gm)].map(([, path]) => ({ path, additions: 1, deletions: 0, changeType: "ADDED", viewerViewedState: "UNVIEWED" }));
  return {
    __typename: "PullRequest", files: page(files), id: `PR_${pr.number}`, number: pr.number, title: pr.title, url: pr.url, body: pr.body ?? "", state: pr.state ?? "OPEN",
    isDraft: pr.isDraft ?? false, mergeable: pr.mergeable ?? "MERGEABLE", reviewDecision: pr.reviewDecision ?? null,
    additions: pr.additions ?? 1, deletions: pr.deletions ?? 0, changedFiles: pr.changedFiles ?? 1,
    createdAt: at(0), updatedAt: at(pr.changes ?? 0), mergedAt: pr.state === "MERGED" ? at(30) : null, closedAt: null, mergeCommit: null, mergedBy: null,
    headRefName: pr.headRefName, baseRefName: pr.baseRefName, headRefOid: pr.headRefOid, isCrossRepository: pr.isCrossRepository ?? false,
    maintainerCanModify: true, headRepositoryOwner: { __typename: "User", login: (pr.headRepository?.nameWithOwner ?? repo).split("/")[0] },
    headRepository: { id: "R_head", nameWithOwner: pr.headRepository?.nameWithOwner ?? repo, viewerPermission: permission }, headRef: { id: "REF_head" },
    author: actor(pr.author ?? "contributor"), repository: { nameWithOwner: repo },
    autoMergeRequest: pr.autoMerge ? { mergeMethod: "SQUASH" } : null, viewerCanUpdate: true, viewerDidAuthor: pr.author === login,
    reviewRequests: page((pr.reviewers ?? []).map((name) => ({ requestedReviewer: actor(name) }))),
    labels: page((pr.labels ?? []).map((name) => ({ name, color: "ededed", description: null }))),
    mergeQueueRemovals: page([]), isInMergeQueue: false, mergeQueueEntry: null, isMergeQueueEnabled: false,
    mergeStateStatus: pr.behindBy ? "BEHIND" : pr.mergeable === "CONFLICTING" ? "DIRTY" : "BLOCKED", viewerCanUpdateBranch: true,
    statusCheckRollup: statuses, stack: null, stackEntry: null,
    baseRef: { compare: { behindBy: pr.behindBy ?? 0 }, rules: page([]), refUpdateRule: null },
    commits: page([{ commit: { id: "C_1", oid: pr.headRefOid, messageHeadline: pr.title, committedDate: at(0), parents: { totalCount: 1 },
      authors: { nodes: [] }, statusCheckRollup: statuses, checkSuites: page([]) } }]),
    comments: page((pr.comments ?? []).map((value, i) => comment(pr, value, i))), reviews: page(reviews), latestReviews: page(reviews),
    latestOpinionatedReviews: page(reviews), reviewThreads: page(threads), reviewDismissals: page([]), timelineItems: page([]), reactionGroups: [],
    viewerMergeBodyText: "",
  };
}

/** The search qualifiers a list was filtered with, as far as the scenarios use them. */
function matches(pr, query) {
  const values = (name) => [...query.matchAll(new RegExp(`(?:^|\\s)${name}:(?:"([^"]*)"|(\\S+))`, "g"))].map((m) => m[1] ?? m[2]);
  const state = (pr.state ?? "OPEN").toLowerCase(), is = [...values("is"), ...values("state")];
  if (["open", "closed", "merged"].some((name) => is.includes(name) && state !== name)) return false;
  if (values("author").some((login) => login !== (pr.author ?? "contributor"))) return false;
  return values("label").every((names) => names.split(",").some((name) => (pr.labels ?? []).includes(name.replaceAll('"', ""))));
}

const MUTATIONS = {
  AddReviewThreadReply: (find, { threadId, body }, login) => {
    const [, thread] = find((pr) => pr.threads?.find((t) => t.id === threadId));
    thread.comments.push({ id: `RC_${threadId}_${thread.comments.length}`, author: login, body });
    return { addPullRequestReviewThreadReply: { comment: { id: "RC_new" } } };
  },
  ResolveReviewThread: (find, { threadId }) => {
    find((pr) => pr.threads?.find((t) => t.id === threadId))[1].isResolved = true;
    return { resolveReviewThread: { thread: { isResolved: true } } };
  },
  UnresolveReviewThread: (find, { threadId }) => {
    find((pr) => pr.threads?.find((t) => t.id === threadId))[1].isResolved = false;
    return { unresolveReviewThread: { thread: { isResolved: false } } };
  },
  UpdateIssueComment: (find, { commentId, body }) => {
    find((pr) => pr.comments?.find((c) => c.id === commentId))[1].body = body;
    return { updateIssueComment: { issueComment: { id: commentId } } };
  },
  UpdateReviewComment: (find, { commentId, body }) => {
    find((pr) => pr.threads?.flatMap((t) => t.comments).find((c) => c.id === commentId))[1].body = body;
    return { updatePullRequestReviewComment: { pullRequestReviewComment: { id: commentId } } };
  },
  AddComment: (find, { subjectId, body }, login) => {
    const [pr] = find((candidate) => `PR_${candidate.number}` === subjectId);
    (pr.comments ??= []).push({ id: `IC_new_${pr.comments.length}`, author: login, body });
    return { addComment: { clientMutationId: null } };
  },
};
const ACTIONS = {
  EnablePullRequestAutoMerge: ["enablePullRequestAutoMerge", (pr) => { pr.autoMerge = true; }],
  DisablePullRequestAutoMerge: ["disablePullRequestAutoMerge", (pr) => { pr.autoMerge = false; }],
  UpdatePullRequestBranch: ["updatePullRequestBranch", (pr) => { pr.behindBy = 0; }],
  // T3 v0.1.18 edits the title and body this way; later versions PATCH the pull request.
  UpdatePullRequest: ["updatePullRequest", (pr, { title, body }) => Object.assign(pr, title != null && { title }, body != null && { body })],
  ClosePullRequest: ["closePullRequest", (pr) => { pr.state = "CLOSED"; }],
  ReopenPullRequest: ["reopenPullRequest", (pr) => { pr.state = "OPEN"; }],
  ConvertPullRequestToDraft: ["convertPullRequestToDraft", (pr) => { pr.isDraft = true; }],
  MarkPullRequestReadyForReview: ["markPullRequestReadyForReview", (pr) => { pr.isDraft = false; }],
};

/** The `data` of the GraphQL OPERATION, or null for one that is not about pull requests. */
export function answerPulls(operation, variables, config, save) {
  const { login, pulls = {} } = config, permission = config.permission ?? "WRITE", viewer = { login, databaseId: 1 };
  const every = Object.entries(pulls).flatMap(([repo, list]) => list.map((pr) => ({ pr, repo })));
  const name = operation.replace(/(Legacy|Enterprise)$/, "");
  const find = (test) => {
    for (const { pr } of every) { const found = test(pr); if (found) return [pr, found]; }
    throw new Error(`fake-github: ${operation} names nothing that exists`);
  };
  if (MUTATIONS[name]) { const data = MUTATIONS[name](find, variables, login); touch(every, save, config); return data; }
  if (ACTIONS[name]) {
    const [field, change] = ACTIONS[name], id = variables.pullRequestId ?? variables.input?.pullRequestId;
    const { pr, repo } = every.find((entry) => `PR_${entry.pr.number}` === id);
    change(pr, variables); touch(every, save, config);
    return { [field]: { pullRequest: node(pr, repo, login, permission) } };
  }
  if (/^PullRequestSearch/.test(name)) {
    const found = page(every.filter(({ pr }) => matches(pr, variables.q)).map(({ pr, repo }) => node(pr, repo, login, permission)));
    return { search: found, moved: found };
  }
  const read = /^(PullRequest(Core|Overview|MergeState|Checks|CheckContexts|Preview|Activity|NodeId|Subject|Stats|ActionState|MergeMessage|BranchToDelete|FilesViewed|FileStats|WatchFingerprint|Conversation|BaseMergeRules|StackMembership)|ReviewThreads|ReviewThreadComments|ViewerPermissions|SubjectPermissions|ReviewerCandidates|LabelCandidates|RepositoryLabels|RepositoryAuthors)$/;
  if (name === "ReactorNames" || name === "PullRequestCommitStats" || name === "ActorAvatars" || name === "PullRequestMergeability") return { viewer, nodes: [] };
  if (name === "RoutingIdentityViewer") return { viewer };
  if (!read.test(name)) return null;
  const repo = `${variables.owner}/${variables.name}`.toLowerCase(), pr = pulls[repo]?.find((candidate) => candidate.number === variables.number);
  if (!pulls[repo]) return null;
  const people = page(PEOPLE.map(actor)), labels = page((config.labels ?? []).map((label) => ({ name: label, color: "ededed", description: null })));
  const full = pr && node(pr, repo, login, permission);
  const subject = full && [...full.reviewThreads.nodes.map((t) => ({ __typename: "PullRequestReviewThread", ...t, threadPullRequest: t.pullRequest })),
    ...full.comments.nodes.map((c) => ({ __typename: "IssueComment", ...c })),
    ...full.reviewThreads.nodes.flatMap((t) => t.comments.nodes).map((c) => ({ __typename: "PullRequestReviewComment", ...c, reviewCommentPullRequest: c.pullRequest }))]
    .find(({ id }) => id === (variables.subjectId ?? variables.threadId));
  return { viewer, node: subject ?? null, repository: { mergeCommitAllowed: true, squashMergeAllowed: true, rebaseMergeAllowed: false, autoMergeAllowed: true,
    viewerPermission: permission, visibility: "PUBLIC", isPrivate: false, defaultBranchRef: { name: "main", rules: page([]), refUpdateRule: null },
    assignableUsers: people, mentionableUsers: people, labels, ref: { rules: page([]), refUpdateRule: null }, pullRequest: full ?? null } };
}

// A changed pull request has a new `updatedAt', by which T3 sees that it changed.
function touch(every, save, config) {
  for (const { pr } of every) pr.changes = (pr.changes ?? 0) + 1;
  save(config);
}

/** Answer a REST request about a pull request as [STATUS, JSON or TEXT], or null. */
export function answerPullRest({ method, path, accept, body }, config, save) {
  const [, name, kind, number, rest = ""] = /^\/repos\/([^/]+\/[^/]+)\/(pulls|issues)\/(\d+)(\/.*)?$/.exec(path) ?? [];
  const pr = config.pulls?.[name?.toLowerCase()]?.find((candidate) => candidate.number === Number(number));
  if (!pr) return null;
  const changed = () => touch([{ pr }], save, config);
  const labels = () => (pr.labels ?? []).map((label) => ({ name: label, color: "ededed" }));
  if (kind === "pulls" && method === "GET" && rest === "" && /diff/.test(accept ?? "")) return [200, pr.diff ?? ""];
  if (kind === "pulls" && method === "POST" && rest === "/reviews") {
    if (pr.refuseReview) return [422, { message: pr.refuseReview, documentation_url: "https://docs.github.com/rest" }];
    const id = (pr.reviews?.length ?? 0) + 1;
    (pr.reviews ??= []).push({ id: `R_${id}`, author: config.login, body: body.body ?? "",
      state: { APPROVE: "APPROVED", REQUEST_CHANGES: "CHANGES_REQUESTED" }[body.event] ?? "COMMENTED" });
    (body.comments ?? []).forEach((value, i) => (pr.threads ??= []).push({ id: `T_${id}_${i}`, path: value.path, line: value.line,
      diffSide: value.side, comments: [{ id: `RC_${id}_${i}`, author: config.login, body: value.body }] }));
    changed();
    return [200, { id, state: "COMMENTED", html_url: `${pr.url}#review` }];
  }
  if (kind === "pulls" && method === "PATCH" && rest === "") {
    Object.assign(pr, body);
    changed();
    return [200, { number: pr.number }];
  }
  if (kind === "pulls" && rest === "/requested_reviewers") {
    const names = body.reviewers ?? [];
    pr.reviewers = method === "POST" ? [...new Set([...(pr.reviewers ?? []), ...names])] : (pr.reviewers ?? []).filter((login) => !names.includes(login));
    changed();
    return [200, { number: pr.number }];
  }
  if (kind === "issues" && rest.startsWith("/labels")) {
    if (method === "POST") pr.labels = [...new Set([...(pr.labels ?? []), ...body.labels])];
    else pr.labels = (pr.labels ?? []).filter((label) => label !== decodeURIComponent(rest.slice("/labels/".length)));
    changed();
    return [200, labels()];
  }
  return null;
}
