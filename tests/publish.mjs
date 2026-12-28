// Starting Git in a folder and publishing its repository, through the built helper, against an
// in-process stand-in for a T3 server.
import assert from "node:assert/strict";
import { environment, startHelper, startServer, THREAD_ID, threadProjection, TOKEN } from "./fixture-server.mjs";

const checkout = "/remote/new-app";
const projection = { ...threadProjection(THREAD_ID, 0) };
projection.thread = { ...projection.thread, worktreePath: checkout };
const none = { isRepo: false, isDefaultRef: false, hasPrimaryRemote: false, refName: null, hasWorkingTreeChanges: false,
  workingTree: { rootPath: checkout, files: [], insertions: 0, deletions: 0 }, hasUpstream: false, aheadCount: 0, behindCount: 0, pr: null };
const local = { ...none, isRepo: true, refName: "main", isDefaultRef: true };
const some = (value) => ({ _id: "Option", _tag: "Some", value }), missing = { _id: "Option", _tag: "None" };
const host = (kind, label, status, auth, account) => ({ kind, label, status, version: missing, installHint: `Install ${label}.`, detail: missing,
  auth: { status: auth, account: account ? some(account) : missing, host: missing, detail: missing } });
const hosts = [host("github", "GitHub", "available", "authenticated", "ann"), host("gitlab", "GitLab", "available", "unknown"),
  host("bitbucket", "Bitbucket", "available", "authenticated", "ann")];
const published = { repository: { provider: "github", nameWithOwner: "ann/new-app", url: "https://github.com/ann/new-app", sshUrl: "git@github.com:ann/new-app.git" },
  remoteName: "origin", remoteUrl: "git@github.com:ann/new-app.git", branch: "main", status: "pushed" };

/** Connect a helper, open the thread and call RUN; ANSWERS (NAME: PAYLOAD => value) stand for the server.
 * They also get a function that moves the thread to another checkout. */
async function scenario(name, answers, run, options = {}) {
  const calls = [];
  let stream;
  const move = () => stream({ kind: "snapshot", snapshotSequence: 2, projection: { ...projection, thread: { ...projection.thread, worktreePath: "/elsewhere" } } });
  const server = await startServer({
    permissions: ["orchestration:read", "orchestration:operate", "source-control:write"],
    settings: { offeredSourceControlProviders: { gitlab: true } },
    rpc(frame, send, reply, fail) {
      if (frame.tag === "orchestration.subscribeThread") {
        stream = send;
        send({ kind: "snapshot", snapshotSequence: 1, projection }, { kind: "synchronized" });
        return true;
      }
      const answer = answers[frame.tag];
      if (!answer) return false;
      calls.push([frame.tag, frame.payload]);
      Promise.resolve(answer(frame.payload, move)).then((value) => value?.failure ? fail(value.failure) : reply(value));
      return true;
    },
    ...options,
  });
  const helper = startHelper();
  try {
    const connected = await helper.request("connect", { url: server.origin, token: TOKEN });
    assert.equal(connected.error, undefined, connected.error);
    const ask = (method, params) => helper.request(method, { threadId: THREAD_ID, checkout, ...params });
    const ok = async (method, params) => {
      const { result, error } = await ask(method, params);
      assert.equal(error, undefined, `${method}: ${error}`);
      return result;
    };
    await ok("open", { keep: true });
    await run({ ok, refused: async (method, params) => (await ask(method, params)).error, calls, sent: (tag) => calls.filter(([name]) => name === tag).map(([, payload]) => payload) });
    console.log(name);
  } finally {
    helper.stop();
    await server.stop();
  }
}

let status = none;
await scenario("A folder without a repository offers to start one, and only that.", {
  "vcs.refreshStatus": () => status, "vcs.init": () => { status = local; return null; } }, async ({ ok, refused, sent }) => {
  const before = await ok("git-status");
  assert.equal(before.isRepo, false);
  assert.deepEqual(before.actions, ["init"]);
  assert.match(await refused("git-init", { checkout: "/elsewhere" }), /checkout changed/i);
  await ok("git-init", {});
  assert.deepEqual(sent("vcs.init"), [{ cwd: checkout }]);
  assert.deepEqual((await ok("git-status")).actions, ["publish"]);
  assert.match(await refused("git-init", {}), /changed/i);
  assert.equal(sent("vcs.init").length, 1);
});

const publishing = { "vcs.refreshStatus": () => local, "server.discoverSourceControl": () => ({ versionControlSystems: [], sourceControlProviders: hosts }),
  "sourceControl.publishHost": () => ({ host: "git.example.test" }) };
const target = { provider: "github", repository: "ann/new-app", visibility: "private", expectedBranch: "main" };

await scenario("The hosts are those the server offers and is signed in to; the answer names the new repository.", { ...publishing,
  "sourceControl.publishRepository": () => published }, async ({ ok, refused, sent }) => {
  assert.deepEqual(await ok("git-publish-hosts"), [
    { provider: "github", label: "GitHub", host: "github.com", owner: "ann", path: "owner/repo", nested: false, visibilities: ["private", "public"] },
    // GitLab says itself which of its servers it would use, and T3 is told to use no other.
    { provider: "gitlab", label: "GitLab", host: "git.example.test", owner: null, expectedHost: "git.example.test",
      path: "group/project", nested: true, visibilities: ["private", "public"] }]);
  assert.match(await refused("git-publish", { ...target, expectedBranch: "other" }), /changed/i);
  // A host in the name would send it elsewhere than the user confirmed.
  for (const repository of ["no-owner", "ghe.example.test/group/name", "https://ghe.example.test/group/name", "git@ghe.example.test:group/name"]) {
    assert.match(await refused("git-publish", { ...target, repository }), /owner\/name/i);
  }
  assert.equal(sent("sourceControl.publishRepository").length, 0);
  assert.deepEqual(await ok("git-publish", { ...target }), published);
  assert.deepEqual(sent("sourceControl.publishRepository"), [{ cwd: checkout, provider: "github", repository: "ann/new-app", visibility: "private" }]);
  await ok("git-publish", { ...target, provider: "gitlab", expectedHost: "git.example.test" });
  assert.equal(sent("sourceControl.publishRepository")[1].expectedHost, "git.example.test");
  await ok("git-publish", { ...target, provider: "gitlab", repository: "group/part/app", expectedHost: "git.example.test" });
  assert.equal(sent("sourceControl.publishRepository")[2].repository, "group/part/app");
});

