// Where a thread runs: which checkout, which branch, and who else works there.
import { missingWorkspacePath, type OrchestrationV2ThreadProjection, type OrchestrationV2ThreadShell, type WorktreeSetupSnapshot, worktreeSetupStageLabel } from "@t3tools/contracts";
import { shellRuntime, threadRuntimeIsActive } from "@t3tools/client-runtime/state/models";
import { deriveThreadStructureRuntime } from "@t3tools/client-runtime/state/thread-execution";
import { worktreeSetupAgentStarted } from "@t3tools/client-runtime/worktree-setup";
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

export interface SetupReport {
  readonly phase: WorktreeSetupSnapshot["phase"];
  /** The step it is at, or the one that failed. */
  readonly step: string | null;
  readonly detail: string | null;
  readonly tail: ReadonlyArray<string>;
  readonly error: string | null;
  readonly endedAt: string | null;
  readonly cancellable: boolean;
}

/** What a reader wants to know of SNAPSHOT: its current or failed step, not all of them. */
export function setupReport(snapshot: WorktreeSetupSnapshot): SetupReport {
  const { phase, stages, setupScript, error, endedAt } = snapshot;
  const stage = stages.find(({ status }) => status === (phase === "running" ? "running" : "failed"));
  return {
    phase,
    step: stage === undefined ? null
      : stage.id === "setup-script" && setupScript ? setupScript.name : worktreeSetupStageLabel(stage.id),
    detail: stage === undefined ? null
      : stage.id === "checkout" && phase === "running" && stage.percent !== null ? `${stage.percent}%` : stage.detail,
    tail: stage?.tail ?? [],
    error,
    endedAt,
    // Once the agent started T3 lets the setup run on.
    cancellable: phase === "running" && !worktreeSetupAgentStarted(snapshot),
  };
}
