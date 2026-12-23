#!/usr/bin/env node
// An MCP server over HTTP on 127.0.0.1 that wants an OAuth sign-in and approves every one.
//   node fake-mcp-oauth.mjs PORT-FILE
// GET /authorize redirects at once with a code, as a browser would be after "Approve".
// GET /revoke ends every sign-in, so the next call needs a new one.
import { createServer } from "node:http";
import { writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";

const tokens = new Set(), codes = new Set();
let base;
const json = (res, status, value, headers = {}) => {
  res.writeHead(status, { "content-type": "application/json", ...headers });
  res.end(value === undefined ? "" : JSON.stringify(value));
};
const server = createServer((req, res) => {
  let body = "";
  req.on("data", (chunk) => { body += chunk; });
  req.on("end", () => {
    const url = new URL(req.url, base);
    if (url.pathname.startsWith("/.well-known/oauth-protected-resource"))
      return json(res, 200, { resource: `${base}/mcp`, authorization_servers: [base] });
    if (url.pathname.startsWith("/.well-known/"))
      return json(res, 200, { issuer: base, authorization_endpoint: `${base}/authorize`, token_endpoint: `${base}/token`,
        registration_endpoint: `${base}/register`, response_types_supported: ["code"], grant_types_supported: ["authorization_code"],
        code_challenge_methods_supported: ["S256"], token_endpoint_auth_methods_supported: ["none"] });
    if (url.pathname === "/register") return json(res, 201, { ...JSON.parse(body), client_id: "fixture-client" });
    if (url.pathname === "/authorize") {
      const code = randomUUID(), back = new URL(url.searchParams.get("redirect_uri"));
      codes.add(code);
      back.searchParams.set("code", code);
      if (url.searchParams.has("state")) back.searchParams.set("state", url.searchParams.get("state"));
      res.writeHead(302, { location: back.href });
      return res.end();
    }
    if (url.pathname === "/token") {
      if (!codes.delete(new URLSearchParams(body).get("code"))) return json(res, 400, { error: "invalid_grant" });
      const token = randomUUID();
      tokens.add(token);
      return json(res, 200, { access_token: token, token_type: "Bearer", expires_in: 3600 });
    }
    if (url.pathname === "/revoke") { tokens.clear(); return json(res, 200, {}); }
    if (url.pathname !== "/mcp") return json(res, 404, { error: "not_found" });
    if (!tokens.has((req.headers.authorization ?? "").replace(/^Bearer /, "")))
      return json(res, 401, { error: "invalid_token" },
        { "www-authenticate": `Bearer resource_metadata="${base}/.well-known/oauth-protected-resource"` });
    if (req.method !== "POST") return json(res, 405, { error: "method_not_allowed" });
    const message = JSON.parse(body);
    if (message.id === undefined) return json(res, 202);
    const result = message.method === "initialize"
      ? { protocolVersion: message.params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: "fixture", version: "1" } }
      : message.method === "tools/list" ? { tools: [{ name: "ping", description: "Ping", inputSchema: { type: "object" } }] }
        : message.method === "tools/call" ? { content: [{ type: "text", text: "pong" }] } : {};
    return json(res, 200, { jsonrpc: "2.0", id: message.id, result });
  });
});
server.listen(0, "127.0.0.1", () => { base = `http://127.0.0.1:${server.address().port}`; writeFileSync(process.argv[2], base); });
