// Where a started thread runs: its branch, its checkout, its project and its folder, through the
// built helper against an in-process stand-in for T3 (no T3 daemon).
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { environment, project, startHelper, startServer, thread, threadProjection, TOKEN } from "./fixture-server.mjs";

const ROOT = project.workspaceRoot;
const TREE = "/tmp/t3-trees/topic";
const PERMISSIONS = ["orchestration:read", "orchestration:operate", "source-control:write"];

/** Start a server whose thread "a" has FIELDS and whose checkouts GIT describes; connect, open "a" and call RUN. */
async function scenario(name, { fields = {}, projection = {}, git = {}, permissions = PERMISSIONS, rows = [], rpc, server: more = {} }, run) {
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
        send({ kind: "snapshot", snapshotSequence: 1, projection: { ...whole, ...projection, thread: { ...whole.thread, ...fields } } }, { kind: "synchronized" });
        return true;
      }
      if (tag === "orchestration.dispatchCommand") {
        world.commands.push(payload);
        if (payload.type === world.refuse) fail({ _tag: "OrchestrationV2DispatchCommandError", commandId: payload.commandId, commandType: payload.type, message: "no" });
        else reply({ sequence: 9 });
        return true;
      }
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

const until = async (what, test) => {
  for (let i = 0; i < 200; i++) { if (test()) return; await new Promise((resolve) => setTimeout(resolve, 20)); }
  assert.fail(`Timed out: ${what}`);
};

const update = (fields) => ({ type: "thread.metadata.update", threadId: "a", ...fields });

const running = (id, fields = {}) => ({ ...thread, id, title: `Thread ${id}`, status: "running", latestRunId: `${id}-run`, activeRunId: `${id}-run`, ...fields });
const restore = (helper, more = {}) => helper.request("restore-branch", { threadId: "a", checkout: ROOT, current: "main", branch: "topic", ...more });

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
  assert.deepEqual((await restore(helper, { branch: "origin/topic" })).result, { refName: "topic" });
  assert.deepEqual(updates(), [update({ branch: "topic", expectedBranch: "origin/topic" })]);
});

await scenario("A restore goes only to the branch that was asked about.", { fields: { branch: "elsewhere" } }, async ({ helper, sent }) => {
  assert.match((await restore(helper)).error, /now belongs on elsewhere/);
  assert.deepEqual(sent("vcs.switchRef"), []);
});

await scenario("A restore needs permission to change branches.", { fields: { branch: "topic" }, permissions: ["orchestration:read", "orchestration:operate"] },
  async ({ helper, sent }) => {
    assert.match((await restore(helper)).error, /permission/);
    assert.deepEqual(sent("vcs.switchRef"), []);
  });

await scenario("A prompt sent on another branch records that branch first.", { fields: { branch: "topic" } }, async ({ helper, updates }) => {
  assert.equal((await helper.request("send", { threadId: "a", text: "go on", branch: "main" })).error, undefined);
  assert.deepEqual(updates()[0], update({ branch: "main", expectedBranch: "topic" }));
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
  assert.deepEqual(updates(), [update({ branch: "topic", expectedBranch: "main" })]);
});

await scenario("A branch that a worktree holds takes the thread there.", { fields: { branch: "main" }, git: { refs, heads: { ...trees } } },
  async ({ helper, sent, updates }) => {
    assert.match((await pick(helper, "in-tree", { keepCheckout: true })).error, /file mentions/);
    assert.deepEqual((await pick(helper, "in-tree")).result, { refName: "in-tree", worktreePath: TREE });
    assert.deepEqual(sent("vcs.switchRef"), []);
    assert.deepEqual(updates(), [update({ branch: "in-tree", worktreePath: TREE, expectedBranch: "main" })]);
  });

// T3 records the branch of a worktree too when it sees the change, often before this request does.
for (const [what, act, branch] of [["switch", (helper) => pick(helper, "topic", { checkout: TREE }), "topic"],
  ["new branch", (helper) => helper.request("thread-create-ref", { threadId: "a", checkout: TREE, refName: "fresh" }), "fresh"]]) {
  for (const recorded of [branch, "someone-else"]) {
    const rpc = ({ tag, payload }, _send, reply, fail, world) => {
      if (tag !== "orchestration.dispatchCommand") return false;
      world.commands.push(payload);
      if (payload.expectedBranch === recorded) reply({ sequence: 9 });
      else fail({ _tag: "OrchestrationV2DispatchCommandError", commandId: payload.commandId, commandType: payload.type, message: "no" });
      return true;
    };
    await scenario(`A ${what} whose thread T3 has put on ${recorded === branch ? "that branch already is done" : "another branch says so"}.`,
      { fields: { branch: "main", worktreePath: TREE }, git: { refs, heads: { [ROOT]: "main", [TREE]: "main" } }, rpc }, async ({ helper }) => {
        const { result, error } = await act(helper);
        if (recorded === branch) assert.deepEqual(result, { refName: branch, worktreePath: TREE }, error);
        else assert.match(error, /T3 rejected the thread change/);
      });
  }
}

const inTree = { branch: "in-tree", worktreePath: TREE };
// T3 lists the branch of every checkout with its folder, the thread's own too.
for (const [where, cwd, worktreePath] of [["the project folder", ROOT, null], ["its worktree", TREE, TREE]]) {
  await scenario(`A thread takes the branch that is now checked out in ${where}.`, { fields: { branch: "main", worktreePath },
    git: { refs: [{ name: "main", isDefault: true }, { name: "topic", worktreePath: cwd }], heads: { [ROOT]: "main", [cwd]: "topic" } } },
  async ({ helper, sent, updates }) => {
    assert.deepEqual((await pick(helper, "topic", { checkout: cwd })).result, { refName: "topic", worktreePath });
    assert.deepEqual(sent("vcs.switchRef"), []);
    assert.deepEqual(updates(), [update({ branch: "topic", worktreePath, expectedBranch: "main" })]);
  });
}

