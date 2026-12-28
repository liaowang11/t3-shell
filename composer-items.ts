// What the prompt's `@` menu offers besides files, and its `#` menu, matched and ranked as T3's
// own composer does.  Each item carries the text it puts in the prompt and that text's records.
import { formatComposerModelMention, rankComposerModelMentions } from "@t3tools/client-runtime/composer-model-mentions";
import { legacyThreadPullRequestKey, threadPullRequestKeyOf } from "@t3tools/client-runtime/thread-pull-requests";
import { matchComposerEnvironmentItems, matchComposerProjectItems, matchComposerThreadItems } from "@t3tools/client-runtime/composerThreadItems";
import { linkedEnvironmentNames } from "@t3tools/client-runtime/link-request";
import { pullRequestComposerContext } from "@t3tools/client-runtime/pull-request-agent-tasks";
import { pullRequestLinkProject } from "@t3tools/client-runtime/pull-request-link-input";
import type { EnvironmentThreadShell } from "@t3tools/client-runtime/state/models";
import { appThreadOpens } from "@t3tools/client-runtime/state/thread-search";
import {
  EnvironmentId, WS_METHODS, type ComposerContextRecord, type OrchestrationProjectShell, type PullRequestDetail, type PullRequestListEntry, type PullRequestListResult,
  type ServerConfig, type ThreadId, type ThreadPullRequestLink,
} from "@t3tools/contracts";
import { composerPullRequestsFromLinks, filterComposerPullRequestMatches, withLinkedComposerPullRequestsFirst } from "@t3tools/shared/composerPullRequestMatches";
import {
  environmentContextRecord, formatComposerContextReference, projectComposerContextForProvider, replaceComposerContextReferences, threadContextRecord, toKindScopedComposerContextId,
} from "@t3tools/shared/composerContextReferences";
import { serializeComposerFileLink } from "@t3tools/shared/composerTrigger";
import { matchesPullRequestQuery } from "@t3tools/shared/pullRequestComposerTrigger";
import { formatThreadLink } from "@t3tools/shared/threadLinks";
import type * as Effect from "effect/Effect";
import type { Client } from "./helper.ts";

export interface ComposerItem {
  readonly kind: "thread" | "machine" | "model" | "project" | "pull-request";
  readonly label: string;
  readonly detail: string;
  readonly text: string;
  readonly records: readonly ComposerContextRecord[];
}

type Provider = ServerConfig["providers"][number];
type Providers = ReadonlyArray<Pick<Provider, "enabled" | "installed" | "status" | "driver" | "displayName" | "instanceId"> &
  { readonly models: ReadonlyArray<Pick<Provider["models"][number], "slug" | "name" | "shortName" | "subProvider" | "isLegacy">> }>;

export interface ComposerItemAccess {
  readonly client: Client;
  readonly environmentId: EnvironmentId;
  readonly run: <A, E>(request: Effect.Effect<A, E>) => Promise<A>;
  readonly config: () => Promise<{ readonly providers: Providers } & Pick<ServerConfig, "environment"> &
    { readonly managedPolicy?: { readonly limits?: { readonly linkedEnvironments?: boolean | undefined } | undefined } | undefined }>;
}

const lineOf = (text: string) => text.replace(/\s+/g, " ").trim();
const withRecord = (record: ComposerContextRecord) => ({ text: formatComposerContextReference(record), records: [record] });

/** A value read at most every SECONDS per client and KEY; an old one is served while it is read again. */
function kept<T>(seconds: number) {
  const byClient = new WeakMap<Client, Map<string, { at: number; value: Promise<T>; next?: Promise<T> | undefined }>>();
  return (client: Client, key: string, read: () => Promise<T>): Promise<T> => {
    let entries = byClient.get(client);
    if (!entries) byClient.set(client, entries = new Map());
    const entry = entries.get(key);
    if (!entry) {
      const value = read();
      const fresh = { at: Date.now(), value };
      entries.set(key, fresh);
      value.catch(() => { if (entries.get(key) === fresh) entries.delete(key); });
      return value;
    }
    if (Date.now() - entry.at > seconds * 1000 && !entry.next) {
      const next = entry.next = read();
      next.then(() => entries.set(key, { at: Date.now(), value: next }), () => { entry.next = undefined; });
    }
    return entry.value;
  };
}

