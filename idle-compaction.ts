import { compactBeforeSendTokens } from "@t3tools/client-runtime/state/context-window";
import { deriveThreadQueueWorkflowState } from "@t3tools/client-runtime/state/thread-workflows";
import { CommandId, MessageId, type OrchestrationV2ThreadProjection, type ServerProvider, type ServerSettings } from "@t3tools/contracts";
import { randomUUID } from "node:crypto";

/** The tokens that sending TEXT now compacts first, as T3's "When you return" setting asks, or null. */
export async function tokensToCompact(projection: OrchestrationV2ThreadProjection, text: string,
  config: () => Promise<{ readonly providers: readonly ServerProvider[]; readonly settings: ServerSettings }>) {
  const { activeRun, queuedRuns } = deriveThreadQueueWorkflowState(projection);
  // Only Claude's context goes stale, so no other send waits for the settings.
  if (activeRun !== null || queuedRuns.length > 0 || !projection.providerThreads.some(({ id, driver }) =>
    id === projection.thread.activeProviderThreadId && driver === "claudeAgent")) return null;
  return compactBeforeSendTokens({ projection, visibleTurnItems: projection.visibleTurnItems, selection: projection.thread.modelSelection,
    ...await config(), text, threadIdle: true, now: new Date().toISOString() });
}

/** The command that compacts; the prompt itself then has to queue behind it. */
export const compactOnReturn = (threadId: OrchestrationV2ThreadProjection["thread"]["id"]) => ({
  type: "message.dispatch" as const, commandId: CommandId.make(randomUUID()), messageId: MessageId.make(randomUUID()), threadId,
  text: "/compact", attachments: [], idleCompaction: "onReturn" as const, createdBy: "user" as const, creationSource: "web" as const,
  dispatchMode: { type: "start_immediately" as const },
});
