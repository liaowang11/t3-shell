// Where a thread runs: which checkout, which branch, and who else works there.
import type { OrchestrationV2ThreadShell } from "@t3tools/contracts";
import { shellRuntime, threadRuntimeIsActive } from "@t3tools/client-runtime/state/models";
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