type Sources = {
  readonly providers: Providers;
  readonly offersMachines: boolean;
  readonly links: ReadonlyArray<{ readonly environmentId: EnvironmentId; readonly label: string }>;
};
const sourcesOf = kept<Sources>(30);

async function readSources({ client, run, config: readConfig }: ComposerItemAccess): Promise<Sources> {
  const config = await readConfig();
  const offersMachines = config.environment.capabilities.peerLinks === true && config.managedPolicy?.limits?.linkedEnvironments !== false;
  // A server that does not name its links only leaves their threads out.
  const links = offersMachines ? await (async () => (await run(client[WS_METHODS.peerLinksNames]({}))).links)().catch(() => []) : [];
  return { providers: config.providers, offersMachines, links };
}

export interface MentionInput {
  readonly query: string;
  readonly threadId: ThreadId | null;
  readonly shells: ReadonlyArray<EnvironmentThreadShell>;
  readonly projects: ReadonlyArray<OrchestrationProjectShell & { readonly isScratch?: true }>;
  /** The servers this client knows, by the names it gives them. */
  readonly machines: ReadonlyArray<{ readonly environmentId: EnvironmentId; readonly label: string }>;
}

/** Threads, machines, models and projects for `@`, and the linked machines whose threads belong there too. */
export async function mentionItems(access: ComposerItemAccess, input: MentionInput) {
  const { query, machines, threadId } = input;
  const { environmentId } = access;
  if (!query) return { items: [], linked: [] };
  const { providers, offersMachines, links } = await sourcesOf(access.client, "", () => readSources(access));
  const linkedEnvironments = linkedEnvironmentNames({ links, environments: machines });
  const models = providers.filter((provider) => provider.enabled && provider.installed && provider.status !== "disabled")
    .flatMap((provider) => provider.models.filter((model) => !model.isLegacy).map((model) => ({ provider, model })));
  // T3 0.1.19 wraps each match with the text it matched.
  type Model = (typeof models)[number];
  const matchedModels = (rankComposerModelMentions(models, query, ({ provider, model }) => ({
    name: model.name, slug: model.slug, driverKind: provider.driver, providerDisplayName: provider.displayName ?? provider.instanceId,
    ...(model.shortName ? { shortName: model.shortName } : {}), ...(model.subProvider ? { subProvider: model.subProvider } : {}),
  })) as ReadonlyArray<Model | { readonly candidate: Model }>).map((match) => "candidate" in match ? match.candidate : match);
  const items: ComposerItem[] = [
    ...threadItems({ ...input, environmentId, excludeThreadId: threadId, home: environmentId }),
    ...(offersMachines ? matchComposerEnvironmentItems({ query, environmentId, linkedEnvironments,
      environments: machines.map((machine) => ({ ...machine, machine: "server" as const })) }) : [])
      .map(({ environmentId, label }) => ({ kind: "machine" as const, label: lineOf(label), detail: "",
        ...withRecord(environmentContextRecord(environmentId, label)) })),
    ...matchedModels.map(({ provider, model }) => ({ kind: "model" as const, label: lineOf(model.name),
      detail: model.subProvider ?? provider.displayName ?? provider.instanceId,
      text: formatComposerModelMention(provider.instanceId, model.slug), records: [] })),
    ...matchComposerProjectItems({ query, environmentId, projects: input.projects.map((project) => ({ ...project, environmentId })) })
      .map(({ path, label }) => ({ kind: "project" as const, label: lineOf(label), detail: path,
        text: serializeComposerFileLink(path), records: [] })),
  ];
  return { items, linked: [...linkedEnvironments].map(([environmentId, label]) => ({ environmentId, label })) };
}

/** Threads of ENVIRONMENTID for a prompt on the server HOME, which reads other servers' threads through its links. */
export function threadItems({ query, shells, environmentId, home, excludeThreadId = null, machine }: {
  readonly query: string;
  readonly shells: ReadonlyArray<EnvironmentThreadShell>;
  readonly environmentId: EnvironmentId;
  readonly home: EnvironmentId;
  readonly excludeThreadId?: ThreadId | null;
  readonly machine?: string;
}): ComposerItem[] {
  return matchComposerThreadItems({ query, shells, environmentId, excludeThreadId, linkedEnvironments: new Map(), now: Date.now(), threadOpens: appThreadOpens })
    .map(({ thread, label }) => {
      const record = threadContextRecord(thread, label);
      return { kind: "thread", label: lineOf(label), detail: machine === undefined ? "" : `on ${machine}`,
        ...withRecord(environmentId === home ? record : { ...record,
          contextId: toKindScopedComposerContextId("thread", JSON.stringify([thread.environmentId, thread.threadId])) }) };
    });
}

