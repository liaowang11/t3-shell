#!/usr/bin/env node
// Scripted stand-in for the Anthropic Messages API, for driving the real `claude` CLI in tests.
//   node fake-anthropic.mjs --script FILE --log FILE --port-file FILE [--port N | --port-range LO-HI]
// The script is JSON: { "default": "text", "rules": [RULE...] }. A RULE has
//   "match":    substring of the last user message's text (tool results excluded)
//   "text":     assistant reply, or
//   "toolUse":  { "name": "Bash", "input": {...} } sent first, then "afterTool" text once the
//               matching tool_result comes back (its content is also logged), or
//   "error":    { "status": 400, "type": "invalid_request_error", "message": "..." } returned as an
//               HTTP error instead of a reply (use a non-retryable 4xx to make the run fail, or
//               "retry": false to stop the client from retrying a 429 or 5xx).
//   "noTools":  true limits the rule to requests that offer no tools (titles, summaries); "match"
//               is then optional, so { "noTools": true, "error": {...} } fails every side request.
//   "toolUse" may also be an array, sent as several tool_use blocks in one reply.
//   "then":     [STEP...] replies sent after each tool_result in turn, before "afterTool"; a STEP is
//               { "toolUse": ... } or { "text": "..." }.
//   "capture":  { "NAME": "regex" } read from the first matching request's JSON body (group 1);
//               "{{NAME}}" in any later tool input of the rule is replaced by the captured text.
// Rules with toolUse only match requests that offer tools, so side requests (titles, summaries)
// that quote the prompt fall through to the default reply. Side jobs that offer only
// StructuredOutput (and the DeferredToolPlaceholder) count as offering no tools, except to a rule whose
// toolUse is that StructuredOutput. The script is re-read per request.
// Every request is appended to the log as one JSON line; credentials are never written.
import { createServer } from "node:http";
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";

const args = Object.fromEntries(process.argv.slice(2).reduce((pairs, arg, i, all) =>
  arg.startsWith("--") ? [...pairs, [arg.slice(2), all[i + 1]]] : pairs, []));
const scriptPath = args.script;
const logPath = args.log;
const expectedKey = process.env.FAKE_ANTHROPIC_EXPECT_KEY ?? "";

const readScript = () => {
  try { return JSON.parse(readFileSync(scriptPath, "utf8")); } catch { return { rules: [] }; }
};
const log = (entry) => { if (logPath) appendFileSync(logPath, JSON.stringify({ time: new Date().toISOString(), ...entry }) + "\n"); };

const blocks = (content) => typeof content === "string" ? [{ type: "text", text: content }] : (content ?? []);
const textOf = (content) => blocks(content).filter((b) => b.type === "text").map((b) => b.text).join("\n");
const toolResultText = (block) => typeof block.content === "string" ? block.content : textOf(block.content);

// Values captured per rule index; only "capture" rules keep state between requests.
const captured = new Map();
const fill = (value, vars) => typeof value === "string"
  ? value.replace(/\{\{(\w+)\}\}/g, (all, name) => vars[name] ?? all)
  : Array.isArray(value) ? value.map((item) => fill(item, vars))
  : value && typeof value === "object" ? Object.fromEntries(Object.entries(value).map(([k, v]) => [k, fill(v, vars)]))
  : value;
// Tool ids carry the rule and step index, so the reply to a tool_result needs no other state.
const toolBlocks = (index, step, toolUse, vars) => [toolUse].flat().map((tool) => ({ type: "tool_use",
  id: `toolu_fake_${index}_${step}_${randomUUID().replaceAll("-", "").slice(0, 16)}`,
  name: tool.name, input: fill(tool.input ?? {}, vars) }));

