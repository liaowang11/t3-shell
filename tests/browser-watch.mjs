// Watching a thread's browser tab through the built helper, against an in-process stand-in for
// T3's preview stream: tickets, pictures as files, pauses, sizes, closed tabs and what is left behind.
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { acceptUpgrade, attachWsReader, environment, startHelper, startServer, TOKEN, wsClose, wsSend, wsSendBinary } from "./fixture-server.mjs";

const NOW = "2026-12-08T00:00:00.000Z";
const EPOCH = "epoch-1";
const THREAD = "a";
const descriptor = { ...environment, capabilities: { ...environment.capabilities, serverBrowser: true } };

/** The headers of a WIDTHxHEIGHT JPEG, with MARK as its data. */
function jpeg(width, height, mark) {
  return Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 4, 0, 0,
    0xff, 0xc0, 0, 11, 8, height >> 8, height & 255, width >> 8, width & 255, 1, 1, 0x11, 0, mark, 0xff, 0xd9]);
}
// The helper may delete an older picture at any moment.
const markOf = (path) => { try { return readFileSync(path).at(-3); } catch { return undefined; } };

const tab = (tabId, url, title, more = {}) => ({ threadId: THREAD, tabId, navStatus: { _tag: "Success", url, title },
  canGoBack: false, canGoForward: false, runtime: "server", updatedAt: NOW, ...more });

async function until(what, predicate) {
  const deadline = Date.now() + 10_000;
  while (!predicate()) {
    if (Date.now() > deadline) throw new Error(`Timed out waiting for ${what}`);
    await sleep(5);
  }
}

/** Start a server and a helper, connect them and call RUN; OPTIONS override the server's. */
async function scenario(name, options, run) {
  const world = { tabs: [tab("t1", "http://localhost:5173/", "Fixture page")], viewers: [], tickets: [], refused: () => false, events: undefined };
  const server = await startServer({
    descriptor,
    rpc(frame, send, reply) {
      if (frame.tag === "preview.list") return reply({ sessions: world.tabs, serverEpoch: EPOCH, revision: 1 }), true;
      if (frame.tag !== "subscribePreviewEvents") return false;
      world.events = (type, tabId, fields) => send({ type, threadId: THREAD, tabId, createdAt: NOW, serverEpoch: EPOCH, revision: 2, ...fields });
      return true;
    },
    ticket(path) {
      const ticket = `ticket-${world.tickets.length + 1}`;
      world.tickets.push([path, ticket]);
      return { ticket, expiresAt: "2027-12-08T01:00:00.000Z" };
    },
    preview(req, socket) {
      const query = new URL(req.url, "http://x").searchParams;
      const viewer = { query, socket, acks: 0, messages: [], open: true };
      world.viewers.push(viewer);
      socket.on("close", () => { viewer.open = false; });
      // Node asks twice after a 401, so a refusal belongs to the ticket, not to the request.
      if (world.refused(query.get("wsTicket"))) {
        return socket.end("HTTP/1.1 401 Unauthorized\r\n\r\n");
      }
      acceptUpgrade(req, socket);
      attachWsReader(socket, (message) => {
        if (message.type === "ack") viewer.acks += 1;
        else viewer.messages.push(message);
      });
      viewer.send = (value) => wsSend(socket, value);
      viewer.frame = (mark, width = 640, height = 400) => wsSendBinary(socket, jpeg(width, height, mark));
      if (world.greet !== false) {
        viewer.send({ type: "frameCapSupported" });
        viewer.send({ type: "viewport", width: 1280, height: 800 });
      }
      world.onViewer?.(viewer);
    },
    ...options,
  });
  const helper = startHelper();
  const directory = mkdtempSync(join(tmpdir(), "t3-shell-browser-test-"));
  const mine = (type) => helper.events.filter((event) => event.event === "browser-watch" && event.type === type);
  const watch = (more = {}) => helper.request("browser-watch", { subscriptionId: "w1", threadId: THREAD, tabId: "t1", directory,
    maxWidth: 1200, maxHeight: 900, frameRate: 20, ...more });
  const update = (more) => helper.request("browser-watch-update", { subscriptionId: "w1", ...more });
  try {
    const connected = await helper.request("connect", { url: server.origin, token: TOKEN });
    assert.equal(connected.error, undefined, connected.error);
    await run({ world, server, helper, directory, mine, watch, update, connected: connected.result });
    // Nothing that opens the stream may leave the helper.
    assert.ok(!JSON.stringify(helper.events).includes("ticket-"), "a ticket reached Emacs");
    console.log(name);
  } finally {
    helper.stop();
    await server.stop();
    rmSync(directory, { recursive: true, force: true });
  }
}