type ExactPullRequest = Pick<PullRequestDetail, "number" | "title" | "url" | "headBranch" | "baseBranch" | "state" | "isDraft" | "projectId" | "repository" | "updatedAt"> &
  { readonly host: string };
const listOf = kept<PullRequestListResult>(60);
const detailOf = kept<ExactPullRequest>(60);
let latest = "";
class Superseded extends Error {}

/** READ for the search KEY, once it was the latest one for a moment: a burst of typing asks the host once. */
const settled = <T>(key: string, read: () => Promise<T>) => async () => {
  await new Promise((resolve) => setTimeout(resolve, 180));
  if (key !== latest) throw new Superseded();
  return read();
};

/** Pull requests of PROJECT for `#`: by number, or by the words of a text; the thread's own LINKS come first. */
export async function pullRequestItems(
  { client, run }: ComposerItemAccess, query: string, project: OrchestrationProjectShell, links: ReadonlyArray<ThreadPullRequestLink>,
): Promise<ComposerItem[] | null> {
  const repository = pullRequestLinkProject(project.repositoryIdentity)?.repository;
  if (repository === undefined) return [];
  const projectId = project.id;
  const linked = composerPullRequestsFromLinks(links, projectId);
  const numeric = /^\d*$/.test(query);
  const key = latest = `${projectId} ${query}`;
  const exactNumber = numeric && Number.isSafeInteger(Number(query)) && Number(query) > 0 ? Number(query) : null;
  const list = () => run(client[WS_METHODS.pullRequestsList]({ state: "all", projectId, limit: 99, ...(numeric ? {} : { query: query.slice(0, 200) }) }));
  const listed = await listOf(client, numeric ? projectId : key, numeric ? list : settled(key, list)).catch((error: unknown) => {
    if (error instanceof Superseded) return null;
    throw error;
  });
  if (listed === null) return null;
  const own = listed.entries.filter((entry) => entry.projectId === projectId && entry.repository.trim().toLowerCase() === repository.trim().toLowerCase());
  const shared = { linked, query, limit: 12, keyOf: threadPullRequestKeyOf };
  if (!numeric) {
    const searched = (host: string) => listed.providers.find((provider) => provider.host === host)?.searchesOnHost === true;
    return withLinkedComposerPullRequestsFirst({ ...shared,
      matches: own.filter((entry) => searched(entry.host) || matchesPullRequestQuery(entry, query)) }).map(pullRequestItem);
  }
  const exact = exactNumber === null || own.some(({ number }) => number === exactNumber) ? null
    : await detailOf(client, key, settled(key, () =>
        run(client[WS_METHODS.pullRequestsDetail]({ projectId, repository, number: exactNumber }))
          .then((detail) => ({ ...detail, host: legacyThreadPullRequestKey(detail).host })))).catch(() => null);
  return filterComposerPullRequestMatches({ ...shared, projectId, repository, entries: exact ? [exact, ...own] : own }).map(pullRequestItem);
}

const pullRequestItem = ({ number, title, url, headBranch, baseBranch, state, isDraft }:
  Pick<PullRequestListEntry, "number" | "title" | "url" | "headBranch" | "baseBranch" | "state" | "isDraft">): ComposerItem => ({
  kind: "pull-request", label: `#${number} ${lineOf(title)}`, detail: isDraft && state === "open" ? "draft" : state,
  ...withRecord(pullRequestComposerContext({ number, title, url, headBranch, baseBranch, state, isDraft }, toKindScopedComposerContextId("review-comment", `pr-reference:${url}`))),
});

/** TEXT as the answer to a question, which carries no records: a thread as its link, the rest spelled out. */
export function answerText(text: string, records: readonly ComposerContextRecord[]) {
  const byId = new Map(records.map((record) => [record.contextId as string, record]));
  return replaceComposerContextReferences(text, (reference) => {
    const record = byId.get(reference.contextId);
    if (record?.kind !== reference.kind) return reference.source;
    return record.kind === "thread" && "threadId" in record ? formatThreadLink(record, reference.label)
      : projectComposerContextForProvider({ text: reference.source, records: [record] });
  });
}
