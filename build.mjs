import { promptLinkAdapter } from './prompt-link-source.mjs';
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdirSync, readFileSync, realpathSync, renameSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';

const here = path.dirname(fileURLToPath(import.meta.url));
const pkg = JSON.parse(readFileSync(path.join(here, 'package.json'), 'utf8'));
const lock = JSON.parse(readFileSync(path.join(here, 't3code.lock.json'), 'utf8'));

const args = process.argv.slice(2);
const allowMismatch = args.includes('--allow-mismatch');
const positional = args.filter((arg) => arg !== '--allow-mismatch');
if (positional.length > 1) {
  throw new Error(`Usage: npm run build -- [--allow-mismatch] /path/to/t3code (pinned: ${lock.repo}@${lock.tag})`);
}
const checkout = positional[0] ?? process.env.T3CODE_DIR;
if (!checkout) {
  throw new Error(`Usage: npm run build -- [--allow-mismatch] /path/to/t3code (pinned: ${lock.repo}@${lock.tag} ${lock.rev})`);
}

const upstream = realpathSync(checkout);
const revision = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: upstream, encoding: 'utf8' }).trim();
if (revision !== lock.rev) {
  const detail = `Expected ${lock.repo} ${lock.tag} (${lock.rev}), got ${revision}`;
  if (!allowMismatch) throw new Error(detail);
  console.warn(`Warning: ${detail}`);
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
alias['@t3-shell/prompt-links'] = promptLinkAdapter(here, upstream);
// Stock modules the package does not export, bundled from the same pinned checkout.
for (const file of ['state/threadInbox']) {
  alias[`@t3tools/client-runtime/${file}`] = path.resolve(runtime, `src/${file}.ts`);
}
alias['@t3tools/provider-core/modelShortName'] = path.resolve(upstream, 'packages/provider-core/src/modelShortName.ts');

mkdirSync(path.join(here, 'dist'), { recursive: true });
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
  define: {
    __T3_SHELL_VERSION__: JSON.stringify(pkg.version),
    __T3_CODE_TAG__: JSON.stringify(lock.tag),
    __T3_CODE_REV__: JSON.stringify(revision),
  },
  banner: { js: 'import { createRequire } from "node:module"; const require = createRequire(import.meta.url);' },
});
renameSync(path.join(here, 'dist/helper.mjs.tmp'), path.join(here, 'dist/helper.mjs'));
copyFileSync(path.join(upstream, 'LICENSE'), path.join(here, 'dist/T3-LICENSE'));