await scenario("The default branch takes a thread from its worktree back to the project folder.", { fields: inTree,
  git: { refs, heads: { [ROOT]: "topic", [TREE]: "in-tree" } } }, async ({ helper, server, updates }) => {
  assert.deepEqual((await pick(helper, "main", { checkout: TREE })).result, { refName: "main", worktreePath: null });
  assert.deepEqual(updates(), [update({ branch: "main", worktreePath: null, expectedBranch: "in-tree" })]);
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
  assert.deepEqual((await pick(helper, "topic")).result, { working: "Thread a", turn: "a-run" });
  assert.deepEqual([sent("vcs.switchRef"), updates()], [[], []]);
  // The answer was about that turn, not a later one.
  assert.equal((await pick(helper, "topic", { busy: "another-run" })).result.working, "Thread a");
  assert.equal((await pick(helper, "topic", { busy: "a-run" })).result.refName, "topic");
});

await scenario("A started thread gets a new branch in its own checkout.", { fields: inTree, git: { refs, heads: { ...trees } } },
  async ({ helper, sent, updates }) => {
    const reply = await helper.request("thread-create-ref", { threadId: "a", checkout: TREE, refName: "next step" });
    assert.deepEqual(reply.result, { refName: "next-step", worktreePath: TREE });
    assert.deepEqual(sent("vcs.createRef"), [{ cwd: TREE, refName: "next-step", switchRef: true }]);
    assert.deepEqual(updates(), [update({ branch: "next-step", expectedBranch: "in-tree" })]);
  });

await scenario("An archived thread keeps its branch.", { fields: { branch: "main", archivedAt: "2026-12-08T00:00:00.000Z" }, git: { refs } }, async ({ helper, sent }) => {
  assert.match((await pick(helper, "topic")).error, /Unarchive/);
  assert.match((await restore(helper)).error, /Unarchive/);
  assert.deepEqual(sent("vcs.switchRef"), []);
});

// Two requests about one checkout overlap.
/** An `rpc' that keeps the answer to TAG in `held' until it is called. */
const hold = (tag) => {
  const held = [];
  return { held, rpc(frame, _send, reply, fail, world) {
    if (frame.tag !== tag) return false;
    held.push(() => reply(tag === "vcs.switchRef" ? world.switchTo(frame.payload.cwd, frame.payload.refName)
      : tag === "vcs.refreshStatus" ? { isRepo: true, hasPrimaryRemote: false, isDefaultRef: false, refName: world.heads[frame.payload.cwd], hasWorkingTreeChanges: false,
        workingTree: { rootPath: frame.payload.cwd, files: [], insertions: 0, deletions: 0 }, hasUpstream: false, aheadCount: 0, behindCount: 0, pr: null }
      : tag === "vcs.listRefs" ? { refs: world.refs.map((ref) => ({ isDefault: false, worktreePath: null, current: false, ...ref })), isRepo: true, hasPrimaryRemote: true, nextCursor: null, totalCount: 3 }
      : tag === "vcs.createRef" ? { refName: frame.payload.refName }
      : tag === "attachments.createUploadUrl" ? { attachmentId: "up1", relativeUrl: "/api/attachments/upload/up1", expiresAt: Date.now() + 60_000 }
      : { sequence: 9 }));
    return true;
  } };
};
const other = { ...thread, id: "b", title: "Thread b", branch: "main" };
/** Another client gives thread "a" FIELDS. */
const elsewhere = async (helper, world, fields, sequence = 2) => {
  const { thread: known } = threadProjection("a", 2);
  world.thread({ kind: "event", sequence, event: { id: `e${sequence}`, threadId: "a", type: "thread.metadata-updated", occurredAt: "2026-12-08T01:00:00.000Z", payload: { ...known, ...fields } } });
  await helper.event((event) => event.event === "thread" && event.projection.thread.worktreePath === { ...known, ...fields }.worktreePath &&
    event.projection.thread.branch === fields.branch);
};

{
  const { held, rpc } = hold("vcs.switchRef");
  await scenario("No turn starts in a checkout while its branch changes, whichever thread asks.", { fields: { branch: "topic" }, rows: [other], rpc,
    projection: { queueState: "held" } }, async ({ helper, updates }) => {
    assert.equal((await helper.request("open", { threadId: "b", keep: true })).error, undefined);
    const restoring = restore(helper);
    await until("the switch", () => held.length === 1);
    for (const threadId of ["a", "b"]) assert.match((await helper.request("send", { threadId, text: "go" })).error, /changing this checkout/);
    assert.match((await helper.request("side-chat-create", { threadId: "a", text: "go" })).error, /changing this checkout/);
    assert.deepEqual(updates(), []);
    held[0]();
    assert.deepEqual((await restoring).result, { refName: "topic" });
    assert.equal((await helper.request("send", { threadId: "b", text: "go" })).error, undefined);
  });
}

