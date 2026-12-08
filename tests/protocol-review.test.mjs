import test from "node:test";
import assert from "node:assert/strict";
import { checkpointBefore, enrichedProject, finishQueuedEdit, retainProjectIdentity, sameTopCursor, RewindLease } from "../protocol-state.ts";

test("late enrichment never applies to the previous root of a moved project", () => {
  const current = { id: "p", workspaceRoot: "/B", repositoryIdentity: null };
  const old = { id: "p", workspaceRoot: "/A", repositoryIdentity: "repoA" };
  assert.strictEqual(enrichedProject(current, old, new Set(["/A"])), current);
  assert.strictEqual(retainProjectIdentity(old, current), current);
});

test("a delta retains same-root identity; only authoritative enrichment clears it", () => {
  const old = { id: "p", workspaceRoot: "/A", repositoryIdentity: "repoA" };
  const delta = { ...old, title: "Renamed", repositoryIdentity: null };
  assert.deepEqual(retainProjectIdentity(old, delta), { ...delta, repositoryIdentity: "repoA" });
  assert.strictEqual(enrichedProject(old, delta, new Set()), old);
  assert.equal(enrichedProject(old, delta, new Set(["/A"])).repositoryIdentity, null);
});

test("rewind never chooses a tracked repository checkpoint at the same ordinal", () => {
  const scopes = [{ id: "root" }, { id: "api", repositoryPath: "/w/api" }];
  const cp = (id, scopeId, appRunOrdinal, status = "ready") =>
    ({ id, scopeId, appRunOrdinal, status, ordinalWithinScope: appRunOrdinal ?? 0 });
  const checkpoints = [cp("root-start", "root", null, "missing"), cp("api-start", "api", null),
    cp("root-one", "root", 1), cp("api-one", "api", 1)];
  assert.equal(checkpointBefore(checkpoints, scopes, 0).id, "root-start");
  assert.equal(checkpointBefore(checkpoints, scopes, 1).id, "root-one");
  assert.equal(checkpointBefore(checkpoints.slice(-1), scopes, 1), undefined);
});

test("a top-of-timeline response cannot advance an interior gap or a stale cursor", () => {
  const history = { historyCursor: "top", gaps: [{ cursor: "gap" }] };
  assert.equal(sameTopCursor("top", history), true);
  assert.equal(sameTopCursor("gap", history), false);
  assert.equal(sameTopCursor("old", history), false);
});

test("queue edits recheck their revision after uploads, before dispatch", async () => {
  let revision = "first", sent = [], finish;
  const upload = new Promise((resolve) => { finish = resolve; });
  const edit = finishQueuedEdit(upload, () => revision === "first",
    () => new Error("changed"), (value) => sent.push(value));
  revision = "second";
  finish(["uploaded"]);
  await assert.rejects(edit, /changed/);
  assert.deepEqual(sent, []);
  await finishQueuedEdit(["kept"], () => revision === "second", () => new Error("changed"), (value) => sent.push(value));
  assert.deepEqual(sent, [["kept"]]);
});

test("commit consumes the lease once without opening a mutation window", async () => {
  const lease = new RewindLease(new AbortController().signal);
  const preparing = lease.begin(), sent = [];
  assert.ok(preparing);
  assert.equal(lease.allows("message.dispatch"), false);
  lease.prepare(preparing, "first", async (owner) => {
    assert.equal(lease.allows("checkpoint.rollback", owner), true);
    sent.push("once");
  });
  lease.finish(preparing); // prepare's finally must not release its published nonce
  assert.equal(lease.allows("queued-run.edit"), false);
  assert.equal(lease.begin(), undefined);
  assert.equal(lease.take("wrong"), undefined);
  const commit = lease.take("first");
  assert.equal(lease.take("first"), undefined);
  assert.equal(lease.cancel("first"), false);
  lease.finish(preparing);
  assert.equal(lease.allows("message.dispatch"), false);
  assert.equal(lease.allows("checkpoint.rollback", preparing), false);
  await commit.commit(commit.owner);
  assert.deepEqual(sent, ["once"]);
  lease.finish(commit.owner);
  assert.equal(lease.allows("message.dispatch"), true);
});

test("expiry, cancel and disconnect release only their own preparation", (t) => {
  t.mock.timers.enable({ apis: ["Date", "setTimeout"], now: 1000 });
  const controller = new AbortController(), lease = new RewindLease(controller.signal);
  const prepare = (nonce, ttl) => lease.prepare(lease.begin(), nonce, async () => {}, ttl);
  assert.equal(prepare("a", 12), true);
  // Advance the wall clock but don't run its timer: even a delayed callback must not extend the lease.
  t.mock.timers.setTime(1012);
  assert.equal(lease.take("a"), undefined);
  assert.equal(lease.allows("message.dispatch"), true);
  assert.equal(prepare("b", 20), true);
  t.mock.timers.tick(5);
  assert.equal(lease.cancel("a"), false);
  assert.equal(lease.allows("queue.resume"), false);
  assert.equal(lease.cancel("b"), true);
  assert.equal(prepare("c", 10), true);
  t.mock.timers.tick(10);
  assert.equal(lease.busy, false);
  assert.equal(lease.take("c"), undefined);
  assert.equal(prepare("d", 10), true);
  controller.abort();
  assert.equal(lease.busy, false);
  assert.equal(lease.take("d"), undefined);
  assert.equal(lease.begin(), undefined);
});
