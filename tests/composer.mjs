// What a prompt can name with `@` and `#`, and what travels with it.
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { ENVIRONMENT_ID, TOKEN, environment, project, serverConfig, startHelper, startServer, thread, threadProjection } from "./fixture-server.mjs";

const provider = { instanceId: "codex", driver: "codex", displayName: "Codex", enabled: true, installed: true, version: "1.0.0", status: "ready",
  auth: { status: "authenticated" }, checkedAt: "2026-12-08T00:00:00.000Z", slashCommands: [], skills: [],
  models: [["gpt-6-sol", "GPT-6 Sol"], ["gpt-4", "GPT-4", { isLegacy: true }]].map(([slug, name, more]) =>
    ({ slug, name, isCustom: false, capabilities: { optionDescriptors: [] }, ...more })) };
const identity = { canonicalKey: "github.com/example/repo", locator: { source: "git-remote", remoteName: "origin", remoteUrl: "https://github.com/example/repo.git" },
  provider: "github", owner: "example", name: "repo", displayName: "example/repo", webUrl: "https://github.com/example/repo" };
const pull = (number, title, fields = {}) => ({ provider: "github", host: "github.com", projectId: project.id, projectTitle: project.title, repository: "example/repo",
  number, title, url: `https://github.com/example/repo/pull/${number}`, author: { login: "octocat", name: null, avatarUrl: null }, headBranch: `b${number}`, baseBranch: "main",
  state: "open", isDraft: false, mergeability: "mergeable", additions: 0, deletions: 0, createdAt: "2026-12-01T00:00:00.000Z", updatedAt: "2026-12-01T00:00:00.000Z",
  viewerReviewRequested: false, labels: [], ...fields });
const row = (id, title, fields = {}) => ({ ...thread, id, title, lineage: { ...thread.lineage, rootThreadId: id }, ...fields });

async function connected(options, body) {
  const descriptor = { ...environment, capabilities: { ...environment.capabilities, peerLinks: true, pullRequests: true } };
  const server = await startServer({ ...options, descriptor, rpc(frame, send, reply, fail) {
    if (options.rpc?.(frame, send, reply, fail)) return true;
    if (frame.tag !== "server.getConfig") return false;
    reply({ ...serverConfig, environment: descriptor, providers: options.providers ?? [], settings: { ...serverConfig.settings, ...options.settings } });
    return true;
  } });
  const helper = startHelper();
  try {
    assert.equal((await helper.request("connect", { url: server.origin, token: TOKEN })).error, undefined);
    await body({ helper, server, calls: (tag) => server.calls.filter((call) => call.tag === tag).map(({ payload }) => payload),
      ask: async (method, params) => { const { result, error } = await helper.request(method, params); assert.equal(error, undefined); return result; } });
  } finally {
    helper.stop();
    await server.stop();
  }
}
const named = ({ items }) => items.map(({ kind, label }) => [kind, label]);

