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
