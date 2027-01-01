// A local stand-in for the GitHub API, served on a Unix socket for stock T3's GitHub client.
//   node fake-github.mjs --socket PATH --config FIXTURE.json --log REQUESTS.jsonl --token-file FILE
// Stock routes every GitHub REST and GraphQL request over the socket that `gh config get
// http_unix_socket` names (tests/stock/fake-gh), as plain HTTP with the original Host. This
// server answers only what the hosted-clone, pull-request and issue paths read:
//   GET  /user                       → { login }
//   GET  /repos/OWNER/NAME           → config.repos["OWNER/NAME"] (full_name, html_url, ssh_url, …)
//   POST /graphql PullRequestByNumber, PullRequestSummary, PullRequestsByHead (single or aliased)
//                                    → config.pulls
//   POST /graphql IssueViewer, IssueSearch, IssueCandidates, IssueDetail, IssueComments, IssueNodeId, IssueStatuses
//   POST /repos/OWNER/NAME/issues/N/comments, PATCH /repos/OWNER/NAME/issues/N
//                                    → config.issues (three comments a page); writes go to FIXTURE.json
//   POST /user/repos, /orgs/OWNER/repos → a new bare repository in config.newRepositories, a folder
//   the pages, lists, reviews and changes of pull requests → fake-github-pulls.mjs
// Anything else gets 404 with a GitHub-shaped error. Each request is logged as one JSON line
// (method, host, path, GraphQL operation and variables, whether the token matched); the token
// itself is never logged. A request without the expected token gets 401.
// FIXTURE.json: { "login": "...", "repos": { "o/n": {...} }, "pulls": { "o/n": [ {PullRequestNode}... ] },
//   "issues": { "o/n": [ { number, title, body, state, comments: [text...], labels: [name...], assignees: [login...], closedBy: [pull number...] }... ] } }
import { execFileSync } from "node:child_process";
import { appendFileSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { answerPullRest, answerPulls } from "./fake-github-pulls.mjs";

const args = Object.fromEntries(process.argv.slice(2).reduce((pairs, arg, i, all) =>
  arg.startsWith("--") ? [...pairs, [arg.slice(2), all[i + 1]]] : pairs, []));
for (const name of ["socket", "config", "log", "token-file"]) {
  if (!args[name]) { console.error(`fake-github: --${name} is required`); process.exit(2); }
}
const config = () => JSON.parse(readFileSync(args.config, "utf8"));
const token = readFileSync(args["token-file"], "utf8").trim();

const send = (res, status, body) => {
  res.writeHead(status, { "content-type": "application/json; charset=utf-8" });
  res.end(JSON.stringify(body));
};
// A scenario reads the file meanwhile, so replace it at once.
const save = (value) => { writeFileSync(`${args.config}.saved`, JSON.stringify(value)); renameSync(`${args.config}.saved`, args.config); };
const notFound = { message: "Not Found", documentation_url: "https://docs.github.com/rest" };

// The PullRequestNode fields stock selects (sourceControlProvider.graphql).
const node = (pr) => ({
  number: pr.number, title: pr.title, url: pr.url, baseRefName: pr.baseRefName, headRefName: pr.headRefName,
  headRefOid: pr.headRefOid, state: pr.state ?? "OPEN", isDraft: pr.isDraft ?? false, mergedAt: pr.mergedAt ?? null,
  closedAt: pr.closedAt ?? null, updatedAt: pr.updatedAt ?? "2026-11-20T10:00:00Z",
  isCrossRepository: pr.isCrossRepository ?? false, headRepository: pr.headRepository ?? null,
  headRepositoryOwner: pr.headRepositoryOwner ? { __typename: "User", ...pr.headRepositoryOwner } : null,
  // The extra fields of PullRequestSummary (pullRequestBatches.graphql), which fills a linked
  // thread's PR snapshot; other reads ignore them. The avatar points at a closed local port.
  mergeable: pr.mergeable ?? "MERGEABLE", reviewDecision: pr.reviewDecision ?? null,
  additions: pr.additions ?? 1, deletions: pr.deletions ?? 0, changedFiles: pr.changedFiles ?? 1,
  author: { __typename: "User", login: pr.author ?? "contributor", avatarUrl: "http://127.0.0.1:9/avatar.png", name: null },
  latestReviews: { nodes: [] }, latestOpinionatedReviews: { nodes: [] }, commits: { nodes: [{ commit: { statusCheckRollup: null } }] },
  baseRef: null, statusCheckRollup: null, potentialMergeCommit: null, stack: null, stackEntry: null,
});
const pullsOf = (owner, name) => config().pulls?.[`${owner}/${name}`.toLowerCase()];

// One `repository(owner: $o, name: $n) { pullRequest(number: $x) | pullRequests(headRefName: $h …) }`
// selection, possibly under an alias; variable names come from the query text.
function answer(query, variables) {
  const data = {};
  const selection = /(?:(\w+)\s*:\s*)?repository\(\s*owner:\s*\$(\w+)[\s,]+name:\s*\$(\w+)\s*\)\s*\{\s*(?:#[^\n]*\n\s*)*(pullRequests?)\(([^)]*)\)/g;
  let match, found = false;
  while ((match = selection.exec(query)) !== null) {
    found = true;
    const [, alias, ownerVar, nameVar, field, fieldArgs] = match;
    const pulls = pullsOf(variables[ownerVar], variables[nameVar]);
    const argVar = (name) => variables[(new RegExp(`${name}:\\s*\\$(\\w+)`).exec(fieldArgs) ?? [])[1]];
    let value;
    if (pulls === undefined) value = null;
    else if (field === "pullRequest") {
      const pr = pulls.find((p) => p.number === argVar("number"));
      value = { pullRequest: pr ? node(pr) : null };
    } else {
      const head = argVar("headRefName");
      const states = argVar("states");
      const first = argVar("first") ?? 30;
      const nodes = pulls.filter((p) => p.headRefName === head && (!states || states.includes(p.state ?? "OPEN")))
        .slice(0, first).map(node);
      value = { pullRequests: { nodes } };
    }
    data[alias ?? "repository"] = value;
  }
  return found ? data : null;
}

// Issues.  Comments page backwards from the newest, three at a time; a cursor is the index before it.
const actor = (login) => ({ __typename: "User", login, avatarUrl: "http://127.0.0.1:9/avatar.png", name: null });
const none = { pageInfo: { hasNextPage: false, endCursor: null }, nodes: [] };
const label = (name) => ({ name, color: "ededed", description: null });
function issueNode(issue, repo, before) {
  const url = `https://github.com/${repo}/issues/${issue.number}`, comments = issue.comments ?? [];
  const end = before === undefined ? comments.length : Number(before), start = Math.max(0, end - 3);
  return { __typename: "Issue", id: `I_${issue.number}`, number: issue.number, title: issue.title, url, body: issue.body ?? "",
    state: issue.state ?? "OPEN", stateReason: issue.stateReason ?? null, createdAt: "2026-11-20T10:00:00Z",
    updatedAt: "2026-11-20T10:00:00Z", closedAt: null, author: actor("contributor"), status: null,
    assignees: { ...none, nodes: (issue.assignees ?? []).map(actor) }, labels: { ...none, nodes: (issue.labels ?? []).map(label) },
    closedByPullRequestsReferences: { ...none, nodes: (issue.closedBy ?? []).map((number) => pullsOf(...repo.split("/"))?.find((pr) => pr.number === number))
      .filter(Boolean).map((pr) => ({ ...node(pr), repository: { nameWithOwner: repo } })) }, timelineItems: { nodes: [] },
    viewerCanUpdate: true, viewerCanClose: true, viewerCanReopen: true, viewerCanSetStatus: false, reactionGroups: [],
    comments: { totalCount: comments.length, pageInfo: { hasPreviousPage: start > 0, startCursor: String(start) },
      nodes: comments.slice(start, end).map((body, i) => ({ id: `C_${start + i}`, author: actor("contributor"), body,
        createdAt: `2026-11-20T10:${String(start + i).padStart(2, "0")}:00Z`, url: `${url}#c${start + i}`, isMinimized: false, reactionGroups: [] })) } };
}
function answerIssues(operation, variables) {
  const { login, issues = {} } = config(), viewer = { login };
  if (operation === "IssueViewer") return { viewer };
  if (/^IssueSearch/.test(operation)) {
    const wanted = (name) => [...variables.q.matchAll(new RegExp(`(?:^|\\s)${name}:"([^"]*)"`, "g"))].map(([, value]) => value);
    const has = (values, all) => all.every((value) => (values ?? []).includes(value));
    const nodes = Object.entries(issues).flatMap(([repo, list]) => list
      .filter((i) => !/state:open|is:open/.test(variables.q) || (i.state ?? "OPEN") === "OPEN")
      .filter((i) => has(i.labels, wanted("label")) && has(i.assignees, wanted("assignee"))).map((i) => issueNode(i, repo)));
    return { search: { ...none, nodes } };
  }
  if (operation === "IssueCandidates") return { repository: { labels: { ...none, nodes: ["bug", "docs"].map(label) },
    assignableUsers: { ...none, nodes: [login, "helper"].map(actor) } } };
  if (!/^Issue(Detail|Comments|NodeId|Statuses)/.test(operation)) return null;
  const repo = `${variables.owner}/${variables.name}`.toLowerCase(), found = issues[repo]?.find((i) => i.number === variables.number);
  return { viewer, repository: { viewerPermission: "WRITE", planningStatuses: { nodes: [] },
    issue: found ? issueNode(found, repo, variables.cursor) : null } };
}
function writeIssue(method, path, body) {
  const [, repo, number, comments] = /^\/repos\/([^/]+\/[^/]+)\/issues\/(\d+)(\/comments)?$/.exec(path) ?? [];
  const c = config(), issue = c.issues?.[repo?.toLowerCase()]?.find((i) => i.number === Number(number));
  if (!issue || method !== (comments ? "POST" : "PATCH")) return null;
  if (comments) (issue.comments ??= []).push(body.body);
  else if (!body.state) for (const key of ["title", "body", "labels", "assignees"]) { if (key in body) issue[key] = body[key]; }
  else { issue.state = body.state.toUpperCase(); issue.stateReason = body.state_reason?.toUpperCase() ?? null; }
  save(c);
  return { number: issue.number, id: 1, html_url: `https://github.com/${repo}/issues/${number}`, state: body.state ?? "open",
    labels: (issue.labels ?? []).map(label), assignees: (issue.assignees ?? []).map(actor) };
}

/** Create the repository BODY for the account or the organization of PATH; one name is taken once. */
function createRepository(path, body) {
  const c = config();
  const owner = path === "/user/repos" ? c.login : /^\/orgs\/([^/]+)\/repos$/.exec(path)?.[1];
  if (!owner || !c.newRepositories || !body?.name) return null;
  const name = `${owner}/${body.name}`, key = name.toLowerCase();
  if (c.repos[key]) return [422, { message: "Repository creation failed.", errors: [{ resource: "Repository", code: "custom", field: "name", message: "name already exists on this account" }] }];
  const folder = `${c.newRepositories}/${owner}-${body.name}.git`;
  execFileSync("git", ["init", "-q", "--bare", "-b", "main", folder]);
  c.repos[key] = { full_name: name, html_url: `file://${folder}`, ssh_url: `file://${folder}`, default_branch: "main", private: body.private };
  save(c);
  return [201, { name: body.name, ...c.repos[key] }];
}

const server = createServer((req, res) => {
  let body = "";
  req.on("data", (chunk) => { body += chunk; });
  req.on("end", () => {
    const url = new URL(req.url, "http://fake");
    const path = url.pathname.replace(/^\/api\/v3/, "");
    const authorized = (req.headers.authorization ?? "").replace(/^(token|bearer)\s+/i, "") === token;
    const entry = { method: req.method, host: req.headers.host, path, authorized };
    let graphql;
    if (req.method === "POST" && path === "/graphql") {
      try { graphql = JSON.parse(body); } catch { graphql = {}; }
      entry.operation = /(?:query|mutation)\s+(\w+)/.exec(graphql.query ?? "")?.[1] ?? null;
      entry.variables = graphql.variables ?? {};
    }
    const input = !graphql && body ? JSON.parse(body) : undefined;
    if (input) entry.body = input;
    appendFileSync(args.log, JSON.stringify(entry) + "\n");
    if (!authorized) return send(res, 401, { message: "Bad credentials", documentation_url: "https://docs.github.com/rest" });
    const c = config();
    if (req.method === "GET" && path === "/user") return send(res, 200, { login: c.login, id: 1, type: "User" });
    const repo = /^\/repos\/([^/]+)\/([^/]+)$/.exec(path);
    if (req.method === "GET" && repo) {
      const key = `${decodeURIComponent(repo[1])}/${decodeURIComponent(repo[2])}`.toLowerCase();
      const found = c.repos?.[key];
      return found ? send(res, 200, { name: key.split("/")[1], private: false, ...found }) : send(res, 404, notFound);
    }
    if (graphql) {
      const data = answerIssues(entry.operation ?? "", graphql.variables ?? {}) ??
        answerPulls(entry.operation ?? "", graphql.variables ?? {}, config(), save) ?? answer(graphql.query ?? "", graphql.variables ?? {});
      if (data) return send(res, 200, { data });
      appendFileSync(args.log, JSON.stringify({ unanswered: graphql.query ?? null }) + "\n");
      return send(res, 200, { data: null, errors: [{ message: `fake-github does not answer ${entry.operation ?? "this query"}` }] });
    }
    const pull = answerPullRest({ method: req.method, path, accept: req.headers.accept, body: input }, c, save);
    if (pull && typeof pull[1] === "string") return res.writeHead(pull[0], { "content-type": "text/plain; charset=utf-8" }).end(pull[1]);
    if (pull) return send(res, ...pull);
    const created = req.method === "POST" && createRepository(path, input);
    if (created) return send(res, ...created);
    const written = input && writeIssue(req.method, path, input);
    if (written) return send(res, req.method === "POST" ? 201 : 200, written);
    return send(res, 404, notFound);
  });
});

rmSync(args.socket, { force: true });
server.listen(args.socket, () => console.log(`fake-github listening on ${args.socket}`));
for (const signal of ["SIGTERM", "SIGINT"]) process.on(signal, () => { rmSync(args.socket, { force: true }); process.exit(0); });
