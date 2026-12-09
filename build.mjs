import { runtimeAliases } from './prompt-link-source.mjs';
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdirSync, readFileSync, realpathSync, renameSync } from 'node:fs';
import path from 'node:path';
import { build } from 'esbuild';

const here = import.meta.dirname;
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
  alias: runtimeAliases(here, upstream),
  define: {
    __T3_SHELL_VERSION__: JSON.stringify(pkg.version),
    __T3_CODE_TAG__: JSON.stringify(lock.tag),
    __T3_CODE_REV__: JSON.stringify(revision),
  },
  banner: { js: 'import { createRequire } from "node:module"; const require = createRequire(import.meta.url);' },
});
renameSync(path.join(here, 'dist/helper.mjs.tmp'), path.join(here, 'dist/helper.mjs'));
copyFileSync(path.join(upstream, 'LICENSE'), path.join(here, 'dist/T3-LICENSE'));