await connected({
  threads: [row("a", "Copy the sol design"), row("b", "Copy fixture"), row("c", "Copy a helper", { lineage: { ...thread.lineage, relationshipToParent: "subagent", parentThreadId: "a" } }),
    row("d", "Copy old", { archivedAt: "2026-12-08T00:00:00.000Z" })],
  providers: [provider],
  rpc(frame, _send, reply) {
    if (frame.tag !== "peerLinks.names") return false;
    reply({ links: [{ environmentId: "env-linked", label: "Attic" }] });
    return true;
  },
}, async ({ ask, calls }) => {
  const machines = [{ environmentId: ENVIRONMENT_ID, label: "Here" }, { environmentId: "env-copy", label: "Copy machine" }];
  const mentions = (query) => ask("composer-mentions", { threadId: "a", query, machines });
  const copy = await mentions("copy");
  assert.deepEqual(named(copy), [["thread", "Copy fixture"], ["machine", "Copy machine"], ["project", "Copy Repo"]]);
  assert.deepEqual(copy.linked, [{ environmentId: "env-linked", label: "Attic" }]);
  const [fixture, machine, repo] = copy.items;
  assert.match(fixture.text, /^\[Copy fixture\]\(t3-context:\/\/v1\/thread\//);
  assert.deepEqual([fixture.records[0].threadId, fixture.records[0].environmentId], ["b", ENVIRONMENT_ID]);
  assert.equal(machine.records[0].kind, "environment");
  assert.equal(machine.records[0].environmentId, "env-copy");
  assert.equal(repo.text, `[t3-copy-fixture](${project.workspaceRoot})`);
  assert.deepEqual(repo.records, []);
  assert.deepEqual((await mentions("sol")).items.map(({ kind, label, text }) => [kind, label, text]).at(-1), ["model", "GPT-6 Sol", "model:codex/gpt-6-sol"]);
  assert.deepEqual((await mentions("gpt-4")).items, [], "a legacy model is not offered");
  assert.deepEqual((await mentions("")).items, [], "a bare @ stays a file picker");
  assert.equal(calls("peerLinks.names").length, 1, "typing reads the links once");
  const remote = await ask("composer-linked-threads", { query: "fixture", home: "env-linked", machine: "Here" });
  assert.deepEqual(remote.items.map(({ label, detail }) => [label, detail]), [["Copy fixture", "on Here"]]);
  assert.notEqual(remote.items[0].records[0].contextId, fixture.records[0].contextId, "a record of another machine has its own id");
  console.log("@ names threads, machines, models and projects.");
});

await connected({
  threads: [row("a", "Work", { pullRequests: [{ host: "github.com", repository: "example/repo", number: 7, url: "https://github.com/example/repo/pull/7",
    source: "manual", linkedAt: "2026-12-01T00:00:00.000Z", snapshot: { title: "Fix the cache", state: "merged", isDraft: false, headBranch: "b7", baseBranch: "main", updatedAt: "2026-11-01T00:00:00.000Z",
      syncedAt: "2026-12-01T00:00:00.000Z" }, stack: null }] })],
  projects: [{ ...project, repositoryIdentity: identity }],
  rpc(frame, _send, reply) {
    if (frame.tag === "pullRequests.list") {
      reply({ viewers: {}, providers: [{ host: "github.com", kind: "github", searchesOnHost: true, projectCount: 1, configured: true, detail: null }], errors: [], truncated: false, nextCursors: {},
        entries: frame.payload.query ? [pull(9, "Cache the list")] : [pull(12, "Other"), pull(70, "Newer")] });
      return true;
    }
    return false;
  },
}, async ({ ask, calls }) => {
  const pulls = async (query) => {
    const { items, superseded } = await ask("composer-pull-requests", { threadId: "a", query });
    return superseded ? "superseded" : items;
  };
  assert.deepEqual((await pulls("7")).map(({ label, detail }) => [label, detail]), [["#7 Fix the cache", "merged"], ["#70 Newer", "open"]]);
  assert.equal(calls("pullRequests.detail").length, 1);
  assert.equal((await pulls(""))[0].label, "#7 Fix the cache", "the thread's own pull request comes first");
  const [superseded, text] = await Promise.all([pulls("cac"), pulls("cache")]);
  assert.equal(superseded, "superseded");
  assert.deepEqual(text.map(({ label }) => label), ["#7 Fix the cache", "#9 Cache the list"]);
  assert.deepEqual(calls("pullRequests.list").map(({ query }) => query), [undefined, "cache"], "a burst of typing asks the host once");
  const [record] = text[1].records;
  assert.deepEqual([record.kind, record.pullRequest.number, record.label], ["review-comment", 9, "#9"]);
  assert.ok(text[1].text.startsWith("[#9](t3-context://v1/review-comment/"), text[1].text);
  console.log("# names pull requests, linked ones first.");
});

const KEY = ["ghp", "9fK2mQ7xLp0ZsT4vBn8WYR3cJd6HgU1eAoXi"].join("_");
await connected({
  rpc(frame, _send, reply) {
    if (frame.tag !== "secrets.storePasted") return false;
    reply({ file: `/srv/t3/secrets/files/${"0".repeat(32)}` });
    return true;
  },
}, async ({ ask, calls, helper }) => {
  assert.equal((await ask("pasted-secret-name", { text: `TOKEN=${KEY}` })).name, "TOKEN");
  assert.equal((await ask("pasted-secret-name", { text: "an ordinary paste" })).name, null);
  const stored = await ask("store-secret", { threadId: "a", name: "TOKEN", value: `TOKEN=${KEY}` });
  assert.match(stored.text, /^TOKEN \(saved in `\/srv\/t3\/secrets\/files\/0{32}`; read it inside commands and never print it\)$/);
  assert.equal((await ask("store-secret", { name: "TOKEN", value: "plain words", prompt: `Use ${stored.text}` })).name, "TOKEN_2");
  const [own, draft] = calls("secrets.storePasted");
  assert.deepEqual(own, { threadId: "a", value: KEY });
  assert.equal(draft.value, "plain words");
  const refused = await helper.request("store-secret", { name: "not a name", value: KEY });
  assert.match(refused.error, /letters, digits and underscores/);
  assert.equal(calls("secrets.storePasted").length, 2);
  assert.ok(!JSON.stringify(helper.events).includes(KEY));
  console.log("A secret is stored by T3 and leaves its file's name.");
});

{
  const AT = "2026-12-08T01:00:00.000Z";
  const base = threadProjection("a", 0);
  const item = { ...threadProjection("a", 1).turnItems[0], id: "ask", type: "user_input_request", requestId: "q", status: "waiting",
    questions: [{ id: "where", header: "Where", question: "Where?", options: [] }] };
  const commands = [];
  const uploads = [];
  const directory = mkdtempSync(path.join(tmpdir(), "t3-answer-"));
  writeFileSync(path.join(directory, "map.txt"), "here");
  await connected({
    rpc(frame, send, reply) {
      if (frame.tag === "orchestration.dispatchCommand") { commands.push(frame.payload); reply({ sequence: 1 }); return true; }
      if (frame.tag === "attachments.createUploadUrl") {
        reply({ attachmentId: "up1", relativeUrl: "/api/attachments/upload/up1", expiresAt: Date.now() + 60_000 });
        return true;
      }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      send({ kind: "snapshot", snapshotSequence: 1, projection: { ...base, turnItems: [item],
        visibleTurnItems: [{ position: 0, visibility: "local", sourceThreadId: "a", sourceItemId: "ask", item }],
        runtimeRequests: [{ id: "q", nodeId: "n1", providerTurnId: null, nativeRequestRef: null, kind: "user_input", status: "pending",
          responseCapability: { type: "message" }, createdAt: AT, resolvedAt: null }] } }, { kind: "synchronized" });
      return true;
    },
    http(req, res) {
      if (req.method !== "POST" || !req.url.includes("attachments")) return false;
      uploads.push(req.url);
      req.resume().on("end", () => res.writeHead(200, { "Content-Type": "application/json" })
        .end("{}"));
      return true;
    },
  }, async ({ ask }) => {
    await ask("open", { threadId: "a", keep: true });
    const record = { version: 1, kind: "thread", contextId: "thread-b", label: "Other", environmentId: ENVIRONMENT_ID, threadId: "b", title: "Other" };
    await ask("answer-questions", { threadId: "a", requestId: "q", answers: { where: "As in [Other](t3-context://v1/thread/thread-b)" },
      threadReferences: [record], files: { where: [{ path: path.join(directory, "map.txt"), mimeType: "text/plain" }] } });
    const [{ answers, attachmentsByQuestionId }] = commands;
    assert.match(answers.where, /^As in \[Other\]\(t3-thread:/, "an answer carries a thread's link");
    assert.deepEqual(attachmentsByQuestionId.where.map(({ name }) => name), ["map.txt"]);
    assert.equal(uploads.length, 1);
    console.log("An answer carries its files, and links to the threads it names.");
  }).finally(() => rmSync(directory, { recursive: true, force: true }));
}

{
  const AT = "2026-12-08T01:00:00.000Z";
  const base = threadProjection("a", 1);
  const modelSelection = { instanceId: "claudeAgent", model: "claude-opus-4-6" };
  const prompt = { ...base.turnItems[0], id: "p", type: "user_message", text: "Fix the build", attachments: [], inputIntent: "turn_start" };
  const commands = [];
  await connected({
    providers: [{ ...provider, instanceId: "claudeAgent", driver: "claudeAgent", slashCommands: [{ name: "compact" }] }],
    rpc(frame, send, reply) {
      if (frame.tag === "orchestration.dispatchCommand") { commands.push(frame.payload); reply({ sequence: 1 }); return true; }
      if (frame.tag !== "orchestration.subscribeThread") return false;
      send({ kind: "snapshot", snapshotSequence: 1, projection: { ...base, thread: { ...base.thread, modelSelection, activeProviderThreadId: "p1" },
        turnItems: [prompt], visibleTurnItems: [{ position: 0, visibility: "local", sourceThreadId: "a", sourceItemId: "p", item: prompt }],
        providerThreads: [{ id: "p1", driver: "claudeAgent", providerInstanceId: "claudeAgent", providerSessionId: "s1", appThreadId: "a", ownerNodeId: null,
          nativeThreadRef: null, nativeConversationHeadRef: null, status: "idle", firstRunOrdinal: 1, lastRunOrdinal: 1, handoffIds: [], forkedFrom: null,
          contextUsage: { usedTokens: 293_611, maxTokens: 1_000_000 }, createdAt: AT, updatedAt: AT }] } }, { kind: "synchronized" });
      return true;
    },
    settings: { idleCompaction: "onReturn" },
  }, async ({ ask }) => {
    await ask("open", { threadId: "a", keep: true });
    const sent = async (params) => {
      commands.length = 0;
      const result = await ask("send", { threadId: "a", text: "Now the tests", ...params });
      return [result.compacted, ...commands.map(({ text, idleCompaction, dispatchMode }) => [text, idleCompaction, dispatchMode.type])];
    };
    assert.deepEqual(await sent({}), [293_611, ["/compact", "onReturn", "start_immediately"], ["Now the tests", undefined, "queue_after_active"]]);
    assert.deepEqual(await sent({ mode: "queue" }), [undefined, ["Now the tests", undefined, "queue_after_active"]]);
    assert.deepEqual(await sent({ text: "/compact keep the API notes" }), [undefined, ["/compact keep the API notes", undefined, "start_immediately"]]);
    console.log("A prompt to a thread left with a large context compacts it first.");
  });
}