await scenario("A server without the capability refuses, and says so.", { descriptor: environment }, async ({ watch, world, connected, directory }) => {
  assert.equal(connected.helperCapabilities.browserWatch, true);
  assert.equal(connected.capabilities.serverBrowser, false);
  assert.match((await watch()).error, /cannot show its browser tabs/);
  assert.equal(world.viewers.length, 0);
  assert.deepEqual(readdirSync(directory), []);
});

await scenario("Tabs are listed with their page and what opened them.", {}, async ({ helper, world }) => {
  world.tabs.push(tab("t2", "https://example.com/", "Popup", { openerTabId: "t1" }),
    tab("t3", "x", "x", { navStatus: { _tag: "Idle" } }),
    tab("t4", "http://localhost:1/", "", { navStatus: { _tag: "LoadFailed", url: "http://localhost:1/", title: "", code: -102, description: "Refused" } }));
  const { result, error } = await helper.request("browser-tabs", { threadId: THREAD });
  assert.equal(error, undefined, error);
  assert.deepEqual(result[0], { tabId: "t1", status: "Success", url: "http://localhost:5173/", title: "Fixture page" });
  assert.equal(result[1].tabId, "t2");
  assert.deepEqual(result[2], { tabId: "t3", status: "Idle" });
  assert.equal(result[3].error, "Refused");
});

await scenario("Pictures become private files, the newest at the asked rate, and unwatching removes them.", {}, async ({ world, helper, directory, mine, watch }) => {
  assert.equal((await watch()).error, undefined);
  await helper.event((event) => event.type === "viewport");
  const [viewer] = world.viewers;
  assert.deepEqual(world.tickets.map(([path]) => path), ["/api/auth/websocket-ticket/media"]);
  assert.deepEqual(Object.fromEntries(viewer.query), { threadId: THREAD, tabId: "t1", maxWidth: "1200", maxHeight: "900", interactive: "false", wsTicket: "ticket-1" });
  assert.deepEqual(mine("viewport").at(-1), { event: "browser-watch", subscriptionId: "w1", type: "viewport", width: 1280, height: 800 });
  assert.equal(mine("status").at(-1).status, "live");

  // An empty message times the link: acknowledged, never shown.
  wsSendBinary(viewer.socket, Buffer.alloc(0));
  const started = Date.now();
  for (let mark = 1; mark <= 60; mark += 1) {
    viewer.frame(mark);
    await sleep(8);
  }
  await until("the last picture", () => mine("frame").some(({ path }) => markOf(path) === 60));
  const seconds = (Date.now() - started) / 1000;
  const frames = mine("frame");
  assert.equal(viewer.acks, 61, "every message is acknowledged, shown or not");
  assert.ok(frames.length <= seconds * 20 + 2, `${frames.length} pictures in ${seconds} s at 20 a second`);
  assert.ok(frames.length >= 4, `only ${frames.length} pictures`);
  assert.equal(new Set(frames.map(({ path }) => path)).size, frames.length, "each picture has its own name");
  assert.deepEqual([frames.at(-1).width, frames.at(-1).height], [640, 400]);
  const files = readdirSync(directory);
  assert.equal(files.length, 4, `kept ${files}`);
  assert.ok(files.every((file) => file.endsWith(".jpg")));
  assert.equal(statSync(join(directory, files[0])).mode & 0o777, 0o600);

  // Not a picture: Emacs would show a broken image.
  wsSendBinary(viewer.socket, Buffer.from("garbage"));
  await sleep(150);
  assert.equal(mine("frame").length, frames.length);

  assert.equal((await helper.request("browser-unwatch", { subscriptionId: "w1" })).error, undefined);
  await until("the stream's end", () => !viewer.open);
  assert.equal(existsSync(directory), false);
  await sleep(100);
  assert.equal(world.viewers.length, 1, "no reconnect after unwatching");
});

await scenario("Who has control and what the page asks are told once each.", {}, async ({ world, helper, mine, watch }) => {
  await watch();
  await helper.event((event) => event.type === "viewport");
  const control = (controller, dialog = null, generation = 1) =>
    world.viewers[0].send({ type: "control", canOperate: false, controller, generation, dialog });
  control("agent");
  control("agent", null, 2);
  control("another-viewer");
  control("unclaimed", { type: "confirm", message: "Leave?", defaultValue: "" });
  await until("the dialog", () => mine("control").some((event) => event.dialog));
  assert.deepEqual(mine("control").map((event) => [event.control, event.dialog]),
    [["Agent has control", null], ["Another viewer has control", null], ["Watching", "Leave?"]]);
});

