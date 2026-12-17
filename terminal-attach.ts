import type { ProviderInstanceId, ThreadId } from "@t3tools/contracts";

export interface TerminalAttachParams {
  readonly threadId: ThreadId;
  readonly terminalId: string;
  readonly cwd?: string;
  readonly worktreePath?: string | null;
  readonly cols?: number;
  readonly rows?: number;
  readonly providerInstanceId?: ProviderInstanceId;
  readonly resume?: boolean;
  readonly restartIfNotRunning?: boolean;
  readonly maxHistoryBytes?: number;
  readonly afterSequence?: number;
  readonly sessionGeneration?: string;
}

export function buildTerminalAttachInput(params: TerminalAttachParams) {
  return {
    threadId: params.threadId,
    terminalId: params.terminalId,
    ...(params.cwd !== undefined ? { cwd: params.cwd } : {}),
    ...(params.worktreePath !== undefined ? { worktreePath: params.worktreePath } : {}),
    ...(params.cols !== undefined ? { cols: params.cols } : {}),
    ...(params.rows !== undefined ? { rows: params.rows } : {}),
    ...(params.providerInstanceId !== undefined ? { providerInstanceId: params.providerInstanceId } : {}),
    ...(params.resume !== undefined ? { resume: params.resume } : {}),
    ...(params.restartIfNotRunning !== undefined ? { restartIfNotRunning: params.restartIfNotRunning } : {}),
    ...(params.maxHistoryBytes !== undefined ? { maxHistoryBytes: params.maxHistoryBytes } : {}),
    ...(params.afterSequence !== undefined ? { afterSequence: params.afterSequence } : {}),
    ...(params.sessionGeneration !== undefined ? { sessionGeneration: params.sessionGeneration } : {}),
  };
}
