// A stand-in for T3 Connect: its OAuth sign-in server and its relay, as T3's CliTokenManager.ts and
// the relay's Api.ts expect and answer.  Made-up accounts only; nothing here talks to T3.
// As a program it prints its addresses as JSON and reads the machines from a JSON file at each request:
//   node tests/fake-t3-connect.mjs MACHINES.json
import { readFileSync } from "node:fs";
import http from "node:http";
import { randomUUID } from "node:crypto";

export const CLIENT_ID = "fixture-client";
const DEVICE_GRANT = "urn:ietf:params:oauth:grant-type:device_code";
const SCOPE = "openid profile email offline_access";

const machine = ({ id, label, url }) => ({ environmentId: id, label, linkedAt: "2026-12-08T00:00:00.000Z",
  endpoint: { httpBaseUrl: url, wsBaseUrl: url.replace(/^http/, "ws"), providerKind: "cloudflare_tunnel" } });

function serve(handler) {
  const server = http.createServer(async (request, response) => {
    let body = "";
    for await (const chunk of request) body += chunk;
    const json = (status, value) => {
      response.writeHead(status, { "content-type": "application/json" });
      response.end(JSON.stringify(value));
    };
    await handler({ path: `${request.method} ${request.url}`, headers: request.headers, form: Object.fromEntries(new URLSearchParams(body)), json });
  });
  const listen = (port) => new Promise((resolve) => server.listen(port, "127.0.0.1", () => resolve(server.address().port)));
  return { listen, stop: () => new Promise((resolve) => { server.close(resolve); server.closeAllConnections(); }) };
}

// `answers` are what the next polls of the device code get; the last one repeats.
export async function startFakeConnect(options = {}) {
  const state = { answers: ["approved"], interval: 0.05, expiresIn: 600, tokenLife: 3600, refresh: "rotate", machines: [], status: 200,
    calls: [], polls: [], secrets: [], hold: undefined, ...options };
  const access = new Set();
  let refreshToken, device;
  const secret = (kind) => { const value = `${kind}_${randomUUID()}`; state.secrets.push(value); return value; };
  const issue = () => {
    const token = secret("oat");
    access.add(token);
    refreshToken = secret("ort");
    const claims = Buffer.from(JSON.stringify({ sub: "user_fixture", email: "ana@example.invalid" })).toString("base64url");
    return { access_token: token, refresh_token: refreshToken, id_token: `e30.${claims}.sig`, expires_in: state.tokenLife, token_type: "Bearer", scope: SCOPE };
  };

  const issuer = serve(async ({ path, form, json }) => {
    state.calls.push(path);
    if (form.client_id !== CLIENT_ID) return json(401, { error: "invalid_client", error_description: "PRIVATE detail" });
    if (path === "POST /oauth/device_authorization") {
      if (form.scope !== SCOPE) return json(400, { error: "invalid_scope" });
      const code = device = secret("dc");
      await state.hold?.("device");
      const page = `${state.issuer}/activate`;
      return json(200, { device_code: code, user_code: "WDJB-MJHT", verification_uri: page,
        verification_uri_complete: `${page}?user_code=WDJB-MJHT`, expires_in: state.expiresIn, interval: state.interval });
    }
    if (path !== "POST /oauth/token") return json(404, {});
    if (form.grant_type === DEVICE_GRANT) {
      state.polls.push(Date.now());
      if (form.device_code !== device) return json(400, { error: "invalid_grant" });
      const answer = state.answers.length > 1 ? state.answers.shift() : state.answers[0];
      if (answer === "approved") return json(200, issue());
      return typeof answer === "number" ? json(answer, { message: "PRIVATE detail" }) : json(400, { error: answer, error_description: "PRIVATE detail" });
    }
    if (form.grant_type === "refresh_token") {
      await state.hold?.("refresh");
      if (state.refresh === "down") return json(503, {});
      // A refresh token works once: Clerk hands out the next one with each renewal.
      if (state.refresh === "refuse" || form.refresh_token !== refreshToken) return json(400, { error: "invalid_grant" });
      return json(200, issue());
    }
    return json(400, { error: "unsupported_grant_type" });
  });

  const invalid = (json) => json(401, { _tag: "RelayAuthInvalidError", code: "auth_invalid", reason: "invalid_bearer", traceId: "trace" });
  const relay = serve(async ({ path, headers, form, json }) => {
    state.calls.push(path);
    if (path === "GET /v1/environments") {
      await state.hold?.("list");
      if (state.status !== 200) return json(state.status, { message: "PRIVATE detail" });
      if (!access.has(headers.authorization?.replace(/^Bearer /, ""))) return invalid(json);
      return json(200, { environments: state.machines.map(machine) });
    }
    // The exchange takes a browser session's token only.  An OAuth token, which is all that a
    // device code gives, is refused by its type, valid or not.
    if (path === "POST /v1/client/dpop-token") {
      return form.subject_token?.startsWith("oat_") || !form.subject_token ? invalid(json) : json(501, {});
    }
    // Status and connect take the exchanged token only.
    return invalid(json);
  });

  state.issuer = `http://127.0.0.1:${await issuer.listen(0)}`;
  const relayPort = await relay.listen(0);
  state.relay = `http://127.0.0.1:${relayPort}`;
  return Object.assign(state, {
    settings: { issuer: state.issuer, relayUrl: state.relay, clientId: CLIENT_ID },
    revoke: () => access.clear(),
    relayDown: relay.stop,
    stop: () => Promise.all([issuer.stop(), relay.stop()]),
  });
}

if (import.meta.main) {
  const fake = await startFakeConnect({ interval: 1, answers: ["authorization_pending", "approved"] });
  Object.defineProperty(fake, "machines", { get: () => JSON.parse(readFileSync(process.argv[2], "utf8")) });
  console.log(JSON.stringify(fake.settings));
}