function choose(body) {
  const script = readScript();
  const rules = script.rules ?? [];
  const lastUser = [...(body.messages ?? [])].reverse().find((m) => m.role === "user");
  const lastBlocks = blocks(lastUser?.content);
  for (const block of lastBlocks.filter((b) => b.type === "tool_result")) {
    const [, index, step] = /^toolu_fake_(\d+)_(\d+)_/.exec(block.tool_use_id ?? "") ?? [];
    const rule = index !== undefined && rules[Number(index)];
    if (!rule) continue;
    const next = (rule.then ?? [])[Number(step)];
    const result = { rule: Number(index), toolResult: toolResultText(block), isError: !!block.is_error };
    if (next?.toolUse) {
      return { ...result, phase: `then${step}`,
        content: [...(next.text ? [{ type: "text", text: next.text }] : []),
          ...toolBlocks(index, Number(step) + 1, next.toolUse, captured.get(Number(index)) ?? {})] };
    }
    return { ...result, phase: next ? `then${step}` : "afterTool",
      content: [{ type: "text", text: next?.text ?? rule.afterTool ?? "Done." }] };
  }
  const text = textOf(lastUser?.content);
  // Title and summary jobs offer only StructuredOutput (plus a deferral placeholder); they are side requests.
  const sideTools = new Set(["StructuredOutput", "DeferredToolPlaceholder"]);
  const hasTools = Array.isArray(body.tools) && body.tools.some((tool) => !sideTools.has(tool.name));
  for (const [index, rule] of rules.entries()) {
    if (rule.noTools ? hasTools || (rule.match && !text.includes(rule.match))
      : !rule.match || !text.includes(rule.match)) continue;
    if (rule.toolUse) {
      // A side request still takes a rule whose tools it offers (a scripted StructuredOutput title).
      const offered = new Set((body.tools ?? []).map((tool) => tool.name));
      if (!hasTools && ![rule.toolUse].flat().every((tool) => sideTools.has(tool.name) && offered.has(tool.name))) continue;
      const vars = {};
      const raw = JSON.stringify(body);
      for (const [name, pattern] of Object.entries(rule.capture ?? {})) {
        const found = new RegExp(pattern).exec(raw)?.[1];
        if (found !== undefined) vars[name] = JSON.parse(`"${found}"`);
      }
      captured.set(index, vars);
      return { rule: index, phase: "toolUse", captured: vars, content: [
        ...(rule.text ? [{ type: "text", text: rule.text }] : []), ...toolBlocks(index, 0, completed(rule.toolUse, body.tools), vars)] };
    }
    if (rule.error) return { rule: index, phase: "error", error: rule.error };
    return { rule: index, phase: "text", content: [{ type: "text", text: rule.text ?? "" }] };
  }
  return { rule: null, phase: "default", content: [{ type: "text", text: script.default ?? "Fake reply." }] };
}

// T3 versions ask for different flags in a scripted StructuredOutput; a missing required one is false.
function completed(toolUse, tools = []) {
  if (toolUse.name !== "StructuredOutput") return toolUse;
  const schema = tools.find((tool) => tool.name === toolUse.name)?.input_schema ?? {};
  const missing = (schema.required ?? []).filter((key) => !(key in toolUse.input) && schema.properties?.[key]?.type === "boolean");
  return { ...toolUse, input: { ...toolUse.input, ...Object.fromEntries(missing.map((key) => [key, false])) } };
}

const usage = (output) => ({ input_tokens: 10, output_tokens: output, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 });

function message(body, content) {
  return { id: `msg_fake_${randomUUID()}`, type: "message", role: "assistant", model: body.model ?? "claude-fake",
    content, stop_reason: content.some((b) => b.type === "tool_use") ? "tool_use" : "end_turn",
    stop_sequence: null, usage: usage(5) };
}

function stream(res, body, content) {
  const full = message(body, content);
  res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", connection: "keep-alive",
    "request-id": `req_fake_${randomUUID()}` });
  const send = (event, data) => res.write(`event: ${event}\ndata: ${JSON.stringify({ type: event, ...data })}\n\n`);
  send("message_start", { message: { ...full, content: [], stop_reason: null, usage: usage(1) } });
  content.forEach((block, index) => {
    if (block.type === "text") {
      send("content_block_start", { index, content_block: { type: "text", text: "" } });
      send("ping", {});
      send("content_block_delta", { index, delta: { type: "text_delta", text: block.text } });
    } else {
      send("content_block_start", { index, content_block: { ...block, input: {} } });
      send("content_block_delta", { index, delta: { type: "input_json_delta", partial_json: JSON.stringify(block.input) } });
    }
    send("content_block_stop", { index });
  });
  send("message_delta", { delta: { stop_reason: full.stop_reason, stop_sequence: null }, usage: { output_tokens: 5 } });
  send("message_stop", {});
  res.end();
}

