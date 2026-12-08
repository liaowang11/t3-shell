// Unit and wire tests for DPoP proof generation, pairing link formats,
// file storage hardening, single-flight 401 renewal, clock skew, and revocation.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, createPublicKey, verify } from "node:crypto";
import { chmodSync, existsSync, lstatSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import http from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const THREAD_ID = "th-dpop-fixture";
const NOW = "2026-12-08T00:00:00.000Z";

let currentEnvironmentId = "env-dpop-1";
let capabilities = { repositoryIdentity: false, accessTokenRenewal: true };
let activeToken = "dpop-access-1";
let activeThumbprint = null;
let ticketCount = 0;
let tokenExchangeCount = 0;
let tokenRenewCount = 0;
let renewalBarrier;
let failTranscriptUnauthorizedOnce = false;
let rejectTokenUntilRenewed = null;
let transcriptErrorMode = null; // null | "time_window"
let failAllAuth = false;
const capturedProofs = [];
const seenJtis = new Set();
const sockets = new Set();

function sha256Base64Url(text) {
  return createHash("sha256").update(text, "utf8").digest("base64url");
}

function jwkThumbprint(jwk) {
  return sha256Base64Url(JSON.stringify({ crv: jwk.crv, kty: jwk.kty, x: jwk.x, y: jwk.y }));
}

function verifyDpopProof(proof, { method, url, expectedAth, expectedThumbprint }) {
  assert.equal(typeof proof, "string", "DPoP proof must be a string");
  const parts = proof.split(".");
  assert.equal(parts.length, 3, "DPoP proof must be compact JWS");
  const header = JSON.parse(Buffer.from(parts[0], "base64url").toString("utf8"));
  const payload = JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8"));
  const sig = Buffer.from(parts[2], "base64url");

  assert.equal(header.typ, "dpop+jwt");
  assert.equal(header.alg, "ES256");
  assert.equal(header.jwk?.kty, "EC");
  assert.equal(header.jwk?.crv, "P-256");
  assert.equal("d" in header.jwk, false, "Private member d must never appear in DPoP header");
  assert.equal(sig.length, 64, "ES256 DPoP signature must be raw IEEE P1363 64 bytes");

  const key = createPublicKey({ key: header.jwk, format: "jwk" });
  const ok = verify(
    "sha256",
    Buffer.from(`${parts[0]}.${parts[1]}`, "utf8"),
    { key, dsaEncoding: "ieee-p1363" },
    sig,
  );
  assert.equal(ok, true, "DPoP proof ECDSA P-256 IEEE P1363 signature must verify");

  const thumbprint = jwkThumbprint(header.jwk);
  if (expectedThumbprint) assert.equal(thumbprint, expectedThumbprint);

  const normalized = new URL(url);
  normalized.search = "";
  normalized.hash = "";
  assert.equal(payload.htm, method.toUpperCase());
  assert.equal(payload.htu, normalized.toString());
  assert.equal(typeof payload.jti, "string");
  assert.equal(seenJtis.has(payload.jti), false, `Replayed jti: ${payload.jti}`);
  seenJtis.add(payload.jti);
  assert.equal(Number.isInteger(payload.iat), true);
  if (expectedAth !== undefined) {
    assert.equal(payload.ath, sha256Base64Url(expectedAth), "DPoP ath mismatch");
  } else {
    assert.equal(payload.ath, undefined, "Token exchange/renewal DPoP proof must omit ath");
  }
  capturedProofs.push({ method, url: payload.htu, thumbprint, header, payload });
  return thumbprint;
}

function wsSend(socket, value) {
  const payload = Buffer.from(JSON.stringify(value), "utf8");
  const header = payload.length < 126
    ? Buffer.from([0x81, payload.length])
    : (() => {
        const buf = Buffer.alloc(4);
        buf[0] = 0x81;
        buf[1] = 126;
        buf.writeUInt16BE(payload.length, 2);
        return buf;
      })();
  socket.write(Buffer.concat([header, payload]));
}

function attachWsReader(socket, onMessage) {
  let buffer = Buffer.alloc(0);
  socket.on("data", (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    while (buffer.length >= 2) {
      const opcode = buffer[0] & 0x0f;
      const masked = (buffer[1] & 0x80) !== 0;
      let length = buffer[1] & 0x7f;
      let offset = 2;
      if (length === 126) {
        if (buffer.length < 4) return;
        length = buffer.readUInt16BE(2);
        offset = 4;
      }
      const maskOffset = offset;
      if (masked) offset += 4;
      if (buffer.length < offset + length) return;
      const data = Buffer.from(buffer.subarray(offset, offset + length));
      if (masked) {
        for (let i = 0; i < length; i++) data[i] ^= buffer[maskOffset + (i & 3)];
      }
      buffer = buffer.subarray(offset + length);
      if (opcode === 0x08) { socket.end(); return; }
      if (opcode === 0x09) {
        socket.write(Buffer.concat([Buffer.from([0x8a, data.length]), data]));
        continue;
      }
      if (opcode === 0x01) onMessage(JSON.parse(data.toString("utf8")));
    }
  });
}

const server = http.createServer(async (req, res) => {
  const origin = `http://127.0.0.1:${server.address().port}`;
  const fullUrl = new URL(req.url, origin);
  if (req.method === "GET" && fullUrl.pathname === "/.well-known/t3/environment") {
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({
      environmentId: currentEnvironmentId,
      label: "DPoP Fixture",
      platform: { os: "linux", arch: "x64" },
      serverVersion: "0.1.14",
      orchestrationProtocolVersion: 2,
      capabilities,
    }));
    return;
  }

  if (req.method === "POST" && fullUrl.pathname === "/oauth/token") {
    const rawBody = await new Promise((resolve) => {
      const chunks = [];
      req.on("data", (c) => chunks.push(c));
      req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    });
    const form = new URLSearchParams(rawBody);
    const thumbprint = verifyDpopProof(req.headers.dpop, {
      method: "POST",
      url: fullUrl.toString(),
      expectedAth: undefined,
    });
    const subjectType = form.get("subject_token_type");
    if (subjectType === "urn:t3:params:oauth:token-type:environment-bootstrap") {
      tokenExchangeCount++;
      assert.equal(form.get("grant_type"), "urn:ietf:params:oauth:grant-type:token-exchange");
      assert.equal(form.get("requested_token_type"), "urn:ietf:params:oauth:token-type:access_token");
      assert.ok(form.get("subject_token")?.length > 0);
      activeThumbprint = thumbprint;
      activeToken = `dpop-access-${tokenExchangeCount}`;
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({
        access_token: activeToken,
        issued_token_type: "urn:ietf:params:oauth:token-type:access_token",
        token_type: "DPoP",
        expires_in: 3600,
        scope: "orchestration:read orchestration:operate",
      }));
      return;
    }
    if (subjectType === "urn:ietf:params:oauth:token-type:access_token") {
      tokenRenewCount++;
      assert.equal(form.has("scope"), false, "Renewal MUST NOT send scope parameter");
      if (failAllAuth || thumbprint !== activeThumbprint || form.get("subject_token") !== activeToken) {
        res.writeHead(401, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ code: "auth_invalid", reason: "invalid_credential", traceId: "tr-renew-fail" }));
        return;
      }
      activeToken = `dpop-access-renewed-${tokenRenewCount}`;
      rejectTokenUntilRenewed = null;
      if (renewalBarrier) {
        const gate = renewalBarrier;
        renewalBarrier = undefined;
        gate.seen.resolve();
        await gate.release.promise;
      }
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({
        access_token: activeToken,
        issued_token_type: "urn:ietf:params:oauth:token-type:access_token",
        token_type: "DPoP",
        expires_in: 3600,
        scope: "orchestration:read orchestration:operate",
      }));
      return;
    }
    res.writeHead(400).end();
    return;
  }

  if (req.method === "POST" && fullUrl.pathname === "/api/auth/websocket-ticket/rpc") {
    ticketCount++;
    if (failAllAuth) {
      res.writeHead(401, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ code: "auth_invalid", reason: "invalid_credential", traceId: "tr-tkt-fail" }));
      return;
    }
    assert.equal(req.headers.authorization, `DPoP ${activeToken}`);
    verifyDpopProof(req.headers.dpop, {
      method: "POST",
      url: fullUrl.toString(),
      expectedAth: activeToken,
      expectedThumbprint: activeThumbprint,
    });
    const ticket = `ws-ticket-${ticketCount}`;
    server.lastTicket = ticket;
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ ticket, expiresAt: "2026-12-08T01:00:00.000Z" }));
    return;
  }

  if (req.method === "GET" && fullUrl.pathname === `/api/orchestration/threads/${THREAD_ID}/transcript`) {
    assert.ok(req.headers.authorization?.startsWith("DPoP "));
    const presentedToken = req.headers.authorization.slice("DPoP ".length);
    verifyDpopProof(req.headers.dpop, {
      method: "GET",
      url: fullUrl.toString(),
      expectedAth: presentedToken,
      expectedThumbprint: activeThumbprint,
    });
    if (transcriptErrorMode === "time_window") {
      res.writeHead(401, { "Content-Type": "application/json" });
      res.end(JSON.stringify({
        code: "auth_invalid",
        reason: "invalid_credential",
        dpopFailureReason: "time_window",
        traceId: "tr-skew",
      }));
      return;
    }
    if (rejectTokenUntilRenewed !== null && presentedToken === rejectTokenUntilRenewed) {
      res.writeHead(401, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ code: "auth_invalid", reason: "invalid_credential", traceId: "tr-401-until-renewed" }));
      return;
    }
    if (failTranscriptUnauthorizedOnce && presentedToken === activeToken) {
      failTranscriptUnauthorizedOnce = false;
      res.writeHead(401, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ code: "auth_invalid", reason: "invalid_credential", traceId: "tr-401-once" }));
      return;
    }
    if (presentedToken !== activeToken) {
      res.writeHead(401, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ code: "auth_invalid", reason: "invalid_credential", traceId: "tr-stale" }));
      return;
    }
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ title: "Transcript", threadId: THREAD_ID, updatedAt: NOW, items: [] }));
    return;
  }

  res.writeHead(404).end();
});

