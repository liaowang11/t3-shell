// A stand-in for the `codex` CLI, just enough for stock T3's Codex provider probe to report the
// instance ready with a model catalog. It runs one kind of turn: whatever the prompt, it proposes
// to change src/a.el, asks for approval unless the thread runs unattended, and does as it is told
// (tests/stock/shell-file-approval.el).
//
//   node tests/stock/fake-codex.mjs app-server [-c ...]   # newline-delimited JSON-RPC on stdio
//   node tests/stock/fake-codex.mjs --version
//
// Stock's probe (apps/server/src/provider/CodexProvider.ts) sends initialize, then account/read,
// then model/list, skills/list and config/read. The account is an API key, so the probe does not
// wait for a ChatGPT models_cache.json. Every other request gets a JSON-RPC error; notifications
// are ignored. fake-provider.sh points the codex instance's binaryPath at a wrapper that runs this
// file when FAKE_PROVIDER_CODEX=1. The catalog: fake-codex-main (default) and fake-codex-mini.
import { randomUUID } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const VERSION = "0.999.0";
const args = process.argv.slice(2);
if (args[0] === "--version") {
  process.stdout.write(`codex-cli ${VERSION}\n`);
  process.exit(0);
}
if (args[0] !== "app-server") process.exit(0);

const efforts = ["low", "medium", "high"].map((reasoningEffort) => ({ reasoningEffort, description: reasoningEffort }));
const model = (slug, displayName, isDefault) => ({
  id: slug, model: slug, displayName, description: `${displayName} (fixture)`, hidden: false, isDefault,
  defaultReasoningEffort: "medium", supportedReasoningEfforts: efforts, inputModalities: ["text"],
});
const home = path.resolve(process.env.CODEX_HOME || path.join(os.homedir(), ".codex"));
const results = {
  initialize: () => ({
    userAgent: `fake_codex/${VERSION} (fixture)`, codexHome: home,
    platformFamily: process.platform === "win32" ? "windows" : "unix",
    platformOs: process.platform === "darwin" ? "macos" : process.platform,
  }),
  "account/read": () => ({ account: { type: "apiKey" }, requiresOpenaiAuth: false }),
  "model/list": () => ({ data: [model("fake-codex-main", "Fake Codex Main", true),
                                model("fake-codex-mini", "Fake Codex Mini", false)], nextCursor: null }),
  "skills/list": (params) => ({ data: (params?.cwds ?? [process.cwd()]).map((cwd) => ({ cwd, errors: [], skills: [] })) }),
};
const write = (message) => process.stdout.write(`${JSON.stringify(message)}\n`);
const notify = (method, params) => write({ method, params, emittedAtMs: Date.now() });
const seconds = () => Math.floor(Date.now() / 1000);

const threads = new Map();
const threadResult = (params) => {
  const id = params?.threadId ?? randomUUID(), cwd = params?.cwd ?? process.cwd(), now = seconds();
  const slug = params?.model ?? "fake-codex-main";
  threads.set(id, { cwd });
  return {
    thread: {
      id, sessionId: id, extra: null, forkedFromId: null, parentThreadId: null, preview: "", ephemeral: false, section: null,
      sectionEnteredAt: null, projectId: null, historyMode: "paginated", modelProvider: "openai", model: slug,
      reasoningEffort: null, createdAt: now, updatedAt: now, recencyAt: now, status: { type: "idle" }, path: null, cwd,
      cliVersion: VERSION, source: "vscode", threadSource: null, agentNickname: null, agentRole: null, gitInfo: null,
      name: null, turns: [], environments: [],
    },
    model: slug, modelProvider: "openai", serviceTier: null, cwd, runtimeWorkspaceRoots: [cwd], instructionSources: [],
    approvalPolicy: params?.approvalPolicy ?? "on-request", approvalsReviewer: "user",
    sandbox: { type: "readOnly", networkAccess: false }, activePermissionProfile: null, reasoningEffort: null,
    multiAgentMode: "explicitRequestOnly",
  };
};
results["thread/start"] = threadResult;
results["thread/resume"] = threadResult;
results["thread/name/set"] = () => ({});
results["thread/unsubscribe"] = () => ({ status: "unsubscribed" });
results["config/read"] = () => ({ config: {}, origins: {} });
results["mcpServerStatus/list"] = () => ({ data: [], nextCursor: null });

const answers = new Map(); // our request id → function of the client's result
let requests = 0;
const ask = (method, params) => new Promise((resolve) => {
  const id = `ask-${++requests}`;
  answers.set(id, resolve);
  write({ id, method, params });
});

const runTurn = async (threadId, turnId, unattended) => {
  const file = path.join(threads.get(threadId)?.cwd ?? process.cwd(), "src/a.el");
  const turn = (status) => ({ id: turnId, items: [], itemsView: "notLoaded", status, error: null, startedAt: seconds(),
    completedAt: status === "inProgress" ? null : seconds(), durationMs: status === "inProgress" ? null : 1 });
  const item = (what, value) => notify(`item/${what}`, { item: value, threadId, turnId,
    [what === "started" ? "startedAtMs" : "completedAtMs"]: Date.now() });
  notify("turn/started", { threadId, turn: turn("inProgress") });
  const before = readFileSync(file, "utf8");
  const change = { type: "fileChange", id: `change-${randomUUID()}`, changes: [{ path: file, kind: { type: "update", move_path: null },
    diff: "@@ -1,2 +1,2 @@\n (defun one ()\n-  1)\n+  \"One, as a word.\")\n" }] };
  item("started", { ...change, status: "inProgress" });
  const { decision } = unattended ? { decision: "accept" } : await ask("item/fileChange/requestApproval",
    { threadId, turnId, itemId: change.id, startedAtMs: Date.now(), reason: "The word reads better.", grantRoot: null });
  const accepted = String(decision).startsWith("accept");
  if (accepted) writeFileSync(file, before.replace("  1)", '  "One, as a word.")'));
  item("completed", { ...change, status: accepted ? "completed" : "declined" });
  const message = { type: "agentMessage", id: `msg-${randomUUID()}`, phase: "final_answer", memoryCitation: null, delivery: null,
    questions: null };
  item("started", { ...message, text: "" });
  item("completed", { ...message, text: accepted ? "CODEX-CHANGED the file." : "CODEX-LEFT the file alone." });
  notify("turn/completed", { threadId, turn: turn("completed") });
};
results["turn/start"] = (params) => {
  const id = randomUUID();
  setImmediate(() => runTurn(params.threadId, id, params.approvalPolicy === "never"));
  return { turn: { id, items: [], itemsView: "notLoaded", status: "inProgress", error: null, startedAt: null,
    completedAt: null, durationMs: null } };
};

let rest = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  rest += chunk;
  const lines = rest.split("\n");
  rest = lines.pop() ?? "";
  for (const line of lines) {
    if (!line.trim()) continue;
    let message;
    try { message = JSON.parse(line); } catch { continue; }
    if (message.method === undefined && answers.has(message.id)) {
      const answer = answers.get(message.id);
      answers.delete(message.id);
      answer(message.result ?? { decision: "decline" });
      continue;
    }
    if (typeof message.method !== "string" || message.id === undefined) continue;
    const result = results[message.method];
    write(result ? { id: message.id, result: result(message.params) }
      : { id: message.id, error: { code: -32601, message: `fake codex does not implement ${message.method}` } });
  }
});
process.stdin.on("end", () => process.exit(0));