{
  const { held, rpc } = hold("orchestration.dispatchCommand");
  await scenario("A checkout keeps its branch while a turn is on its way there.", { fields: { branch: "topic" }, rows: [other], git: { refs }, rpc },
    async ({ helper, sent }) => {
      assert.equal((await helper.request("open", { threadId: "b", keep: true })).error, undefined);
      const sending = helper.request("send", { threadId: "b", text: "go" });
      await until("the prompt", () => held.length === 1);
      assert.match((await restore(helper)).error, /on its way/);
      assert.match((await helper.request("thread-create-ref", { threadId: "a", checkout: ROOT, refName: "new" })).error, /on its way/);
      assert.match((await pick(helper, "main")).error, /on its way/);
      held[0]();
      assert.equal((await sending).error, undefined);
      assert.deepEqual([sent("vcs.switchRef"), sent("vcs.createRef")], [[], []]);
      assert.equal((await restore(helper)).error, undefined);
    });
}

for (const [what, tag, ask] of [["restore", "vcs.refreshStatus", (helper) => restore(helper)], ["switch", "vcs.listRefs", (helper) => pick(helper, "main")]]) {
  const { held, rpc } = hold(tag);
  await scenario(`A ${what} stops when the thread moved meanwhile.`, { fields: { branch: "topic" }, git: { refs }, rpc }, async ({ helper, world, sent, updates }) => {
    const asked = ask(helper);
    await until("the question to T3", () => held.length === 1);
    await elsewhere(helper, world, { branch: "in-tree", worktreePath: TREE });
    held[0]();
    assert.match((await asked).error, /changed meanwhile/);
    assert.deepEqual([sent("vcs.switchRef"), updates()], [[], []]);
  });
}

{
  const { held, rpc } = hold("vcs.refreshStatus");
  await scenario("A restore stops when the thread got another branch meanwhile.", { fields: { branch: "topic" }, rpc }, async ({ helper, world, sent, updates }) => {
    const asked = restore(helper);
    await until("the question to T3", () => held.length === 1);
    await elsewhere(helper, world, { branch: "newer" });
    held[0]();
    assert.match((await asked).error, /branch changed meanwhile/);
    assert.deepEqual([sent("vcs.switchRef"), updates()], [[], []]);
  });
}

/** A scenario whose file uploads wait in HELD. */
const uploading = (name, options, run) => {
  const { held, rpc } = hold("attachments.createUploadUrl");
  return scenario(name, { fields: { branch: "topic" }, ...options,
    rpc: (frame, send, reply, fail, world) => frame.tag === "attachments.delete" ? (reply(null), true) : rpc(frame, send, reply, fail, world),
    server: { http: (req, res) => req.url === "/api/attachments/upload/up1" && (req.resume(), res.writeHead(204).end(), true) } },
  (context) => run({ ...context, held }));
};
const files = [{ path: fileURLToPath(new URL("fixture-server.mjs", import.meta.url)), mimeType: "text/plain" }];
const launch = (helper, more = {}) => helper.request("launch", { projectId: project.id, text: "read this", files, modelSelection: thread.modelSelection,
  runtimeMode: "approval-required", interactionMode: "default", workspaceStrategy: { type: "root" }, ...more });
/** Another client gives the project another folder. */
const projectMoves = async (helper, server) => {
  const from = helper.events.length;
  server.shell({ kind: "project.updated", sequence: 5, project: { ...project, workspaceRoot: "/tmp/elsewhere" } });
  await helper.event((event) => event.event === "project-navigation-changed", from);
};

for (const [what, method, change, reason, more = {}] of [
  ["A prompt whose thread moved", "send", { branch: "in-tree", worktreePath: TREE }, /checkout changed meanwhile/, { branch: "main" }],
  ["A prompt whose thread got another branch", "send", { branch: "newer" }, /branch changed meanwhile/],
  ["A prompt for the branch in the checkout, whose thread got another one", "send", { branch: "newer" }, /branch changed meanwhile/, { branch: "main" }],
  ["A side chat whose parent got another branch", "side-chat-create", { branch: "newer" }, /branch changed meanwhile/],
  ["A side chat whose parent moved", "side-chat-create", { branch: "in-tree", worktreePath: TREE }, /checkout changed meanwhile/],
]) {
  await uploading(`${what} during its upload is not sent, and its file is deleted.`, {}, async ({ helper, world, sent, updates, held }) => {
    const sending = helper.request(method, { threadId: "a", text: "read this", files, ...more });
    await until("the upload", () => held.length === 1);
    await elsewhere(helper, world, change);
    held[0]();
    assert.match((await sending).error, reason);
    assert.deepEqual(updates(), []);
    assert.deepEqual(sent("attachments.delete"), [{ attachmentId: "up1" }]);
  });
}

{
  const guest = { id: "g1", text: "Try tabs", attachments: [], status: "pending", submittedAt: "2026-12-08T01:00:00.000Z" };
  const fields = { branch: "topic", guestShare: { id: "share-1", host: "machine.invalid", createdAt: "2026-12-08T01:00:00.000Z",
    expiresAt: "2026-12-09T01:00:00.000Z", guestName: "Ana", messages: [guest] } };
  const answer = (helper, decision) => helper.request("answer-guest-message", { threadId: "a", guestMessageId: "g1", decision, text: "Try tabs", attachmentIds: [] });
  const switching = hold("vcs.switchRef");
  await scenario("A guest's message is not sent while the checkout changes, but can be dismissed.", { fields, rpc: switching.rpc }, async ({ helper, updates }) => {
    const restoring = restore(helper);
    await until("the switch", () => switching.held.length === 1);
    assert.match((await answer(helper, "send")).error, /changing this checkout/);
    assert.deepEqual(updates(), []);
    assert.equal((await answer(helper, "dismiss")).error, undefined);
    switching.held[0]();
    assert.equal((await restoring).error, undefined);
    assert.equal((await answer(helper, "send")).error, undefined);
  });
  const sending = hold("orchestration.dispatchCommand");
  await scenario("A checkout keeps its branch while a guest's message is on its way.", { fields, rpc: sending.rpc }, async ({ helper, sent }) => {
    const answering = answer(helper, "send");
    await until("the message", () => sending.held.length === 1);
    assert.match((await restore(helper)).error, /on its way/);
    assert.deepEqual(sent("vcs.switchRef"), []);
    sending.held[0]();
    assert.equal((await answering).error, undefined);
  });
}