server.on("upgrade", (req, socket) => {
  const origin = `http://127.0.0.1:${server.address().port}`;
  const fullUrl = new URL(req.url, origin);
  assert.equal(fullUrl.pathname, "/ws");
  const wsTicket = fullUrl.searchParams.get("wsTicket");
  assert.equal(wsTicket, server.lastTicket);
  verifyDpopProof(fullUrl.searchParams.get("dpop"), {
    method: "GET",
    url: `${origin}/ws`,
    expectedAth: wsTicket,
    expectedThumbprint: activeThumbprint,
  });
  const accept = createHash("sha1").update(`${req.headers["sec-websocket-key"]}${WS_GUID}`).digest("base64");
  socket.write(
    "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
    `Sec-WebSocket-Accept: ${accept}\r\n\r\n`,
  );
  sockets.add(socket);
  socket.on("close", () => sockets.delete(socket));
  attachWsReader(socket, (frame) => {
    if (frame._tag === "Ping") { wsSend(socket, { _tag: "Pong" }); return; }
    if (frame._tag !== "Request") return;
    if (frame.tag === "orchestration.subscribeShell") {
      wsSend(socket, {
        _tag: "Chunk",
        requestId: frame.id,
        values: [{
          kind: "snapshot",
          snapshot: {
            schemaVersion: 1,
            snapshotSequence: 1,
            threads: [],
            archivedThreads: [],
            projects: [],
          },
        }],
      });
    } else if (frame.tag === "orchestration.subscribeThread") {
      const empty = Object.fromEntries(["runs", "attempts", "nodes", "subagents", "providerSessions", "providerThreads",
        "providerTurns", "runtimeRequests", "messages", "plans", "turnItems", "checkpointScopes", "checkpoints",
        "contextHandoffs", "contextTransfers", "visibleTurnItems"].map((key) => [key, []]));
      const thread = {
        id: THREAD_ID, projectId: "proj-fixture", createdBy: "user", creationSource: "web", title: "Fixture",
        providerInstanceId: "fixture", modelSelection: { instanceId: "fixture", model: "fixture" },
        runtimeMode: "approval-required", interactionMode: "default", branch: null, worktreePath: null,
        activeProviderThreadId: null, forkedFrom: null, createdAt: NOW, updatedAt: NOW, archivedAt: null,
        deletedAt: null, lineage: { rootThreadId: THREAD_ID, parentThreadId: null, relationshipToParent: null },
      };
      wsSend(socket, { _tag: "Chunk", requestId: frame.id, values: [
        { kind: "snapshot", snapshotSequence: 1, projection: { thread, ...empty, updatedAt: NOW } },
        { kind: "synchronized" },
      ] });
    } else if (frame.tag === "subscribeServerConfig") {
      wsSend(socket, {
        _tag: "Chunk",
        requestId: frame.id,
        values: [{
          version: 1,
          type: "snapshot",
          config: {
            environment: {
              environmentId: currentEnvironmentId,
              label: "DPoP Fixture",
              platform: { os: "linux", arch: "x64" },
              serverVersion: "0.1.14",
              orchestrationProtocolVersion: 2,
              capabilities,
            },
            auth: {
              policy: "loopback-browser",
              bootstrapMethods: ["one-time-token"],
              sessionMethods: ["dpop-access-token"],
              sessionCookieName: "t3_session",
            },
            cwd: "/tmp",
            keybindingsConfigPath: "/tmp/keybindings.json",
            keybindings: [],
            issues: [],
            providers: [],
            availableEditors: [],
            observability: {
              logsDirectoryPath: "/tmp/logs",
              localTracingEnabled: false,
              otlpTracesEnabled: false,
              otlpMetricsEnabled: false,
              otlpLogsEnabled: false,
            },
            settings: {
              defaultRuntimeMode: "approval-required",
              defaultThreadEnvMode: "worktree",
              newWorktreesStartFromOrigin: false,
              providerInstances: {},
            },
          },
        }],
      });
    }
  });
});

