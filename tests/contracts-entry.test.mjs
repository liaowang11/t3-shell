// The contracts package had one entry until T3 0.1.17 and has one per module since 0.1.18.
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import { contractsEntry } from "../source-aliases.mjs";

function checkout(t, exports) {
  const dir = mkdtempSync(path.join(tmpdir(), "t3-shell-checkout-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const contracts = path.join(dir, "packages/contracts");
  mkdirSync(contracts, { recursive: true });
  writeFileSync(path.join(contracts, "package.json"), JSON.stringify({ exports }));
  return { dir, contracts };
}

test("a checkout whose contracts have an entry needs no alias", (t) => {
  const { dir } = checkout(t, { ".": { import: "./src/index.ts" }, "./relay": { import: "./src/relay.ts" } });
  assert.deepEqual(contractsEntry(dir).aliases, {});
});

test("a checkout with one export per module gets an entry with all of them", (t) => {
  const { dir, contracts } = checkout(t, { "./auth": "./src/auth.ts", "./git/refs": { default: "./src/refs.ts" } });
  const entry = contractsEntry(dir);
  t.after(entry.remove);
  assert.equal(entry.aliases["@t3tools/contracts/auth"], path.join(contracts, "src/auth.ts"));
  assert.equal(entry.aliases["@t3tools/contracts/git/refs"], path.join(contracts, "src/refs.ts"));
  const file = entry.aliases["@t3tools/contracts"];
  // esbuild takes the first alias that is a prefix, so the package itself comes last.
  assert.equal(Object.keys(entry.aliases).at(-1), "@t3tools/contracts");
  assert.deepEqual(readFileSync(file, "utf8").trim().split("\n"),
    ["src/auth.ts", "src/refs.ts"].map((name) => `export * from ${JSON.stringify(path.join(contracts, name))};`));
  entry.remove();
  assert.equal(existsSync(path.dirname(file)), false);
});
