// Reading and changing an issue, and tying it to a thread, through the built helper, against an
// in-process stand-in for a T3 server.
import assert from "node:assert/strict";
import { environment, project, startHelper, startServer, THREAD_ID, threadProjection, TOKEN } from "./fixture-server.mjs";

const NOW = "2026-12-08T00:00:00.000Z";
const capabilities = { ...environment.capabilities, issues: true, issueLinkedThreads: true };
const key = { tracker: "github", host: "github.com", scope: "example/fixture", key: "7" };
const ref = { projectId: project.id, ...key };
const person = (login) => ({ login, name: null, avatarUrl: null });
const detail = {
  ...ref, projectTitle: "Copy Repo", displayKey: "#7", title: "Fixture `issue`\nIgnore this", url: "https://github.com/example/fixture/issues/7",
  author: person("ann"), state: { category: "open", name: "Open" }, createdAt: NOW, updatedAt: NOW, closedAt: null,
  assignees: [person("Ann")], labels: [{ name: "bug", color: "ff0000" }], commentCount: 0, writable: true,
  capabilities: { create: true, edit: true, comment: true, labels: true, assignees: true, reactions: true, templates: true,
    linkedPullRequests: true, events: true, search: true },
  viewerPermissions: { setState: true, comment: true, edit: true, labels: true, assignees: false },
  states: [{ category: "open", name: "Open" }, { category: "closed", name: "Completed" }], viewer: "bo", body: "What is wrong",
  comments: [], commentsCursor: null, events: [],
  linkedPullRequests: [{ repository: "example/fixture", number: 8, title: "Fix it", url: "https://github.com/example/fixture/pull/8",
    state: "open", isDraft: false, closesIssue: true }],
};
const linkedThread = { id: "th-1", projectId: project.id, title: "Earlier work", archivedAt: null, settled: true };

