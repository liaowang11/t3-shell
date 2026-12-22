#!/usr/bin/env node
// A minimal ACP (v1) agent on stdio for stock T3's acpRegistry driver: line-delimited JSON-RPC.
//   node stub-acp.mjs STATE.json [LOG.jsonl]
// STATE.json holds {"sessions": [{sessionId, title, updatedAt, history: [{role, text}]}]}; it is
// re-read per request and rewritten on session/delete, because T3 spawns a fresh agent process
// for each management call. session/list reports every session in the requested cwd;
// session/load replays a session's history as session/update notifications. Each request is
// appended to LOG (method and params) so a scenario can see what T3 sent. A prompt starts a turn
// that reports a change to src/a.el with its diff, asks permission and does as it is told
// (tests/stock/shell-file-approval.el), or, asked for a picture, one that returns an image
// (tests/stock/shell-output.el).
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { createInterface } from "node:readline";

const [statePath, logPath] = process.argv.slice(2);
if (!statePath) { process.stderr.write("usage: stub-acp.mjs STATE.json [LOG.jsonl]\n"); process.exit(2); }
const readState = () => JSON.parse(readFileSync(statePath, "utf8"));
const send = (message) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\n");
const update = (sessionId, update) => send({ method: "session/update", params: { sessionId, update } });
let probeSessions = 0;
const folders = new Map(); // session id → its directory

const answers = new Map(); // our request id → function of the client's result
const ask = (method, params) => new Promise((resolve) => {
  const id = `ask-${answers.size + 1}-${Date.now()}`;
  answers.set(id, resolve);
  send({ id, method, params });
});

const changeFile = async (sessionId) => {
  const file = path.join(folders.get(sessionId) ?? process.cwd(), "src/a.el");
  const oldText = readFileSync(file, "utf8"), newText = oldText.replace("  1)", '  "One, as a word.")');
  const toolCallId = `edit-${Date.now()}`;
  const call = { toolCallId, title: "Edit src/a.el", kind: "edit", locations: [{ path: file }],
    content: [{ type: "diff", path: file, oldText, newText }] };
  update(sessionId, { sessionUpdate: "tool_call", ...call, status: "pending" });
  const { outcome } = await ask("session/request_permission", { sessionId, toolCall: call, options: [
    { optionId: "yes", name: "Allow", kind: "allow_once" }, { optionId: "always", name: "Always allow", kind: "allow_always" },
    { optionId: "no", name: "Reject", kind: "reject_once" }] });
  const accepted = outcome?.outcome === "selected" && outcome.optionId !== "no";
  if (accepted) writeFileSync(file, newText);
  update(sessionId, { sessionUpdate: "tool_call_update", toolCallId, status: accepted ? "completed" : "failed" });
  update(sessionId, { sessionUpdate: "agent_message_chunk", messageId: `m-${Date.now()}`,
    content: { type: "text", text: accepted ? "AGENT-CHANGED the file." : "AGENT-LEFT the file alone." } });
  return { stopReason: "end_turn" };
};

const takePicture = (sessionId) => {
  const toolCallId = `picture-${Date.now()}`;
  const data = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";
  update(sessionId, { sessionUpdate: "tool_call", toolCallId, title: "take_screenshot", kind: "other", status: "pending" });
  update(sessionId, { sessionUpdate: "tool_call_update", toolCallId, status: "completed",
    rawOutput: { content: [{ type: "text", text: "The page now:" }, { type: "image", mimeType: "image/png", data }] } });
  update(sessionId, { sessionUpdate: "agent_message_chunk", messageId: `m-${Date.now()}`,
    content: { type: "text", text: "PICTURE-DONE" } });
  return { stopReason: "end_turn" };
};

const handlers = {
  initialize: () => ({
    protocolVersion: 1,
    agentInfo: { name: "t3-shell-stub-acp", version: "0.0.1" },
    agentCapabilities: { loadSession: true, sessionCapabilities: { list: {}, delete: {} } },
    authMethods: [],
  }),
  "session/prompt": ({ sessionId, prompt }) =>
    JSON.stringify(prompt).includes("picture") ? takePicture(sessionId) : changeFile(sessionId),
  "session/new": ({ cwd }) => {
    const { models, modes, configOptions } = readState();
    const sessionId = `stub-probe-${process.pid}-${++probeSessions}`;
    folders.set(sessionId, cwd);
    return {
      sessionId,
      ...(models ? { models } : {}),
      ...(modes ? { modes } : {}),
      ...(configOptions ? { configOptions } : {}),
    };
  },
  "session/list": ({ cwd }) => ({
    sessions: readState().sessions.map(({ sessionId, title, updatedAt }) =>
      ({ sessionId, cwd, title, updatedAt })),
  }),
  "session/load": ({ sessionId }) => {
    const session = readState().sessions.find((s) => s.sessionId === sessionId);
    if (!session) throw { code: -32002, message: `Unknown session ${sessionId}` };
    session.history.forEach(({ role, text }, index) =>
      update(sessionId, { sessionUpdate: role === "user" ? "user_message_chunk" : "agent_message_chunk",
        messageId: `${sessionId}-${index}`, content: { type: "text", text } }));
    return {};
  },
  "session/delete": ({ sessionId }) => {
    // The probe deletes its own throwaway session; only listed ids change the state.
    const state = readState();
    const kept = state.sessions.filter((s) => s.sessionId !== sessionId);
    if (kept.length !== state.sessions.length) writeFileSync(statePath, JSON.stringify({ ...state, sessions: kept }, null, 2));
    return {};
  },
  "session/close": () => ({}),
  "session/cancel": () => undefined,
};

createInterface({ input: process.stdin }).on("line", async (line) => {
  if (!line.trim()) return;
  let message;
  try { message = JSON.parse(line); } catch { return; }
  if (logPath) appendFileSync(logPath, JSON.stringify({ pid: process.pid, method: message.method,
    id: message.id, params: message.params }) + "\n");
  if (message.method === undefined) {
    answers.get(message.id)?.(message.result ?? {});
    answers.delete(message.id);
    return;
  }
  const handler = handlers[message.method];
  if (message.id === undefined) { if (handler) try { handler(message.params ?? {}); } catch { /* notification */ } return; }
  if (!handler) { send({ id: message.id, error: { code: -32601, message: `Method not found: ${message.method}` } }); return; }
  try { send({ id: message.id, result: (await handler(message.params ?? {})) ?? null }); }
  catch (error) { send({ id: message.id, error: error.code ? error : { code: -32603, message: String(error) } }); }
});
