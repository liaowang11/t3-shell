import { parseNewThreadLink as parse, promptLinkSourceControl } from "@t3tools/client-runtime/prompt-links";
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
export function parsePromptLinkRepository(path: string) {
  return promptLinkSourceControl.repository(`https://github.com/${path}`);
}
export function promptLinkPullRequestUrl(pr: PromptLinkPullRequest): string { return pr.url; }
export function pullRequestRepository(pr: PromptLinkPullRequest): PromptLinkRepository { return pr.repository; }
export function repositoryPath(repo: PromptLinkRepository): string { return repo.path; }
