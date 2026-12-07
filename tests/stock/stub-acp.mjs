#!/usr/bin/env node
// A minimal ACP (v1) agent on stdio for stock T3's acpRegistry driver: line-delimited JSON-RPC.
//   node stub-acp.mjs STATE.json [LOG.jsonl]
// STATE.json holds {"sessions": [{sessionId, title, updatedAt, history: [{role, text}]}]}; it is
// re-read per request and rewritten on session/delete, because T3 spawns a fresh agent process
// for each management call. session/list reports every session in the requested cwd;
// session/load replays a session's history as session/update notifications. Each request is
// appended to LOG (method and params) so a scenario can see what T3 sent.
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
import { createInterface } from "node:readline";

const [statePath, logPath] = process.argv.slice(2);
if (!statePath) { process.stderr.write("usage: stub-acp.mjs STATE.json [LOG.jsonl]\n"); process.exit(2); }
const readState = () => JSON.parse(readFileSync(statePath, "utf8"));
const send = (message) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\n");
const update = (sessionId, update) => send({ method: "session/update", params: { sessionId, update } });
let probeSessions = 0;

const handlers = {
  initialize: () => ({
    protocolVersion: 1,
    agentInfo: { name: "t3-shell-stub-acp", version: "0.0.1" },
    agentCapabilities: { loadSession: true, sessionCapabilities: { list: {}, delete: {} } },
    authMethods: [],
  }),
  "session/new": () => {
    const { models, modes, configOptions } = readState();
    return {
      sessionId: `stub-probe-${process.pid}-${++probeSessions}`,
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

createInterface({ input: process.stdin }).on("line", (line) => {
  if (!line.trim()) return;
  let message;
  try { message = JSON.parse(line); } catch { return; }
  if (logPath) appendFileSync(logPath, JSON.stringify({ pid: process.pid, method: message.method,
    id: message.id, params: message.params }) + "\n");
  if (message.method === undefined) return; // a response to a request we never send
  const handler = handlers[message.method];
  if (message.id === undefined) { if (handler) try { handler(message.params ?? {}); } catch { /* notification */ } return; }
  if (!handler) { send({ id: message.id, error: { code: -32601, message: `Method not found: ${message.method}` } }); return; }
  try { send({ id: message.id, result: handler(message.params ?? {}) ?? null }); }
  catch (error) { send({ id: message.id, error: error.code ? error : { code: -32603, message: String(error) } }); }
});
