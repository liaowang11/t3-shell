// What T3's own clients say at the end of a thread beside its transcript.
import { presentProviderGoal, providerGoalControls } from "@t3tools/client-runtime/state/thread-execution";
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

export function threadNotices(projection: OrchestrationV2ThreadProjection) {
  return { goal: goalNotice(projection) };
}