await uploading("A prompt goes out when its branch was recorded for the thread meanwhile.", {}, async ({ helper, world, updates, held }) => {
  const sending = helper.request("send", { threadId: "a", text: "read this", branch: "main", files });
  await until("the upload", () => held.length === 1);
  await elsewhere(helper, world, { branch: "main" });
  held[0]();
  assert.equal((await sending).error, undefined);
  assert.deepEqual(updates().map(({ type }) => type), ["message.dispatch"]);
});

await uploading("A launch whose project moved during its upload is not sent, and its file is deleted.", {}, async ({ helper, server, sent, held }) => {
  const launching = launch(helper);
  await until("the upload", () => held.length === 1);
  await projectMoves(helper, server);
  held[0]();
  assert.match((await launching).error, /folder changed meanwhile/);
  assert.deepEqual(sent("orchestration.launchThread"), []);
  assert.deepEqual(sent("attachments.delete"), [{ attachmentId: "up1" }]);
});

{
  const { held, rpc } = hold("vcs.listRefs");
  await scenario("A launch whose project moved while it read the options is not sent.", { git: { refs }, rpc }, async ({ helper, server, sent }) => {
    const launching = launch(helper, { files: [] });
    await until("the options", () => held.length === 1);
    await projectMoves(helper, server);
    held[0]();
    assert.match((await launching).error, /folder changed meanwhile/);
    assert.deepEqual(sent("orchestration.launchThread"), []);
  });
}

for (const [what, tag, error] of [["whose fork is refused", "thread.fork", /T3 rejected/], ["whose settings are refused", "thread.runtime-mode.set", /T3 created side chat/]]) {
  await uploading(`A side chat ${what} leaves no file behind.`, { git: { refuse: tag } }, async ({ helper, sent, updates, held }) => {
    const creating = helper.request("side-chat-create", { threadId: "a", text: "read this", files, runtimeMode: "full-access" });
    await until("the upload", () => held.length === 1);
    held[0]();
    assert.match((await creating).error, error);
    assert.deepEqual(sent("attachments.delete"), [{ attachmentId: "up1" }]);
    assert.equal(updates().some(({ type }) => type === "message.dispatch"), false);
  });
}

// A draft's branch is the checkout's own.
const draftSwitch = (helper, more = {}) => helper.request("draft-switch-ref", { projectId: project.id, refName: "topic", ...more });
const draftCreate = (helper, more = {}) => helper.request("draft-create-ref", { projectId: project.id, refName: "new", ...more });

await uploading("A draft changes no branch under a prompt that is on its way.", { git: { refs } }, async ({ helper, sent, held }) => {
  const sending = helper.request("send", { threadId: "a", text: "read this", files });
  await until("the upload", () => held.length === 1);
  for (const change of [draftSwitch, draftCreate]) assert.match((await change(helper)).error, /on its way/);
  // A base for a new worktree changes nothing here, and another folder is free.
  assert.deepEqual((await draftSwitch(helper, { base: true })).result, { refName: "topic" });
  assert.deepEqual((await draftCreate(helper, { worktreePath: TREE })).result, { refName: "new" });
  held[0]();
  assert.equal((await sending).error, undefined);
  assert.deepEqual(sent("vcs.switchRef"), []);
  assert.deepEqual((await draftSwitch(helper)).result, { refName: "topic", worktreePath: null });
});

for (const [what, tag, change] of [["switches", "vcs.switchRef", draftSwitch], ["creates", "vcs.createRef", draftCreate]]) {
  const { held, rpc } = hold(tag);
  await scenario(`No turn starts in a checkout while a draft ${what} its branch.`, { fields: { branch: "topic" }, git: { refs }, rpc }, async ({ helper, sent, updates }) => {
    const changing = change(helper);
    await until("the change", () => held.length === 1);
    assert.match((await helper.request("send", { threadId: "a", text: "go" })).error, /changing this checkout/);
    assert.match((await launch(helper, { files: [] })).error, /changing this checkout/);
    assert.deepEqual([updates(), sent("orchestration.launchThread")], [[], []]);
    held[0]();
    assert.equal((await changing).error, undefined);
    assert.equal((await helper.request("send", { threadId: "a", text: "go" })).error, undefined);
  });
}

{
  const { held, rpc } = hold("orchestration.dispatchCommand");
  await scenario("A switch stops when the thread moved to a third place while T3 recorded the switch.", { fields: { branch: "in-tree", worktreePath: TREE },
    git: { refs, heads: { [ROOT]: "topic", [TREE]: "in-tree" } }, rpc }, async ({ helper, world, sent }) => {
    const asked = pick(helper, "main", { checkout: TREE });
    await until("the move", () => held.length === 1);
    await elsewhere(helper, world, { branch: "third", worktreePath: "/tmp/t3-trees/third" });
    held[0]();
    assert.match((await asked).error, /checkout changed meanwhile/);
    // The other client's move stands.
    assert.deepEqual([sent("vcs.switchRef"), held.length], [[], 1]);
  });
}

