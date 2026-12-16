import type { EnvironmentThreadShell } from "@t3tools/client-runtime/state/models";

// Prior to arranged inbox moves, Working used the most recent return directly.
export function inboxOrder<T extends EnvironmentThreadShell>(rows: T[], returnedAt?: (row: T) => number | undefined) {
  return new Map(rows.map(row => {
    const time = Math.max(Date.parse(row.createdAt), Date.parse(row.unsettledAt ?? "") || 0,
      returnedAt ? Date.parse(row.latestRun?.requestedAt ?? "") || 0 : 0,
      returnedAt ? Date.parse(row.latestRun?.completedAt ?? "") || 0 : 0, returnedAt?.(row) ?? 0);
    return [row, (!returnedAt && row.activeOrderKey) || String(1e14 - time)] as const;
  }));
}
