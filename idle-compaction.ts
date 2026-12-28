import { compactBeforeSendTokens } from "@t3tools/client-runtime/state/context-window";
import { deriveThreadQueueWorkflowState } from "@t3tools/client-runtime/state/thread-workflows";
import { CommandId, MessageId, type OrchestrationV2ThreadProjection, type ServerProvider, type ServerSettings } from "@t3tools/contracts";
import { randomUUID } from "node:crypto";

/** Whether the thread is idle with a context that goes stale: only Claude's does. */
function mayCompact(projection: OrchestrationV2ThreadProjection): boolean {
  const { activeRun, queuedRuns } = deriveThreadQueueWorkflowState(projection);
  return activeRun === null && queuedRuns.length === 0 && projection.providerThreads.some(({ id, driver }) =>
    id === projection.thread.activeProviderThreadId && driver === "claudeAgent");
}

/** The tokens that sending TEXT now compacts first, as T3's "When you return" setting asks, or null. */
export async function tokensToCompact(current: () => OrchestrationV2ThreadProjection, text: string,
  config: () => Promise<{ readonly providers: readonly ServerProvider[]; readonly settings: ServerSettings }>) {
  // No other send waits for the settings.
  if (!mayCompact(current())) return null;
  const known = await config();
  // The thread may have gone on meanwhile.
  const projection = current();
  return mayCompact(projection) ? compactBeforeSendTokens({ projection, visibleTurnItems: projection.visibleTurnItems,
    selection: projection.thread.modelSelection, ...known, text, threadIdle: true, now: new Date().toISOString() }) : null;
}

/** The command that compacts; the prompt itself then has to queue behind it. */
export const compactOnReturn = (threadId: OrchestrationV2ThreadProjection["thread"]["id"]) => ({
  type: "message.dispatch" as const, commandId: CommandId.make(randomUUID()), messageId: MessageId.make(randomUUID()), threadId,
  text: "/compact", attachments: [], idleCompaction: "onReturn" as const, createdBy: "user" as const, creationSource: "web" as const,
  dispatchMode: { type: "start_immediately" as const },
});