for (const [what, last, switched] of [["goes on", undefined, 1], ["stops", { branch: "third", worktreePath: null }, 0]]) {
  const { held, rpc } = hold("orchestration.dispatchCommand");
  await scenario(`A switch ${what} when T3 shows the move ${last ? "and then another branch there" : "before it answers"}.`, { fields: { branch: "in-tree", worktreePath: TREE },
    git: { refs, heads: { [ROOT]: "topic", [TREE]: "in-tree" } }, rpc }, async ({ helper, world, sent }) => {
    const asked = pick(helper, "main", { checkout: TREE });
    await until("the move", () => held.length === 1);
    await elsewhere(helper, world, { branch: "main", worktreePath: null }, 2);
    if (last) await elsewhere(helper, world, last, 3);
    held[0]();
    const { error } = await asked;
    if (last) assert.match(error, /checkout changed meanwhile/); else assert.equal(error, undefined);
    assert.deepEqual([sent("vcs.switchRef").length, held.length], [switched, 1]);
  });
}

{
  const { held, rpc } = hold("vcs.listRefs");
  await scenario("A draft's branch stays when the project moved while T3 listed the branches.", { git: { refs }, rpc }, async ({ helper, server, sent }) => {
    const switching = draftSwitch(helper);
    await until("the list", () => held.length === 1);
    await projectMoves(helper, server);
    held[0]();
    assert.match((await switching).error, /folder changed meanwhile/);
    assert.deepEqual(sent("vcs.switchRef"), []);
  });
}

for (const [what, strategy, where, free] of [["in the project folder", { type: "root" }, {}, { worktreePath: TREE }], ["where T3 settles it", undefined, {}, { worktreePath: TREE }],
  ["in a worktree", { type: "existing_worktree", worktreePath: TREE }, { worktreePath: TREE }, {}]]) {
  const { held, rpc } = hold("vcs.listRefs");
  await scenario(`A launch ${what} holds the branch from the start.`, { git: { refs }, rpc }, async ({ helper, sent }) => {
    const launching = launch(helper, { files: [], workspaceStrategy: strategy });
    await until("the options", () => held.length === 1);
    assert.match((await draftCreate(helper, where)).error, /on its way/);
    assert.equal((await draftCreate(helper, free)).error, undefined);
    held[0]();
    await launching;
    assert.equal(sent("orchestration.launchThread").length, 1);
  });
}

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
  const from = { projectId: thread.projectId, worktreePath: null };
  const move = (target, more) => helper.request("thread-move-workspace", { threadId: "a", ...from, target, ...more });
  assert.deepEqual((await move({ type: "project", projectId: "p2" })).result, { projectId: "p2", cwd: "/srv/beta" });
  await move({ type: "scratch" });
  await move({ type: "directory", path: " /srv/beta " });
  assert.deepEqual(sent("threads.moveWorkspace").map(({ target }) => target),
    [{ type: "project", projectId: "p2" }, { type: "scratch" }, { type: "directory", path: "/srv/beta" }]);
  assert.match((await move({ type: "elsewhere" })).error, /destination/);
  // Someone else moved it while the user chose.
  for (const more of [{ projectId: "p0" }, { worktreePath: TREE }]) assert.match((await move({ type: "scratch" }, more)).error, /changed meanwhile/);
  assert.equal(sent("threads.moveWorkspace").length, 3);
});

await scenario("T3's own reason for refusing a move is shown.", moved({ _tag: "OrchestrationDispatchCommandError", message: "Finish or stop the thread's current work before moving it." }),
  async ({ helper }) => {
    const params = { threadId: "a", projectId: thread.projectId, worktreePath: null };
    assert.equal((await helper.request("thread-move-workspace", { ...params, target: { type: "scratch" } })).error, "Finish or stop the thread's current work before moving it.");
    assert.equal((await helper.request("project-promote", params)).error, "Finish or stop the thread's current work before moving it.");
  });

await scenario("A thread without a project becomes one.", moved({ projectId: "p3" }), async ({ helper, sent }) => {
  assert.deepEqual((await helper.request("project-promote", { threadId: "a", projectId: thread.projectId, worktreePath: null })).result, { id: "p3" });
  assert.deepEqual(sent("projects.createFromThread"), [{ threadId: "a" }]);
});

// The thread's folder is gone.
const NOW = "2026-12-08T01:00:00.000Z";
const run = (id, ordinal, status, more = {}) => ({ id, threadId: "a", ordinal, providerInstanceId: "codex", modelSelection: thread.modelSelection,
  providerThreadId: null, userMessageId: `${id}-m`, rootNodeId: null, activeAttemptId: null, status, requestedAt: NOW,
  startedAt: NOW, completedAt: status === "failed" || status === "completed" ? NOW : null, checkpointId: null, contextHandoffId: null, ...more });
const request = (type) => ({ id: "q", nodeId: "n", providerTurnId: null, nativeRequestRef: null, kind: "user_input", status: "pending",
  responseCapability: type === "live" ? { type, providerSessionId: "s" } : { type }, createdAt: "2026-12-08T00:00:00.000Z", resolvedAt: null });
const asked = (type) => {
  const whole = threadProjection("a", 2);
  const item = { ...whole.turnItems[0], id: "i", type: "user_input_request", requestId: "q", status: "completed", questions: [{ id: "one", header: "One", question: "One?", options: [], required: true }] };
  return { turnItems: [item], visibleTurnItems: [{ ...whole.visibleTurnItems[0], item }], runtimeRequests: [request(type)] };
};
const answer = (helper, more = {}) => helper.request("answer-questions", { threadId: "a", requestId: "q", answers: { one: "A" }, ...more });

