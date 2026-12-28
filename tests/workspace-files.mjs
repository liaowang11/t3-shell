// The files of a checkout on a server: finding, searching, reading, saving and downloading them,
// through the built helper against an in-process stand-in for T3 (no T3 daemon).
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { environment, project, startHelper, startServer, TOKEN } from "./fixture-server.mjs";

const cwd = project.workspaceRoot;
const PERMISSIONS = ["orchestration:read", "filesystem:read", "filesystem:write"];
const revision = (text) => `${text.length}:${createHash("sha256").update(text).digest("hex")}`;

/** A server with FILES (path -> text) that saves as T3 VERSION does; connect and call RUN. */
async function scenario(name, { files = {}, permissions = PERMISSIONS, version = "0.1.18", read = {}, rpc, http }, run) {
  const world = { files: { ...files } };
  const server = await startServer({ permissions, http,
    descriptor: { ...environment, serverVersion: version },
    rpc(frame, _send, reply, fail) {
      const { tag, payload } = frame;
      if (rpc?.(frame, reply, fail)) return true;
      if (tag === "projects.readFile") {
        const text = world.files[payload.relativePath];
        if (text === undefined) fail({ _tag: "ProjectReadFileError", failure: "operation_failed", operation: "realpath-target", message: "raw detail" });
        else reply({ relativePath: payload.relativePath, contents: text, byteLength: Buffer.byteLength(text), truncated: false, ...read });
        return true;
      }
      if (tag === "projects.writeFile") {
        const now = world.files[payload.relativePath];
        // Before 0.1.18 a server knows no revisions and replaces what is there.
        if (version === "0.1.18" && payload.ifRevisions && now !== payload.contents &&
            !(now !== undefined && payload.ifRevisions.includes(revision(now)))) {
          fail({ _tag: "ProjectWriteFileError", failure: "changed_on_disk", message: "raw detail" });
        } else { world.files[payload.relativePath] = payload.contents; reply({ relativePath: payload.relativePath }); }
        return true;
      }
      return false;
    } });
  const helper = startHelper();
  try {
    const connected = await helper.request("connect", { url: server.origin, token: TOKEN });
    assert.equal(connected.error, undefined, `${name}: ${connected.error}`);
    await run({ server, helper, world, sent: (tag) => server.calls.filter((call) => call.tag === tag).map((call) => call.payload) });
    console.log(name);
  } finally { helper.stop(); await server.stop(); }
}

await scenario("Finding files asks T3's index, and lists a folder that was typed.", {
  rpc({ tag, payload }, reply) {
    if (tag === "projects.searchEntries") reply({ entries: [{ path: "src/main.ts", kind: "file" }, { path: "src", kind: "directory" }], truncated: true });
    else if (tag === "projects.listEntries") reply({ entries: [{ path: `${payload.directoryPath}/deep`, kind: "directory" }, { path: `${payload.directoryPath}/.env`, kind: "file", ignored: true }], truncated: false });
    else return false;
    return true;
  },
}, async ({ helper, sent }) => {
  assert.deepEqual((await helper.request("files-find", { cwd, query: " main " })).result, { paths: ["src/main.ts", "src/"], truncated: true });
  assert.deepEqual(sent("projects.searchEntries"), [{ cwd, query: "main", limit: 100 }]);
  assert.deepEqual((await helper.request("files-find", { cwd, query: "src/" })).result, { paths: ["src/deep/", "src/.env"], truncated: false });
  assert.deepEqual(sent("projects.listEntries"), [{ cwd, directoryPath: "src" }]);
});

await scenario("Matches say where the found text is, in characters as Emacs counts them.", {
  rpc({ tag }, reply) {
    if (tag !== "projects.searchContents") return false;
    reply({ matches: [{ path: "a.txt", lineNumber: 3, lineContent: "\u{1F600} needle", matchRanges: [{ start: 3, end: 9 }] }], truncated: false, regexFallbackError: "unclosed group" });
    return true;
  },
}, async ({ helper, sent }) => {
  assert.deepEqual((await helper.request("files-search", { cwd, query: "needle ", regexp: true })).result,
    { matches: [{ path: "a.txt", line: 3, text: "\u{1F600} needle", ranges: [[2, 8]] }], truncated: false, literal: "unclosed group" });
  assert.deepEqual(sent("projects.searchContents"), [{ cwd, query: "needle ", limit: 500, caseSensitive: false, wholeWord: false, useRegex: true }]);
  assert.match((await helper.request("files-search", { cwd, query: "x".repeat(257) })).error, /256/);
});

await scenario("A read file can be saved, and saved again.", { files: { "a.txt": "one\n" } }, async ({ helper, world, sent }) => {
  const read = (await helper.request("file-read", { cwd, path: "a.txt" })).result;
  assert.equal(read.revision, revision("one\n"));
  assert.equal(read.refusal, null);
  const saved = (await helper.request("file-write", { cwd, path: "a.txt", contents: "two\n", revision: read.revision })).result;
  assert.deepEqual(saved, { revision: revision("two\n") });
  assert.deepEqual(sent("projects.writeFile"), [{ cwd, relativePath: "a.txt", contents: "two\n", ifRevisions: [revision("one\n")] }]);
  assert.deepEqual((await helper.request("file-write", { cwd, path: "a.txt", contents: "three\n", revision: saved.revision })).result, { revision: revision("three\n") });
  assert.equal(world.files["a.txt"], "three\n");
});

