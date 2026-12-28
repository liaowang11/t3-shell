// T3's workflow runs through the built helper, against an in-process stand-in for T3.
import assert from "node:assert/strict";
import { environment, startHelper, startServer, TOKEN } from "./fixture-server.mjs";

const at = (minute) => `2026-12-28T10:${String(minute).padStart(2, "0")}:00.000Z`;
const run = (runId, status, fields = {}) => ({ runId, workflow: "release", version: 1, title: `Run ${runId}`, status, detail: null,
  result: null, pauses: 0, retired: false, resumesAt: null, parentRunId: null, parentStep: null, startedAt: at(1), updatedAt: at(2), endedAt: null, ...fields });
const step = (name, kind, fields = {}) => ({ name, kind, status: "completed", attempts: 1, detail: null, threadId: null, environmentId: null,
  result: null, said: null, startedAt: at(1), endedAt: at(2), ...fields });

const question = { runId: "child", name: "ship", askedAt: at(3), thread: { threadId: "th-agent", environmentId: null },
  request: { title: "Ship 1.2?", choices: ["Ship", "Hold"], choiceDetails: [{ value: "Hold", description: "Keeps the branch", requireReason: true }],
    data: { body: "Three **fixes**." }, links: [{ label: "Notes", url: "https://example.org/notes" }, { label: "bad", url: "javascript:1" }] } };
const runs = [
  run("done", "completed", { endedAt: at(9), result: { shipped: "1.1" } }),
  run("sleeps", "waiting", { detail: "sleep nightly", updatedAt: at(4) }),
  run("parent", "waiting", { detail: "child", updatedAt: at(3) }),
  run("child", "waiting", { parentRunId: "parent", parentStep: "sub", workflow: "sub", title: "Sub run" }),
  run("broken", "paused", { detail: "step build failed\nstack", updatedAt: at(8) }),
  run("quiet", "skipped", { endedAt: at(9) }),
];
const definitions = { directory: "/srv/.t3/workflows", single: false, problems: [], revision: 1, problem: null, files: [
  { name: "release.ts", source: "export default 1;\n", workflows: ["release@1"], problems: [{ message: "Unexpected token", line: 4 }] }] };

async function scenario(name, { settings = { workflowsEnabled: true }, version = "0.1.18", permissions = ["orchestration:read", "orchestration:operate", "filesystem:read"], rpc = () => false }, test) {
  const server = await startServer({ permissions, settings, descriptor: { ...environment, serverVersion: version },
    rpc(frame, send, reply, fail) {
      const { tag, payload } = frame;
      if (rpc(frame, send, reply, fail)) return true;
      if (tag === "workflows.counts") send({ needsYou: 2, active: 4, total: 6 });
      else if (tag === "workflows.subscribe") send({ workflows: [{ name: "release", version: 1, triggers: ["daily at 09:00"] }], runs, questions: [question] });
      else if (tag === "workflows.getDefinition") reply(definitions);
      else if (tag === "workflows.get" && payload.runId === "parent") reply({ run: runs[2], references: [{ kind: "pullRequest", key: "k", title: "Release", state: "open", url: "https://github.com/acme/app/pull/4",
        address: { projectId: "p", host: "github.com", repository: "acme/app", number: 4 }, steps: [], origin: "step" }], children: [runs[3]], steps: [
        step("notes", "step", { endedAt: at(1), result: "3 fixes" }),
        step("review", "agent", { threadId: "th-agent", said: "Looks good.", result: { approved: true } }),
        step("approve", "ask", { result: { choice: "Yes", reason: "tested", answeredBy: "Emacs" } }),
        step("build", "step", { status: "failed", attempts: 3, detail: "exit 1" }),
        step("sub/start", "step", { endedAt: at(1) }), step("sub", "wait", { status: "running", endedAt: null })] });
      else if (tag === "workflows.get") fail({ _tag: "WorkflowRequestError", message: `Workflow run ${payload.runId} was not found.` });
      else if (["workflows.answer", "workflows.resume", "workflows.cancel"].includes(tag)) reply(null);
      else return false;
      return true;
    } });
  const helper = startHelper();
  try {
    const connected = await helper.request("connect", { url: server.origin, token: TOKEN });
    assert.equal(connected.error, undefined, `${name}: ${connected.error}`);
    await test({ helper, sent: (tag) => server.calls.filter((call) => call.tag === tag).map((call) => call.payload) });
    console.log(name);
  } finally { helper.stop(); await server.stop(); }
}