for (const [what, projection, change, reason] of [
  ["An answer that starts a turn is not sent when the thread moved during its upload.", asked("message"), { branch: "in-tree", worktreePath: TREE }, /checkout changed meanwhile/],
  ["An answer to a turn that waits goes out all the same.", asked("live"), { branch: "newer" }],
]) {
  await uploading(what, { projection }, async ({ helper, world, sent, updates, held }) => {
    const answering = answer(helper, { files: { one: files } });
    await until("the upload", () => held.length === 1);
    if (reason) assert.match((await draftCreate(helper)).error, /on its way/);
    await elsewhere(helper, world, change);
    held[0]();
    const { error } = await answering;
    if (reason) assert.match(error, reason); else assert.equal(error, undefined);
    assert.deepEqual(updates().map(({ type }) => type), reason ? [] : ["runtime-request.respond"]);
    assert.deepEqual(sent("attachments.delete"), reason ? [{ attachmentId: "up1" }] : []);
  });
}

await uploading("A later answer does not overtake one whose file is on its way.", { projection: asked("live") }, async ({ helper, updates, held }) => {
  const answering = answer(helper, { files: { one: files } });
  await until("the upload", () => held.length === 1);
  assert.match((await answer(helper, { answers: { one: "B" } })).error, /still on its way/);
  assert.match((await helper.request("dismiss-question", { threadId: "a", requestId: "q" })).error, /still on its way/);
  held[0]();
  assert.equal((await answering).error, undefined);
  assert.deepEqual(updates().map(({ answers }) => answers), [{ one: "A" }]);
  // One that failed can be sent again.
  const { error } = await answer(helper, { files: { one: [{ path: "/no/such/file", mimeType: "text/plain" }] } });
  assert.ok(error);
  assert.equal((await answer(helper)).error, undefined);
});

{
  const { held, rpc } = hold("orchestration.dispatchCommand");
  await scenario("No answer overtakes a dismissal.", { projection: asked("message"), rpc }, async ({ helper }) => {
    const dismissing = helper.request("dismiss-question", { threadId: "a", requestId: "q" });
    await until("the dismissal", () => held.length === 1);
    assert.match((await answer(helper, { files: { one: files } })).error, /still on its way/);
    held[0]();
    assert.equal((await dismissing).error, undefined);
    assert.equal(held.length, 1);
  });
}

{
  const { held, rpc } = hold("vcs.switchRef");
  await scenario("An answer starts no turn in a checkout while its branch changes.", { fields: { branch: "topic" }, projection: asked("message"), rpc }, async ({ helper, updates }) => {
    const restoring = restore(helper);
    await until("the switch", () => held.length === 1);
    assert.match((await answer(helper)).error, /changing this checkout/);
    assert.deepEqual(updates(), []);
    held[0]();
    assert.equal((await restoring).error, undefined);
    assert.equal((await answer(helper)).error, undefined);
  });
}

const git = { isRepo: true, hasPrimaryRemote: true, isDefaultRef: false, refName: "main", hasUpstream: true, aheadCount: 0, pr: null };
for (const [action, status, tag, blocks] of [
  ["pull", { behindCount: 1, hasWorkingTreeChanges: false, workingTree: { rootPath: ROOT, files: [], insertions: 0, deletions: 0 } }, "vcs.pull", true],
  ["push", { behindCount: 0, aheadCount: 1, hasWorkingTreeChanges: false, workingTree: { rootPath: ROOT, files: [], insertions: 0, deletions: 0 } }, "git.runStackedAction", false],
]) {
  const held = [];
  await scenario(`A ${action} ${blocks ? "keeps turns out of the checkout" : "lets a turn start"}, and no branch changes meanwhile.`, { fields: { branch: "main" }, git: { refs },
    rpc(frame, _send, reply, fail) {
      if (frame.tag === tag) { held.push(() => blocks ? reply({ status: "pulled", refName: "main", upstreamRef: null }) : fail({ _tag: "GitManagerError", operation: "push", detail: "no" })); return true; }
      if (frame.tag !== "vcs.refreshStatus") return false;
      reply({ ...git, ...status });
      return true;
    } }, async ({ helper, sent }) => {
    const { result } = await helper.request("git-status", { threadId: "a", checkout: ROOT });
    const acting = helper.request("git-action", { threadId: "a", checkout: ROOT, action, revision: result.revision, expectedBranch: "main" });
    await until("the action", () => held.length === 1);
    const { error } = await helper.request("send", { threadId: "a", text: "go" });
    if (blocks) assert.match(error, /changing this checkout/); else assert.equal(error, undefined);
    for (const change of [draftSwitch, draftCreate]) assert.match((await change(helper)).error, /changing this checkout|Git action is already in progress/);
    assert.deepEqual([sent("vcs.switchRef"), sent("vcs.createRef")], [[], []]);
    held[0]();
    assert.equal(Boolean((await acting).error), !blocks);
  });
}

{
  const { held, rpc } = hold("orchestration.dispatchCommand");
  await scenario("A turn is not resumed, nor its mode changed, when the thread moved while its branch was recorded.", { fields: { branch: "topic", interactionMode: "plan" },
    projection: { runs: [run("r1", 1, "interrupted")], providerThreads: [{ id: "p1", driver: "codex", providerInstanceId: "codex", providerSessionId: null, appThreadId: "a", ownerNodeId: null,
      nativeThreadRef: { driver: "codex", nativeId: "x", strength: "strong" }, nativeConversationHeadRef: null, status: "idle", firstRunOrdinal: 1, lastRunOrdinal: 1, handoffIds: [], forkedFrom: null,
      createdAt: NOW, updatedAt: NOW }] }, rpc }, async ({ helper, world, sent }) => {
    const resuming = helper.request("resume-turn", { threadId: "a", runId: "r1", branch: "main" });
    await until("the branch", () => held.length === 1);
    await elsewhere(helper, world, { branch: "in-tree", worktreePath: TREE, interactionMode: "plan" });
    held[0]();
    assert.match((await resuming).error, /checkout changed meanwhile/);
    assert.deepEqual(sent("orchestration.dispatchCommand").map(({ type }) => type), ["thread.metadata.update"]);
  });
}

