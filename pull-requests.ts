// Reading, reviewing and changing pull requests.  T3's own rules say what an account may do, so
// Emacs offers only what the server would accept.
import { allowedPullRequestMergeMethods, allowedPullRequestUpdateMethods, canPerformPullRequestAction } from "@t3tools/client-runtime/pull-request-actions";
import { canEditPullRequestChangeRequest, canEditPullRequestComment, canResolvePullRequestThread } from "@t3tools/client-runtime/pull-request-editing";
import {
  PullRequestAction, type PullRequestActivity, type PullRequestConversationThread, type PullRequestDetail,
  pullRequestConversationThreads, PullRequestThreadCommentsInput, PullRequestThreadReplyInput,
  PullRequestThreadResolutionInput, WS_METHODS,
} from "@t3tools/contracts";
import type * as Effect from "effect/Effect";
import * as Schema from "effect/Schema";
import type { Client } from "./helper.ts";

export interface PullRequestAccess {
  readonly client: Client;
  readonly run: <A, E>(request: Effect.Effect<A, E>) => Promise<A>;
  /** Makes the kind of error whose message reaches the user. */
  readonly error: (message: string) => Error;
}

const tagOf = (error: unknown) =>
  error !== null && typeof error === "object" && "_tag" in error ? error._tag : undefined;

const OPERATION_PREFIX = /^(?:Pull request|Issue) operation \w+ failed:\s*/iu;
const TOOL_NOISE = [/^[\w ]{0,20}(cli|api)?\s*(command\s*)?failed\.?$/iu, /^exited? with (code|status) \d+\.?$/iu, /^unknown error\.?$/iu];
const MAX_DETAIL = 320;

/** What T3 says went wrong, as its own pages show it; HINT when it says nothing useful. */
export function pullRequestFailure(error: unknown, hint: string): string {
  const tag = tagOf(error);
  if (tag === "EnvironmentAuthorizationError") {
    return `This T3 session lacks the ${(error as { requiredScope?: string }).requiredScope ?? "source-control:write"} permission.`;
  }
  if (tag !== "PullRequestOperationError" && tag !== "PullRequestUnavailableError" && tag !== "GitCommandError") return hint;
  const text = tag === "GitCommandError" ? (error as unknown as { detail: string }).detail : (error as Error).message;
  const detail = text.replace(OPERATION_PREFIX, "").trim();
  if (!detail || TOOL_NOISE.some((pattern) => pattern.test(detail))) return hint;
  return detail.length <= MAX_DETAIL ? detail : `${detail.slice(0, MAX_DETAIL - 1).trimEnd()}…`;
}

function conversation(detail: PullRequestDetail, activity: PullRequestActivity) {
  const { review } = detail.capabilities;
  const comments = <T extends Parameters<typeof canEditPullRequestComment>[1]>(list: readonly T[]) =>
    list.map((comment) => ({ ...comment, canEdit: canEditPullRequestComment(detail, comment) }));
  return {
    comments: comments(activity.comments),
    commentsTruncated: activity.commentsTruncated || activity.reviewThreadsTruncated === true,
    reviewThreads: pullRequestConversationThreads(activity).map((thread: PullRequestConversationThread) => ({
      ...thread,
      canReply: review.reply,
      canResolve: review.resolve && canResolvePullRequestThread(detail, thread),
      comments: comments(thread.comments.map((comment) => ({ ...comment, kind: "review-comment" as const }))),
    })),
  };
}

/** What Emacs shows of a pull request; ACTIVITY is null when the server could not read it. */
export function pullRequestPage(detail: PullRequestDetail, activity: PullRequestActivity | null) {
  const { capabilities, viewerPermissions } = detail;
  return {
    ...detail,
    can: {
      actions: PullRequestAction.literals.filter((action) => canPerformPullRequestAction(detail, action)),
      mergeMethods: allowedPullRequestMergeMethods(detail),
      updateMethods: allowedPullRequestUpdateMethods(detail),
      verdicts: capabilities.review.verdicts.filter((verdict) => viewerPermissions.verdicts.includes(verdict)),
      edit: canEditPullRequestChangeRequest(detail),
      labels: capabilities.labels === true && viewerPermissions.labels !== false,
      reviewers: capabilities.reviewers.request && capabilities.reviewers.listCandidates && viewerPermissions.requestReviewers,
    },
    ...(activity ? conversation(detail, activity) : { commentsUnavailable: true }),
  };
}

const METHODS = ["pr-reply", "pr-resolve", "pr-thread-comments"] as const;
export type PullRequestMethod = typeof METHODS[number];
export const isPullRequestMethod = (method: unknown): method is PullRequestMethod => METHODS.some((name) => name === method);

export async function pullRequestRequest(access: PullRequestAccess, method: PullRequestMethod, params: Record<string, unknown>): Promise<unknown> {
  const { client } = access;
  const read = <T, E>(schema: Schema.Codec<T, E>): T => {
    try {
      return Schema.decodeUnknownSync(schema)(params);
    } catch {
      throw access.error("This pull request action is incomplete. Reopen the page and try again.");
    }
  };
  const run = <A, E>(request: Effect.Effect<A, E>, hint: string) => access.run(request).catch((error: unknown) => {
    throw access.error(pullRequestFailure(error, hint));
  });
  const unsure = (what: string) => `${what} not acknowledged. Refresh before trying again.`;
  switch (method) {
    case "pr-reply":
      await run(client[WS_METHODS.pullRequestsReplyToThread](read(PullRequestThreadReplyInput)), unsure("Reply"));
      return null;
    case "pr-resolve":
      await run(client[WS_METHODS.pullRequestsSetThreadResolution](read(PullRequestThreadResolutionInput)), unsure("Change"));
      return null;
    case "pr-thread-comments":
      return run(client[WS_METHODS.pullRequestsThreadComments](read(PullRequestThreadCommentsInput)), "Could not load more of this thread.");
  }
}