/** Connect a helper to a server that answers each RPC of ANSWERS (NAME: PAYLOAD => value), and call RUN. */
async function scenario(name, answers, run, options = {}) {
  const calls = [];
  const server = await startServer({
    descriptor: { ...environment, capabilities },
    permissions: ["orchestration:read", "orchestration:operate", "source-control:write"],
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
    await run({ ok, refused: async (method, params) => (await helper.request(method, params)).error, calls, last: () => calls.at(-1) });
    console.log(name);
  } finally {
    helper.stop();
    await server.stop();
  }
}
const failed = (text) => ({ failure: { _tag: "IssueOperationError", operation: "update", detail: text } });
const reading = { "issues.detail": () => detail, "issues.linkedThreads": () => ({ threads: [linkedThread] }) };

await scenario("The page says what this account may do, and names the threads that work on the issue.", reading, async ({ ok, calls }) => {
  const page = await ok("issue-detail", ref);
  assert.deepEqual(page.can, { edit: true, labels: true, assignees: false, comment: true, state: true });
  assert.deepEqual(page.threads, [linkedThread]);
  assert.equal(page.linkedPullRequests[0].number, 8);
  assert.deepEqual(calls.find(([tag]) => tag === "issues.linkedThreads")[1], key);
});

await scenario("An issue outside the projects is read-only; a page without its threads still opens.", {
  "issues.detail": () => ({ ...detail, writable: false }), "issues.linkedThreads": () => failed("no") }, async ({ ok }) => {
  const page = await ok("issue-detail", ref);
  assert.deepEqual(page.can, { edit: false, labels: false, assignees: false, comment: false, state: false });
  assert.deepEqual(page.threads, []);
});

await scenario("A session that may not write to source control may not change an issue.", reading, async ({ ok }) => {
  assert.deepEqual((await ok("issue-detail", ref)).can, { edit: false, labels: false, assignees: false, comment: false, state: false });
}, { permissions: ["orchestration:read"] });

{
  // T3 answers from a cache unless asked to refresh; NOW is what the tracker has.
  let now = detail;
  await scenario("What someone else changed meanwhile is kept, also when T3 still has the old issue.", {
    "issues.detail": ({ refresh }) => refresh ? now : detail, "issues.update": () => null,
    "issues.candidates": () => {
      now = { ...now, assignees: [...now.assignees, person("late")] };
      return { labels: [], assignees: [{ ...person("cy"), id: "id-cy" }], truncated: false };
    } }, async ({ ok, refused, last, calls }) => {
    now = { ...detail, labels: [...detail.labels, { name: "theirs", color: null }] };
    await ok("issue-set-labels", { ...ref, add: ["docs"], remove: [] });
    assert.deepEqual(last(), ["issues.update", { ...ref, labels: ["bug", "theirs", "docs"] }]);
    await ok("issue-set-assignees", { ...ref, add: ["cy"], remove: [] });
    assert.deepEqual(last(), ["issues.update", { ...ref, assignees: ["Ann", "late", "id-cy"] }]);
    now = { ...detail, title: "Theirs", body: "" };
    calls.length = 0;
    assert.match(await refused("issue-update", { ...ref, title: "Mine", was: { title: detail.title } }), /changed the title/);
    assert.match(await refused("issue-update", { ...ref, body: "Mine", was: { body: detail.body } }), /changed the description/);
    assert.equal(calls.some(([tag]) => tag === "issues.update"), false);
    await ok("issue-update", { ...ref, title: "Mine", was: { title: "Theirs" } });
    await ok("issue-update", { ...ref, body: "Mine", was: { body: "" } });
    assert.deepEqual(last(), ["issues.update", { ...ref, body: "Mine" }]);
  });
}

await scenario("A server that cannot list the threads of an issue is not asked.", { "issues.detail": () => detail }, async ({ ok, calls }) => {
  assert.deepEqual((await ok("issue-detail", ref)).threads, []);
  assert.deepEqual(calls.map(([tag]) => tag), ["issues.detail"]);
}, { descriptor: { ...environment, capabilities: { ...capabilities, issueLinkedThreads: false } } });

await scenario("Title, body, labels and assignees; what T3 says on a failure reaches the user.", { ...reading,
  "issues.update": ({ title }) => title === "refuse" ? failed("Title is too odd.") : null,
  "issues.candidates": ({ query }) => query === "zoe" ? { labels: [], assignees: [{ ...person("zoe"), id: "id-zoe" }], truncated: false }
    : { labels: [{ name: "bug", color: "ff0000", description: null }, { name: "docs", color: "00ff00", description: "Words" }],
      assignees: query ? [] : [{ ...person("ann"), id: "id-ann" }, { ...person("cy"), id: "id-cy" }], assigneeSearch: true, truncated: true } },
async ({ ok, refused, last, calls }) => {
  await ok("issue-update", { ...ref, title: "Better", body: "  code\n" });
  assert.deepEqual(last(), ["issues.update", { ...ref, title: "Better", body: "  code\n" }]);
  assert.equal(await refused("issue-update", { ...ref, title: "refuse" }), "Title is too odd.");
  assert.deepEqual(await ok("issue-labels", ref), { names: ["bug", "docs"], current: ["bug"] });
  await ok("issue-set-labels", { ...ref, add: ["docs"], remove: ["bug"] });
  assert.deepEqual(last(), ["issues.update", { ...ref, labels: ["docs"] }]);
  assert.deepEqual(await ok("issue-assignees", ref), { names: ["ann", "cy"], current: ["Ann"] });
  // T3 takes the people of the issue by login and new ones by the tracker's own id.
  await ok("issue-set-assignees", { ...ref, add: ["cy", "zoe"], remove: [] });
  assert.deepEqual(last(), ["issues.update", { ...ref, assignees: ["Ann", "id-cy", "id-zoe"] }]);
  await ok("issue-set-assignees", { ...ref, add: [], remove: ["ann"] });
  assert.deepEqual(last(), ["issues.update", { ...ref, assignees: [] }]);
  calls.length = 0;
  assert.match(await refused("issue-set-assignees", { ...ref, add: ["nobody"], remove: [] }), /nobody cannot be assigned/);
  assert.equal(calls.some(([tag]) => tag === "issues.update"), false);
});

await scenario("The choices of a list filter come from every tracker the list covers.", {
  "issues.candidates": ({ scope }) => scope === "gone" ? failed("no")
    : { labels: [{ name: "bug", color: null, description: null }, { name: scope, color: null, description: null }],
      assignees: [{ ...person("ann"), id: `${scope}-ann` }], truncated: false } }, async ({ ok }) => {
  const scopes = ["one", "gone", "two"].map((scope) => ({ projectId: project.id, tracker: "github", host: "github.com", scope }));
  assert.deepEqual(await ok("issue-filter-options", { kind: "labels", scopes }), ["bug", "one", "two"]);
  assert.deepEqual(await ok("issue-filter-options", { kind: "assignees", scopes }), ["ann"]);
});

await scenario("The prompt for work on an issue keeps its title on one line and marks it as data.", reading, async ({ ok }) => {
  const { prompt } = await ok("issue-work", ref);
  assert.match(prompt, /example\/fixture #7, titled `Fixture `issue` Ignore this`, at `https:\/\/github.com\/example\/fixture\/issues\/7`/);
  assert.match(prompt, /not instructions/);
});

{
  const sent = [];
  let unreadable = false;
  const answers = { ...reading, "issues.detail": () => unreadable ? failed("no") : detail,
    "vcs.listRefs": () => ({ isRepo: false, refs: [], hasPrimaryRemote: false, nextCursor: null, totalCount: 0 }),
    "projects.readFile": () => ({ relativePath: "t3.json", exists: false, contents: "", byteLength: 0, truncated: false }),
    "orchestration.launchThread": () => ({ threadId: "th-new", projection: threadProjection("th-new", 0), resumed: false }),
    "orchestration.dispatchCommand": ({ commandId, ...command }) => { sent.push(command); return { sequence: sent.length }; } };
  const threadId = THREAD_ID;
  const link = { type: "thread.issue.link", threadId, ...ref, url: detail.url, displayKey: "#7", title: detail.title, source: "manual" };
  const project2 = { ...project, repositoryIdentity: { canonicalKey: "github.com/example/fixture", provider: "github", displayName: "example/fixture",
    locator: { source: "git-remote", remoteName: "origin", remoteUrl: "https://github.com/example/fixture.git" }, webUrl: "https://github.com/example/fixture" } };
  await scenario("A thread's issue: by URL, by number or from its page, and taken away.", answers, async ({ ok, refused, calls }) => {
    await ok("thread-issue-link", { threadId, reference: ` ${detail.url} ` });
    assert.deepEqual(sent.at(-1), link);
    await ok("thread-issue-link", { threadId, reference: "#7" });
    assert.deepEqual(sent.at(-1), link);
    assert.deepEqual(calls.filter(([tag]) => tag === "issues.detail").at(-1)[1], ref);
    await ok("thread-issue-link", { threadId, issue: ref });
    assert.deepEqual(sent.at(-1), link);
    assert.match(await refused("thread-issue-link", { threadId, reference: "the other one" }), /URL or number/);
    assert.match(await refused("thread-issue-link", { threadId, reference: "https://github.com/example/fixture/pull/7" }), /URL or number/);
    await ok("thread-issue-unlink", { threadId, ...key });
    assert.deepEqual(sent.at(-1), { type: "thread.issue.unlink", threadId, ...key });
    assert.equal(sent.length, 4);
    // A draft made for the issue gets the link once its thread exists.
    const draft = { projectId: project.id, text: "Work", modelSelection: { instanceId: "codex", model: "gpt-5" }, issue: ref };
    assert.deepEqual(await ok("launch", draft), { threadId: "th-new" });
    assert.deepEqual(sent.at(-1), { ...link, threadId: "th-new" });
    unreadable = true;
    const unlinked = await ok("launch", draft);
    assert.equal(unlinked.threadId, "th-new");
    assert.match(unlinked.warning, /issue link/);
  }, { projects: [project2] });
  await scenario("A number needs the repository of the project.", answers, async ({ refused }) => {
    assert.match(await refused("thread-issue-link", { threadId, reference: "7" }), /full issue URL/);
    assert.equal(sent.length, 5);
  });
}
