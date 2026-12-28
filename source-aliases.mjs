import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';

// Resolve runtime exports once so the compiler and bundler use the same source.
export function runtimeAliases(upstream) {
  const runtime = path.join(upstream, 'packages/client-runtime');
  const entries = JSON.parse(readFileSync(path.join(runtime, 'package.json'), 'utf8')).exports;
  const aliases = {};
  for (const [key, entry] of Object.entries(entries)) {
    const target = typeof entry === 'string' ? entry : entry.default;
    if (key.startsWith('./') && typeof target === 'string') {
      aliases[`@t3tools/client-runtime${key.slice(1)}`] = path.resolve(runtime, target);
    }
  }
  return {
    ...aliases,
    '@t3tools/client-runtime/state/threadInbox': path.resolve(runtime, 'src/state/threadInbox.ts'),
    '@t3tools/provider-core/modelShortName': path.resolve(upstream, 'packages/provider-core/src/modelShortName.ts'),
    '@t3tools/ssh/tunnel': path.resolve(upstream, 'packages/ssh/src/tunnel.ts'),
  };
}

// Since v0.1.18 the contracts package has one export per module and no entry of
// its own.  Give the compiler and the bundler an entry that exports them all.
// Call `remove` when the build is over.
export function contractsEntry(upstream) {
  const root = path.join(upstream, 'packages/contracts');
  const entries = JSON.parse(readFileSync(path.join(root, 'package.json'), 'utf8')).exports;
  if (entries['.']) return { aliases: {}, remove() {} };
  const modules = Object.entries(entries).map(([key, entry]) =>
    [key.slice(1), path.resolve(root, typeof entry === 'string' ? entry : entry.default ?? entry.import)]);
  const dir = mkdtempSync(path.join(tmpdir(), 't3-shell-contracts-'));
  const entry = path.join(dir, 'index.ts');
  writeFileSync(entry, modules.map(([, target]) => `export * from ${JSON.stringify(target)};\n`).join(''));
  return {
    aliases: {
      ...Object.fromEntries(modules.map(([key, target]) => [`@t3tools/contracts${key}`, target])),
      '@t3tools/contracts': entry,
    },
    remove() { rmSync(dir, { recursive: true, force: true }); },
  };
}
