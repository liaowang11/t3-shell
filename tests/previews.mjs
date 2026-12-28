// The development servers of a thread: listing them and stopping one of its own.
import assert from "node:assert/strict";
import { environment, startHelper, startServer, THREAD_ID, TOKEN } from "./fixture-server.mjs";

const found = (port, fields = {}) => ({ host: "localhost", port, url: `http://localhost:${port}/`, processName: "node", pid: port + 1, terminal: null, agent: null, ...fields });
const servers = [found(5173, { agent: { threadId: THREAD_ID } }), found(5174, { terminal: { threadId: THREAD_ID, terminalId: "t1" }, processName: "vite" }),
  found(5175, { agent: { threadId: "th-other" } }), found(5176)];

for (const localServerStop of [true, false]) {
  const server = await startServer({ permissions: ["orchestration:read", "terminal:operate"],
    descriptor: { ...environment, capabilities: { ...environment.capabilities, localServerStop } },
    rpc({ tag, payload }, send, reply, fail) {
      if (tag === "subscribeDiscoveredLocalServers") send({ servers, scannedAt: "2026-12-28T10:00:00.000Z" });
      else if (tag === "preview.stopLocalServer" && payload.port === 5173) reply(null);
      else if (tag === "preview.stopLocalServer") {
        fail(payload.port === 5174 ? { _tag: "PreviewStopLocalServerError", reason: "shared-group" }
          : { _tag: "EnvironmentAuthorizationError", message: "raw detail", requiredScope: "terminal:operate" });
      } else return false;
      return true;
    } });
  const helper = startHelper();
  try {
    await helper.request("connect", { url: server.origin, token: TOKEN });
    // Another thread's server is not listed, and one that no thread started is not this thread's to stop.
    const own = localServerStop ? [{ pid: 5174, port: 5173 }, { pid: 5175, port: 5174 }] : [{}, {}];
    assert.deepEqual((await helper.request("previews", { threadId: THREAD_ID })).result, [
      { url: "http://localhost:5173/", name: "node", ...own[0] }, { url: "http://localhost:5174/", name: "vite", ...own[1] },
      { url: "http://localhost:5176/", name: "node" }]);
    if (!localServerStop) continue;
    assert.equal((await helper.request("preview-stop", { pid: 5174, port: 5173 })).error, undefined);
    assert.deepEqual(server.calls.filter(({ tag }) => tag === "preview.stopLocalServer").map(({ payload }) => payload), [{ pid: 5174, port: 5173 }]);
    assert.match((await helper.request("preview-stop", { pid: 5175, port: 5174 })).error, /^This server shares a process group/);
    assert.match((await helper.request("preview-stop", { pid: 9, port: 9 })).error, /could not stop this server/);
  } finally { helper.stop(); await server.stop(); }
}
console.log("Development servers of a thread are listed and stopped.");
