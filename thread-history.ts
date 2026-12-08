import {
  ORCHESTRATION_PROTOCOL_HEADER,
  ORCHESTRATION_PROTOCOL_VERSION_TEXT,
  OrchestrationV2ThreadHistoryPage,
  type OrchestrationV2ProjectedTurnItem,
  type OrchestrationV2Subagent,
  type OrchestrationV2ThreadProjection,
  type OrchestrationV2TurnItem,
} from "@t3tools/contracts";
import {
  EMPTY_THREAD_HISTORY_META,
  applyHistoryPageMeta,
  mergeOlderHistoryIntoProjection,
  mergeOlderSubagentsIntoProjection,
  type ThreadHistoryMeta,
} from "@t3tools/client-runtime/state/thread-history-merge";
import { boundedSnapshotProjection } from "@t3tools/shared/orchestrationV2BoundedSnapshot";
import * as Schema from "effect/Schema";
import { sameTopCursor } from "./protocol-state.ts";

/**
 * HTTP and pure state support for the Node helper's thread history.
 *
 * The helper owns selection, the socket, publication, and the applied cursor.
 * The helper must keep `historyEpoch` next to the projection and increment it
 * whenever a socket snapshot replaces the projection (or the thread is deleted
 * or reopened). Requests capture that epoch; a page from an older epoch is never
 * merged into a newer projection.
 */

const DEFAULT_TIMEOUT_MS = 6_000;
const WORK_HISTORY_CHANGED_MESSAGE = "Work history changed. Retry loading it.";
const HISTORY_DID_NOT_ADVANCE_MESSAGE = "History did not advance.";
const WORK_HISTORY_DID_NOT_ADVANCE_MESSAGE = "Work history did not advance.";
const HISTORY_TIMEOUT_MESSAGE = "Timed out loading more thread history.";
const HISTORY_NETWORK_MESSAGE = "Could not reach T3 to load more thread history.";
const HISTORY_INVALID_JSON_MESSAGE = "T3 returned an invalid thread history page.";
const HISTORY_UNAUTHORIZED_MESSAGE = "The T3 session lacks permission to read thread history.";

const decodeHistoryPage = Schema.decodeUnknownSync(
  Schema.toCodecJson(OrchestrationV2ThreadHistoryPage),
);

export { EMPTY_THREAD_HISTORY_META };
export type { ThreadHistoryMeta };

export type HistoryView = "conversation" | "activity" | "work";

export interface HistoryPage {
  readonly snapshotSequence: number;
  readonly items: ReadonlyArray<OrchestrationV2ProjectedTurnItem>;
  readonly nextCursor: string | null;
  readonly hasMoreHistory: boolean;
  readonly subagents: ReadonlyArray<OrchestrationV2Subagent>;
}

export type HistoryPageResult =
  | { readonly _tag: "page"; readonly page: HistoryPage }
  | { readonly _tag: "missing" }
  | { readonly _tag: "failed"; readonly message: string };

export interface LoadHistoryPageInput {
  readonly origin: string;
  readonly token?: string | undefined;
  readonly fetchAuthenticated?:
    | ((
        url: URL,
        init: {
          readonly method: "GET";
          readonly headers: Record<string, string>;
          readonly signal: AbortSignal;
        },
      ) => Promise<Response>)
    | undefined;
  readonly threadId: string;
  /** Opaque server cursor; never parsed or rewritten. */
  readonly cursor: string;
  readonly throughEntryId?: string | undefined;
  readonly view?: HistoryView | undefined;
  readonly signal?: AbortSignal | undefined;
  readonly timeoutMs?: number | undefined;
}

class HistoryHttpError extends Error {}
class HistoryMissingError extends Error {}

/** The bearer token may only travel to the exact bare origin the helper connected to. */
function parseOrigin(origin: string): URL {
  let url: URL;
  try {
    url = new URL(origin);
  } catch {
    throw new TypeError("The T3 origin is not a valid URL.");
  }
  if (
    (url.protocol !== "http:" && url.protocol !== "https:") ||
    url.username !== "" ||
    url.password !== "" ||
    url.pathname !== "/" ||
    url.search !== "" ||
    url.hash !== ""
  ) {
    throw new TypeError("The T3 origin must be a bare HTTP(S) origin.");
  }
  return url;
}

function historyParams(input: LoadHistoryPageInput): URLSearchParams {
  const params = new URLSearchParams({ cursor: input.cursor, compactIds: "1" });
  if (input.throughEntryId === undefined) {
    // Collapse long tool runs only when the caller is not targeting a row or work group.
    params.set("deferWork", "1");
  } else {
    params.set("throughEntryId", input.throughEntryId);
  }
  if (input.view !== undefined) params.set("view", input.view);
  return params;
}