await scenario("A refused ticket is replaced.", {}, async ({ world, helper, mine, watch }) => {
  const refused = new Set(["ticket-1", "ticket-2"]);
  world.refused = (ticket) => refused.has(ticket);
  const used = () => [...new Set(world.viewers.map(({ query }) => query.get("wsTicket")))];
  await watch();
  await helper.event((event) => event.type === "viewport");
  assert.deepEqual(used(), ["ticket-1", "ticket-2", "ticket-3"]);
  assert.deepEqual(mine("failed"), []);
  // A ticket that ran out during the watch is refused at the next reconnect.
  refused.add("ticket-3");
  world.viewers.at(-1).socket.destroy();
  await until("a new ticket", () => used().includes("ticket-4"));
  await until("live again", () => mine("status").at(-1).status === "live");
  assert.deepEqual(used(), ["ticket-1", "ticket-2", "ticket-3", "ticket-4"]);
});

await scenario("A server that keeps refusing is asked four times, not for ever.", {}, async ({ world, helper, watch }) => {
  world.refused = () => true;
  await watch();
  assert.match((await helper.event((event) => event.type === "failed")).message, /did not accept/);
  await sleep(300);
  assert.equal(world.tickets.length, 4);
});

await scenario("A stream that opens and is then refused does not loop either.", {}, async ({ world, helper, watch }) => {
  world.greet = false;
  world.onViewer = ({ socket }) => wsClose(socket, 1008);
  await watch();
  await helper.event((event) => event.type === "failed");
  assert.equal(world.viewers.length, 4);
});

await scenario("An older server gives its one kind of ticket.", {
  ticket: (path) => path === "/api/auth/websocket-ticket" ? { ticket: "ticket-old", expiresAt: "2027-12-08T01:00:00.000Z" } : undefined,
}, async ({ world, helper, watch }) => {
  await watch();
  await helper.event((event) => event.type === "viewport");
  assert.equal(world.viewers[0].query.get("wsTicket"), "ticket-old");
});

// v0.1.11's client can neither pause nor change size: there the helper ends and restarts the stream.
await scenario("A hidden watch sends nothing; showing it again brings the newest picture.", {}, async ({ world, helper, mine, watch, update }) => {
  await watch();
  await helper.event((event) => event.type === "viewport");
  const [viewer] = world.viewers;
  viewer.frame(1);
  await helper.event((event) => event.type === "frame");
  await update({ paused: true });
  await until("the pause", () => !viewer.open || viewer.messages.some(({ type }) => type === "pause"));
  const shown = mine("frame").length;
  if (viewer.open) for (let mark = 2; mark <= 9; mark += 1) viewer.frame(mark);
  await sleep(200);
  assert.equal(mine("frame").length, shown, "a picture was sent while hidden");
  const kept = viewer.open;
  await update({ paused: false });
  if (kept) await until("the resume", () => viewer.messages.some(({ type }) => type === "resume"));
  else await until("the new stream", () => world.viewers.at(-1) !== viewer && world.viewers.at(-1).open);
  world.viewers.at(-1).frame(10);
  await until("a picture", () => mine("frame").some(({ path }) => existsSync(path) && markOf(path) === 10));
});

await scenario("A new window size changes the size asked for.", {}, async ({ world, helper, watch, update }) => {
  await watch();
  await helper.event((event) => event.type === "viewport");
  await update({ maxWidth: 800, maxHeight: 600 });
  await until("the new size", () => world.viewers[0].messages.some((message) => message.type === "frameCap" && message.maxWidth === 800 && message.maxHeight === 600) ||
    world.viewers[1]?.query.get("maxWidth") === "800");
});

await scenario("A server that cannot change the size gets a new stream with it.", {}, async ({ world, helper, watch, update }) => {
  world.greet = false;
  world.onViewer = (viewer) => viewer.send({ type: "viewport", width: 1280, height: 800 });
  await watch();
  await helper.event((event) => event.type === "viewport");
  await update({ maxWidth: 800, maxHeight: 600 });
  await until("a second stream", () => world.viewers[1]?.query.get("maxWidth") === "800");
  await until("the first one's end", () => !world.viewers[0].open);
});