const json = (res, status, value, headers = {}) => {
  res.writeHead(status, { ...headers, "content-type": "application/json", "request-id": `req_fake_${randomUUID()}` });
  res.end(JSON.stringify(value));
};

const server = createServer((req, res) => {
  let raw = "";
  req.on("data", (chunk) => { raw += chunk; });
  req.on("end", () => {
    let body = {};
    try { body = raw ? JSON.parse(raw) : {}; } catch { /* logged as raw */ }
    const path = new URL(req.url, "http://fake").pathname;
    const apiKey = req.headers["x-api-key"];
    const auth = { apiKey: apiKey === undefined ? "absent" : apiKey === expectedKey ? "expected-dummy" : "OTHER",
      authorization: req.headers.authorization === undefined ? "absent" : "present" };
    const entry = { method: req.method, path, auth, userAgent: req.headers["user-agent"],
      anthropicBeta: req.headers["anthropic-beta"], model: body.model, stream: body.stream,
      toolCount: Array.isArray(body.tools) ? body.tools.length : 0,
      toolNames: Array.isArray(body.tools) ? body.tools.map((tool) => tool.name) : [],
      messageCount: Array.isArray(body.messages) ? body.messages.length : 0,
      lastUserText: textOf([...(body.messages ?? [])].reverse().find((m) => m.role === "user")?.content).slice(-2000),
      // Claude Code 2.1.330+ delivers a mid-turn steer as a system-role message in `messages`.
      midTurnText: (body.messages ?? []).filter((m) => m.role === "system").map((m) => textOf(m.content)).join("\n").slice(-2000) };
    if (req.method === "POST" && path === "/v1/messages") {
      const choice = choose(body);
      log({ ...entry, rule: choice.rule, phase: choice.phase, captured: choice.captured, toolResult: choice.toolResult, toolResultIsError: choice.isError,
        reply: choice.content, error: choice.error });
      if (choice.error) {
        return json(res, choice.error.status ?? 400, { type: "error", error: {
          type: choice.error.type ?? "invalid_request_error", message: choice.error.message ?? "fake-anthropic scripted error" } },
          choice.error.retry === false ? { "x-should-retry": "false" } : {});
      }
      return body.stream ? stream(res, body, choice.content) : json(res, 200, message(body, choice.content));
    }
    log({ ...entry, raw: raw.slice(0, 2000) });
    if (req.method === "POST" && path === "/v1/messages/count_tokens") return json(res, 200, { input_tokens: 100 });
    if (req.method === "GET" && path === "/v1/models") {
      return json(res, 200, { data: [], has_more: false, first_id: null, last_id: null });
    }
    if (req.method === "HEAD" || (req.method === "GET" && path === "/")) return json(res, 200, {});
    json(res, 404, { type: "error", error: { type: "not_found_error", message: `fake-anthropic: no route ${req.method} ${path}` } });
  });
});

function listen(ports) {
  const [port, ...rest] = ports;
  server.once("error", (error) => {
    if (error.code === "EADDRINUSE" && rest.length) return listen(rest);
    console.error(`fake-anthropic: ${error.message}`); process.exit(1);
  });
  server.listen(port, "127.0.0.1", () => {
    const actual = server.address().port;
    if (args["port-file"]) writeFileSync(args["port-file"], `${actual}\n`);
    console.error(`fake-anthropic listening on http://127.0.0.1:${actual}`);
  });
}

const [lo, hi] = (args["port-range"] ?? "").split("-").map(Number);
const candidates = args.port !== undefined ? [Number(args.port)]
  : lo && hi ? Array.from({ length: hi - lo + 1 }, (_, i) => lo + i).sort(() => Math.random() - 0.5) : [0];
listen(candidates);
for (const signal of ["SIGTERM", "SIGINT"]) process.on(signal, () => { server.close(() => process.exit(0)); server.closeAllConnections(); });
