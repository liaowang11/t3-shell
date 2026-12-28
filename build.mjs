import { contractsEntry, runtimeAliases } from './source-aliases.mjs';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFileSync, existsSync, mkdirSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

export const HELPER_PROTOCOL = 6;

export const HELPER_SOURCE_FILES = [
  'browser-watch.ts',
  'build.mjs',
  'composer-items.ts',
  'diff-files.ts',
  'dpop-auth.ts',
  'helper.ts',
  'idle-compaction.ts',
  'inbox-order.ts',
  'issues.ts',
  'model-preferences.ts',
  'package-lock.json',
  'package.json',
  'pasted-secret.ts',
  'prompt-links.ts',
  'protocol-state.ts',
  'publish.ts',
  'pull-requests.ts',
  'server-admin.ts',
  'mcp-servers.ts',
  'server-access.ts',
  'preferences.ts',
  'usage-limits.ts',
  'server-voice.ts',
  't3-connect.ts',
  'server-methods.ts',
  'source-aliases.mjs',
  'ssh-host.ts',
  't3code.lock.json',
  'terminal-attach.ts',
  'thread-history.ts',
  'thread-notices.ts',
  'thread-workspace.ts',
  'workflow-runs.ts',
  'workspace-files.ts',
];

export function computeHelperSourceHash(here = import.meta.dirname) {
  const hash = createHash('sha256');
  for (const file of HELPER_SOURCE_FILES) {
    hash.update(`${file}\0`);
    hash.update(readFileSync(path.join(here, file)));
    hash.update('\0');
  }
  return hash.digest('hex');
}

function parseCliArgs(argv, here) {
  let outDir = path.join(here, 'dist');
  let allowMismatch = false;
  const positional = [];
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--allow-mismatch') {
      allowMismatch = true;
    } else if (arg === '--out-dir') {
      const value = argv[++i];
      if (!value) throw new Error('Expected a directory after --out-dir');
      outDir = path.resolve(value);
    } else if (arg.startsWith('--out-dir=')) {
      const value = arg.slice('--out-dir='.length);
      if (!value) throw new Error('Expected a directory after --out-dir=');
      outDir = path.resolve(value);
    } else {
      positional.push(arg);
    }
  }
  return { outDir, allowMismatch, positional };
}

async function loadEsbuild() {
  const override = process.env.T3_SHELL_ESBUILD;
  const mod = override
    ? await import(pathToFileURL(path.resolve(override)).href)
    : await import('esbuild');
  const build = mod.build ?? mod.default?.build;
  if (typeof build !== 'function') {
    throw new Error('Could not load esbuild build() function');
  }
  return build;
}

export async function runBuild(argv = process.argv.slice(2)) {
  const here = import.meta.dirname;
  const pkg = JSON.parse(readFileSync(path.join(here, 'package.json'), 'utf8'));
  const lock = JSON.parse(readFileSync(path.join(here, 't3code.lock.json'), 'utf8'));
  const { outDir, allowMismatch, positional } = parseCliArgs(argv, here);

  if (positional.length > 1) {
    throw new Error(`Usage: npm run build -- [--allow-mismatch] [--out-dir DIR] /path/to/t3code (pinned: ${lock.repo}@${lock.tag})`);
  }
  const checkout = positional[0] ?? process.env.T3CODE_DIR;
  if (!checkout) {
    throw new Error(`Usage: npm run build -- [--allow-mismatch] [--out-dir DIR] /path/to/t3code (pinned: ${lock.repo}@${lock.tag} ${lock.rev})`);
  }

  const upstream = realpathSync(checkout);
  const revision = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: upstream, encoding: 'utf8' }).trim();
  if (revision !== lock.rev) {
    const detail = `Expected ${lock.repo} ${lock.tag} (${lock.rev}), got ${revision}`;
    if (!allowMismatch) throw new Error(detail);
    console.warn(`Warning: ${detail}`);
  }

  const helperSourceHash = computeHelperSourceHash(here);
  const runtime = path.join(upstream, 'packages/client-runtime');
  const build = await loadEsbuild();
  mkdirSync(outDir, { recursive: true });

  const helperTmp = path.join(outDir, '.helper.mjs.tmp');
  const helperFinal = path.join(outDir, 'helper.mjs');
  const metaTmp = path.join(outDir, '.helper.meta.json.tmp');
  const metaFinal = path.join(outDir, 'helper.meta.json');
  const licenseTmp = path.join(outDir, '.T3-LICENSE.tmp');
  const licenseFinal = path.join(outDir, 'T3-LICENSE');

  const contracts = contractsEntry(upstream);
  // Written aside and renamed into place so a starting helper never sees a half-written bundle or stale sidecar.
  await build({
    absWorkingDir: here,
    entryPoints: ['helper.ts'],
    outfile: helperTmp,
    platform: 'node',
    target: 'node24',
    format: 'esm',
    bundle: true,
    nodePaths: [path.join(runtime, 'node_modules'), path.join(upstream, 'packages/shared/node_modules'), path.join(upstream, 'node_modules')],
    alias: { ...runtimeAliases(upstream), ...contracts.aliases },
    define: {
      __T3_SHELL_VERSION__: JSON.stringify(pkg.version),
      __T3_HELPER_PROTOCOL__: JSON.stringify(HELPER_PROTOCOL),
      __T3_HELPER_SOURCE_HASH__: JSON.stringify(helperSourceHash),
      __T3_CODE_TAG__: JSON.stringify(lock.tag),
      __T3_CODE_REV__: JSON.stringify(revision),
    },
    banner: { js: 'import { createRequire } from "node:module"; const require = createRequire(import.meta.url);' },
  }).finally(contracts.remove);

  rmSync(metaFinal, { force: true });
  renameSync(helperTmp, helperFinal);
  copyFileSync(path.join(upstream, 'LICENSE'), licenseTmp);
  renameSync(licenseTmp, licenseFinal);
  const meta = {
    helperVersion: pkg.version,
    helperProtocol: HELPER_PROTOCOL,
    helperSourceHash,
    t3CodeTag: lock.tag,
    t3CodeRev: revision,
  };
  writeFileSync(metaTmp, `${JSON.stringify(meta, null, 2)}\n`);
  renameSync(metaTmp, metaFinal);
}

const isEntrypoint = Boolean(
  process.argv[1] &&
  existsSync(process.argv[1]) &&
  realpathSync(process.argv[1]) === realpathSync(import.meta.filename),
);
if (isEntrypoint) {
  await runBuild();
}