await scenario("Runs that wait on a person come first, with the question of a run they invoked.", {}, async ({ helper }) => {
  const { result } = await helper.request("workflows");
  assert.deepEqual(result.runs.map(({ runId, section, state, now }) => [runId, section, state, now]), [
    ["broken", "needs-you", "Paused", "step build failed"], ["parent", "needs-you", "Needs you", "Sub run: Asks: Ship 1.2?"],
    ["sleeps", "running", "Sleeping", "Sleeping at nightly"], ["done", "finished", "Done", "shipped: 1.1"]]);
  assert.deepEqual(result.runs[1].questions, [{ runId: "child", name: "ship", run: "Sub run", title: "Ship 1.2?", body: "Three **fixes**.",
    choices: [{ value: "Ship", description: null, requireReason: false }, { value: "Hold", description: "Keeps the branch", requireReason: true }],
    links: [{ label: "Notes", url: "https://example.org/notes" }], askedAt: at(3), thread: { threadId: "th-agent", environmentId: null } }]);
  assert.deepEqual([result.runs[0].canResume, result.runs[0].canCancel, result.runs[3].canCancel, result.skipped], [true, true, false, 1]);
  assert.deepEqual(result.definitions, { directory: "/srv/.t3/workflows", problems: [], files: [{ name: "release.ts", workflows: ["release@1"], problems: ["line 4: Unexpected token"] }] });
  assert.deepEqual(result.workflows, [{ name: "release", triggers: ["daily at 09:00"] }]);
});

await scenario("The number of runs that wait is told without being asked for.", {}, async ({ helper }) => {
  assert.deepEqual(await helper.event(({ event }) => event === "workflow-counts"), { event: "workflow-counts", needsYou: 2, active: 4 });
});

await scenario("One run tells its steps and what they said.", {}, async ({ helper }) => {
  const { result } = await helper.request("workflow-run", { runId: "parent" });
  assert.deepEqual(result.steps.map(({ kind, name, status, told, thread, childRunId }) => [kind, name, status, told, thread?.threadId ?? null, childRunId ?? null]), [
    ["quick", "notes", "completed", "", null, null],
    ["agent", "review", "completed", "Looks good.\napproved: yes", "th-agent", null],
    ["ask", "approve", "completed", "Yes: tested (Emacs)", null, null],
    ["step", "build", "failed", "exit 1", null, null],
    ["run", "Sub run", "running", "", null, "child"]]);
  assert.equal(result.steps[1].time, "1m 0s");
  assert.equal(result.questions[0].name, "ship");
  assert.deepEqual(result.references, [{ label: "#4", title: "Release", state: "open", url: "https://github.com/acme/app/pull/4", threadId: null }]);
  assert.equal((await helper.request("workflow-run", { runId: "gone" })).error, "Workflow run gone was not found.");
});

await scenario("An answer, a resume and a cancellation reach T3.", {}, async ({ helper, sent }) => {
  assert.equal((await helper.request("workflow-answer", { runId: "child", name: "ship", choice: "Hold", reason: " later " })).error, undefined);
  assert.equal((await helper.request("workflow-answer", { runId: "child", name: "ship", choice: "Ship", reason: "" })).error, undefined);
  assert.deepEqual(sent("workflows.answer"), [{ runId: "child", name: "ship", choice: "Hold", reason: "later" }, { runId: "child", name: "ship", choice: "Ship" }]);
  await helper.request("workflow-resume", { runId: "broken" });
  await helper.request("workflow-cancel", { runId: "broken" });
  assert.deepEqual([sent("workflows.resume"), sent("workflows.cancel")], [[{ runId: "broken" }], [{ runId: "broken" }]]);
});

await scenario("T3's own refusal is shown, and any other failure in plain words.", {
  rpc({ tag, payload }, _send, _reply, fail) {
    if (tag !== "workflows.answer") return false;
    fail(payload.name === "ship" ? { _tag: "WorkflowRequestError", message: "Nobody asks this any more." }
      : { _tag: "EnvironmentAuthorizationError", message: "raw detail", requiredScope: "orchestration:operate" });
    return true;
  },
}, async ({ helper }) => {
  assert.equal((await helper.request("workflow-answer", { runId: "child", name: "ship", choice: "Ship" })).error, "Nobody asks this any more.");
  assert.match((await helper.request("workflow-answer", { runId: "child", name: "other", choice: "Ship" })).error, /could not confirm the answer/);
});

await scenario("A server with workflows off says so, and nothing is read.", { settings: { workflowsEnabled: false } }, async ({ helper, sent }) => {
  assert.deepEqual((await helper.request("workflows")).result, { enabled: false });
  assert.deepEqual(sent("workflows.subscribe"), []);
});

await scenario("Runs are listed without the right to read the definitions.", {
  rpc({ tag }, _send, _reply, fail) {
    if (tag !== "workflows.getDefinition") return false;
    fail({ _tag: "EnvironmentAuthorizationError", message: "raw detail", requiredScope: "filesystem:read" });
    return true;
  },
}, async ({ helper }) => {
  const { result } = await helper.request("workflows");
  assert.equal(result.definitions, null);
  assert.equal(result.runs.length, 4);
});

await scenario("A server older than workflows is asked for nothing.", { version: "0.1.11", settings: {} }, async ({ helper, sent }) => {
  assert.match((await helper.request("workflow-resume", { runId: "x" })).error, /0\.1\.14 or later/);
  assert.deepEqual(sent("workflows.counts"), []);
});
console.log("Workflow runs suite passed.");
