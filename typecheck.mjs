import { promptLinkAdapter } from './prompt-link-source.mjs';
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const lock = JSON.parse(readFileSync(path.join(here, 't3code.lock.json'), 'utf8'));
const args = process.argv.slice(2);
if (args.length > 1) {
  throw new Error(`Usage: npm run typecheck -- /path/to/t3code (pinned: ${lock.repo}@${lock.tag})`);
}
const checkout = args[0] ?? process.env.T3CODE_DIR;
if (!checkout) {
  throw new Error(`Usage: npm run typecheck -- /path/to/t3code (pinned: ${lock.repo}@${lock.tag})`);
}

const upstream = realpathSync(checkout);
const runtime = path.join(upstream, 'packages/client-runtime');
const runtimeExports = JSON.parse(readFileSync(path.join(runtime, 'package.json'), 'utf8')).exports;
const paths = {};

for (const [key, entry] of Object.entries(runtimeExports)) {
  if (!key.startsWith('./')) continue;
  const target = typeof entry === 'string' ? entry : entry.default;
  if (typeof target === 'string') {
    paths[`@t3tools/client-runtime${key.slice(1)}`] = [path.resolve(runtime, target)];
  }
}
paths['@t3-shell/prompt-links'] = [promptLinkAdapter(here, upstream)];
paths['@t3tools/client-runtime/state/threadInbox'] = [path.resolve(runtime, 'src/state/threadInbox.ts')];
paths['@t3tools/provider-core/modelShortName'] = [path.resolve(upstream, 'packages/provider-core/src/modelShortName.ts')];

for (const pkgName of ['contracts', 'shared']) {
  const pkgDir = path.join(upstream, 'packages', pkgName);
  const pkgJson = JSON.parse(readFileSync(path.join(pkgDir, 'package.json'), 'utf8'));
  const pkgExports = pkgJson.exports ?? {};
  for (const [key, entry] of Object.entries(pkgExports)) {
    const target = typeof entry === 'string' ? entry : entry.default;
    if (typeof target !== 'string') continue;
    const alias = key === '.' ? `@t3tools/${pkgName}` : `@t3tools/${pkgName}${key.slice(1)}`;
    paths[alias] = [path.resolve(pkgDir, target)];
  }
  const srcIndex = path.join(pkgDir, 'src/index.ts');
  if (!paths[`@t3tools/${pkgName}`] && existsSync(srcIndex)) {
    paths[`@t3tools/${pkgName}`] = [srcIndex];
  }
  paths[`@t3tools/${pkgName}/*`] = [path.join(pkgDir, 'src/*.ts'), path.join(pkgDir, 'src/*/index.ts')];
}

// Effect and any transitive runtime packages live in pnpm's per-package or root node_modules.
const effectDir = [
  path.join(runtime, 'node_modules/effect'),
  path.join(upstream, 'node_modules/effect'),
].find((candidate) => existsSync(path.join(candidate, 'package.json')));

if (effectDir) {
  const effectPkg = JSON.parse(readFileSync(path.join(effectDir, 'package.json'), 'utf8'));
  const effectExports = effectPkg.exports ?? {};
  for (const [key, entry] of Object.entries(effectExports)) {
    if (key !== '.' && !key.startsWith('./')) continue;
    const runtimeTarget = typeof entry === 'string' ? entry : (entry?.import ?? entry?.default);
    // Effect 4's string exports point to JS with adjacent declarations, including
    // the wildcard subpaths. Explicit path aliases need the declaration extension.
    const target = entry?.types ?? runtimeTarget?.replace(/\.js$/, '.d.ts');
    if (typeof target !== 'string') continue;
    const alias = key === '.' ? 'effect' : `effect${key.slice(1)}`;
    paths[alias] = [path.resolve(effectDir, target)];
  }
  if (!paths['effect']) {
    paths['effect'] = [path.join(effectDir, 'dist/dts/index.d.ts')];
  }
  if (!paths['effect/*']) {
    paths['effect/*'] = [path.join(effectDir, 'dist/dts/*.d.ts'), path.join(effectDir, 'dist/dts/*/index.d.ts')];
  }
}

const tsconfigPath = path.join(here, 'tsconfig.generated.json');
const tsconfig = {
  compilerOptions: {
    target: 'ES2024',
    module: 'ESNext',
    moduleResolution: 'Bundler',
    allowImportingTsExtensions: true,
    noEmit: true,
    strict: true,
    skipLibCheck: true,
    paths,
    types: ['node'],
    typeRoots: [
      path.join(here, 'node_modules/@types'),
      path.join(upstream, 'node_modules/@types'),
    ],
  },
  files: ['helper.ts', 'dpop-auth.ts', 'thread-history.ts'],
};

writeFileSync(tsconfigPath, `${JSON.stringify(tsconfig, null, 2)}\n`);
try {
  const localTsc = path.join(here, 'node_modules/.bin/tsc');
  const command = existsSync(localTsc) ? localTsc : 'tsc';
  const result = spawnSync(command, ['-p', tsconfigPath], { cwd: here, stdio: 'inherit' });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
} finally {
  rmSync(tsconfigPath, { force: true });
}