{
  const { held, rpc } = hold("vcs.switchRef");
  await scenario("No thread moves to a worktree whose branch changes.", { fields: { branch: "main" }, git: { refs, heads: { ...trees } }, rpc }, async ({ helper, updates }) => {
    const changing = draftSwitch(helper, { worktreePath: TREE });
    await until("the switch", () => held.length === 1);
    assert.match((await pick(helper, "in-tree")).error, /changing this checkout/);
    assert.deepEqual(updates(), []);
    held[0]();
    await changing;
  });
}

const failedFor = (path) => {
  const error = { createdBy: "agent", creationSource: "provider", id: "e1", threadId: "a", runId: "r1", nodeId: null, providerThreadId: null,
    providerTurnId: null, nativeItemRef: null, parentItemId: null, ordinal: 1, status: "failed", title: null, startedAt: NOW, completedAt: NOW, updatedAt: NOW,
    type: "error", failure: { class: "unknown", message: `This thread's workspace folder no longer exists or is not a directory: ${path}`, code: null, retryable: null } };
  return { runs: [run("r1", 1, "failed")], turnItems: [error],
    visibleTurnItems: [{ position: 0, visibility: "local", sourceThreadId: "a", sourceItemId: "e1", item: error }] };
};
const metadata = (entry) => (frame, _send, reply, fail) => {
  if (frame.tag !== "filesystem.getMetadata") return false;
  if (entry === "fail") fail({ _tag: "Denied" }); else reply({ entries: [entry] });
  return true;
};
const shown = (helper) => helper.events.findLast((event) => event.event === "thread").projection.missingWorkspace;

await scenario("A missing folder is named with the failure that said so.", { projection: failedFor(ROOT), rpc: metadata(null) }, async ({ helper, sent }) => {
  assert.deepEqual(shown(helper), { path: ROOT, failure: `e1@${NOW}` });
  assert.deepEqual((await helper.request("workspace-folder", { threadId: "a", checkout: ROOT })).result, { missing: true });
  assert.deepEqual(sent("filesystem.getMetadata"), [{ paths: [ROOT] }]);
});

await scenario("A folder that is back is not missing.", { projection: failedFor(ROOT), rpc: metadata({ kind: "directory" }) }, async ({ helper }) => {
  assert.deepEqual((await helper.request("workspace-folder", { threadId: "a", checkout: ROOT })).result, { missing: false });
});

await scenario("A folder T3 cannot look at is reported as unknown.", { projection: failedFor(ROOT), rpc: metadata("fail") }, async ({ helper }) => {
  assert.match((await helper.request("workspace-folder", { threadId: "a", checkout: ROOT })).error, /could not check/);
});

await scenario("A failure about another folder says nothing of this one.", { projection: failedFor("/tmp/elsewhere") }, async ({ helper }) => {
  assert.equal(shown(helper), undefined);
});

await scenario("A later turn that ran clears the failure.", { projection: { ...failedFor(ROOT), runs: [run("r1", 1, "failed"), run("r2", 2, "completed")] } },
  async ({ helper }) => { assert.equal(shown(helper), undefined); });

// A new worktree is set up for the thread.
const stage = (id, status, more = {}) => ({ id, status, startedAt: null, endedAt: null, percent: null, detail: null, tail: [], ...more });
const setup = (stages, more = {}) => ({ threadId: "a", phase: "running", startedAt: NOW, endedAt: null, branch: "t3/x", baseRef: "main", worktreePath: null,
  setupScript: { name: "Install", command: "npm ci", terminalId: "t" }, stages, error: null, sequence: 1, attemptId: "one", ...more });
const setups = (helper) => helper.events.filter((event) => event.event === "worktree-setup").map((event) => event.setup);
/** Thread "a" with RUNS and FIELDS whose setup streams first say FIRST, one entry for each stream. */
const settingUp = (runs, first, fields = {}) => {
  const streams = [];
  return { streams, options: { fields, projection: { runs }, rpc(frame, send, reply) {
    if (frame.tag === "worktreeSetup.cancel") { reply({ cancelled: true }); return true; }
    if (frame.tag !== "subscribeWorktreeSetup") return false;
    send(first[streams.length] ?? null);
    streams.push({ id: frame.id, send });
    return true;
  } } };
};
const runEvent = (sequence, value) => ({ kind: "event", sequence, event: { id: `e${sequence}`, threadId: "a", type: "run.updated", occurredAt: NOW, payload: value } });

{
  const { streams, options } = settingUp([run("r1", 1, "preparing")], [null]);
  await scenario("Setting up a worktree reports its step and output, then the watch ends.", options, async ({ helper, server, world }) => {
    await until("the watch", () => streams.length === 1);
    // T3 names no setup until it begins one: the run still prepares, so the watch stays.
    streams[0].send(setup([stage("checkout", "running", { percent: 40 }), stage("setup-script", "pending"), stage("agent", "pending")]));
    await helper.event((event) => event.event === "worktree-setup");
    assert.deepEqual(setups(helper), [{ phase: "running", step: "Check out files", detail: "40%", tail: [], error: null, endedAt: null, cancellable: true }]);
    streams[0].send(setup([stage("checkout", "done", { percent: 100 }), stage("setup-script", "running", { tail: ["one", "two"] }), stage("agent", "pending")]));
    await until("the script", () => setups(helper).length === 2);
    assert.deepEqual(setups(helper)[1], { phase: "running", step: "Install", detail: null, tail: ["one", "two"], error: null, endedAt: null, cancellable: true });
    assert.deepEqual(server.interrupts, []);
    world.thread(runEvent(2, run("r1", 1, "running")));
    streams[0].send(setup([stage("checkout", "done"), stage("setup-script", "failed", { tail: ["boom"] }), stage("agent", "done")], { phase: "done", endedAt: NOW }));
    await until("the end", () => setups(helper).length === 3);
    assert.deepEqual(setups(helper)[2], { phase: "done", step: "Install", detail: null, tail: ["boom"], error: null, endedAt: NOW, cancellable: false });
    await until("the watch to end", () => server.interrupts.includes(streams[0].id));
  });
}