await scenario("The host, the name and who can see it are what T3 will really use.", { ...publishing,
  "server.discoverSourceControl": () => {
    const github = host("github", "GitHub", "available", "authenticated", "ann");
    return { versionControlSystems: [], sourceControlProviders: [{ ...github, auth: { ...github.auth, host: some("ghe.example.test") } },
      host("azure-devops", "Azure DevOps", "available", "authenticated", "ann@example.test"),
      host("cursor-origin", "Cursor Origin", "available", "authenticated", "ann"), host("gitlab", "GitLab", "available", "authenticated", "ann")] };
  },
  "sourceControl.publishHost": () => ({ failure: { _tag: "SourceControlRepositoryError", provider: "gitlab", operation: "publishHost", detail: "no" } }) },
async ({ ok }) => {
  const hosts = Object.fromEntries((await ok("git-publish-hosts")).map((entry) => [entry.provider, entry]));
  assert.equal(hosts.github.host, "ghe.example.test");
  // Its project's permissions decide, and the account is not a project.
  assert.deepEqual([hosts["azure-devops"].visibilities, hosts["azure-devops"].owner], [[], null]);
  assert.deepEqual(hosts["cursor-origin"].visibilities, ["private"]);
  assert.equal(hosts.gitlab.host, null);
  assert.equal("expectedHost" in hosts.gitlab, false);
}, { settings: { offeredSourceControlProviders: { gitlab: true, "azure-devops": true, "cursor-origin": true } } });

await scenario("A folder of a larger repository is not published: the whole repository would be.", { ...publishing,
  "vcs.refreshStatus": () => ({ ...local, workingTree: { ...local.workingTree, rootPath: "/remote" } }),
  "sourceControl.publishRepository": () => published }, async ({ ok, refused, sent }) => {
  assert.deepEqual((await ok("git-status")).actions, []);
  assert.match(await refused("git-publish", { ...target }), /changed/i);
  assert.equal(sent("sourceControl.publishRepository").length, 0);
});

let headSha = "a".repeat(40);
await scenario("A commit made since the user looked is not published.", { ...publishing, "vcs.refreshStatus": () => ({ ...local, headSha }),
  "sourceControl.publishRepository": () => published }, async ({ ok, refused, sent }) => {
  const seen = (await ok("git-status")).headSha;
  assert.equal(seen, headSha);
  headSha = "b".repeat(40);
  assert.match(await refused("git-publish", { ...target, expectedHead: seen }), /changed/i);
  assert.equal(sent("sourceControl.publishRepository").length, 0);
  await ok("git-publish", { ...target, expectedHead: headSha });
});

for (const [method, tag, before] of [["git-init", "vcs.init", none], ["git-publish", "sourceControl.publishRepository", local]]) {
  await scenario(`${method} stops when the thread moves to another checkout meanwhile.`, { ...publishing,
    "vcs.refreshStatus": async (_, move) => { move(); await new Promise((done) => setTimeout(done, 300)); return before; }, [tag]: () => published }, async ({ refused, sent }) => {
    assert.match(await refused(method, method === "git-init" ? {} : { ...target }), /changed/i);
    assert.equal(sent(tag).length, 0);
  });
}

await scenario("What T3 says of a failure reaches the user, and a hint when it says nothing.", { ...publishing,
  "sourceControl.publishRepository": ({ repository }) => ({ failure: { _tag: "SourceControlRepositoryError", provider: "github", operation: "publishRepository",
    detail: repository === "ann/odd" ? "The source control operation could not be completed." : "Sign in to GitHub again." } }) }, async ({ refused }) => {
  assert.equal(await refused("git-publish", { ...target }), "Sign in to GitHub again.");
  assert.match(await refused("git-publish", { ...target, repository: "ann/odd" }), /name may be taken/);
});

await scenario("Without a host that can be used, the user reads what to do.", { ...publishing,
  "server.discoverSourceControl": () => ({ versionControlSystems: [], sourceControlProviders: [host("github", "GitHub", "available", "unauthenticated")] }) },
async ({ refused }) => {
  assert.match(await refused("git-publish-hosts"), /GitHub is not signed in/);
}, { settings: {} });

await scenario("A repository with a remote is not published again.", { ...publishing, "vcs.refreshStatus": () => ({ ...local, hasPrimaryRemote: true }),
  "sourceControl.publishRepository": () => published }, async ({ ok, refused, sent }) => {
  const { actions } = await ok("git-status");
  assert.deepEqual(actions, []);
  assert.match(await refused("git-publish", { ...target }), /changed/i);
  assert.equal(sent("sourceControl.publishRepository").length, 0);
});

await scenario("A session that may not write to source control is refused before anything is sent.", { ...publishing,
  "vcs.refreshStatus": () => none, "vcs.init": () => null }, async ({ refused, sent }) => {
  assert.match(await refused("git-init", {}), /permission/);
  assert.equal(sent("vcs.init").length, 0);
}, { permissions: ["orchestration:read", "orchestration:operate"] });
