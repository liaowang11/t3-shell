// Where a started thread runs: its branch, its checkout, its project and its folder, through the
// built helper against an in-process stand-in for T3 (no T3 daemon).
import assert from "node:assert/strict";
import { environment, project, startHelper, startServer, thread, threadProjection, TOKEN } from "./fixture-server.mjs";

const ROOT = project.workspaceRoot;
const TREE = "/tmp/t3-trees/topic";
const PERMISSIONS = ["orchestration:read", "orchestration:operate", "source-control:write"];

/** Start a server whose thread "a" has FIELDS and whose checkouts GIT describes; connect, open "a" and call RUN. */
async function scenario(name, { fields = {}, git = {}, permissions = PERMISSIONS, rows = [], rpc, server: more = {} }, run) {
  const world = {
    // Folder -> what is checked out there.
    heads: { [ROOT]: "main" }, dirty: false, refs: [], switchTo: (cwd, refName) => { world.heads[cwd] = refName; return { refName }; },
    commands: [], ...git,
  };
  const server = await startServer({
    permissions,
    threads: [{ ...thread, id: "a", ...fields }, ...rows],
    ...more,
    rpc(frame, send, reply, fail) {
      const { tag, payload } = frame;
      if (rpc?.(frame, send, reply, fail, world)) return true;
      if (tag === "orchestration.subscribeThread") {
        const whole = threadProjection(payload.threadId, 2);
        world.thread = send;
        send({ kind: "snapshot", snapshotSequence: 1, projection: { ...whole, thread: { ...whole.thread, ...fields } } }, { kind: "synchronized" });
        return true;
      }
      if (tag === "orchestration.dispatchCommand") { world.commands.push(payload); reply({ sequence: 9 }); return true; }
      if (tag === "vcs.refreshStatus") {
        reply({ isRepo: true, hasPrimaryRemote: false, isDefaultRef: false, refName: world.heads[payload.cwd],
          hasWorkingTreeChanges: world.dirty, workingTree: { rootPath: payload.cwd, files: [], insertions: 0, deletions: 0 },
          hasUpstream: false, aheadCount: 0, behindCount: 0, pr: null });
        return true;
      }
      if (tag === "vcs.listRefs") {
        const refs = world.refs.map((ref) => ({ isDefault: false, worktreePath: null, ...ref, current: world.heads[payload.cwd] === ref.name }));
        reply({ refs: payload.query ? refs.filter((ref) => ref.name.includes(payload.query)) : refs, isRepo: true, hasPrimaryRemote: true, nextCursor: null, totalCount: refs.length });
        return true;
      }
      if (tag === "vcs.switchRef" || tag === "vcs.createRef") {
        const result = world.switchTo(payload.cwd, payload.refName);
        if (result._tag) fail(result); else reply(result);
        return true;
      }
      return false;
    },
  });
  const helper = startHelper();
  try {
    const connected = await helper.request("connect", { url: server.origin, token: TOKEN });
    assert.equal(connected.error, undefined, `${name}: ${connected.error}`);
    world.capabilities = connected.result.capabilities;
    const opened = await helper.request("open", { threadId: "a", keep: true });
    assert.equal(opened.error, undefined, `${name}: ${opened.error}`);
    const sent = (tag) => server.calls.filter((call) => call.tag === tag).map((call) => call.payload);
    await run({ server, helper, world, sent, updates: () => world.commands.map(({ commandId, ...command }) => command) });
    console.log(name);
  } finally {
    helper.stop();
    await server.stop();
  }
}

const update = (fields) => ({ type: "thread.metadata.update", threadId: "a", ...fields });

const running = (id, fields = {}) => ({ ...thread, id, title: `Thread ${id}`, status: "running", latestRunId: `${id}-run`, activeRunId: `${id}-run`, ...fields });
const restore = (helper, more = {}) => helper.request("restore-branch", { threadId: "a", checkout: ROOT, current: "main", ...more });

await scenario("Restoring a branch checks it out in the project folder.", { fields: { branch: "topic" } }, async ({ helper, sent, updates }) => {
  assert.deepEqual((await helper.request("checkout-branch", { threadId: "a", checkout: ROOT })).result, { refName: "main", dirty: false });
  assert.deepEqual((await restore(helper)).result, { refName: "topic" });
  assert.deepEqual(sent("vcs.switchRef"), [{ cwd: ROOT, refName: "topic" }]);
  // The thread is on its own branch again: nothing to record.
  assert.deepEqual(updates(), []);
});

