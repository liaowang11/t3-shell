import type { PromptLinkRepository, PromptLinkPullRequest } from "@t3tools/shared/promptLinks";

export { parseNewThreadLink, parsePromptLinkRepository, promptLinkPullRequestUrl } from "@t3tools/shared/promptLinks";
export function pullRequestRepository(pr: PromptLinkPullRequest): PromptLinkRepository { return pr; }
export function repositoryPath(repo: PromptLinkRepository): string { return `${repo.owner}/${repo.name}`; }
