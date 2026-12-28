import assert from "node:assert/strict";
import test from "node:test";
import { guardClient, missingMessage, missingMethods } from "../server-methods.ts";

test("a server lacks what T3 added after its release", () => {
  const old = missingMethods("0.1.14");
  assert.equal(old.has("secrets.storePasted"), true);
  assert.equal(old.has("threads.moveWorkspace"), false);
  assert.equal(missingMethods("0.1.11").has("threads.moveWorkspace"), true);
  assert.equal(missingMethods("0.2.0").size, 0);
  assert.equal(missingMethods("0.1.9").has("threads.moveWorkspace"), true);
});

test("each method counts from the release that brought it", () => {
  for (const [version, before, name] of [["0.1.12", "0.1.11", "provider.mcpSignIn.start"], ["0.1.12", "0.1.11", "peerLinks.pairClient"],
    ["0.1.13", "0.1.12", "workflows.about"], ["0.1.14", "0.1.13", "threadHandoff.options"], ["0.1.16", "0.1.15", "command:thread.group.set"],
    ["0.1.17", "0.1.16", "secrets.storePasted"], ["0.1.18", "0.1.17", "server.getWrappedHistory"]]) {
    assert.equal(missingMethods(before).has(name), true, `${before} lacks ${name}`);
    assert.equal(missingMethods(version).has(name), false, `${version} has ${name}`);
    assert.match(missingMessage(name, before), new RegExp(`needs ${version.replaceAll(".", "\\.")} or later`));
  }
});

test("a nightly has the methods of its release, and an unreadable version all of them", () => {
  assert.equal(missingMethods("0.1.19-nightly.20261228.6911").has("guestShare.list"), false);
  assert.equal(missingMethods("0.1.18").has("guestShare.list"), true);
  assert.equal(missingMethods("dev").size, 0);
});

test("a guarded client refuses only what is missing, before anything is sent", () => {
  let sent = 0;
  const client = guardClient({ "a.old": () => { sent += 1; return "ok"; }, "b.new": () => { sent += 1; } },
    new Set(["b.new"]), (name) => new Error(`no ${name}`));
  assert.equal(client["a.old"](), "ok");
  assert.throws(() => client["b.new"](), /^Error: no b\.new$/);
  assert.equal(sent, 1);
});

test("the refusal names both versions", () => {
  assert.equal(missingMessage("secrets.storePasted", "0.1.14"),
    "This T3 server runs T3 Code 0.1.14. This needs 0.1.17 or later; update the server.");
});