await scenario("Uncommitted changes must be confirmed before a restore.", { fields: { branch: "topic" }, git: { dirty: true } }, async ({ helper, sent }) => {
  assert.equal((await helper.request("checkout-branch", { threadId: "a", checkout: ROOT })).result.dirty, true);
  assert.match((await restore(helper)).error, /uncommitted changes/);
  assert.deepEqual(sent("vcs.switchRef"), []);
  assert.deepEqual((await restore(helper, { dirty: true })).result, { refName: "topic" });
});

await scenario("A restore refuses when the branch moved again.", { fields: { branch: "topic" }, git: { heads: { [ROOT]: "other" } } }, async ({ helper, sent }) => {
  assert.match((await restore(helper)).error, /now on other/);
  assert.deepEqual(sent("vcs.switchRef"), []);
});

await scenario("A restore refuses while another thread works in the same folder.", { fields: { branch: "topic" },
  rows: [running("elsewhere", { worktreePath: TREE }), running("b")] }, async ({ helper, sent }) => {
  assert.match((await restore(helper)).error, /"Thread b" is working in this checkout/);
  assert.deepEqual(sent("vcs.switchRef"), []);
});

await scenario("A run in another folder does not stop a restore.", { fields: { branch: "topic" },
  rows: [running("elsewhere", { worktreePath: TREE })] }, async ({ helper }) => {
  assert.deepEqual((await restore(helper)).result, { refName: "topic" });
});

await scenario("The branch T3 really checked out is recorded.", { fields: { branch: "origin/topic" },
  git: { switchTo: () => ({ refName: "topic" }) } }, async ({ helper, updates }) => {
  assert.deepEqual((await restore(helper)).result, { refName: "topic" });
  assert.deepEqual(updates(), [update({ branch: "topic", worktreePath: null })]);
});

await scenario("A restore needs permission to change branches.", { fields: { branch: "topic" }, permissions: ["orchestration:read", "orchestration:operate"] },
  async ({ helper, sent }) => {
    assert.match((await restore(helper)).error, /permission/);
    assert.deepEqual(sent("vcs.switchRef"), []);
  });

await scenario("A prompt sent on another branch records that branch first.", { fields: { branch: "topic" } }, async ({ helper, updates }) => {
  assert.equal((await helper.request("send", { threadId: "a", text: "go on", branch: "main" })).error, undefined);
  assert.deepEqual(updates()[0], update({ branch: "main" }));
  assert.equal(updates()[1].type, "message.dispatch");
  await helper.request("send", { threadId: "a", text: "and on" });
  assert.equal(updates().length, 3);
});

// A started thread changes branch or checkout.
const refs = [{ name: "main", isDefault: true }, { name: "topic" }, { name: "in-tree", worktreePath: TREE }];
const pick = (helper, refName, more = {}) => helper.request("thread-switch-ref", { threadId: "a", checkout: ROOT, refName, ...more });
const trees = { [ROOT]: "main", [TREE]: "in-tree" };

await scenario("A started thread switches branches where it runs.", { fields: { branch: "main" }, git: { refs } }, async ({ helper, sent, updates }) => {
  const listed = (await helper.request("thread-list-refs", { threadId: "a", checkout: ROOT })).result;
  assert.deepEqual(listed.map(({ name, current }) => [name, current]), [["main", true], ["topic", false], ["in-tree", false]]);
  assert.deepEqual((await pick(helper, "topic")).result, { refName: "topic", worktreePath: null });
  assert.deepEqual(sent("vcs.switchRef"), [{ cwd: ROOT, refName: "topic" }]);
  assert.deepEqual(updates(), [update({ branch: "topic", worktreePath: null })]);
});

await scenario("A branch that a worktree holds takes the thread there.", { fields: { branch: "main" }, git: { refs, heads: { ...trees } } },
  async ({ helper, sent, updates }) => {
    assert.match((await pick(helper, "in-tree", { keepCheckout: true })).error, /file mentions/);
    assert.deepEqual((await pick(helper, "in-tree")).result, { refName: "in-tree", worktreePath: TREE });
    assert.deepEqual(sent("vcs.switchRef"), []);
    assert.deepEqual(updates(), [update({ branch: "in-tree", worktreePath: TREE })]);
  });

const inTree = { branch: "in-tree", worktreePath: TREE };
await scenario("The default branch takes a thread from its worktree back to the project folder.", { fields: inTree,
  git: { refs, heads: { [ROOT]: "topic", [TREE]: "in-tree" } } }, async ({ helper, server, updates }) => {
  assert.deepEqual((await pick(helper, "main", { checkout: TREE })).result, { refName: "main", worktreePath: null });
  assert.deepEqual(updates(), [update({ branch: "main", worktreePath: null })]);
  // T3 can refuse the move, so it comes before Git changes a folder that others share.
  const order = server.calls.map((call) => call.tag).filter((tag) => tag === "vcs.switchRef" || tag === "orchestration.dispatchCommand");
  assert.deepEqual(order, ["orchestration.dispatchCommand", "vcs.switchRef"]);
});

