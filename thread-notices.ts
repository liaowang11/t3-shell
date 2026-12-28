// What T3's own clients say at the end of a thread beside its transcript.
import {
  canResumeThread, deriveResumableRunId, deriveThreadStructureRuntime, presentProviderGoal, providerGoalControls,
} from "@t3tools/client-runtime/state/thread-execution";
import { resolveActiveThreadRun } from "@t3tools/client-runtime/state/thread-workflows";
import type { OrchestrationV2ThreadProjection } from "@t3tools/contracts";

/** The goal the thread's agent pursues, and the changes its provider takes now. */
function goalNotice(projection: OrchestrationV2ThreadProjection) {
  const active = projection.providerThreads.find(({ id }) => id === projection.thread.activeProviderThreadId);
  if (active?.goal == null) return undefined;
  const busy = resolveActiveThreadRun(projection) !== null;
  return { ...presentProviderGoal(active.goal, busy, undefined, "en-US"),
    ...providerGoalControls({ goal: active.goal, driver: active.driver, busy }) };
}

/** Whether T3 waits with the queue because the turn before it was stopped. */
export function queueHeld(projection: OrchestrationV2ThreadProjection): boolean {
  return projection.runs.some(({ status, queueHeld }) => status === "queued" && queueHeld === true);
}

/** The stopped turn that the server would continue now. */
export function resumableRun(projection: OrchestrationV2ThreadProjection) {
  if (projection.thread.archivedAt !== null || projection.thread.deletedAt !== null) return undefined;
  const run = deriveResumableRunId(projection, deriveThreadStructureRuntime(projection));
  return run !== null && canResumeThread(projection, run, queueHeld(projection)) ? run : undefined;
}

export function threadNotices(projection: OrchestrationV2ThreadProjection) {
  return { goal: goalNotice(projection), resumableRunId: resumableRun(projection) };
}
