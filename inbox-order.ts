import { activeSortKeys } from "@t3tools/client-runtime/state/thread-sort";
import { inboxActiveOrder } from "@t3tools/client-runtime/state/threadInbox";
import type { EnvironmentThreadShell } from "@t3tools/client-runtime/state/models";

// Emacs merges these keys across helpers, one per connected server.
export function inboxOrder<T extends EnvironmentThreadShell>(rows: T[], returnedAt?: (row: T) => number | undefined) {
  return activeSortKeys(rows, returnedAt ? inboxActiveOrder(returnedAt) : undefined);
}