await scenario("A failed switch puts the thread back in its worktree.", { fields: inTree,
  git: { refs, heads: { [ROOT]: "topic", [TREE]: "in-tree" }, switchTo: () => ({ _tag: "Conflict" }) } },
async ({ helper, updates }) => {
  assert.match((await pick(helper, "main", { checkout: TREE })).error, /could not switch to that branch/);
  assert.deepEqual(updates()[1], update({ branch: "in-tree", worktreePath: TREE, expectedBranch: "main", expectedWorktreePath: null }));
});

await scenario("A working thread cannot change worktrees, but can change branches.", { fields: { branch: "main" }, git: { refs, heads: { ...trees } },
  server: { threads: [running("a", { branch: "main" })] } }, async ({ helper, sent, updates }) => {
  assert.match((await pick(helper, "in-tree")).error, /[Ss]top the current turn/);
  // Someone works here: say so before Git changes the files under them.
  assert.deepEqual((await pick(helper, "topic")).result, { working: "Thread a" });
  assert.deepEqual([sent("vcs.switchRef"), updates()], [[], []]);
  assert.equal((await pick(helper, "topic", { busy: true })).result.refName, "topic");
});

await scenario("A started thread gets a new branch in its own checkout.", { fields: inTree, git: { refs, heads: { ...trees } } },
  async ({ helper, sent, updates }) => {
    const reply = await helper.request("thread-create-ref", { threadId: "a", checkout: TREE, refName: "next step" });
    assert.deepEqual(reply.result, { refName: "next-step", worktreePath: TREE });
    assert.deepEqual(sent("vcs.createRef"), [{ cwd: TREE, refName: "next-step", switchRef: true }]);
    assert.deepEqual(updates(), [update({ branch: "next-step", worktreePath: TREE })]);
  });

await scenario("An archived thread keeps its branch.", { fields: { branch: "main", archivedAt: "2026-12-08T00:00:00.000Z" }, git: { refs } }, async ({ helper, sent }) => {
  assert.match((await pick(helper, "topic")).error, /Unarchive/);
  assert.deepEqual(sent("vcs.switchRef"), []);
});

// A thread changes its project or its folder.
const moves = { ...environment, capabilities: { ...environment.capabilities, threadWorkspaceMoves: true, threadProjectFromScratch: true } };
const moved = (answer) => ({
  server: { descriptor: moves },
  rpc(frame, _send, reply, fail) {
    if (frame.tag !== "threads.moveWorkspace" && frame.tag !== "projects.createFromThread") return false;
    if (answer._tag) fail(answer); else reply(answer);
    return true;
  },
});

await scenario("A thread moves to a project, to none and to a folder.", moved({ projectId: "p2", cwd: "/srv/beta" }), async ({ helper, sent, world }) => {
  assert.deepEqual([world.capabilities.workspaceMoves, world.capabilities.projectFromScratch], [true, true]);
  const move = (target) => helper.request("thread-move-workspace", { threadId: "a", target });
  assert.deepEqual((await move({ type: "project", projectId: "p2" })).result, { projectId: "p2", cwd: "/srv/beta" });
  await move({ type: "scratch" });
  await move({ type: "directory", path: " /srv/beta " });
  assert.deepEqual(sent("threads.moveWorkspace").map(({ target }) => target),
    [{ type: "project", projectId: "p2" }, { type: "scratch" }, { type: "directory", path: "/srv/beta" }]);
  assert.match((await move({ type: "elsewhere" })).error, /destination/);
});

await scenario("T3's own reason for refusing a move is shown.", moved({ _tag: "OrchestrationDispatchCommandError", message: "Finish or stop the thread's current work before moving it." }),
  async ({ helper }) => {
    const target = { type: "scratch" };
    assert.equal((await helper.request("thread-move-workspace", { threadId: "a", target })).error, "Finish or stop the thread's current work before moving it.");
    assert.equal((await helper.request("project-promote", { threadId: "a" })).error, "Finish or stop the thread's current work before moving it.");
  });

await scenario("A thread without a project becomes one.", moved({ projectId: "p3" }), async ({ helper, sent }) => {
  assert.deepEqual((await helper.request("project-promote", { threadId: "a" })).result, { id: "p3" });
  assert.deepEqual(sent("projects.createFromThread"), [{ threadId: "a" }]);
});