function rethrowIfAborted(signal: AbortSignal | undefined): void {
  if (signal?.aborted === true) {
    throw signal.reason ?? new DOMException("Aborted", "AbortError");
  }
}

async function cancelBody(response: Response): Promise<void> {
  try {
    await response.body?.cancel();
  } catch {
    // The connection is already unusable; nothing to preserve.
  }
}

async function httpFailure(response: Response): Promise<never> {
  if (response.status === 404) {
    await cancelBody(response);
    throw new HistoryMissingError();
  }
  if (response.status === 401 || response.status === 403) {
    await cancelBody(response);
    throw new HistoryHttpError(HISTORY_UNAUTHORIZED_MESSAGE);
  }
  if (response.status === 400) {
    let reason: string | undefined;
    try {
      const body: unknown = await response.json();
      if (body !== null && typeof body === "object" && "reason" in body) {
        const candidate = body.reason;
        if (typeof candidate === "string") reason = candidate;
      }
    } catch {
      // The status is still a safe diagnosis; never echo the response body.
    }
    if (reason === "invalid_history_cursor") {
      throw new HistoryHttpError("T3 rejected the thread history cursor.");
    }
  } else {
    await cancelBody(response);
  }
  throw new HistoryHttpError(`T3 could not load more thread history (HTTP ${response.status}).`);
}

async function fetchHistoryJson(
  input: LoadHistoryPageInput,
  params: URLSearchParams,
): Promise<unknown> {
  rethrowIfAborted(input.signal);
  if (input.fetchAuthenticated === undefined && (input.token === undefined || input.token.trim() === "")) {
    throw new TypeError("The T3 session token is empty.");
  }
  const base = parseOrigin(input.origin);
  const url = new URL(
    `/api/orchestration/threads/${encodeURIComponent(input.threadId)}/history`,
    base,
  );
  if (url.origin !== base.origin) {
    throw new TypeError("The T3 history endpoint must stay on the connected origin.");
  }
  for (const [key, value] of params) url.searchParams.set(key, value);

  const timeout = new AbortController();
  const timer = setTimeout(() => timeout.abort(), input.timeoutMs ?? DEFAULT_TIMEOUT_MS);
  const signal =
    input.signal === undefined ? timeout.signal : AbortSignal.any([input.signal, timeout.signal]);
  try {
    let response: Response;
    try {
      response = input.fetchAuthenticated
        ? await input.fetchAuthenticated(url, {
            method: "GET",
            headers: {
              [ORCHESTRATION_PROTOCOL_HEADER]: ORCHESTRATION_PROTOCOL_VERSION_TEXT,
              Accept: "application/json",
            },
            signal,
          })
        : await fetch(url, {
            method: "GET",
            headers: {
              Authorization: `Bearer ${input.token!}`,
              [ORCHESTRATION_PROTOCOL_HEADER]: ORCHESTRATION_PROTOCOL_VERSION_TEXT,
              Accept: "application/json",
            },
            redirect: "error",
            signal,
          });
    } catch (error) {
      rethrowIfAborted(input.signal);
      if (timeout.signal.aborted) throw new HistoryHttpError(HISTORY_TIMEOUT_MESSAGE);
      if (error instanceof Error && error.name === "DpopAuthError") throw error;
      throw new HistoryHttpError(HISTORY_NETWORK_MESSAGE);
    }
    if (!response.ok) await httpFailure(response);
    try {
      return await response.json();
    } catch {
      rethrowIfAborted(input.signal);
      if (timeout.signal.aborted) throw new HistoryHttpError(HISTORY_TIMEOUT_MESSAGE);
      throw new HistoryHttpError(HISTORY_INVALID_JSON_MESSAGE);
    }
  } finally {
    clearTimeout(timer);
  }
}

/**
 * A bounded snapshot proves the server can page history. `null` means a legacy
 * complete snapshot, for which the helper must reset its history metadata.
 */
function historyMetaFromSnapshot(snapshot: {
  readonly historyCursor?: string | null | undefined;
  readonly hasMoreHistory?: boolean | undefined;
  readonly latestLocalTurnOrdinal?: number | null | undefined;
}): ThreadHistoryMeta | null {
  const hasProgressiveHistory =
    snapshot.historyCursor !== undefined ||
    snapshot.hasMoreHistory !== undefined ||
    snapshot.latestLocalTurnOrdinal !== undefined;
  if (!hasProgressiveHistory) return null;
  return {
    historyCursor: snapshot.historyCursor ?? null,
    hasMoreHistory: snapshot.hasMoreHistory ?? false,
    loading: false,
    error: null,
    expanded: false,
    latestLocalTurnOrdinal: snapshot.latestLocalTurnOrdinal ?? null,
  };
}

