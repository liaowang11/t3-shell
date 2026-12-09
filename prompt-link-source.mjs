import { readFileSync } from 'node:fs';
import path from 'node:path';

// Select from the checkout being compiled (also for --allow-mismatch), not
// from the version printed by a remote server or embedded in the client pin.
export function promptLinkAdapter(here, upstream) {
  const source = readFileSync(path.join(upstream, 'packages/shared/src/promptLinks.ts'), 'utf8');
  if (/^export function parsePromptLinkRepository\(/m.test(source)) return path.join(here, 'prompt-link-legacy.ts');
  if (/^export interface PromptLinkSourceControl\b/m.test(source)) return path.join(here, 'prompt-link-source-control.ts');
  throw new Error('Unsupported upstream prompt-link API; update the source compatibility adapter.');
}

// Resolve runtime exports once so the compiler and bundler use the same source.
export function runtimeAliases(here, upstream) {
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
    '@t3-shell/prompt-links': promptLinkAdapter(here, upstream),
    '@t3tools/client-runtime/state/threadInbox': path.resolve(runtime, 'src/state/threadInbox.ts'),
    '@t3tools/provider-core/modelShortName': path.resolve(upstream, 'packages/provider-core/src/modelShortName.ts'),
  };
}
