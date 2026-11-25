// A local stand-in for the GitHub API, served on a Unix socket for stock T3's GitHub client.
//   node fake-github.mjs --socket PATH --config FIXTURE.json --log REQUESTS.jsonl --token-file FILE
// Stock routes every GitHub REST and GraphQL request over the socket that `gh config get
// http_unix_socket` names (tests/stock/fake-gh), as plain HTTP with the original Host. This
// server answers only what the hosted-clone and pull-request paths read:
//   GET  /user                       → { login }
//   GET  /repos/OWNER/NAME           → config.repos["OWNER/NAME"] (full_name, html_url, ssh_url, …)
//   POST /graphql PullRequestByNumber, PullRequestSummary, PullRequestsByHead (single or aliased)
//                                    → config.pulls
// Anything else gets 404 with a GitHub-shaped error. Each request is logged as one JSON line
// (method, host, path, GraphQL operation and variables, whether the token matched); the token
// itself is never logged. A request without the expected token gets 401.
// FIXTURE.json: { "login": "...", "repos": { "o/n": {...} }, "pulls": { "o/n": [ {PullRequestNode}... ] } }
import { appendFileSync, readFileSync, rmSync } from "node:fs";
import { createServer } from "node:http";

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
  latestReviews: { nodes: [] }, commits: { nodes: [{ commit: { statusCheckRollup: null } }] },
  stack: null, stackEntry: null,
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
      const data = answer(graphql.query ?? "", graphql.variables ?? {});
      if (data) return send(res, 200, { data });
      appendFileSync(args.log, JSON.stringify({ unanswered: graphql.query ?? null }) + "\n");
      return send(res, 200, { data: null, errors: [{ message: `fake-github does not answer ${entry.operation ?? "this query"}` }] });
    }
    return send(res, 404, notFound);
  });
});

rmSync(args.socket, { force: true });
server.listen(args.socket, () => console.log(`fake-github listening on ${args.socket}`));
for (const signal of ["SIGTERM", "SIGINT"]) process.on(signal, () => { rmSync(args.socket, { force: true }); process.exit(0); });