/** Restore a compact socket snapshot and derive its history metadata in one step. */
export function applyThreadSnapshot(snapshot: {
  readonly projection: OrchestrationV2ThreadProjection;
  readonly turnItemsOmitLocalVisible?: true | undefined;
  readonly historyCursor?: string | null | undefined;
  readonly hasMoreHistory?: boolean | undefined;
  readonly latestLocalTurnOrdinal?: number | null | undefined;
}): {
  readonly projection: OrchestrationV2ThreadProjection;
  readonly history: ThreadHistoryMeta | null;
} {
  return {
    projection: boundedSnapshotProjection(snapshot),
    history: historyMetaFromSnapshot(snapshot),
  };
}

/**
 * Loads one older-history page. The caller mirrors client-runtime's view order
 * and paging decisions; this function only performs one request.
 */
export async function loadHistoryPage(
  input: LoadHistoryPageInput,
): Promise<HistoryPageResult> {
  try {
    const raw = await fetchHistoryJson(input, historyParams(input));
    let decoded: {
      readonly snapshotSequence: number;
      readonly items: ReadonlyArray<OrchestrationV2ProjectedTurnItem>;
      readonly nextCursor: string | null;
      readonly hasMoreHistory: boolean;
      readonly subagents?: ReadonlyArray<OrchestrationV2Subagent> | undefined;
    };
    try {
      decoded = decodeHistoryPage(raw) as typeof decoded;
    } catch {
      return { _tag: "failed", message: HISTORY_INVALID_JSON_MESSAGE };
    }
    return {
      _tag: "page",
      page: {
        snapshotSequence: decoded.snapshotSequence,
        items: decoded.items,
        nextCursor: decoded.nextCursor,
        hasMoreHistory: decoded.hasMoreHistory,
        subagents: decoded.subagents ?? [],
      },
    };
  } catch (error) {
    rethrowIfAborted(input.signal);
    if (error instanceof HistoryMissingError) return { _tag: "missing" };
    if (error instanceof HistoryHttpError) {
      return { _tag: "failed", message: error.message };
    }
    throw error;
  }
}

export interface HistoryRequest {
  readonly epoch: number;
  /** Opaque server cursor; pages replace it only through `advanceHistoryRequest`. */
  readonly cursor: string;
  readonly throughEntryId?: string | undefined;
  readonly workAnchorId?: string | undefined;
  readonly views: ReadonlyArray<HistoryView | undefined>;
}

export interface BeginHistoryInput {
  readonly projection: OrchestrationV2ThreadProjection;
  readonly history: ThreadHistoryMeta;
  readonly epoch: number;
  readonly throughEntryId?: string | undefined;
  readonly workAnchorId?: string | undefined;
}

export type BeginHistoryResult =
  | {
      readonly _tag: "begin";
      readonly request: HistoryRequest;
      readonly history: ThreadHistoryMeta;
    }
  | { readonly _tag: "noop" }
  | { readonly _tag: "busy" };

function deferredWorkCursor(
  projection: OrchestrationV2ThreadProjection,
  workAnchorId: string,
): string | null {
  const row = projection.visibleTurnItems.find((candidate) => candidate.sourceItemId === workAnchorId);
  return row?.item.deferredWork?.cursor ?? null;
}

/** Mirrors client-runtime's loadEarlier guards and view sequence. */
export function beginHistoryLoad(input: BeginHistoryInput): BeginHistoryResult {
  const workAnchorId = input.workAnchorId;
  const cursor =
    workAnchorId === undefined
      ? input.history.historyCursor
      : deferredWorkCursor(input.projection, workAnchorId);
  if (cursor === null) return { _tag: "noop" };
  if (workAnchorId === undefined) {
    if (!input.history.hasMoreHistory) return { _tag: "noop" };
    if (input.history.loading) return { _tag: "busy" };
  }

  const views: ReadonlyArray<HistoryView | undefined> =
    workAnchorId !== undefined
      ? ["work"]
      : input.throughEntryId === undefined
        ? [undefined]
        : ["conversation", undefined];
  const request: HistoryRequest = {
    epoch: input.epoch,
    cursor,
    views,
    ...(input.throughEntryId === undefined ? {} : { throughEntryId: input.throughEntryId }),
    ...(workAnchorId === undefined ? {} : { workAnchorId }),
  };
  return {
    _tag: "begin",
    request,
    history:
      workAnchorId === undefined
        ? { ...input.history, loading: true, error: null }
        : input.history,
  };
}