await scenario("A page that moved on before the watch began is told too.", {}, async ({ world, mine, watch }) => {
  world.tabs[0] = tab("t1", "http://localhost:5173/loaded", "Loaded meanwhile");
  await watch();
  await until("the page", () => mine("tab").some((event) => event.tab.title === "Loaded meanwhile"));
  assert.equal(mine("tab").length, 1);
});

await scenario("A page that moves on and opens a popup is told; a closed tab ends the watch once.", {}, async ({ world, helper, directory, mine, watch }) => {
  await watch();
  await helper.event((event) => event.type === "viewport");
  await until("the events", () => world.events);
  await until("the page as it is", () => mine("tab").length === 1);
  world.viewers[0].frame(1);
  await helper.event((event) => event.type === "frame");
  world.events("navigated", "t1", { snapshot: tab("t1", "http://localhost:5173/next", "Next page") });
  world.events("navigated", "other", { snapshot: tab("other", "http://localhost:9/", "Another tab") });
  await until("the next page", () => mine("tab").at(-1).tab.title === "Next page");
  const popup = { snapshot: tab("t9", "https://example.com/", "Popup", { openerTabId: "t1" }) };
  world.events("opened", "t9", popup);
  world.events("opened", "t9", popup);
  world.events("failed", "t1", { url: "http://localhost:5173/bad", title: "", code: -102, description: "Refused" });
  await until("the failure", () => mine("tab").at(-1).tab.error === "Refused");
  assert.equal(mine("tab").length, 3);
  // Until v0.1.14 T3's contract did not name a popup's opener.
  const { t3CodeTag } = (await helper.request("helper-info")).result;
  assert.deepEqual(mine("popup").map((event) => event.tab.tabId), ["v0.1.11", "v0.1.14"].includes(t3CodeTag) ? [] : ["t9"]);

  world.tabs = [];
  world.events("closed", "t1", {});
  wsClose(world.viewers[0].socket, 4404, "tab closed");
  await helper.event((event) => event.type === "closed");
  await sleep(700);
  assert.equal(mine("closed").length, 1);
  assert.equal(world.viewers.length, 1, "a closed tab is not opened again");
  // The last picture stays until Emacs is done with it.
  assert.equal(readdirSync(directory).length, 1);
  await helper.request("browser-unwatch", { subscriptionId: "w1" });
  assert.equal(existsSync(directory), false);
});

await scenario("A tab T3 lists but cannot stream belongs to a desktop app.", {}, async ({ world, helper, mine, watch }) => {
  world.greet = false;
  world.onViewer = ({ socket }) => wsClose(socket, 4404, "tab closed");
  await watch();
  assert.match((await helper.event((event) => event.type === "failed")).message, /desktop app/);
  assert.deepEqual(mine("closed"), []);
  assert.equal(world.viewers.length, 1);
});

await scenario("A host that must be set up first says what to run.", {}, async ({ world, helper, watch }) => {
  world.greet = false;
  world.onViewer = ({ socket }) => wsClose(socket, 4503, JSON.stringify({ need: "libraries", command: "sudo npx t3 browser setup" }));
  await watch();
  assert.match((await helper.event((event) => event.type === "failed")).message, /missing libraries.*sudo npx t3 browser setup/);
});

for (const [how, act] of [
  ["Disconnecting", ({ helper }) => helper.request("detach")],
  ["Losing the server", ({ server }) => server.drop()],
]) {
  await scenario(`${how} ends the stream; the pictures go when Emacs lets them.`, {}, async (all) => {
    const { world, helper, directory, watch } = all;
    await watch();
    await helper.event((event) => event.type === "viewport");
    world.viewers[0].frame(1);
    await helper.event((event) => event.type === "frame");
    await act(all);
    await until("the stream's end", () => !world.viewers[0].open);
    await sleep(700);
    assert.equal(world.viewers.length, 1);
    await helper.request("browser-unwatch", { subscriptionId: "w1" });
    assert.equal(existsSync(directory), false);
  });
}

for (const [how, act] of [
  ["Emacs gone", (child) => child.stdin.end()],
  ["SIGHUP", (child) => child.kill("SIGHUP")],
  ["SIGTERM", (child) => child.kill("SIGTERM")],
]) {
  await scenario(`${how}: the helper exits and leaves no picture.`, {}, async ({ world, helper, directory, watch }) => {
    await watch();
    await helper.event((event) => event.type === "viewport");
    world.viewers[0].frame(1);
    await helper.event((event) => event.type === "frame");
    act(helper.child);
    await until("the exit", () => helper.child.exitCode !== null || helper.child.signalCode !== null);
    assert.equal(existsSync(directory), false);
  });
}
console.log("Browser watch suite passed.");
