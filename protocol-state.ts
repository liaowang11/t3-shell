// Cross-version rules shared by the helper's shell stream and mutation handlers.
// Keep them independent of the transport so schema changes can be exercised offline.
type Project = { readonly workspaceRoot: string; readonly repositoryIdentity?: unknown };

export function retainProjectIdentity<P extends Project>(previous: P | undefined, next: P): P {
  return next.repositoryIdentity == null && previous?.repositoryIdentity != null && previous.workspaceRoot === next.workspaceRoot
    ? { ...next, repositoryIdentity: previous.repositoryIdentity } : next;
}

// Enrichment is metadata-only: it cannot resurrect a deleted project, undo a move,
// or clear a known identity unless that root was actually resolved by this refresh.
export function enrichedProject<P extends Project>(current: P, candidate: P, resolved: ReadonlySet<string>): P {
  if (current.workspaceRoot !== candidate.workspaceRoot) return current;
  if (resolved.has(current.workspaceRoot) || (current.repositoryIdentity == null && candidate.repositoryIdentity != null)) {
    return { ...current, repositoryIdentity: candidate.repositoryIdentity };
  }
  return current;
}

type Checkpoint = { readonly scopeId: string; readonly status: string; readonly ordinalWithinScope: number;
  readonly appRunOrdinal: number | null };
type Scope = { readonly id: string; readonly repositoryPath?: unknown };

export function checkpointBefore<C extends Checkpoint>(checkpoints: readonly C[], scopes: readonly Scope[], ordinal: number): C | undefined {
  const repositoryIds = new Set(scopes.filter((s) => typeof s.repositoryPath === "string").map((s) => s.id));
  // Missing snapshots can still roll back a conversation. Both supported server
  // versions permit ready/missing; do not offer "error" to an older server.
  return checkpoints.findLast((c) => !repositoryIds.has(c.scopeId) && (c.status === "ready" || c.status === "missing")
    && (ordinal === 0 ? c.ordinalWithinScope === 0 && c.appRunOrdinal === null : c.appRunOrdinal === ordinal));
}

// Our top-of-timeline request cannot be applied to a different cursor (including an
// interior gap in v0.1.14). Deferred work has its own anchor-specific check.
export function sameTopCursor(request: string, history: { readonly historyCursor: string | null }): boolean {
  return history.historyCursor === request;
}

// The read and dispatch must execute in the same synchronous turn, *after* all
// preparation, including uploads. Only the server could make this a cross-client CAS.
export async function finishQueuedEdit<P, R>(prepared: P | Promise<P>, current: () => boolean,
    changed: () => Error, dispatch: (value: P) => R): Promise<R> {
  const value = await prepared;
  if (!current()) throw changed();
  return dispatch(value);
}

// One thread-local lease from preparation through commit. Never persisted on reconnect.
// A timer releases abandoned preparations; the deadline check also handles delayed timers.
type RewindState =
  | { phase: "working"; owner: symbol }
  | { phase: "prepared"; nonce: string; expiresAt: number; timer: NodeJS.Timeout; commit: (owner: symbol) => Promise<readonly string[]> };

export class RewindLease {
  #state: RewindState | undefined;
  readonly #lifetime: AbortSignal;

  constructor(lifetime: AbortSignal) {
    this.#lifetime = lifetime;
    lifetime.addEventListener("abort", () => this.#clear(), { once: true });
  }

  #clear() {
    if (this.#state?.phase === "prepared") clearTimeout(this.#state.timer);
    this.#state = undefined;
  }

  get busy(): boolean {
    if (this.#state?.phase === "prepared" && Date.now() >= this.#state.expiresAt) this.#clear();
    return this.#state !== undefined;
  }

  begin(): symbol | undefined {
    if (this.busy || this.#lifetime.aborted) return undefined;
    const owner = Symbol("rewind");
    this.#state = { phase: "working", owner };
    return owner;
  }

  finish(owner: symbol) {
    if (this.#state?.phase === "working" && this.#state.owner === owner) this.#clear();
  }

  prepare(owner: symbol, nonce: string, commit: (owner: symbol) => Promise<readonly string[]>, ttl = 120_000): boolean {
    if (this.#state?.phase !== "working" || this.#state.owner !== owner) return false;
    const timer = setTimeout(() => this.cancel(nonce), ttl);
    timer.unref();
    this.#state = { phase: "prepared", nonce, commit, timer, expiresAt: Date.now() + ttl };
    return true;
  }

  cancel(nonce: unknown): boolean {
    if (this.#state?.phase !== "prepared" || this.#state.nonce !== nonce) return false;
    this.#clear();
    return true;
  }

  take(nonce: unknown) {
    if (!this.busy || this.#state?.phase !== "prepared" || this.#state.nonce !== nonce) return undefined;
    const { commit } = this.#state;
    this.#clear();
    const owner = Symbol("commit rewind");
    this.#state = { phase: "working", owner };
    return { owner, commit };
  }

  // Called at dispatch, not just before potentially asynchronous attachment preparation.
  allows(command: string, owner?: symbol): boolean {
    return !this.busy || command === "thread.stop" || command === "run.interrupt" ||
      (command === "checkpoint.rollback" && this.#state?.phase === "working" && this.#state.owner === owner);
  }
}
