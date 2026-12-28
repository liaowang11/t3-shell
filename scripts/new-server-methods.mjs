#!/usr/bin/env node
// Print the WebSocket methods and thread commands that the T3 checkout NEW has and OLD lacks,
// for server-methods.ts.  Usage: scripts/new-server-methods.mjs /path/to/OLD /path/to/NEW
import { readdirSync, readFileSync } from "node:fs";
import path from "node:path";

function names(checkout) {
  const dir = path.join(checkout, "packages/contracts/src");
  const found = new Set();
  for (const file of readdirSync(dir)) {
    if (!file.endsWith(".ts") || file.includes(".test.")) continue;
    const source = readFileSync(path.join(dir, file), "utf8");
    for (const [, body] of source.matchAll(/WS_METHODS = \{([\s\S]*?)\n\} as const/g)) {
      for (const [, name] of body.matchAll(/:\s*"([^"]+)"/g)) found.add(name);
    }
    if (file !== "orchestrationV2.ts") continue;
    for (const [, name] of source.matchAll(/type: Schema\.Literal\("([a-z-]+(?:\.[a-z-]+)+)"\)/g)) found.add(`command:${name}`);
  }
  if (found.size === 0) throw new Error(`No T3 methods found in ${dir}`);
  return found;
}

const [older, newer] = process.argv.slice(2);
if (!newer) throw new Error("Usage: scripts/new-server-methods.mjs /path/to/OLD /path/to/NEW");
const before = names(older);
console.log([...names(newer)].filter((name) => !before.has(name)).sort().join("\n"));