await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const origin = `http://127.0.0.1:${server.address().port}`;
const workDir = mkdtempSync(join(tmpdir(), "t3-dpop-unit-"));
const authDir = join(workDir, "auth");

function spawnHelper() {
  const helper = spawn(process.execPath, [fileURLToPath(new URL("../dist/helper.mjs", import.meta.url))], {
    stdio: ["pipe", "pipe", "inherit"],
    timeout: 30_000,
  });
  const pending = new Map();
  let seq = 0;
  createInterface({ input: helper.stdout }).on("line", (line) => {
    const msg = JSON.parse(line);
    const done = pending.get(msg.id);
    if (!done) return;
    pending.delete(msg.id);
    done(msg);
  });
  return {
    helper,
    request(method, params = {}) {
      const id = ++seq;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(new Error(`Timed out waiting for ${method}`));
        }, 10_000);
        pending.set(id, (msg) => { clearTimeout(timer); resolve(msg); });
        helper.stdin.write(`${JSON.stringify({ id, method, params })}\n`);
      });
    },
    close() {
      helper.stdin.end();
      helper.kill();
    },
  };
}

let client;
try {
  client = spawnHelper();

  // 1. Pre-v0.1.11 server without capabilities.accessTokenRenewal fails before spending pairing code.
  capabilities = { repositoryIdentity: false };
  const unsupported = await client.request("pair", {
    pairingUrl: `${origin}/pair#token=PRE011-CODE01`,
    authDir,
  });
  assert.equal(unsupported.errorCode, "unsupported_server");
  assert.equal(tokenExchangeCount, 0);

  // 2. Pair via all URL/input variants and check permissions/no-secret response.
  capabilities = { repositoryIdentity: false, accessTokenRenewal: true };
  const pairingInputs = [
    { pairingUrl: `${origin}/pair#token=PAIR11-AAAAAA`, authDir },
    { pairingUrl: `${origin}/pair?token=PAIR22-BBBBBB`, authDir },
    { pairingUrl: `https://app.t3.gg/pair?host=${encodeURIComponent(origin)}#token=PAIR33-CCCCCC`, authDir },
    { pairingUrl: `t3code://pair?pairingUrl=${encodeURIComponent(`${origin}/pair#token=PAIR44-DDDDDD`)}`, authDir },
    { url: origin, code: "PAIR55-EEEEEE", authDir },
  ];
  for (const params of pairingInputs) {
    const paired = await client.request("pair", params);
    assert.equal(paired.error, undefined, paired.error);
    assert.equal(paired.result.origin, origin);
    assert.equal(paired.result.environmentId, currentEnvironmentId);
    assert.equal("accessToken" in paired.result, false);
    assert.equal("privateKeyPem" in paired.result, false);
  }
  assert.equal(tokenExchangeCount, pairingInputs.length);

  // Permissions check: 0700 dir, 0600 file.
  const dirMode = lstatSync(authDir).mode & 0o777;
  assert.equal(dirMode, 0o700);
  const authDigest = createHash("sha256").update(origin, "utf8").digest("hex").slice(0, 24);
  const recordPath = join(authDir, `env-${authDigest}.json`);
  const fileMode = lstatSync(recordPath).mode & 0o777;
  assert.equal(fileMode, 0o600);

  // 3. Connect + collect >25 verified IEEE P1363 DPoP proofs across HTTP + WS + renewal.
  const connected = await client.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(connected.error, undefined, connected.error);
  assert.equal(connected.result.environmentId, currentEnvironmentId);

  for (let i = 0; i < 20; i++) {
    const tr = await client.request("thread-transcript", { threadId: THREAD_ID });
    assert.equal(tr.error, undefined, tr.error);
  }
  assert.ok(capturedProofs.length >= 25, `Expected >= 25 verified DPoP proofs, got ${capturedProofs.length}`);

  // 4. Concurrent HTTP 401s both receive 401 and coalesce into ONE single-flight renewal.
  const beforeToken = JSON.parse(readFileSync(recordPath, "utf8")).accessToken;
  rejectTokenUntilRenewed = beforeToken;
  const [trA, trB] = await Promise.all([
    client.request("thread-transcript", { threadId: THREAD_ID }),
    client.request("thread-transcript", { threadId: THREAD_ID }),
  ]);
  assert.equal(trA.error, undefined, trA.error);
  assert.equal(trB.error, undefined, trB.error);
  assert.equal(tokenRenewCount, 1, "Concurrent 401s must coalesce into one renewal request");
  const afterToken = JSON.parse(readFileSync(recordPath, "utf8")).accessToken;
  assert.notEqual(afterToken, beforeToken);

  // 5. Clock skew error preserves stored token on disk.
  transcriptErrorMode = "time_window";
  const skewReply = await client.request("thread-transcript", { threadId: THREAD_ID });
  assert.equal(skewReply.errorCode, "clock_skew");
  assert.equal(JSON.parse(readFileSync(recordPath, "utf8")).accessToken, afterToken);
  transcriptErrorMode = null;

  // 6. Symlink attack rejected on auth file read.
  client.close();
  const realBackup = readFileSync(recordPath, "utf8");
  rmSync(recordPath);
  const unrelated = join(workDir, "unrelated-fixture.txt");
  writeFileSync(unrelated, "not an auth file");
  symlinkSync(unrelated, recordPath);
  client = spawnHelper();
  const symReply = await client.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(symReply.errorCode, "re-pair");
  rmSync(recordPath);
  // Restore genuine record via fresh pair for next assertions.
  const rePaired = await client.request("pair", { url: origin, code: "PAIR66-FFFFFF", authDir });
  assert.equal(rePaired.error, undefined, rePaired.error);
  chmodSync(recordPath, 0o600);
  void realBackup;

  // 7. Mismatched environmentId fails closed before ticket request.
  const ticketsBefore = ticketCount;
  currentEnvironmentId = "env-replaced-999";
  const mismatchReply = await client.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(mismatchReply.errorCode, "env_mismatch");
  assert.equal(ticketCount, ticketsBefore, "Must not mint ticket against mismatched environmentId");

  // 8. Terminal 401 on ticket + renewal returns re-pair and persists accessToken: null.
  currentEnvironmentId = "env-dpop-1";
  failAllAuth = true;
  const revokedReply = await client.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(revokedReply.errorCode, "re-pair");
  assert.equal(JSON.parse(readFileSync(recordPath, "utf8")).accessToken, null);
  const reConnectAfterClear = await client.request("connect", { url: origin, authMode: "pairing", authDir });
  assert.equal(reConnectAfterClear.errorCode, "re-pair");

  // 9. set-token rejected in pairing mode.
  failAllAuth = false;
  const rePaired2 = await client.request("pair", { url: origin, code: "PAIR77-GGGGGG", authDir });
  assert.equal(rePaired2.error, undefined, rePaired2.error);
  assert.equal((await client.request("connect", { url: origin, authMode: "pairing", authDir })).error, undefined);
  const setTokReply = await client.request("set-token", { token: "should-fail" });
  assert.match(setTokReply.error, /pairing authentication/);

  assert.equal((await client.request("helper-info")).result.helperCapabilities.renewablePairing, true);

  // Two independently connected helpers share the local auth directory. Neither a
  // failed renewal nor a stale explicit unpair may overwrite/delete a newer key.
  const peer = spawnHelper();
  try {
    assert.equal((await peer.request("pair", { url: origin, code: "PAIR88-GGGGGG", authDir })).error, undefined);
    const replacement = readFileSync(recordPath, "utf8");
    const staleDelete = await client.request("unpair", { url: origin, authDir });
    assert.equal(staleDelete.errorCode, "re-pair");
    const staleRenew = await client.request("renew-auth");
    assert.equal(staleRenew.errorCode, "re-pair");
    assert.equal(readFileSync(recordPath, "utf8"), replacement);
    assert.equal((await client.request("connect", { url: origin, authMode: "pairing", authDir })).error, undefined);
    assert.equal((await peer.request("connect", { url: origin, authMode: "pairing", authDir })).error, undefined);
    // A same-key stale process must adopt an already refreshed token instead
    // of clearing it on receipt of a rejection for the previous token.
    assert.equal((await peer.request("renew-auth")).error, undefined);
    const renewed = readFileSync(recordPath, "utf8");
    assert.equal((await client.request("renew-auth")).error, undefined);
    assert.equal(readFileSync(recordPath, "utf8"), renewed);
    // Local unpair need not revoke a still-valid test server session. Its next
    // successful network renewal must not recreate the deleted local JSON.
    const gate = { seen: Promise.withResolvers(), release: Promise.withResolvers() };
    renewalBarrier = gate;
    const pendingRenewal = client.request("renew-auth");
    try {
      await Promise.race([gate.seen.promise, pendingRenewal.then(() => { throw new Error("Missing renewal barrier"); })]);
      assert.equal((await peer.request("unpair", { url: origin, authDir })).result.removed, true);
    } finally {
      gate.release.resolve();
    }
    assert.equal((await pendingRenewal).errorCode, "unpaired");
    assert.equal(existsSync(recordPath), false);
  } finally {
    peer.close();
  }

  // 10. unpair removes persisted auth file.
  assert.equal((await client.request("pair", { url: origin, code: "PAIR99-HHHHHH", authDir })).error, undefined);
  const connectParams = { url: origin, authMode: "pairing", authDir };
  assert.equal((await client.request("connect", connectParams)).error, undefined);
  assert.equal((await client.request("open", { threadId: THREAD_ID })).error, undefined);
  await client.request("detach"); // saves the cursor for the previously open thread
  currentEnvironmentId = "fixture-replacement";
  assert.equal((await client.request("connect", connectParams)).errorCode, "env_mismatch");
  assert.equal((await client.request("pair", { url: origin, code: "FIXTURE-NEW-ENV", authDir })).error, undefined);
  const fresh = await client.request("connect", connectParams);
  assert.equal(fresh.error, undefined, fresh.error);
  assert.equal(fresh.result.environmentId, currentEnvironmentId);
  assert.equal(fresh.result.sync, undefined, "Never replay an old authorization's cursors on re-pair");

  const unpairReply = await client.request("unpair", { url: origin, authDir });
  assert.equal(unpairReply.result.removed, true);
  assert.equal((await client.request("connect", { url: origin, authMode: "pairing", authDir })).errorCode, "unpaired");

  console.log(`DPoP unit and wire suite passed (${capturedProofs.length} verified proofs).`);
} finally {
  client?.close();
  for (const s of sockets) s.destroy();
  server.close();
  rmSync(workDir, { recursive: true, force: true });
}
