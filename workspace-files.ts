// The files of a checkout on its server: finding and searching them, and saving a change
// without replacing what somebody else wrote there meanwhile.
import { PROJECT_SEARCH_CONTENTS_QUERY_MAX_LENGTH, type ProjectReadFileResult, WS_METHODS } from "@t3tools/contracts";
import { fileContentRevision } from "@t3tools/shared/fileContentRevision";
import type * as Effect from "effect/Effect";
import { randomUUID } from "node:crypto";
import { createWriteStream } from "node:fs";
import { rename, rm } from "node:fs/promises";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import type { Client } from "./helper.ts";

export interface FileAccess {
  readonly client: Client;
  readonly run: <A, E>(request: Effect.Effect<A, E>, failure?: string) => Promise<A>;
  readonly error: (message: string, code?: string) => Error;
}

const NO_WRITE = "This T3 session does not have permission to write files.";
const OUTSIDE = "This file is outside this checkout, where T3 does not write.";

const tagOf = (error: unknown) =>
  error !== null && typeof error === "object" && "_tag" in error ? error._tag : undefined;
const failureOf = (error: unknown) =>
  error !== null && typeof error === "object" && "failure" in error ? error.failure : undefined;

/** The paths that match QUERY, or what is in a folder when QUERY names one; a folder ends in "/". */
export async function findFiles({ client, run }: FileAccess, cwd: string, query: string) {
  const failure = "T3 could not search the files of this checkout. Check filesystem:read access.";
  const { entries, truncated } = query.endsWith("/")
    ? await run(client[WS_METHODS.projectsListEntries]({ cwd, directoryPath: query.replace(/\/+$/, "") }), failure)
    : await run(client[WS_METHODS.projectsSearchEntries]({ cwd, query: query.trim().slice(0, 256), limit: 100 }), failure);
  return { paths: entries.map(({ path, kind }) => kind === "directory" ? `${path}/` : path), truncated };
}

/** The lines that hold QUERY.  LITERAL says why a regular expression was read as plain text. */
export async function searchFiles({ client, run, error }: FileAccess, cwd: string, query: string,
  { regexp, caseSensitive, wholeWord }: { regexp: boolean; caseSensitive: boolean; wholeWord: boolean }) {
  if (query.length > PROJECT_SEARCH_CONTENTS_QUERY_MAX_LENGTH) {
    throw error(`T3 searches for at most ${PROJECT_SEARCH_CONTENTS_QUERY_MAX_LENGTH} characters.`);
  }
  const { matches, truncated, regexFallbackError } = await run(client[WS_METHODS.projectsSearchContents]({
    cwd, query, limit: 500, caseSensitive, wholeWord, useRegex: regexp,
  }), "T3 could not search in the files of this checkout. Check filesystem:read access.");
  return {
    matches: matches.map(({ path, lineNumber, lineContent, matchRanges }) => ({ path, line: lineNumber, text: lineContent,
      // Emacs counts characters, not UTF-16 units.
      ranges: matchRanges.map(({ start, end }) => [start, end].map((at) => Array.from(lineContent.slice(0, at)).length)) })),
    truncated,
    literal: regexFallbackError ?? null,
  };
}

/** Why the file at PATH, read as FILE, cannot be edited; null when it can. */
export function editRefusal(path: string, file: ProjectReadFileResult, mayWrite: boolean): string | null {
  if (file.truncated) return "This file is too large to edit here: T3 sends only its first part.";
  if (file.readOnly || /^(?:[\\/]|~[\\/]|[a-z]:[\\/])/i.test(path)) return OUTSIDE;
  const bytes = Buffer.byteLength(file.contents);
  // T3 reads past a byte order mark, and puts it back.
  if (bytes !== file.byteLength && bytes + 3 !== file.byteLength) return "This file is not UTF-8 text, so saving it would change it.";
  return mayWrite ? null : NO_WRITE;
}

/** Save CONTENTS if the file still has the text REVISION names; without one, replace whatever is there. */
export async function saveFile({ client, run, error }: FileAccess, { cwd, path, contents, revision, checks }: {
  readonly cwd: string; readonly path: string; readonly contents: string; readonly revision: string | undefined;
  /** Whether the server compares revisions itself. */
  readonly checks: boolean;
}) {
  const saved = fileContentRevision(contents);
  const changed = () => error("This file changed on the server after you opened it.", "changed_on_disk");
  if (revision !== undefined && !checks) {
    const now = await run(client[WS_METHODS.projectsReadFile]({ cwd, relativePath: path })).then(
      ({ contents }) => fileContentRevision(contents), () => undefined);
    if (now !== revision && now !== saved) throw changed();
  }
  try {
    await run(client[WS_METHODS.projectsWriteFile]({ cwd, relativePath: path, contents,
      ...(revision === undefined ? {} : { ifRevisions: [revision] }) }));
  } catch (cause) {
    if (tagOf(cause) === "EnvironmentAuthorizationError") throw error(NO_WRITE);
    switch (failureOf(cause)) {
      case "changed_on_disk": throw changed();
      case "workspace_path_outside_root":
      case "resolved_path_outside_root": throw error("T3 does not write here: the file is outside this checkout, or in its .git folder.");
      default: throw error("T3 could not save this file. Check that the server can write it and has free space.");
    }
  }
  return { revision: saved };
}

/** Write the body of RESPONSE to DESTINATION, which keeps its old content until all of it is there. */
export async function saveDownload(response: Response, destination: string) {
  if (!response.ok || !response.body) { await response.body?.cancel(); throw new Error(`HTTP ${response.status}`); }
  const partial = `${destination}.${randomUUID()}.part`;
  try {
    await pipeline(Readable.fromWeb(response.body as Parameters<typeof Readable.fromWeb>[0]), createWriteStream(partial, { flags: "wx" }));
    await rename(partial, destination);
  } catch (error) { await rm(partial, { force: true }); throw error; }
}
