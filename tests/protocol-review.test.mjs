import test from "node:test";
import assert from "node:assert/strict";
import { checkpointBefore, enrichedProject, finishQueuedEdit, retainProjectIdentity, sameTopCursor } from "../protocol-state.ts";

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
