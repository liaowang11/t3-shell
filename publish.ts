// Publishing a repository that has no remote yet, by the rules of T3's own dialog.
import { isSourceControlProviderOffered, type OfferedSourceControlProviders } from "@t3tools/client-runtime/operations/projects";
import { sourceControlClients } from "@t3tools/client-runtime/source-control-clients";
import { SourceControlPublishRepositoryInput, type SourceControlProviderKind, WS_METHODS } from "@t3tools/contracts";
import * as Option from "effect/Option";
import * as Schema from "effect/Schema";
import { type PullRequestAccess, pullRequestFailure } from "./pull-requests.ts";

type Access = Omit<PullRequestAccess, "fetch" | "folder">;

/** The hosts that can take the repository in CWD, with the account's name there. */
export async function publishHosts({ client, run, error }: Access, cwd: string, offered: OfferedSourceControlProviders | undefined) {
  const { sourceControlProviders } = await run(client[WS_METHODS.serverDiscoverSourceControl]({}))
    .catch(() => { throw error("T3 could not list the hosts it can publish to."); });
  const known = sourceControlClients.definitions.filter(({ kind }) => isSourceControlProviderOffered(offered, kind))
    .map((definition) => ({ definition, found: sourceControlProviders.find(({ kind }) => kind === definition.kind) }));
  const ready = known.filter(({ found }) => found?.status === "available" && found.auth.status !== "unauthenticated");
  if (!ready.length) {
    const reasons = known.map(({ definition, found }) =>
      `${definition.pickerLabel} is not ${found?.status === "available" ? "signed in" : "set up"}`);
    throw error(`T3 cannot publish yet: ${reasons.join(", ") || "no host is turned on"}. See T3's source control settings on the server.`);
  }
  return Promise.all(ready.map(async ({ definition, found }) => {
    const account = found!.auth;
    const fixed = definition.publishHost(Option.getOrNull(account.host));
    // T3 must then use the server the user was shown.
    const chosen = fixed ?? await checkoutHost(client, run, cwd, definition.kind);
    return { provider: definition.kind, label: definition.pickerLabel, host: chosen, owner: Option.getOrNull(account.account),
      ...(fixed === null && chosen ? { expectedHost: chosen } : {}) };
  }));
}

/** The server that T3 would publish CWD to, or null when it cannot say; servers before 0.1.17 are not asked. */
async function checkoutHost(client: Access["client"], run: Access["run"], cwd: string, provider: SourceControlProviderKind) {
  try {
    return (await run(client[WS_METHODS.sourceControlPublishHost]({ cwd, provider }))).host;
  } catch {
    return null;
  }
}

export async function publishRepository({ client, run, error }: Access, cwd: string, params: Record<string, unknown>) {
  let input: SourceControlPublishRepositoryInput;
  try {
    input = Schema.decodeUnknownSync(SourceControlPublishRepositoryInput)({ cwd, provider: params.provider,
      repository: params.repository, visibility: params.visibility,
      ...(params.expectedHost === undefined ? {} : { expectedHost: params.expectedHost }) });
  } catch {
    throw error("This repository's name or host is incomplete. Choose them again.");
  }
  if (!/^[^/]+\/.*[^/]$/.test(input.repository)) throw error("Name the repository as owner/name.");
  return run(client[WS_METHODS.sourceControlPublishRepository](input), 170_000).catch((cause: unknown) => {
    throw error(pullRequestFailure(cause, "T3 did not confirm the new repository: the name may be taken, or this account may not create it. "
      + "Look at the host and this checkout's remotes before trying again."));
  });
}