export interface HistoryLoadCheckInput {
  readonly projection: OrchestrationV2ThreadProjection;
  readonly history: ThreadHistoryMeta;
  readonly epoch: number;
  readonly request: HistoryRequest;
}

/** True only while the request's epoch and opaque cursor are both still applied. */
function isHistoryLoadCurrent(input: HistoryLoadCheckInput): boolean {
  if (input.epoch !== input.request.epoch) return false;
  if (input.request.workAnchorId !== undefined) {
    return (
      deferredWorkCursor(input.projection, input.request.workAnchorId) === input.request.cursor
    );
  }
  return sameTopCursor(input.request.cursor, input.history);
}

export interface ApplyHistoryPageInput extends HistoryLoadCheckInput {
  readonly view: HistoryView | undefined;
  readonly page: HistoryPage;
}

export type ApplyHistoryPageResult =
  | {
      readonly _tag: "applied";
      readonly projection: OrchestrationV2ThreadProjection;
      readonly history: ThreadHistoryMeta;
      readonly continueCursor: string | null;
      readonly complete: boolean;
    }
  | {
      readonly _tag: "stale";
      readonly history: ThreadHistoryMeta;
    }
  | { readonly _tag: "error"; readonly history: ThreadHistoryMeta; readonly message: string };

function wakeTurnStarts(item: OrchestrationV2TurnItem): boolean {
  return (
    item.type === "notification" ||
    (item.type === "user_message" &&
      item.inputIntent !== "steer" &&
      item.inputIntent !== "promoted_queued_to_steer")
  );
}

/**
 * Applies one loaded page and returns the exact paging decision client-runtime
 * makes for that view. `applyHistoryPageMeta` is applied only for the final
 * complete view; `continueCursor` is the next request's opaque cursor.
 */
export function applyHistoryPage(input: ApplyHistoryPageInput): ApplyHistoryPageResult {
  if (!isHistoryLoadCurrent(input)) {
    if (input.epoch !== input.request.epoch && input.request.workAnchorId !== undefined) {
      return { _tag: "stale", history: input.history };
    }
    if (input.request.workAnchorId !== undefined) {
      const changed = deferredWorkCursor(input.projection, input.request.workAnchorId) !== null;
      if (changed) {
        return { _tag: "error", history: input.history, message: WORK_HISTORY_CHANGED_MESSAGE };
      }
    }
    return { _tag: "stale", history: input.history };
  }

  const complete = input.view !== "conversation";
  const keepPaging =
    complete &&
    (input.request.workAnchorId !== undefined
      ? input.page.nextCursor !== null
      : input.request.throughEntryId === undefined &&
        input.page.hasMoreHistory &&
        !input.page.items.some((row) => wakeTurnStarts(row.item)));
  if (
    keepPaging &&
    (input.page.nextCursor === null || input.page.nextCursor === input.request.cursor)
  ) {
    const message =
      input.request.workAnchorId === undefined
        ? HISTORY_DID_NOT_ADVANCE_MESSAGE
        : WORK_HISTORY_DID_NOT_ADVANCE_MESSAGE;
    return {
      _tag: "error",
      history:
        input.request.workAnchorId === undefined
          ? { ...input.history, loading: false, error: message }
          : input.history,
      message,
    };
  }

  const work =
    input.request.workAnchorId === undefined
      ? undefined
      : { anchorId: input.request.workAnchorId, nextCursor: input.page.nextCursor };
  const projection = mergeOlderSubagentsIntoProjection(
    mergeOlderHistoryIntoProjection(input.projection, input.page.items, work),
    input.page.subagents,
  );
  const history =
    input.request.workAnchorId === undefined && complete
      ? { ...applyHistoryPageMeta(input.history, input.page), loading: keepPaging }
      : { ...input.history, expanded: true };
  return {
    _tag: "applied",
    projection,
    history,
    continueCursor: keepPaging ? input.page.nextCursor : null,
    complete,
  };
}

export function advanceHistoryRequest(
  request: HistoryRequest,
  cursor: string,
): HistoryRequest {
  return { ...request, cursor };
}

export interface HistoryFailureInput extends HistoryLoadCheckInput {
  readonly message: string;
}

/** Records a failed request only while it is still the applied request. */
export function historyLoadFailure(input: HistoryFailureInput): ThreadHistoryMeta {
  if (!isHistoryLoadCurrent(input)) return input.history;
  if (input.request.workAnchorId !== undefined) return input.history;
  return { ...input.history, loading: false, error: input.message };
}