for (const version of ["0.1.18", "0.1.14"]) {
  await scenario(`A file changed on a ${version} server is replaced only when the user says so.`, { version, files: { "a.txt": "one\n" } }, async ({ helper, world }) => {
    const { revision: base } = (await helper.request("file-read", { cwd, path: "a.txt" })).result;
    world.files["a.txt"] = "theirs\n";
    const refused = await helper.request("file-write", { cwd, path: "a.txt", contents: "mine\n", revision: base });
    assert.equal(refused.errorCode, "changed_on_disk");
    assert.equal(world.files["a.txt"], "theirs\n");
    assert.equal((await helper.request("file-write", { cwd, path: "a.txt", contents: "mine\n" })).error, undefined);
    assert.equal(world.files["a.txt"], "mine\n");
    delete world.files["a.txt"];
    assert.equal((await helper.request("file-write", { cwd, path: "a.txt", contents: "more\n", revision: revision("mine\n") })).errorCode, "changed_on_disk");
    assert.equal(world.files["a.txt"], undefined);
  });
}

const refusal = async (helper, path = "a.txt") => (await helper.request("file-read", { cwd, path })).result.refusal;
await scenario("A session without the write permission says so before anyone edits.", { files: { "a.txt": "one\n" }, permissions: PERMISSIONS.slice(0, 2) },
  async ({ helper }) => assert.match(await refusal(helper), /permission to write files/));
await scenario("A link out of the checkout is read-only.", { files: { "a.txt": "one\n" }, read: { readOnly: true } },
  async ({ helper }) => assert.match(await refusal(helper), /outside this checkout/));
await scenario("A file cut off at T3's limit is read-only.", { files: { "a.txt": "one\n" }, read: { truncated: true, byteLength: 5e6 } },
  async ({ helper }) => assert.match(await refusal(helper), /too large/));
await scenario("Text that T3 could not decode whole is read-only.", { files: { "a.txt": "one\uFFFD\n" }, read: { byteLength: 5 } },
  async ({ helper }) => assert.match(await refusal(helper), /UTF-8/));
await scenario("A file of the host outside the checkout is read-only.", { files: { "/etc/hosts": "one\n", "~/notes": "two\n" } },
  async ({ helper }) => {
    assert.match(await refusal(helper, "/etc/hosts"), /outside this checkout/);
    assert.match(await refusal(helper, "~/notes"), /outside this checkout/);
    assert.match((await helper.request("file-read", { cwd, path: "gone.txt" })).error, /Check that it exists/);
  });

for (const [error, text] of [[{ _tag: "ProjectWriteFileError", failure: "resolved_path_outside_root", message: "raw detail" }, /outside this checkout, or in its \.git/],
  [{ _tag: "EnvironmentAuthorizationError", message: "raw detail", requiredScope: "filesystem:write" }, /permission to write files/],
  [{ _tag: "ProjectWriteFileError", failure: "operation_failed", message: "raw detail" }, /could not save/]]) {
  await scenario(`A refused save is told in words: ${text}`, { files: { "a.txt": "one\n" },
    rpc({ tag }, _reply, fail) { if (tag !== "projects.writeFile") return false; fail(error); return true; } },
  async ({ helper }) => {
    const reply = await helper.request("file-write", { cwd, path: "a.txt", contents: "two\n", revision: revision("one\n") });
    assert.match(reply.error, text);
    assert.doesNotMatch(reply.error, /raw detail/);
  });
}

const directory = mkdtempSync(join(tmpdir(), "t3-files-"));
try {
  const target = join(directory, "copy.bin");
  let answer = [200, Buffer.from([0, 1, 2, 255])];
  await scenario("A download replaces a local file only once it is complete.", {
    rpc({ tag }, reply) {
      if (tag !== "assets.createUrl") return false;
      reply({ relativeUrl: "/api/assets/token/a.bin", expiresAt: Date.now() + 60_000 });
      return true;
    },
    http(req, res) {
      if (!req.url.startsWith("/api/assets/")) return false;
      if (answer[1] === null) { res.writeHead(200, { "Content-Length": 100 }); res.write("part"); setTimeout(() => res.destroy(), 20); }
      else res.writeHead(answer[0]).end(answer[1]);
      return true;
    },
  }, async ({ helper, sent }) => {
    assert.deepEqual((await helper.request("file-download", { cwd, path: "a.bin", destination: target })).result, { path: target });
    assert.deepEqual([...readFileSync(target)], [0, 1, 2, 255]);
    assert.equal(sent("assets.createUrl")[0].resource.disposition, "attachment");
    writeFileSync(target, "kept");
    for (const next of [[404, ""], [200, null]]) {
      answer = next;
      assert.match((await helper.request("file-download", { cwd, path: "a.bin", destination: target })).error, /could not download/);
      assert.equal(readFileSync(target, "utf8"), "kept");
    }
    assert.match((await helper.request("file-download", { cwd, path: "a.bin", destination: "copy.bin" })).error, /absolute/);
  });

  const waiting = [];
  await scenario("Two downloads to one file do not break each other.", {
    rpc({ tag }, reply) {
      if (tag !== "assets.createUrl") return false;
      reply({ relativeUrl: "/api/assets/token/a.bin", expiresAt: Date.now() + 60_000 });
      return true;
    },
    http(req, res) {
      if (!req.url.startsWith("/api/assets/")) return false;
      res.writeHead(200, { "Content-Length": 5 }).write("wh");
      waiting.push(res);
      // Each is under way before either ends.
      if (waiting.length === 2) setTimeout(() => { for (const each of waiting) each.end("ole"); }, 100);
      return true;
    },
  }, async ({ helper }) => {
    const get = () => helper.request("file-download", { cwd, path: "a.bin", destination: target });
    for (const reply of await Promise.all([get(), get()])) assert.deepEqual(reply.result, { path: target }, reply.error);
    assert.equal(readFileSync(target, "utf8"), "whole");
    assert.deepEqual(readdirSync(directory), ["copy.bin"]);
  });
} finally { rmSync(directory, { recursive: true, force: true }); }
