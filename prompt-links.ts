import { parseNewThreadLink as parse } from "@t3tools/client-runtime/prompt-links";
import type { PromptLinkPullRequest, PromptLinkRepository } from "@t3tools/shared/promptLinks";

// The Emacs clone/PR confirmation and thread-linking flows currently
// support GitHub only. Do not reinterpret another host's path as GitHub.
export function parseNewThreadLink(query: string): ReturnType<typeof parse> {
  const result = parse(query);
  if (result.ok) {
    const link = result.value;
    const repo = link.kind === "new" ? link.repository : link.pullRequest.repository;
    if (repo && repo.host !== "github.com") return { ok: false, error: "T3 Shell supports GitHub prompt links only." };
  }
  return result;
}
// Not every T3 version exports a reader for a repository alone, so read it from a link.
export function parsePromptLinkRepository(path: string): PromptLinkRepository | null {
  const result = parse(new URLSearchParams({ prompt: "-", repo: `https://github.com/${path}` }).toString());
  return result.ok && result.value.kind === "new" ? result.value.repository : null;
}
export function promptLinkPullRequestUrl(pr: PromptLinkPullRequest): string { return pr.url; }
export function pullRequestRepository(pr: PromptLinkPullRequest): PromptLinkRepository { return pr.repository; }
export function repositoryPath(repo: PromptLinkRepository): string { return repo.path; }
