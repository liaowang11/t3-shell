import { execFileSync } from 'node:child_process';
import { copyFileSync, readFileSync, realpathSync, renameSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';

const expectedRevision = '59651c1761f6c63e9b6056839067066968e6a406';
const here = path.dirname(fileURLToPath(import.meta.url));
const checkout = process.argv[2];
if (!checkout || process.argv.length !== 3) {
  throw new Error('Usage: npm run build -- /path/to/t3code');
}
const upstream = realpathSync(checkout);
const revision = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: upstream, encoding: 'utf8' }).trim();
if (revision !== expectedRevision) {
  throw new Error(`Expected T3 Code v0.1.11 (${expectedRevision}), got ${revision}`);
}
const runtime = path.join(upstream, 'packages/client-runtime');
const exports = JSON.parse(readFileSync(path.join(runtime, 'package.json'), 'utf8')).exports;
const alias = Object.fromEntries([
  './state/orchestration-v2-projection', './state/thread-history-merge', './state/command-output',
  './state/item-support', './state/thread-workflows', './state/thread-sort', './operations/projects', './state/project-grouping',
  './prompt-links', './user-message', './thread-reference', './work-log/presentation', './state/models', './state/thread-settled',
  './secret-request', './operations', './state/thread-undo', './providerSkills',
].map((key) => {
  const entry = exports[key];
  return [`@t3tools/client-runtime${key.slice(1)}`, path.resolve(runtime, typeof entry === 'string' ? entry : entry.default)];
}));
// Stock modules the package does not export, bundled from the same pinned checkout.
for (const file of ['state/threadInbox']) {
  alias[`@t3tools/client-runtime/${file}`] = path.resolve(runtime, `src/${file}.ts`);
}
alias['@t3tools/provider-core/modelShortName'] = path.resolve(upstream, 'packages/provider-core/src/modelShortName.ts');
await build({
  absWorkingDir: here,
  entryPoints: ['helper.ts'],
  // Written aside and renamed into place, so a helper starting meanwhile never reads half a file.
  outfile: 'dist/helper.mjs.tmp',
  platform: 'node',
  target: 'node24',
  format: 'esm',
  bundle: true,
  nodePaths: [path.join(runtime, 'node_modules'), path.join(upstream, 'node_modules')],
  alias,
  banner: { js: 'import { createRequire } from "node:module"; const require = createRequire(import.meta.url);' },
});
renameSync(path.join(here, 'dist/helper.mjs.tmp'), path.join(here, 'dist/helper.mjs'));
copyFileSync(path.join(upstream, 'LICENSE'), path.join(here, 'dist/T3-LICENSE'));