{
  const failed = setup([stage("fetch", "failed")], { phase: "failed", error: "No such ref", endedAt: NOW });
  const { streams, options } = settingUp([run("r1", 1, "preparing")], [failed, failed]);
  await scenario("A settled setup is watched once for each preparation.", options, async ({ helper, world, server }) => {
    await helper.event((event) => event.event === "worktree-setup");
    assert.deepEqual(setups(helper), [{ phase: "failed", step: "Fetch base branch", detail: null, tail: [], error: "No such ref", endedAt: NOW, cancellable: false }]);
    world.thread(runEvent(2, run("r1", 1, "preparing", { startedAt: null })));
    world.thread(runEvent(3, run("r1", 1, "failed")));
    await until("the watch to end", () => server.interrupts.includes(streams[0].id));
    assert.equal(streams.length, 1);
    // Preparing again is a new setup.  T3 still has the failed one, which is not this one's end.
    world.thread(runEvent(4, run("r1", 1, "preparing")));
    await until("the second watch", () => streams.length === 2);
    await until("the old failure", () => setups(helper).length === 2);
    streams[1].send(setup([stage("fetch", "running")], { attemptId: "two" }));
    await until("the new setup", () => setups(helper).at(-1).phase === "running");
    assert.equal(server.interrupts.includes(streams[1].id), false);
  });
}

for (const [what, ended, last] of [
  ["A setup that fails at once is still reported.", run("r1", 1, "failed"), setup([stage("fetch", "failed")], { phase: "failed", error: "No such ref", endedAt: NOW })],
  ["A script that runs on after a quick start is still reported.", run("r1", 1, "running"), setup([stage("setup-script", "running"), stage("agent", "done")])],
]) {
  const { streams, options } = settingUp([run("r1", 1, "preparing")], [null]);
  await scenario(what, options, async ({ helper, world }) => {
    await until("the watch", () => streams.length === 1);
    // The thread hears of it first.
    world.thread(runEvent(2, ended));
    streams[0].send(last);
    await until("the report", () => setups(helper).length === 1);
    assert.equal(setups(helper)[0].phase, last.phase);
  });
}

{
  const { streams, options } = settingUp([run("r1", 1, "preparing")], [null]);
  await scenario("A preparation without a worktree ends the watch with nothing to say.", options, async ({ helper, world, server }) => {
    await until("the watch", () => streams.length === 1);
    world.thread(runEvent(2, run("r1", 1, "running")));
    await until("the watch to end", () => server.interrupts.includes(streams[0].id));
    assert.deepEqual(setups(helper), []);
  });
}

{
  const { streams, options } = settingUp([run("r1", 1, "running")],
    [setup([stage("setup-script", "running", { tail: ["still"] }), stage("agent", "done")])], { worktreePath: TREE, branch: "in-tree" });
  await scenario("A setup script that outlives the preparation is found on opening.", options, async ({ helper }) => {
    await helper.event((event) => event.event === "worktree-setup");
    // The agent has started: T3 cancels nothing from here on.
    assert.equal(setups(helper)[0].cancellable, false);
    assert.equal(streams.length, 1);
    // T3 forgot it, as after a restart: the notice goes.
    streams[0].send(null);
    await until("the notice to go", () => setups(helper).length === 2);
    assert.equal(setups(helper)[1], null);
  });
}

{
  const { streams, options } = settingUp([run("r1", 1, "completed")], [setup([stage("setup-script", "running"), stage("agent", "done")])], { worktreePath: TREE });
  await scenario("A setup script that outlives the turn is found on opening.", options, async ({ helper, server }) => {
    await helper.event((event) => event.event === "worktree-setup");
    streams[0].send(setup([stage("setup-script", "failed", { tail: ["boom"] }), stage("agent", "done")], { phase: "done", endedAt: NOW }));
    await until("the end", () => setups(helper).length === 2);
    await until("the watch to end", () => server.interrupts.includes(streams[0].id));
  });
}

{
  const { streams, options } = settingUp([run("r1", 1, "completed")], []);
  await scenario("A thread in its project folder is not watched, and closing one ends its watch.", options, async ({ helper, world, server }) => {
    assert.equal(streams.length, 0);
    world.thread(runEvent(2, run("r2", 2, "preparing")));
    await until("the watch", () => streams.length === 1);
    await helper.request("close", { threadId: "a" });
    await until("the watch to end", () => server.interrupts.includes(streams[0].id));
  });
}

{
  const { options } = settingUp([run("r1", 1, "preparing")], [null]);
  await scenario("A setup is cancelled by thread.", options, async ({ helper, sent }) => {
    assert.deepEqual((await helper.request("worktree-setup-cancel", { threadId: "a" })).result, { cancelled: true });
    assert.deepEqual(sent("worktreeSetup.cancel"), [{ threadId: "a" }]);
  });
}
