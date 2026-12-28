// Where a thread runs: which checkout, which branch, and who else works there.
import { missingWorkspacePath, type OrchestrationV2ThreadProjection, type OrchestrationV2ThreadShell } from "@t3tools/contracts";
import { shellRuntime, threadRuntimeIsActive } from "@t3tools/client-runtime/state/models";
import { deriveThreadStructureRuntime } from "@t3tools/client-runtime/state/thread-execution";
import { normalizeProjectPathForComparison } from "@t3tools/shared/path";

export const sameFolder = (a: string, b: string) =>
  normalizeProjectPathForComparison(a) === normalizeProjectPathForComparison(b);

/** The first of ROWS that works in CHECKOUT now; WORKSPACE-OF says where a row runs. */
export function workingIn(rows: Iterable<OrchestrationV2ThreadShell>, checkout: string,
  workspaceOf: (row: OrchestrationV2ThreadShell) => string | undefined): OrchestrationV2ThreadShell | undefined {
  for (const row of rows) {
    const workspace = workspaceOf(row);
    if (workspace !== undefined && sameFolder(workspace, checkout) && threadRuntimeIsActive(shellRuntime(row))) return row;
  }
  return undefined;
}

/** The thread's own folder, when its last turn failed because that folder is gone.  FAILURE tells one such turn from the next. */
export function missingWorkspace(projection: OrchestrationV2ThreadProjection, workspace: string | undefined) {
  const names = (text: string | null | undefined) => workspace !== undefined && missingWorkspacePath(text) === workspace;
  // Most threads never failed this way; only then is the whole runtime worth deriving.
  if (!projection.providerSessions.some((session) => names(session.lastError)) &&
      !projection.turnItems.some((item) => item.type === "error" && names(item.failure.message))) return undefined;
  const runtime = deriveThreadStructureRuntime(projection);
  return names(runtime?.lastError) ? { path: workspace!, failure: runtime!.lastErrorSource ?? projection.thread.id } : undefined;
}
