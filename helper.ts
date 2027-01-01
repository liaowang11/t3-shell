import { buildTerminalAttachInput } from "./terminal-attach.ts";
import { type BrowserWatch, watchBrowserTab } from "./browser-watch.ts";
import { withTestFiles } from "./diff-files.ts";
import { isIssueMethod, type IssueAccess, issueLink, issuePage, issueRequest, resolveIssueReference } from "./issues.ts";
import { publishHosts, publishRepository } from "./publish.ts";
import { isPullRequestMethod, pullRequestLink, resolvePullRequestLink, pullRequestPage, pullRequestRequest } from "./pull-requests.ts";
import { answerText, mentionItems, pullRequestItems, threadItems, type ComposerItemAccess } from "./composer-items.ts";
import { pastedSecret, pastedSecretName, pastedSecretReference } from "./pasted-secret.ts";
import { checkpointBefore, enrichedProject, finishQueuedEdit, retainProjectIdentity, RewindLease } from "./protocol-state.ts";
import { compactOnReturn, tokensToCompact } from "./idle-compaction.ts";
import { inboxOrder } from "./inbox-order.ts";
import { modelPlaces } from "./model-preferences.ts";
import { queueHeld, resumableRun, threadNotices } from "./thread-notices.ts";
import { connectRequest, endConnectSignIn, isConnectMethod } from "./t3-connect.ts";
import { type AdminAccess, adminRequest, isAdminMethod, providerPrograms } from "./server-admin.ts";
import { guardClient, missingMessage, missingMethods, serverAtLeast } from "./server-methods.ts";
import { editRefusal, findFiles, saveDownload, saveFile, searchFiles } from "./workspace-files.ts";
import { workflowRunView, workflowsView } from "./workflow-runs.ts";
import { type Forward, forwardPort, reachServer, SshError, sshAddress, sshHost, stopRemoteServer } from "./ssh-host.ts";
import { missingWorkspace, sameFolder, type SetupReport, setupReport, workingIn } from "./thread-workspace.ts";
import { usageLimits } from "./usage-limits.ts";
import { preferencePatch, preferenceRows } from "./preferences.ts";
import { deriveThreadStructureRuntime } from "@t3tools/client-runtime/state/thread-execution";
import { deriveLatestContextWindowSnapshot, latestProviderTurnTokenUsage } from "@t3tools/client-runtime/state/context-window";
import { modelShortName } from "@t3tools/provider-core/modelShortName";
import { T3_MCP_TOOL_NAMES, resolveT3McpToolDefinition } from "@t3tools/shared/t3McpToolPresentation";
import { createHash, createPrivateKey, type KeyObject, randomUUID } from "node:crypto";
import { createWriteStream, openAsBlob } from "node:fs";
import { mkdir, stat } from "node:fs/promises";
import { basename, isAbsolute, join, posix, win32 } from "node:path";
import { pipeline } from "node:stream/promises";
import * as gtI18n from "gt-i18n";
import { createInterface } from "node:readline";
import { stdin, stdout } from "node:process";
import { setTimeout as delay } from "node:timers/promises";
import { isDeepStrictEqual } from "node:util";
import { deriveLogicalProjectKeyFromSettings, derivePhysicalProjectKeyFromPath } from "@t3tools/client-runtime/state/project-grouping";

import { getAddProjectInitialQuery, getCloneDestinationPath, getCloneDirectoryPath, getDefaultCloneUrl } from "@t3tools/client-runtime/operations/projects";
import { findPromptLinkProjects, findPromptLinkPullRequestThread, resolvePromptLinkModelSelection } from "@t3tools/client-runtime/prompt-links";
import { applyCommandOutputFrame, EMPTY_COMMAND_OUTPUT } from "@t3tools/client-runtime/state/command-output";
import { resolveV2ItemSupport } from "@t3tools/client-runtime/state/item-support";
import { fileContentRevision } from "@t3tools/shared/fileContentRevision";
import { deriveThreadTitleSeed } from "@t3tools/client-runtime/operations";
import { withImplicitFastModeDefault } from "@t3tools/shared/model";
import { canForkProjectedAssistantItem, deriveThreadQueueWorkflowState, getUserQueuedThreadRuns, resolveActiveThreadRun, resolveLatestMergeBackRun } from "@t3tools/client-runtime/state/thread-workflows";
import { planPinnedReorder, sortActiveThreadsByOrderKey, sortPinnedThreadsByOrderKey } from "@t3tools/client-runtime/state/thread-sort";
import { applyOrchestrationV2ProjectionEvent } from "@t3tools/client-runtime/state/orchestration-v2-projection";
import {
  type AssetResource,
  AssistantCitation,
  AttachmentCreateUploadUrlInput,
  AuthPairingCredentialResult,
  AuthMcpClientAccess,
  AuthSessionState,
  AuthOrchestrationOperateScope,
  AuthOrchestrationReadScope,
  AuthFilesystemWriteScope,
  AuthProvidersManageScope,
  requiredScopesForServerSettingsPatch,
  AuthSourceControlWriteScope,
  AuthWebSocketTicketResult,
  type ChatAttachment,
  WorkflowRequestError,
  PreviewStopLocalServerError,
  ChatFileAttachment,
  ChatImageAttachment,
  ClientServerSettingsPatch,
  DEFAULT_CLIENT_SETTINGS,
  ComposerContextId,
  type FileContextRecord,
  type ImageContextRecord,
  SourceControlRepositoryLookupInput,
  SidebarProjectGroupingMode,
  MentionContextRecord,
  COMPOSER_CONTEXT_MAX_RECORDS,
  DEFAULT_MAX_TERMINAL_BUFFER_BYTES,
  DEFAULT_TERMINAL_ID,
  chunkTerminalWrite,
  PROVIDER_SEND_TURN_MAX_ATTACHMENTS,
  PROVIDER_SEND_TURN_SUPPORTED_IMAGE_MIME_TYPES,
  CommandId,
  ExecutionEnvironmentDescriptor,
  type ExecutionEnvironmentCapabilities,
  MessageId,
  ProjectId,
  ProjectScript,
  OrchestrationProjectShell,
  OrchestrationV2ThreadShellJson,
  OrchestrationV2TurnItemJson,
  TurnItemId,
  OrchestrationV2ThreadLaunchInput,
  OrchestrationDispatchCommandError,
  type ThreadWorkspaceDestination,
  type VcsRef,
  WS_METHODS,
  T3_PROJECT_FILE_NAME,
  resolveProjectProviderInstanceEnabled,
  sessionGrantsScope,
  repositoryGroupingKeyOf,
  isListedThreadLineage,
  isOlderSettledThreadShell,
  isProviderNativeSubagentThread,
  ORCHESTRATION_PROTOCOL_QUERY_PARAM,
  ORCHESTRATION_PROTOCOL_HEADER,
  ORCHESTRATION_PROTOCOL_VERSION_TEXT,
  ORCHESTRATION_PROTOCOL_VERSION,
  ORCHESTRATION_V2_WS_METHODS as rpc,
  OrchestrationV2ThreadProjectionJson,
  OrchestrationV2CheckpointScopeJson,
  ProviderApprovalDecision,
  BooleanProviderOptionDescriptor,
  ModelCapabilities,
  ModelSelection,
  ProviderInstanceId,
  type ProviderAuthResponse,
  type ProviderAuthState,
  RuntimeMode,
  SelectProviderOptionDescriptor,
  ServerConfig,
  UsageSummaryInput,
  ScheduledTaskUpsertInput,
  type ScheduledTask,
  PullRequestListInput,
  PullRequestRef,
 
  PullRequestCommentInput, ThreadPullRequestKey, ThreadIssueKey,
  IssueListInput,
  IssueRef,
  IssueCommentsPageInput,
  IssueCommentInput,
  IssueSetStateInput,
  ServerConfigStreamProviderStatusDeltasEvent,
  ServerConfigStreamProviderStatusesEvent,
  ServerConfigStreamSnapshotEvent,
  ServerConfigStreamUsageLimitSourcesUpdatedEvent,
  ServerProvider,
  ServerProviderDelta,
  ServerProviderModel,
  ServerProviderUpdatedPayload,
  ServerProviderWorkspaceSnapshot,
  ServerSettings,
  RuntimeRequestId,
  RunId,
  ThreadId,
  WsRpcGroup,
  EnvironmentId,
  GitStackedAction,
  type PeerLinkRequestAnswerInput,
  type PreviewSessionSnapshot,
  OrchestrationV2Command,
  type ComposerContextRecord,
  type OrchestrationV2OlderSettledCursor,
  type OrchestrationV2OlderSettledThreads,
  type OrchestrationV2ShellStreamItem,
  type OrchestrationV2ThreadProjection,
  type OrchestrationV2ThreadShell,
  type OrchestrationV2PromptSuggestion,
  type OrchestrationV2ThreadStreamItem,
  EnvironmentContextRecord,
  ResponseContextRecord,
  ReviewCommentContextRecord,
  ThreadContextRecord,
  type OrchestrationV2TurnItem,
} from "@t3tools/contracts";
import { deriveLocalBranchNameFromRemoteRef, sanitizeNewRefName } from "@t3tools/shared/git";
import { modelFavoriteChanges, resolveModelPreferences } from "@t3tools/shared/serverSettings";
import { resolveNewThreadEnvMode, resolveProjectSettings, resolveWorktreeCleanup } from "@t3tools/shared/projectSettings";
import { resolveProjectScripts } from "@t3tools/shared/projectScripts";
import { parseT3ProjectFile } from "@t3tools/shared/t3ProjectFile";
import { createAssistantTextSelector, parseAssistantCitationHref, serializeAssistantCitation, splitsSurrogatePair } from "@t3tools/shared/assistantCitations";
import { parseMarkdownFileLink } from "@t3tools/shared/markdownLinks";
import { backgroundWorkHoldsCompletion } from "@t3tools/shared/orchestrationV2PendingBackgroundWork";
import { parseThreadLinkHref, threadLinkCandidates } from "@t3tools/shared/threadLinks";
import { threadChipCopyTarget } from "@t3tools/client-runtime/thread-reference";
import { DEFAULT_HOSTED_APP_URL } from "@t3tools/shared/connectAuth";
import { normalizeProjectPathForComparison, workspaceRelativeFilePath } from "@t3tools/shared/path";
import { hasProviderUsageLimits, resolveNewThreadModelSelection } from "@t3tools/shared/usageLimits";
import { foldSearchQuery, PALETTE_THREAD_LIMIT, rankMessageMatches, rankSearchItems, scoreThreadSearch } from "@t3tools/shared/paletteSearch";
import { isLocalLoopbackHost } from "@t3tools/shared/hostClassification";
import { proposedPlanTitle } from "@t3tools/shared/proposedPlanText";
import { threadSearchPullRequests } from "@t3tools/shared/threadPullRequests";
import { dedupeProviderSkillsByName, getProviderSlashCommandsForSlashMenu, isProviderSkillUserInvocable } from "@t3tools/client-runtime/providerSkills";
import { configuredSecretSources, secretRequestLink, secretRequestReference } from "@t3tools/client-runtime/secret-request";
import { resolveUserMessagePresentation } from "@t3tools/client-runtime/user-message";
import { presentThreadShell, shellRuntime, threadRuntimeIsActive, type PendingSubagentRequest } from "@t3tools/client-runtime/state/models";
import { createInboxReturnTracker, sortInboxThreadsByReturn, sortWorkingThreadsBySend } from "@t3tools/client-runtime/state/threadInbox";
import { canSnooze, effectiveSnoozed, resolveSnoozePresets, threadWokeAt } from "@t3tools/client-runtime/state/thread-settled";
import { executeThreadUndo, planThreadUndo, type ThreadUndoPlan, type ThreadUndoStep } from "@t3tools/client-runtime/state/thread-undo";
import { latestExecutedRun } from "@t3tools/shared/orchestrationV2ThreadError";
import { workEntryHiddenByToolCallVisibility } from "@t3tools/client-runtime/work-log/presentation";
import { htmlRenderFromToolItem, sentMessageFromToolItem } from "@t3tools/shared/toolOutput";
import { htmlRenderFileName } from "@t3tools/shared/htmlRender";
import { decodeComposerContextClipboardHtml, encodeComposerContextClipboardHtml, encodeComposerContextFragment } from "@t3tools/shared/composerContextClipboard";
import { upgradeLegacyContextMessage } from "@t3tools/shared/composerContextLegacy";
import { ATTACHMENT_ONLY_BOOTSTRAP_PROMPT, collectComposerContextReferences, formatComposerContextReference, isAttachmentOnlyBootstrapPrompt, replaceComposerContextReferences, sanitizeComposerContextLabel, threadContextRecord, threadLinkContextReferences, toKindScopedComposerContextId } from "@t3tools/shared/composerContextReferences";
import { parseNewThreadLink, parsePromptLinkRepository, promptLinkPullRequestUrl, pullRequestRepository, repositoryPath } from "./prompt-links.ts";
import { buildNewThreadLink, parseThreadLinkPrompt, promptLinkAppPath, PROMPT_LINK_MAX_PROMPT_LENGTH } from "@t3tools/shared/promptLinks";
import * as DateTime from "effect/DateTime";
import * as Deferred from "effect/Deferred";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import * as Redacted from "effect/Redacted";
import * as Schedule from "effect/Schedule";
import * as Schema from "effect/Schema";
import * as Cause from "effect/Cause";
import * as Stream from "effect/Stream";
import * as RpcClient from "effect/rpc/RpcClient";
import * as RpcSchema from "effect/rpc/RpcSchema";
import * as RpcSerialization from "effect/rpc/RpcSerialization";
import * as Socket from "effect/socket/Socket";
import {
  EMPTY_THREAD_HISTORY_META,
  advanceHistoryRequest,
  applyHistoryPage,
  applyThreadSnapshot,
  beginHistoryLoad,
  historyLoadFailure,
  loadHistoryPage,
  type ThreadHistoryMeta,
} from "./thread-history.ts";
import {
  DPOP_ACCESS_TOKEN_REFRESH_SKEW_MS,
  DPOP_PROACTIVE_FLOOR_EXPIRED_MS,
  DPOP_PROACTIVE_FLOOR_LIVE_MS,
  DpopAuthError,
  type PairedAuthRecord,
  assertAllowedOrigin,
  classifyDpopAuthError,
  createWsUpgradeDpopProof,
  deleteAuthRecord,
  exchangePairingCredential,
  generateDpopKeyPair,
  parsePairingInput,
  readAuthRecord,
  readDpopErrorDetails,
  renewDpopAccessToken,
  signDpopProof,
  updateAuthRecord,
  writeAuthRecord,
} from "./dpop-auth.ts";

class HelperError extends Error {
  readonly code?: string;
  constructor(message: string, code?: string) {
    super(message);
    this.code = code;
  }
}

declare const __T3_SHELL_VERSION__: string | undefined;
declare const __T3_HELPER_PROTOCOL__: number | undefined;
declare const __T3_HELPER_SOURCE_HASH__: string | undefined;
declare const __T3_CODE_TAG__: string | undefined;
declare const __T3_CODE_REV__: string | undefined;

function helperMeta() {
  return {
    helperCapabilities: { renewablePairing: true, preparedRewind: true, terminalBridge: true, remoteFileAccess: true, browserWatch: true, sshHosts: true },
    helperVersion: typeof __T3_SHELL_VERSION__ === "string" ? __T3_SHELL_VERSION__ : null,
    helperProtocol: typeof __T3_HELPER_PROTOCOL__ === "number" ? __T3_HELPER_PROTOCOL__ : 1,
    helperSourceHash: typeof __T3_HELPER_SOURCE_HASH__ === "string" ? __T3_HELPER_SOURCE_HASH__ : null,
    t3CodeTag: typeof __T3_CODE_TAG__ === "string" ? __T3_CODE_TAG__ : null,
    t3CodeRev: typeof __T3_CODE_REV__ === "string" ? __T3_CODE_REV__ : null,
  };
}

// Pinned v0.1.11 contracts only accept `role: "reasoning"` on select options; newer
// servers emit `role: "mode"` on select and boolean options and may add other role tags.
const shellOptionRole = Schema.String.check(
  Schema.isMaxLength(64),
  Schema.isPattern(/^[a-z][a-zA-Z0-9_-]*$/),
);
const shellOptionDescriptor = Schema.Union([
  SelectProviderOptionDescriptor.mapFields((fields) => ({
    ...fields,
    role: Schema.optional(shellOptionRole),
  })),
  BooleanProviderOptionDescriptor.mapFields((fields) => ({
    ...fields,
    role: Schema.optional(shellOptionRole),
  })),
]);
const shellModelCapabilities = ModelCapabilities.mapFields((fields) => ({
  ...fields,
  optionDescriptors: Schema.optional(Schema.Array(shellOptionDescriptor)),
}));
const shellProviderModel = ServerProviderModel.mapFields((fields) => ({
  ...fields,
  capabilities: Schema.NullOr(shellModelCapabilities),
}));
const shellWorkspaceSnapshot = ServerProviderWorkspaceSnapshot.mapFields((fields) => ({
  ...fields,
  optionDescriptors: Schema.optional(Schema.Array(shellOptionDescriptor)),
  models: Schema.optional(Schema.Array(shellProviderModel)),
}));
const shellServerProvider = ServerProvider.mapFields((fields) => ({
  ...fields,
  supportedRuntimeModes: Schema.optional(Schema.Array(Schema.String)),
  models: Schema.Array(shellProviderModel),
  workspaceSnapshots: Schema.optionalKey(Schema.Array(shellWorkspaceSnapshot)),
}));
type ShellServerProvider = typeof shellServerProvider.Type;
const shellServerProviderDelta = ServerProviderDelta.mapFields((fields) => ({
  ...fields,
  models: Schema.optionalKey(shellServerProvider.fields.models),
  supportedRuntimeModes: shellServerProvider.fields.supportedRuntimeModes,
  workspaceSnapshots: shellServerProvider.fields.workspaceSnapshots,
}));
const shellServerProviders = Schema.Array(shellServerProvider);
const shellProviderUpdatedPayload = ServerProviderUpdatedPayload.mapFields((fields) => ({
  ...fields,
  providers: shellServerProviders,
}));

// Effect RPC validates the wire shape before its decoding fallback runs. Project
// out server-only configuration here, before newer variants reach that codec.
const shellServerSettings = ServerSettings.mapFields(({ usageLimitSources, ...fields }) => fields);
const shellManagedPolicy = Schema.Struct({
  limits: Schema.optionalKey(
    Schema.Struct({
      linkedEnvironments: Schema.optionalKey(Schema.Boolean),
    }),
  ),
});
const shellServerConfig = ServerConfig.mapFields((fields) => ({
  environment: fields.environment,
  scratchWorkspaceRoot: fields.scratchWorkspaceRoot,
  newProjectsRoot: fields.newProjectsRoot,
  secretRequestReferences: fields.secretRequestReferences,
  pastedSecretFiles: fields.pastedSecretFiles,
  managedPolicy: Schema.optionalKey(shellManagedPolicy),
  settings: shellServerSettings,
  providers: shellServerProviders,
}));
const shellServerConfigEvent = Schema.Union([
  ServerConfigStreamUsageLimitSourcesUpdatedEvent,
  ServerConfigStreamSnapshotEvent.mapFields((fields) => ({ ...fields, config: shellServerConfig })),
  ServerConfigStreamProviderStatusesEvent.mapFields(({ payload, ...fields }) => ({
    ...fields,
    payload: payload.mapFields((fields) => ({ ...fields, providers: shellServerProviders })),
  })),
  ServerConfigStreamProviderStatusDeltasEvent.mapFields(({ payload, ...fields }) => ({
    ...fields,
    payload: payload.mapFields((fields) => ({ ...fields, providers: Schema.Array(shellServerProviderDelta) })),
  })),
  Schema.Struct({
    version: Schema.Literal(1),
    type: Schema.Literals([
      "keybindingsUpdated",
      "settingsUpdated",
      "settingsPatched",
      "environmentThemesUpdated",
      "hostPressureUpdated",
      "discoveryUpdated",
      "checkStampsUpdated",
    ]),
  }),
]);

const getServerConfigRpc = WsRpcGroup.requests.get(WS_METHODS.serverGetConfig);
const subscribeServerConfigRpc = WsRpcGroup.requests.get(WS_METHODS.subscribeServerConfig);
const refreshProvidersRpc = WsRpcGroup.requests.get(WS_METHODS.serverRefreshProviders);
const updateProviderRpc = WsRpcGroup.requests.get(WS_METHODS.serverUpdateProvider);
const updateSettingsRpc = WsRpcGroup.requests.get(WS_METHODS.serverUpdateSettings);
if (getServerConfigRpc?._tag !== WS_METHODS.serverGetConfig ||
    subscribeServerConfigRpc?._tag !== WS_METHODS.subscribeServerConfig ||
    refreshProvidersRpc?._tag !== WS_METHODS.serverRefreshProviders ||
    updateProviderRpc?._tag !== WS_METHODS.serverUpdateProvider ||
    updateSettingsRpc?._tag !== WS_METHODS.serverUpdateSettings) {
  throw new Error("The T3 RPC group is missing server configuration or provider methods.");
}
const makeClient = RpcClient.make(WsRpcGroup
  .omit(
    WS_METHODS.serverGetConfig,
    WS_METHODS.subscribeServerConfig,
    WS_METHODS.serverRefreshProviders,
    WS_METHODS.serverUpdateProvider,
    WS_METHODS.serverUpdateSettings,
  )
  .add(
    getServerConfigRpc.setSuccess(shellServerConfig),
    subscribeServerConfigRpc.setSuccess(
      RpcSchema.Stream(shellServerConfigEvent, subscribeServerConfigRpc.successSchema.error),
    ),
    refreshProvidersRpc.setSuccess(shellProviderUpdatedPayload),
    updateProviderRpc.setSuccess(shellProviderUpdatedPayload),
    updateSettingsRpc.setSuccess(ServerSettings.mapFields(({ projectSettingsOverrides }) => ({ projectSettingsOverrides }))),
  ));
export type Client = Effect.Success<typeof makeClient>;
const Request = Schema.Struct({
  id: Schema.Int,
  method: Schema.optionalKey(Schema.Unknown),
  params: Schema.optionalKey(Schema.Unknown),
});
const Params = Schema.Record(Schema.String, Schema.Unknown);
type Params = typeof Params.Type;
const decodeRequest = Schema.decodeUnknownSync(Schema.fromJsonString(Request));
const decodeParams = Schema.decodeUnknownSync(Params);
const encodeThreadRow = Schema.encodeSync(Schema.toCodecJson(OrchestrationV2ThreadShellJson));
const encodeTurnItem = Schema.encodeSync(Schema.toCodecJson(OrchestrationV2TurnItemJson));
const decodeAssistantCitation = Schema.decodeUnknownOption(AssistantCitation);
const decodeLaunch = Schema.decodeUnknownSync(OrchestrationV2ThreadLaunchInput);
const decodeModelSelection = Schema.decodeUnknownSync(Schema.toCodecJson(ModelSelection));
type Location = "active" | "archive";
type SyncMode = "replay" | "snapshot";
interface ThreadCursor {
  readonly origin: string;
  readonly environmentId: EnvironmentId;
  readonly projection: OrchestrationV2ThreadProjection;
  readonly sequence: number;
  readonly history: ThreadHistoryMeta;
  readonly keep: boolean;
  readonly focus: boolean;
}
interface Detail {
  readonly id: ThreadId;
  readonly lifetime: AbortController;
  readonly initial: PromiseWithResolvers<void>;
  sync: SyncMode;
  projection: OrchestrationV2ThreadProjection | undefined;
  sequence: number;
  history: ThreadHistoryMeta;
  historyEpoch: number;
  readonly rewind: RewindLease;
  // Kept details stay open beside others (T3 Shell); an unkept open replaces every other detail.
  keep: boolean;
  publishing?: Promise<void> | undefined;
  republishing?: Promise<void> | undefined;
  // The provider's predicted next prompt, and the text last offered for it.
  suggestion?: OrchestrationV2PromptSuggestion;
  suggestionWatch?: AbortController | undefined;
  offered?: string | null;
  // What T3 last said of a new worktree's setup while it is watched, and the preparing run it settled for.
  setupWatch?: { readonly stop: AbortController; report: SetupReport | null | undefined; ending?: NodeJS.Timeout | undefined } | undefined;
}
interface SettledPageState {
  readonly project: ProjectId | undefined;
  readonly sequence: number;
  readonly rows: Map<ThreadId, OrchestrationV2ThreadShell>;
  before: OrchestrationV2OlderSettledCursor;
  pages: number;
  more: boolean;
}
// Stock showThreadUndoNotice: an undoable organize action stays undoable for 5 s, and Undo
// restores the latest run of same-kind actions together.
const THREAD_UNDO_WINDOW_MS = 5_000;
type UndoAction = "archive" | "settle" | "snooze" | "unpin";
interface UndoEntry { action: UndoAction; threadId: ThreadId; plan?: ThreadUndoPlan; at: number }

type SessionAuth =
  | { kind: "bearer"; token: string }
  | {
      kind: "dpop";
      authDir: string;
      record: PairedAuthRecord;
      privateKey: KeyObject;
      renewing?: Promise<string>;
      renewTimer?: ReturnType<typeof setTimeout>;
    };

interface Session {
  readonly origin: string;
  readonly auth: SessionAuth;
  readonly lifetime: AbortController;
  readonly shellReady: PromiseWithResolvers<void>;
  serverVersion?: string;
  environmentId?: EnvironmentId;
  threadStop?: boolean;
  projectOrganization?: boolean;
  freshContext?: boolean;
  threadAutoSettleOptOut?: boolean;
  pullRequests?: boolean;
  threadPullRequestWatch?: boolean;
  capabilities?: ExecutionEnvironmentCapabilities;
  issues?: boolean;
  issueLinkedThreads?: boolean;
  scheduling?: { once: boolean; modes: boolean; gate: boolean };
  threadGroups?: boolean;
  groupsEnabled?: boolean;
  shellOlderSettled?: boolean;
  olderSettled?: OrchestrationV2OlderSettledThreads | undefined;
  olderCountsDirty?: boolean;
  settledPage?: SettledPageState;
  gitWrites?: Set<string>;
  /** Questions whose answer is on its way. */
  answering?: Set<string>;
  /** Checkouts that change branch or thread now, and those where turns are about to start: never both. */
  readonly checkouts: { readonly changing: Set<string>; readonly starting: Map<string, number> };
  /** The last send of each thread that may compact it: the next one waits for it. */
  readonly sends: Map<ThreadId, Promise<void>>;
  /** Compactions T3 took but does not show yet. */
  readonly compactions: Map<ThreadId, { readonly messageId: MessageId; readonly until: number }>;
  watchingClones?: boolean;
  serverBrowser?: boolean;
  localServerStop?: boolean;
  workspaceMoves?: boolean;
  projectFromScratch?: boolean;
  cloneFrame?: object;
  client?: Client;
  connected: boolean;
  shellSequence: number;
  projects: Map<ProjectId, OrchestrationProjectShell>;
  rows: Map<ThreadId, { location: Location; row: OrchestrationV2ThreadShell }>;
  openings: Map<ThreadId, Detail>;
  details: Map<ThreadId, Detail>;
  // The last opened thread: a new thread starts with its model.
  focus?: ThreadId | undefined;
  // What `projects' needs of the server configuration, until something changes it.
  projectConfig?: Promise<{ scratchWorkspaceRoot?: string | undefined }> | undefined;
  promptSuggestions?: boolean;
  watchRows?: boolean;
  rowsTimer?: ReturnType<typeof setTimeout> | undefined;
  rowsDue?: number;
  inbox?: ReturnType<typeof createInboxReturnTracker>;
  undos?: UndoEntry[];
}

const SOCKET_TIMEOUT = "15 seconds";
const INITIAL_TIMEOUT_MS = 30_000;
// A prompt sent while its thread opens waits this long.  With the send itself it stays within
// Emacs' own deadline, so a prompt that Emacs gave up on is not sent later.
const OPENING_WAIT_MS = 15_000;
// How long a compaction that T3 took keeps later prompts behind it before the transcript shows it.
const COMPACTION_SHOWS_MS = 30_000;
const encodeProjection = Schema.encodeSync(Schema.toCodecJson(OrchestrationV2ThreadProjectionJson));
const decodeDescriptor = Schema.decodeUnknownSync(Schema.toCodecJson(ExecutionEnvironmentDescriptor));
const decodeAuthSession = Schema.decodeUnknownSync(Schema.toCodecJson(AuthSessionState));
const decodeTicket = Schema.decodeUnknownSync(Schema.toCodecJson(AuthWebSocketTicketResult));
const decodeProjectGrouping = Schema.decodeUnknownSync(Schema.Struct({
  sidebarProjectGroupingMode: SidebarProjectGroupingMode,
  sidebarProjectGroupingOverrides: Schema.Record(Schema.String, SidebarProjectGroupingMode),
}));
const decodeDecision = Schema.decodeUnknownSync(ProviderApprovalDecision);
let active: Session | undefined;
let savedThreads: ThreadCursor[] = [];
let closing = false;
const commandOutputSubscriptions = new Map<string, AbortController>();
const terminalSubscriptions = new Map<string, AbortController>();
const terminalWriteQueues = new Map<string, Promise<void>>();
// Kept until Emacs unwatches: a watch that ended still owns its last pictures.
const browserWatches = new Map<string, { readonly watch: BrowserWatch; readonly lifetime: AbortController }>();

function removeBrowserWatch(subscriptionId: string): void {
  const entry = browserWatches.get(subscriptionId);
  if (entry === undefined) return;
  browserWatches.delete(subscriptionId);
  entry.lifetime.abort();
  entry.watch.end();
  entry.watch.removeFiles();
}

// T3 cuts some texts by length, which can leave half an emoji.  Emacs refuses a frame with one.
function frame(value: object): string {
  const json = JSON.stringify(value);
  return `${/\\ud[89a-f]/.test(json) ? json.replace(/\\(?:(ud[89a-f][0-9a-f]{2})|.)/g, (escape, half) => half ? "\ufffd" : escape) : json}\n`;
}

function emit(value: object): void {
  if (!closing) stdout.write(frame(value));
}

function connection(state: "connecting" | "connected" | "disconnected", message?: string, code?: string): void {
  emit({
    event: "connection",
    state,
    ...(message !== undefined ? { message } : {}),
    ...(code !== undefined ? { code } : {}),
  });
}

function message(error: unknown, fallback: string): string {
  // Never emit raw fetch/RPC/codec errors: they can contain a ticket URL or payload.
  return error instanceof HelperError || error instanceof DpopAuthError ? error.message : fallback;
}

function errorCode(error: unknown): string | undefined {
  return error instanceof HelperError || error instanceof DpopAuthError ? error.code : undefined;
}

function tag(error: unknown): unknown {
  return error !== null && typeof error === "object" && "_tag" in error ? error._tag : undefined;
}

function subscriptionError(error: unknown, fallback: string): HelperError {
  switch (tag(error)) {
    case "EnvironmentAuthorizationError":
      return new HelperError("The T3 session lacks the orchestration:read grant.", "auth");
    case "RpcClientError":
      return new HelperError("The T3 WebSocket became unavailable.");
    default:
      return new HelperError(fallback);
  }
}

// What the connect reply says of the server: Emacs offers only what it has.
function serverSupport(session: Session) {
  return { serverVersion: session.serverVersion, missingMethods: [...missingMethods(session.serverVersion ?? "")],
    capabilities: { freshContext: session.freshContext, threadGroups: session.threadGroups,
      serverBrowser: session.serverBrowser, workspaceMoves: session.workspaceMoves, projectFromScratch: session.projectFromScratch,
      threadPullRequestWatch: session.threadPullRequestWatch, voiceTranscription: session.capabilities?.voiceTranscription === true } };
}

function closeSession(session: Session, reason: string, code?: string): void {
  // Only synchronized details are eligible. The reducer replaces rather than mutates
  // projections, so replay can work on a new detail without changing these saved pairs.
  const saved: ThreadCursor[] = [];
  for (const detail of session.details.values()) {
    const projection = detail.projection;
    if (projection === undefined || session.environmentId === undefined) continue;
    saved.push({
      origin: session.origin,
      environmentId: session.environmentId,
      projection,
      sequence: detail.sequence,
      history: detail.history.loading ? { ...detail.history, loading: false } : detail.history,
      keep: detail.keep,
      focus: session.focus === detail.id,
    });
  }
  // A drop during replay leaves threads this session never reopened; keep their cursors too.
  if (saved.length) savedThreads = [...savedThreads.filter((cursor) => cursor.origin === session.origin &&
    cursor.environmentId === session.environmentId &&
    !saved.some((other) => other.projection.thread.id === cursor.projection.thread.id)), ...saved];
  if (session.auth.kind === "dpop" && session.auth.renewTimer !== undefined) {
    clearTimeout(session.auth.renewTimer);
    session.auth.renewTimer = undefined;
  }
  const error = new HelperError(reason, code);
  session.shellReady.reject(error);
  for (const detail of [...session.openings.values(), ...session.details.values()]) {
    detail.initial.reject(error);
    detail.lifetime.abort();
  }
  for (const controller of terminalSubscriptions.values()) controller.abort();
  terminalSubscriptions.clear();
  terminalWriteQueues.clear();
  for (const { watch, lifetime } of browserWatches.values()) {
    lifetime.abort();
    watch.end();
  }
  if (session.rowsTimer !== undefined) clearTimeout(session.rowsTimer);
  session.lifetime.abort(error);
}

function disconnect(session: Session, reason: string, code?: string): void {
  if (active !== session) return;
  active = undefined;
  closeSession(session, reason, code);
  connection("disconnected", reason, code);
}

const MAX_TIMEOUT_MS = 2_147_483_647;

function scheduleProactiveRenewal(session: Session, overrideDelayMs?: number): void {
  if (session.auth.kind !== "dpop" || active !== session || session.lifetime.signal.aborted) return;
  const auth = session.auth;
  if (auth.renewTimer !== undefined) {
    clearTimeout(auth.renewTimer);
    auth.renewTimer = undefined;
  }
  const waitMs = (() => {
    if (overrideDelayMs !== undefined) return Math.min(MAX_TIMEOUT_MS, Math.max(0, overrideDelayMs));
    const now = Date.now();
    const remaining = auth.record.expiresAtEpochMs - DPOP_ACCESS_TOKEN_REFRESH_SKEW_MS - now;
    const floor = now < auth.record.expiresAtEpochMs
      ? DPOP_PROACTIVE_FLOOR_LIVE_MS
      : DPOP_PROACTIVE_FLOOR_EXPIRED_MS;
    return Math.min(MAX_TIMEOUT_MS, Math.max(floor, remaining));
  })();
  auth.renewTimer = setTimeout(() => {
    auth.renewTimer = undefined;
    if (active !== session || session.lifetime.signal.aborted) return;
    void ensureDpopToken(session, { force: true }).catch((error: unknown) => {
      if (active !== session || session.lifetime.signal.aborted) return;
      if (errorCode(error) === "re-pair") {
        disconnect(session, message(error, "The paired T3 session expired or was revoked. Re-pair with M-x t3-shell-pair."), "re-pair");
        return;
      }
      // Transient or clock-skew failure keeps the live socket up and retries later.
      scheduleProactiveRenewal(session, DPOP_PROACTIVE_FLOOR_EXPIRED_MS);
    });
  }, waitMs);
}

async function ensureDpopToken(
  session: Session,
  options?: { readonly failedToken?: string; readonly force?: boolean; readonly signal?: AbortSignal },
): Promise<string> {
  if (session.auth.kind !== "dpop") {
    throw new HelperError("DPoP renewal requested on a non-pairing session.");
  }
  const auth = session.auth;
  if (options?.signal?.aborted) {
    throw options.signal.reason ?? new DOMException("Aborted", "AbortError");
  }
  const current = auth.record.accessToken;
  if (current === null) {
    throw new DpopAuthError(
      "The paired T3 session expired or was revoked. Re-pair with M-x t3-shell-pair.",
      "re-pair",
    );
  }
  if (options?.failedToken !== undefined && current !== options.failedToken) {
    return current;
  }
  if (auth.renewing === undefined) {
    const needsRenewal =
      options?.force === true ||
      Date.now() >= auth.record.expiresAtEpochMs - DPOP_ACCESS_TOKEN_REFRESH_SKEW_MS;
    if (!needsRenewal) return current;

    auth.renewing = (async () => {
      const renewalSignal = AbortSignal.any([session.lifetime.signal, AbortSignal.timeout(15_000)]);
      const snapshot = auth.record;
      try {
        let next: PairedAuthRecord;
        let rejection: DpopAuthError | undefined;
        try {
          const renewed = await renewDpopAccessToken({
            origin: session.origin, accessToken: current, privateKey: auth.privateKey,
            publicJwk: snapshot.publicJwk, signal: renewalSignal,
          });
          next = { ...snapshot, accessToken: renewed.accessToken, expiresAtEpochMs: renewed.expiresAtEpochMs,
            lastRenewedAt: new Date().toISOString() };
        } catch (error) {
          if (!(error instanceof DpopAuthError) || error.code !== "re-pair") throw error;
          rejection = error;
          next = { ...snapshot, accessToken: null };
        }
        const saved = await updateAuthRecord(auth.authDir, snapshot, next);
        auth.record = saved;
        if (saved.accessToken === null) {
          throw rejection ?? new DpopAuthError("This T3 pairing is no longer valid. Re-pair to connect.", "re-pair");
        }
        if (session.connected && active === session) scheduleProactiveRenewal(session);
        return saved.accessToken;
      } catch (error) {
        if (error instanceof DpopAuthError && (error.code === "re-pair" || error.code === "unpaired") &&
            session.connected && active === session) {
          disconnect(session, error.message, error.code);
        }
        throw error;
      } finally {
        auth.renewing = undefined;
      }
    })();
  }
  if (options?.signal === undefined) return auth.renewing;
  return new Promise<string>((resolve, reject) => {
    const signal = options.signal!;
    const onAbort = () => reject(signal.reason ?? new DOMException("Aborted", "AbortError"));
    if (signal.aborted) { onAbort(); return; }
    signal.addEventListener("abort", onAbort, { once: true });
    auth.renewing!.then(
      (token) => { signal.removeEventListener("abort", onAbort); resolve(token); },
      (err) => { signal.removeEventListener("abort", onAbort); reject(err); },
    );
  });
}

function endpoint(text: string, allowHttp: boolean): string {
  return assertAllowedOrigin(text, allowHttp);
}

async function fetchDescriptor(origin: string, signal: AbortSignal): Promise<ExecutionEnvironmentDescriptor> {
  let response: Response;
  try {
    response = await fetch(new URL("/.well-known/t3/environment", origin), {
      method: "GET",
      redirect: "error",
      signal,
    });
  } catch {
    throw new HelperError("Could not reach the T3 server. Check the server URL and connectivity.");
  }
  if (!response.ok) {
    void response.body?.cancel().catch(() => {});
    if (response.status === 404 || response.status === 410) {
      throw new HelperError(`No T3 server answers at this address (HTTP ${response.status}). Check the server URL, then retry.`, "incompatible_descriptor");
    }
    throw new HelperError(`The T3 server did not describe itself (HTTP ${response.status}).`);
  }
  let raw: unknown;
  try {
    raw = await response.json();
  } catch (error) {
    // An incomplete body (lost connection or timeout) is not an incompatible server.
    if (!(error instanceof SyntaxError)) throw new HelperError("The connection closed before the T3 server had described itself.");
    throw new HelperError("The server at this address did not answer as a T3 server does.", "incompatible_descriptor");
  }
  let descriptor: ExecutionEnvironmentDescriptor;
  try {
    descriptor = decodeDescriptor(raw);
  } catch {
    throw new HelperError("The server at this address did not answer as a T3 server does.", "incompatible_descriptor");
  }
  if (descriptor.orchestrationProtocolVersion !== ORCHESTRATION_PROTOCOL_VERSION) {
    throw new HelperError(`This helper requires T3 orchestration protocol ${ORCHESTRATION_PROTOCOL_VERSION}.`, "incompatible_descriptor");
  }
  return descriptor;
}

async function authedFetch(session: Session, target: string | URL, init?: RequestInit): Promise<Response> {
  const url = target instanceof URL ? target : new URL(target, session.origin);
  if (url.origin !== session.origin) {
    throw new HelperError("Refused to send T3 credentials to a different origin.");
  }
  const method = (init?.method ?? "GET").toUpperCase();
  const signal = init?.signal ?? rpcSignal(session);

  if (session.auth.kind === "bearer") {
    const headers = new Headers(init?.headers);
    headers.set("Authorization", `Bearer ${session.auth.token}`);
    return fetch(url, { ...init, method, headers, redirect: "error", signal });
  }

  const sendSigned = (token: string) => {
    if (session.auth.kind !== "dpop") throw new HelperError("Unexpected auth mode.");
    const headers = new Headers(init?.headers);
    headers.set("Authorization", `DPoP ${token}`);
    headers.set("DPoP", signDpopProof({
      privateKey: session.auth.privateKey,
      publicJwk: session.auth.record.publicJwk,
      method,
      url: url.toString(),
      accessToken: token,
    }));
    return fetch(url, { ...init, method, headers, redirect: "error", signal });
  };

  const token = await ensureDpopToken(session, { signal });
  const response = await sendSigned(token);
  if (response.status !== 401) return response;

  const details = await readDpopErrorDetails(response);
  if (details.dpopFailureReason === "time_window") {
    throw classifyDpopAuthError(response.status, details, "resource");
  }
  const renewed = await ensureDpopToken(session, { failedToken: token, force: true, signal });
  return sendSigned(renewed);
}

async function fetchTicket(session: Session, use: "rpc" | "media" = "rpc"): Promise<AuthWebSocketTicketResult> {
  const signal = AbortSignal.any([session.lifetime.signal, AbortSignal.timeout(15_000)]);
  let response: Response;
  try {
    response = await authedFetch(session, `/api/auth/websocket-ticket/${use}`, { method: "POST", signal });
    if (use === "media" && response.status === 404) {
      // An older server has one kind of ticket, at the bare path (stock issueWebSocketTicketWithFallback).
      void response.body?.cancel().catch(() => {});
      response = await authedFetch(session, "/api/auth/websocket-ticket", { method: "POST", signal });
    }
  } catch (error) {
    if (error instanceof DpopAuthError || error instanceof HelperError) throw error;
    throw new HelperError("Could not obtain a T3 WebSocket ticket. Check the server URL and connectivity.");
  }
  if (!response.ok) {
    if (response.status === 401 || response.status === 403) {
      if (session.auth.kind === "dpop") {
        const details = await readDpopErrorDetails(response);
        throw classifyDpopAuthError(response.status, details, "resource");
      }
      void response.body?.cancel().catch(() => {});
      throw new HelperError("T3 rejected the session credential. Check that it is valid and unexpired.", "auth");
    }
    void response.body?.cancel().catch(() => {});
    throw new HelperError(`Could not obtain a T3 WebSocket ticket (HTTP ${response.status}).`);
  }
  let raw: unknown;
  try {
    raw = await response.json();
  } catch {
    throw new HelperError("T3 returned invalid JSON when attempting to obtain a T3 WebSocket ticket.");
  }
  try {
    return decodeTicket(raw);
  } catch {
    throw new HelperError("The server did not return a valid T3 WebSocket ticket.");
  }
}

async function prepareSocket(session: Session): Promise<string> {
  const signal = AbortSignal.any([session.lifetime.signal, AbortSignal.timeout(15_000)]);
  const descriptor = await fetchDescriptor(session.origin, signal);
  if (session.auth.kind === "dpop" && session.auth.record.environmentId !== descriptor.environmentId) {
    throw new HelperError("The T3 environment at this origin has changed. Re-pair with M-x t3-shell-pair.", "env_mismatch");
  }
  session.environmentId = descriptor.environmentId;
  session.serverVersion = descriptor.serverVersion;
  session.capabilities = descriptor.capabilities;
  session.threadStop = descriptor.capabilities.threadStop === true;
  session.projectOrganization = descriptor.capabilities.projectOrganization === true;
  session.freshContext = descriptor.capabilities.freshContext === true;
  session.threadAutoSettleOptOut = descriptor.capabilities.threadAutoSettleOptOut === true;
  session.shellOlderSettled = descriptor.capabilities.shellOlderSettled === true;
  session.serverBrowser = descriptor.capabilities.serverBrowser === true;
  session.localServerStop = descriptor.capabilities.localServerStop === true;
  session.workspaceMoves = descriptor.capabilities.threadWorkspaceMoves === true;
  session.projectFromScratch = descriptor.capabilities.threadProjectFromScratch === true;
  session.pullRequests = descriptor.capabilities.pullRequests === true;
  session.threadPullRequestWatch = descriptor.capabilities.threadPullRequestWatch === true;
  session.issues = descriptor.capabilities.issues === true;
  session.issueLinkedThreads = descriptor.capabilities.issueLinkedThreads === true;
  session.scheduling = { once: descriptor.capabilities.oneTimeSchedules === true,
    modes: descriptor.capabilities.scheduledTaskThreadModes === true,
    gate: "scheduledTaskGateScripts" in descriptor.capabilities && descriptor.capabilities.scheduledTaskGateScripts === true };
  session.threadGroups = "group" in OrchestrationV2ThreadLaunchInput.fields &&
    "threadGroups" in descriptor.capabilities && descriptor.capabilities.threadGroups === true;

  const result = await fetchTicket(session);
  const wsTicket = Redacted.value(result.ticket);
  const url = new URL("/ws", session.origin);
  url.protocol = url.protocol === "https:" ? "wss:" : "ws:";
  url.searchParams.set(ORCHESTRATION_PROTOCOL_QUERY_PARAM, String(ORCHESTRATION_PROTOCOL_VERSION));
  url.searchParams.set("wsTicket", wsTicket);
  if (session.auth.kind === "dpop") {
    url.searchParams.set("dpop", createWsUpgradeDpopProof({
      privateKey: session.auth.privateKey,
      publicJwk: session.auth.record.publicJwk,
      wsUrl: url,
      wsTicket,
    }));
  }
  return url.toString();
}

function putRow(session: Session, location: Location, row: OrchestrationV2ThreadShell): void {
  const previous = session.rows.get(row.id);
  session.rows.set(row.id, { location, row });
  rowsChanged(session, previous?.location === location && onlyProgressed(previous.row, row) ? PROGRESS_DEBOUNCE_MS : ROWS_DEBOUNCE_MS);
}

// T3 republishes a running thread's row for nearly every step of its transcript.
function onlyProgressed(before: OrchestrationV2ThreadShell, after: OrchestrationV2ThreadShell): boolean {
  const { updatedAt, itemCount, visibleItemCount, latestVisibleMessage } = after;
  return isDeepStrictEqual({ ...before, updatedAt, itemCount, visibleItemCount, latestVisibleMessage }, after);
}

const ROWS_DEBOUNCE_MS = 80;
const PROGRESS_DEBOUNCE_MS = 400;
function rowsChanged(session: Session, delay = ROWS_DEBOUNCE_MS): void {
  if (!session.watchRows) return;
  const due = Date.now() + delay;
  if (session.rowsTimer !== undefined) {
    if (session.rowsDue! <= due) return;
    clearTimeout(session.rowsTimer);
  }
  session.rowsDue = due;
  session.rowsTimer = setTimeout(() => {
    session.rowsTimer = undefined;
    if (active === session && session.connected && session.watchRows) emit({ event: "rows-changed" });
  }, delay);
}

function applyShell(session: Session, item: OrchestrationV2ShellStreamItem): void {
  if (item.kind === "snapshot") {
    // Enrichment snapshots after bootstrap don't replace the thread list.
    if (session.shellSequence >= 0 && item.resolvedRepositoryIdentityRoots !== undefined) {
      let changed = false;
      const resolved = new Set(item.resolvedRepositoryIdentityRoots);
      for (const project of item.snapshot.projects) {
        const previous = session.projects.get(project.id);
        if (previous === undefined) continue;
        const next = enrichedProject(previous, project, resolved);
        if (!isDeepStrictEqual(previous.repositoryIdentity, next.repositoryIdentity)) {
          session.projects.set(project.id, next);
          changed = true;
        }
      }
      if (session.connected && changed) emit({ event: "project-navigation-changed" });
      return;
    }
    session.rows.clear();
    session.olderSettled = item.snapshot.olderSettled;
    session.olderCountsDirty = session.olderSettled !== undefined && session.olderSettled.asOfSequence !== item.snapshot.snapshotSequence;
    const previousProjects = new Map(session.projects);
    session.projects.clear();
    for (const project of item.snapshot.projects) session.projects.set(project.id, retainProjectIdentity(previousProjects.get(project.id), project));
    for (const row of item.snapshot.threads) putRow(session, "active", row);
    for (const row of item.snapshot.archivedThreads) putRow(session, "archive", row);
    session.shellSequence = item.snapshot.snapshotSequence;
    session.shellReady.resolve();
  } else if ("sequence" in item && item.sequence > session.shellSequence) {
    session.shellSequence = item.sequence;
    if (item.kind === "project.updated" || item.kind === "project.removed") {
      session.projectConfig = undefined;
      if (item.kind === "project.updated") session.projects.set(item.project.id, retainProjectIdentity(session.projects.get(item.project.id), item.project));
      else session.projects.delete(item.projectId);
      if (session.connected) emit({ event: "project-navigation-changed" });
    }
    if (item.kind === "thread.updated") {
      const previous = session.rows.get(item.thread.id);
      if (session.olderSettled) {
        const before = Date.parse(session.olderSettled.before);
        // A newly delivered pre-cut thread may have just left the omitted set.
        if (previous === undefined ? DateTime.toEpochMillis(item.thread.createdAt) < before :
            previous.row.projectId !== item.thread.projectId ||
            isOlderSettledThreadShell(previous.row, before) !== isOlderSettledThreadShell(item.thread, before)) {
          session.olderCountsDirty = true;
        }
      }
      putRow(session, item.location, item.thread);
      if (session.connected && (previous?.row.projectId !== item.thread.projectId ||
          previous.location !== item.location || previous.row.title !== item.thread.title ||
          previous.row.pinOrderKey !== item.thread.pinOrderKey ||
          previous.row.branch !== item.thread.branch || previous.row.worktreePath !== item.thread.worktreePath ||
          previous.row.status !== item.thread.status ||
          previous.row.activeOrderKey !== item.thread.activeOrderKey || previous.row.pinnedAt !== item.thread.pinnedAt ||
          (previous.row.autoSettleDisabledAt != null) !== (item.thread.autoSettleDisabledAt != null) ||
          hasUnseenCompletion(previous.row) !== hasUnseenCompletion(item.thread) ||
          requestAttention(previous.row) !== requestAttention(item.thread) ||
          projectActivity(previous.row) !== projectActivity(item.thread) ||
          childAttentionChanged(previous.row, item.thread) ||
          threadSnoozeChanged(previous.row, item.thread, session.environmentId!))) {
        emit({ event: "project-navigation-changed" });
      }
    }
    if (item.kind === "thread.removed") {
      const previous = session.rows.get(item.threadId);
      if (previous?.location === item.location) session.rows.delete(item.threadId);
      if (session.olderSettled) session.olderCountsDirty = true;
      rowsChanged(session);
      if (session.connected && (previous?.location === item.location || session.settledPage?.rows.has(item.threadId))) {
        emit({ event: "project-navigation-changed" });
      }
    }
  }
}

function providerBanner(provider: ShellServerProvider) {
  if (provider.status === "disabled") return null;
  const unauthenticated = provider.status === "error" && provider.auth.status === "unauthenticated";
  const advisory = provider.compatibilityAdvisory;
  const incompatible = !unauthenticated && (advisory?.status === "broken" ||
    (provider.status === "ready" && advisory?.status === "unsupported")) ? advisory : undefined;
  if (!incompatible && (provider.status === "ready" ||
    (provider.driver === "antigravity" && provider.installed && provider.status === "warning" &&
      provider.auth.status === "unknown"))) return null;
  const name = provider.displayName?.trim() || provider.driver;
  const setup = provider.driver === "antigravity" || provider.setup?.canAuthenticate === true ||
    provider.setup?.canInstall === true;
  const title = unauthenticated ? `${name} is unauthenticated`
    : incompatible ? `${name} ${provider.version ?? ""} is ${incompatible.status === "broken" ? "known to be broken" : "unsupported"}`
    : `${name} provider status`;
  const message = incompatible?.message || provider.message ||
    (!provider.installed && setup ? `Open provider setup to install ${name} on this environment.`
      : provider.auth.status === "unauthenticated" ? (setup ? "Open provider setup to sign in." : "Sign in via the CLI to authenticate again.")
      : provider.status === "error" ? `${name} provider is unavailable.` : `${name} provider has limited availability.`);
  const key = incompatible
    ? [incompatible.status, provider.version ?? "", incompatible.message ?? ""]
    : [provider.status, provider.auth.status, provider.message ?? ""];
  return { instanceId: provider.instanceId, key, title, message, setup };
}

function runSocket(session: Session, url: string) {
  return Effect.scoped(Effect.gen(function* () {
    const disconnected = yield* Deferred.make<never, HelperError>();
    const hooks = RpcClient.ConnectionHooks.of({
      onConnect: Effect.void,
      onDisconnect: Deferred.fail(disconnected, new HelperError("The T3 WebSocket disconnected.")).pipe(Effect.asVoid),
    });
    const socket = Socket.layerWebSocket(url, { openTimeout: SOCKET_TIMEOUT }).pipe(
      Layer.provide(Socket.layerWebSocketConstructorGlobal),
    );
    const protocol = Layer.effect(
      RpcClient.Protocol,
      RpcClient.makeProtocolSocket({
        pingTimeout: SOCKET_TIMEOUT,
        retryTransientErrors: false,
        retryPolicy: Schedule.recurs(0),
      }).pipe(Effect.map((client): RpcClient.Protocol["Service"] => ({
        ...client,
        // A closed socket cannot carry stream interrupts. Don't delay teardown on them.
        send: (id, request, transferables) =>
          request._tag !== "Request" && Deferred.isDoneUnsafe(disconnected)
            ? Effect.void
            : client.send(id, request, transferables),
      }))),
    ).pipe(Layer.provide(Layer.mergeAll(
      socket,
      RpcSerialization.layerJson,
      Layer.succeed(RpcClient.ConnectionHooks, hooks),
    )));
    const context = yield* Layer.build(protocol);
    const client = yield* makeClient.pipe(Effect.provide(context));
    session.client = guardClient(client, missingMethods(session.serverVersion ?? ""),
      (name) => new HelperError(missingMessage(name, session.serverVersion ?? ""), "unsupported"));
    let banners: ReadonlyArray<NonNullable<ReturnType<typeof providerBanner>>> = [];
    let programs: string | undefined;
    yield* client[WS_METHODS.subscribeServerConfig]({ workspaceSnapshotsOnDemand: true, providerCatalogsOnDemand: true }).pipe(
      Stream.runForEach((event) => Effect.sync(() => {
        if (event.type === "snapshot") {
          session.groupsEnabled = session.threadGroups && "threadGroupsEnabled" in event.config.settings &&
            event.config.settings.threadGroupsEnabled === true;
          session.projectConfig = Promise.resolve({ scratchWorkspaceRoot: event.config.scratchWorkspaceRoot });
          setPromptSuggestions(session, event.config.settings.promptSuggestionsEnabled === true);
        } else if (event.type === "settingsUpdated" || event.type === "settingsPatched") {
          session.projectConfig = undefined;
          rowsChanged(session);
          // The model pickers follow the favorites and hidden models of the settings.
          if (active === session) emit({ event: "settings-changed" });
          // The event carries no settings.  The read is shared with the next one for the projects.
          if (session.details.size) void readProjectConfig(session).catch(() => {});
        } else if (event.type === "discoveryUpdated") session.projectConfig = undefined;
        const providers = event.type === "snapshot" ? event.config.providers
          : event.type === "providerStatuses" ? event.payload.providers : undefined;
        if (providers === undefined) return;
        const versions = JSON.stringify(providers.map(({ instanceId, installed, version, versionAdvisory, updateState }) =>
          [instanceId, installed, version, versionAdvisory?.latestVersion, updateState?.status, updateState?.message]));
        if (programs !== undefined && programs !== versions && active === session) emit({ event: "providers-changed" });
        programs = versions;
        const next = providers.map(providerBanner).filter((banner) => banner !== null);
        if (isDeepStrictEqual(banners, next)) return;
        banners = next;
        if (active === session) emit({ event: "provider-banners", banners });
      })),
      Effect.andThen(Effect.fail(new HelperError("The provider status stream ended."))),
      Effect.catchCause((cause) => Effect.sync(() => {
        if (active === session && !session.lifetime.signal.aborted &&
            !Deferred.isDoneUnsafe(disconnected) && !Cause.hasInterruptsOnly(cause)) {
          emit({ event: "provider-status-error",
            message: "Provider status updates stopped. Reconnect to resume them." });
        }
      })),
      Effect.forkScoped,
    );
    // Runs that wait on a person need attention as threads do.  T3 sends zeros while workflows are off.
    if (!missingMethods(session.serverVersion ?? "").has(WS_METHODS.workflowsCounts)) {
      yield* client[WS_METHODS.workflowsCounts]({}).pipe(
        Stream.runForEach((counts) => Effect.sync(() => {
          if (active === session) emit({ event: "workflow-counts", needsYou: counts.needsYou, active: counts.active });
        })),
        // Only the count is lost with it; the page still reads the runs itself.
        Effect.catchCause(() => Effect.void),
        Effect.forkScoped,
      );
    }
    yield* client[rpc.subscribeShell](session.shellOlderSettled ? { omitOlderSettled: true } : {}).pipe(
      Stream.runForEach((item) => Effect.sync(() => applyShell(session, item))),
      Effect.mapError((error) => subscriptionError(error, "Could not subscribe to the T3 thread list.")),
      Effect.andThen(Effect.fail(new HelperError("The T3 thread list stream ended."))),
      Effect.raceFirst(Deferred.await(disconnected)),
    );
  }));
}

const toolDisplayCache = new WeakMap<OrchestrationV2TurnItem, "result" | "failure" | "normal">();

function threadProgress(projection: OrchestrationV2ThreadProjection) {
  const { thread, providerThreads, providerTurns, runs, attempts, plans, visibleTurnItems } = projection;
  const active = providerThreads.find(row => row.id === thread.activeProviderThreadId);
  const discarded = new Set(runs.filter(run => run.status === "rolled_back").map(run => run.id));
  const removed = new Set(attempts.filter(attempt => discarded.has(attempt.runId)).map(attempt => attempt.id));
  const turns = providerTurns.filter(turn => (!active || turn.providerThreadId === active.id) &&
    (turn.runAttemptId === null || !removed.has(turn.runAttemptId)));
  const usage = latestProviderTurnTokenUsage(turns, projection, active);
  const contextWindow = deriveLatestContextWindowSnapshot(visibleTurnItems, usage, active);
  const plan = plans.findLast(p => p.kind === "todo_list" && p.status !== "superseded" &&
    (p.runId === null || !discarded.has(p.runId)));
  const item = visibleTurnItems.findLast(({ item }) => item.type === "todo_list" &&
    (item.runId === null || !discarded.has(item.runId)) &&
    (plan ? item.planId === plan.id : !plans.some(p => p.id === item.planId && p.status === "superseded")))?.item;
  const tasks = plan?.kind === "todo_list" && !plan.detailInTurnItem && plan.steps.length ? plan.steps :
    item?.type === "todo_list" ? item.steps : undefined;
  return { contextWindow, tasks };
}

function projectedToolDisplay(projection: OrchestrationV2ThreadProjection) {
  const results: string[] = [];
  const failures: string[] = [];
  const sentMessages: Record<string, string> = {};
  const htmlRenders: Record<string, { title: string }> = {};
  for (const { sourceItemId, item } of projection.visibleTurnItems) {
    if (item.status !== "completed") continue;
    if (item.type === "dynamic_tool") {
      // Stock renders send_to_user text as the agent's own Markdown message.
      const sent = sentMessageFromToolItem(item);
      if (sent !== undefined) sentMessages[sourceItemId] = sent;
      // Stock shows an html_render result as its page (session-logic.ts html-render entries).
      const page = htmlRenderFromToolItem(item);
      if (page !== undefined) htmlRenders[sourceItemId] = { title: page.title };
    }
    if (item.type !== "command_execution" && item.type !== "dynamic_tool" && item.type !== "file_change" &&
        item.type !== "file_search" && item.type !== "web_search") continue;
    let display = toolDisplayCache.get(item);
    if (display === undefined) {
      const detail = item.type === "file_search" ? item.pattern
        : item.type === "web_search" ? item.patterns?.join(", ") : undefined;
      display = item.type === "dynamic_tool" &&
          (htmlRenderFromToolItem(item) !== undefined || sentMessageFromToolItem(item) !== undefined)
        ? "result"
        : workEntryHiddenByToolCallVisibility({ id: item.id, createdAt: DateTime.formatIso(item.startedAt ?? item.updatedAt),
            label: item.title ?? "", itemType: item.type, tone: "tool",
            toolLifecycleStatus: "completed", structuredPayload: item, ...(detail ? { detail } : {}) },
          "hideSuccessful") ? "normal" : "failure";
      toolDisplayCache.set(item, display);
    }
    if (display === "result") results.push(sourceItemId);
    if (display === "failure") failures.push(sourceItemId);
  }
  return { ...(failures.length ? { displayToolFailures: failures } : {}),
    ...(results.length ? { displayToolResults: results } : {}),
    ...(Object.keys(sentMessages).length ? { sentMessages } : {}),
    ...(Object.keys(htmlRenders).length ? { htmlRenders } : {}) };
}

function jsonObject(value: Schema.Json) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new HelperError("T3 did not encode a JSON object.");
  }
  return value;
}

// As T3's web client, leave out a prompt still in the queue and the message that carries the answer to a
// question of the same run: the question's own row shows it.
function shownTurnItems(rows: OrchestrationV2ThreadProjection["visibleTurnItems"]) {
  const answered = new Map<string, OrchestrationV2TurnItem["runId"]>(rows.flatMap(({ item }) => item.type === "user_input_request" && item.questionAnswer
    ? [[`async-answer:${item.questionAnswer.requestId}`, item.runId] as const] : []));
  return rows.filter(({ item }) => item.type !== "user_message" ||
    !((item.inputIntent === "queued_turn" && item.status === "pending") ||
      (answered.has(item.messageId) && answered.get(item.messageId) === item.runId)));
}

async function writeDetail(session: Session, detail: Detail): Promise<void> {
  const projection = detail.projection;
  if (active !== session || !session.connected || session.details.get(detail.id) !== detail || projection === undefined || closing) return;
  // Read the current projection at publication time so reconnect cannot publish behind the live tail.
  // T3 Shell reads the transcript from visibleTurnItems; turnItems would send its text again.
  const line = frame({ event: "thread", threadId: detail.id, environmentId: session.environmentId,
    projection: { ...jsonObject(encodeProjection({ ...projection, turnItems: [], visibleTurnItems: shownTurnItems(projection.visibleTurnItems) })), turnItems: undefined,
      ...projectedToolDisplay(projection), ...threadProgress(projection), ...threadNotices(projection),
      missingWorkspace: missingWorkspace(projection, threadWorkspace(session, detail.id)) }, history: detail.history });
  const { promise, resolve } = Promise.withResolvers<void>();
  stdout.write(line, () => resolve());
  offerSuggestion(session, detail);
  return promise;
}

// Resolves once the reader has taken DETAIL's current state.  A frame holds the whole projection,
// so everything that happens while one waits on the pipe goes out together in the next.
function publishDetail(session: Session, detail: Detail): Promise<void> {
  if (detail.publishing !== undefined) {
    return detail.republishing ??= detail.publishing.catch(() => {}).then(() => {
      detail.republishing = undefined;
      return publishDetail(session, detail);
    });
  }
  return detail.publishing = writeDetail(session, detail).finally(() => { detail.publishing = undefined; });
}

// T3's own rule: a suggestion counts while the run that produced it is the last one that ran.
function offerSuggestion(session: Session, detail: Detail): void {
  const run = detail.suggestion && detail.projection &&
    latestExecutedRun(detail.projection.runs.filter((candidate) => candidate.status !== "rolled_back"));
  const text = run && run.id === detail.suggestion?.runId && run.status === "completed" ? detail.suggestion.text : null;
  if (text === (detail.offered ?? null) || !session.connected || session.details.get(detail.id) !== detail) return;
  detail.offered = text;
  emit({ event: "prompt-suggestion", threadId: detail.id, text });
}

// The server setting turns it on and off, also while the thread is open.
function watchSuggestion(session: Session, detail: Detail): void {
  if (session.promptSuggestions !== true) {
    detail.suggestionWatch?.abort();
    detail.suggestionWatch = undefined;
    detail.suggestion = null;
    offerSuggestion(session, detail);
  } else if (detail.suggestionWatch === undefined && session.client !== undefined) {
    const watch = detail.suggestionWatch = new AbortController();
    void Effect.runPromise(session.client[rpc.subscribePromptSuggestion]({ threadId: detail.id }).pipe(
      Stream.runForEach((suggestion) => Effect.sync(() => {
        if (watch.signal.aborted) return;
        detail.suggestion = suggestion;
        offerSuggestion(session, detail);
      })),
      // A missing suggestion is no fault of the thread.
    ), { signal: AbortSignal.any([detail.lifetime.signal, watch.signal]) }).catch(() => {});
  }
}

const SETUP_LAST_REPORT_MS = 1_000;

// T3 reports a worktree's setup beside the thread and only while it lasts.  Watch it while a run
// prepares, and once on OPENING a thread with a worktree: a setup script may outlive even the turn.
function watchSetup(session: Session, detail: Detail, opening = false): void {
  const isPreparing = () => detail.projection?.runs.some(({ status }) => status === "preparing") === true;
  const preparing = isPreparing();
  // While a run prepares, a setup that ended can be the one before it, which T3 keeps for a while.
  const over = (report: SetupReport | null | undefined) => report !== undefined && report?.phase !== "running" && !isPreparing();
  // The thread can hear that its preparation ended before the last report arrives.
  const endSoon = (watch: Detail["setupWatch"]) => {
    if (!watch || watch.ending || !over(watch.report)) return;
    watch.ending = setTimeout(() => {
      watch.ending = undefined;
      if (detail.setupWatch === watch && over(watch.report)) endSetupWatch(detail);
    }, SETUP_LAST_REPORT_MS).unref();
  };
  endSoon(detail.setupWatch);
  if (detail.setupWatch !== undefined || session.client === undefined || detail.lifetime.signal.aborted) return;
  if (!preparing && !(opening && detail.projection?.thread.worktreePath)) return;
  const watch: NonNullable<Detail["setupWatch"]> = { stop: new AbortController(), report: undefined };
  detail.setupWatch = watch;
  void Effect.runPromise(session.client[WS_METHODS.subscribeWorktreeSetup]({ threadId: detail.id }).pipe(
    // A script can print faster than anyone reads: only the newest state counts.
    Stream.buffer({ capacity: 1, strategy: "sliding" }),
    Stream.runForEach((snapshot) => Effect.sync(() => {
      if (watch.stop.signal.aborted || active !== session) return;
      const report = snapshot && setupReport(snapshot);
      if (report || watch.report) emit({ event: "worktree-setup", threadId: detail.id, setup: report });
      watch.report = report;
      endSoon(watch);
    }).pipe(Effect.andThen(Effect.sleep(100)))),
    // The thread itself says how its preparation ended.
  ), { signal: AbortSignal.any([detail.lifetime.signal, watch.stop.signal]) }).catch(() => {}).finally(() => {
    if (detail.setupWatch === watch) detail.setupWatch = undefined;
  });
}

function endSetupWatch(detail: Detail): void {
  clearTimeout(detail.setupWatch?.ending);
  detail.setupWatch?.stop.abort();
  detail.setupWatch = undefined;
}

function setPromptSuggestions(session: Session, enabled: boolean): void {
  if (session.promptSuggestions === enabled) return;
  session.promptSuggestions = enabled;
  for (const detail of session.details.values()) watchSuggestion(session, detail);
}

function failDetail(session: Session, detail: Detail, error: unknown): void {
  if (detail.lifetime.signal.aborted || active !== session) return;
  const reason = message(error, "Could not synchronize the T3 thread projection.");
  if (session.details.get(detail.id) !== detail) detail.initial.reject(new HelperError(reason));
  else if (!detail.keep) disconnect(session, reason);
  else {
    // A kept thread fails alone; the connection and other open threads stay live.
    session.details.delete(detail.id);
    if (session.focus === detail.id) session.focus = undefined;
    detail.lifetime.abort();
    emit({ event: "thread-failed", threadId: detail.id, message: reason });
  }
}

function deleteDetail(session: Session, detail: Detail): Effect.Effect<void> {
  const reason = "The selected T3 thread was deleted.";
  detail.projection = undefined;
  savedThreads = savedThreads.filter((cursor) => !(cursor.origin === session.origin &&
    cursor.environmentId === session.environmentId && cursor.projection.thread.id === detail.id));
  if (session.details.get(detail.id) === detail) {
    session.details.delete(detail.id);
    if (session.focus === detail.id) session.focus = undefined;
    if (session.connected) emit({ event: "thread-deleted", threadId: detail.id });
  } else {
    if (session.openings.get(detail.id) === detail) session.openings.delete(detail.id);
    detail.initial.reject(new HelperError(reason));
  }
  detail.lifetime.abort();
  return Effect.void;
}

function applyDetail(session: Session, detail: Detail, item: OrchestrationV2ThreadStreamItem): Effect.Effect<void> {
  return Effect.suspend(() => {
    if (active !== session || (session.openings.get(detail.id) !== detail && session.details.get(detail.id) !== detail)) {
      return Effect.void;
    }
    switch (item.kind) {
      case "synchronized": {
        if (session.openings.get(detail.id) !== detail) return Effect.void;
        const projection = detail.projection;
        if (projection === undefined) {
          detail.initial.reject(new HelperError("T3 did not send a thread projection."));
          return Effect.void;
        }
        // An unkept open (the original single-thread client) replaces every open thread;
        // a kept open only replaces an earlier subscription to the same thread.
        for (const previous of [...session.details.values()]) {
          if (previous.id !== detail.id && (detail.keep || previous.keep)) continue;
          previous.initial.reject(new HelperError("The thread open was superseded."));
          previous.lifetime.abort();
          session.details.delete(previous.id);
        }
        session.details.set(detail.id, detail);
        session.openings.delete(detail.id);
        savedThreads = savedThreads.filter((cursor) => cursor.projection.thread.id !== detail.id);
        return Effect.promise(() => session.connected ? publishDetail(session, detail) : Promise.resolve())
          .pipe(Effect.andThen(Effect.sync(() => {
            detail.initial.resolve();
            watchSuggestion(session, detail);
            watchSetup(session, detail, true);
          })));
      }
      case "unknown-event":
        if (detail.projection !== undefined) detail.sequence = Math.max(detail.sequence, item.sequence);
        return Effect.void;
      case "snapshot":
        if (item.projection.thread.deletedAt !== null) return deleteDetail(session, detail);
        // The server may replace a resume cursor with a snapshot, even with a lower sequence.
        detail.sync = "snapshot";
        detail.sequence = item.snapshotSequence;
        const snapshot = applyThreadSnapshot(item);
        detail.projection = snapshot.projection;
        detail.history = snapshot.history ?? EMPTY_THREAD_HISTORY_META;
        detail.historyEpoch++;
        break;
      case "event": {
        if (item.sequence <= detail.sequence) return Effect.void;
        if (item.event.type === "thread.deleted") return deleteDetail(session, detail);
        if (detail.projection === undefined) return Effect.void;
        const partial = detail.history.hasMoreHistory || detail.history.historyCursor !== null;
        const next = applyOrchestrationV2ProjectionEvent(detail.projection, item.event, partial
          ? { partialTimeline: true, latestLocalTurnOrdinal: detail.history.latestLocalTurnOrdinal }
          : undefined);
        detail.sequence = item.sequence;
        if (next === null || next === detail.projection) return Effect.void;
        detail.projection = next;
        if (partial && item.event.type === "turn-item.updated" &&
          item.event.payload.ordinal > (detail.history.latestLocalTurnOrdinal ?? -1)) {
          detail.history = { ...detail.history, latestLocalTurnOrdinal: item.event.payload.ordinal };
        }
        break;
      }
    }
    // Do not wait for the reader here: later items must reach the projection meanwhile.
    if (session.connected && session.details.get(detail.id) === detail) {
      void publishDetail(session, detail).catch((error: unknown) => failDetail(session, detail, error));
      watchSetup(session, detail);
    }
    return Effect.void;
  });
}

async function subscribeThread(
  session: Session,
  id: ThreadId,
  cursor?: ThreadCursor,
  keep = false,
  focus = true,
): Promise<void> {
  const client = session.client;
  if (active !== session || client === undefined) throw new HelperError("Not connected to T3.");
  // An unkept open supersedes every pending open, as the single-thread client expects.
  for (const pending of [...session.openings.values()]) {
    if (pending.id !== id && keep) continue;
    pending.initial.reject(new HelperError("The thread open was superseded."));
    pending.lifetime.abort();
    session.openings.delete(pending.id);
  }
  const open = session.details.get(id);
  if (open !== undefined) {
    if (keep) open.keep = true;
    if (focus) session.focus = id;
    if (!keep) {
      for (const other of [...session.details.values()]) {
        if (other.id === id) continue;
        other.lifetime.abort();
        session.details.delete(other.id);
      }
    }
    await publishDetail(session, open);
    return;
  }

  const lifetime = new AbortController();
  const detail: Detail = {
    id,
    lifetime,
    rewind: new RewindLease(lifetime.signal),
    initial: Promise.withResolvers(),
    sync: cursor === undefined ? "snapshot" : "replay",
    projection: cursor?.projection,
    sequence: cursor?.sequence ?? -1,
    history: cursor?.history ?? EMPTY_THREAD_HISTORY_META,
    historyEpoch: 0,
    keep,
  };
  session.openings.set(id, detail);
  const stream = client[rpc.subscribeThread]({
    threadId: id,
    requestCompletionMarker: true,
    acceptBoundedSnapshot: true,
    acceptDeferredWork: true,
    acceptCompactTurnItems: true,
    acceptCompactIds: true,
    ...(cursor === undefined ? {} : { afterSequence: cursor.sequence }),
  }).pipe(
    Stream.runForEach((item) => applyDetail(session, detail, item)),
    Effect.mapError((error) => subscriptionError(error, "Could not open the T3 thread. It may have been removed.")),
    Effect.andThen(Effect.fail(new HelperError("The T3 thread stream ended."))),
  );
  void Effect.runPromiseExit(stream, { signal: detail.lifetime.signal }).then((exit) => {
    if (detail.lifetime.signal.aborted || active !== session || exit._tag === "Success") return;
    // A dropped socket interrupts its streams before it reports itself.  The connection failed,
    // not this thread: disconnect while the detail is still there to be replayed.
    if (Cause.hasInterruptsOnly(exit.cause)) return disconnect(session, "The T3 WebSocket disconnected.");
    failDetail(session, detail, Cause.squash(exit.cause));
  });
  const timeout = setTimeout(() => detail.initial.reject(new HelperError("Timed out loading the T3 thread.")), INITIAL_TIMEOUT_MS);
  try {
    await detail.initial.promise;
    if (focus) session.focus = id;
  } finally {
    clearTimeout(timeout);
    if (session.openings.get(id) === detail) {
      session.openings.delete(id);
      detail.lifetime.abort();
    }
  }
}

async function connect(origin: string, auth: SessionAuth) {
  if (active !== undefined) closeSession(active, "The connection attempt was superseded.");
  const session: Session = {
    origin,
    auth,
    connected: false,
    lifetime: new AbortController(),
    shellReady: Promise.withResolvers(),
    shellSequence: -1,
    rows: new Map(),
    checkouts: { changing: new Set(), starting: new Map() },
    sends: new Map(),
    compactions: new Map(),
    projects: new Map(),
    openings: new Map(),
    details: new Map(),
  };
  active = session;
  connection("connecting");
  const timeout = setTimeout(() => disconnect(session, "Timed out connecting to T3."), INITIAL_TIMEOUT_MS);
  void prepareSocket(session).then((url) =>
    Effect.runPromise(runSocket(session, url), { signal: session.lifetime.signal }),
  ).catch((error: unknown) =>
    disconnect(session, message(error, "Could not connect to the T3 WebSocket."), errorCode(error)));

  try {
    await session.shellReady.promise;
    // Each replayed thread below has its own deadline.
    clearTimeout(timeout);
    const environmentId = session.environmentId!;
    const peerPairingAddress = isLocalLoopbackHost(new URL(origin).hostname) ? null : origin;
    if (active !== session) throw new HelperError("The connection attempt was cancelled.");
    let resumeError: string | undefined;
    const cursors = savedThreads.filter((cursor) => cursor.origin === origin && cursor.environmentId === environmentId);
    savedThreads = cursors;
    const replay = async (cursor: ThreadCursor) => {
      try {
        await subscribeThread(session, cursor.projection.thread.id, cursor, cursor.keep, cursor.focus);
      } catch (error) {
        if (active !== session) return;
        resumeError ??= message(error, "Could not reopen the selected T3 thread.");
        if (cursor.keep) emit({ event: "thread-failed", threadId: cursor.projection.thread.id,
          message: message(error, "Could not reopen this T3 thread.") });
      }
    };
    // Kept threads replay together; an unkept one replaces pending opens, so it goes last.
    await Promise.all(cursors.filter((cursor) => cursor.keep).map(replay));
    for (const cursor of cursors.filter((cursor) => !cursor.keep)) await replay(cursor);
    if (active !== session) throw new HelperError("The connection attempt was cancelled.");
    savedThreads = [];
    const detail = session.focus === undefined ? undefined : session.details.get(session.focus);
    session.connected = true;
    scheduleProactiveRenewal(session);
    connection("connected", resumeError);
    for (const other of session.details.values()) {
      if (other !== detail) await publishDetail(session, other);
    }
    if (detail !== undefined) {
      await publishDetail(session, detail);
      if (active !== session) throw new HelperError("The connection attempt was cancelled.");
      return { environmentId, sync: detail.sync, peerPairingAddress, ...serverSupport(session), ...helperMeta() };
    }
    return { environmentId, peerPairingAddress, ...serverSupport(session), ...helperMeta() };
  } catch (error) {
    const reason = message(error, "Could not synchronize with T3.");
    const code = errorCode(error);
    disconnect(session, reason, code);
    throw new HelperError(reason, code);
  } finally {
    clearTimeout(timeout);
  }
}

/** The way to a server that only SSH reaches; it outlives a session, so that a reconnect can use it again. */
let tunnel: Forward & { readonly address: string } | undefined;
let reaching: AbortController | undefined;
/** Ports of that host that a preview needs, by "host:port" as the host names them. */
const previewForwards = new Map<string, Promise<Forward>>();
const localOrigin = (port: number) => `http://127.0.0.1:${port}`;
const sshError = (error: unknown) => error instanceof SshError ? new HelperError(error.message, error.code) : error;

function closePreviews(): void {
  for (const forward of previewForwards.values()) void forward.then((opened) => opened.close(), () => {});
  previewForwards.clear();
}

function closeTunnel(): void {
  tunnel?.close();
  tunnel = undefined;
  closePreviews();
}

async function answersAsT3(port: number): Promise<boolean> {
  try {
    const response = await fetch(`${localOrigin(port)}/.well-known/t3/environment`, { redirect: "error", signal: AbortSignal.timeout(10_000) });
    const descriptor: unknown = await response.json();
    return response.ok && typeof (descriptor as { environmentId?: unknown } | null)?.environmentId === "string";
  } catch {
    return false;
  }
}

/** Connect to the T3 server of the host that URL (ssh://HOST) names; whoever may log in there may pair with it. */
async function connectOverSsh(url: string, params: Params) {
  const host = sshHost(url);
  if (!host) throw new HelperError("Name the host as ssh does, such as ssh://build-box or ssh://me@build-box:2222.");
  const authDir = stringParam(params, "authDir").trim();
  if (!authDir) throw new HelperError("Enter an auth storage directory.");
  const address = sshAddress(host);
  reaching?.abort();
  const attempt = reaching = new AbortController();
  if (active) {
    const superseded = active;
    active = undefined;
    closeSession(superseded, "The connection attempt was superseded.");
  }
  let record = await readAuthRecord(authDir, address);
  if (attempt.signal.aborted) throw new HelperError("The connection attempt was superseded.");
  const pair = params.pair === true || record === null;
  if (!pair && record!.accessToken === null) {
    throw new HelperError("The paired T3 session expired or was revoked. Re-pair with M-x t3-shell-pair.", "re-pair");
  }
  if (tunnel?.address !== address) closeTunnel();
  const previous = tunnel;
  let code: string | undefined;
  if (pair || !previous?.open() || !await answersAsT3(previous.port)) {
    previous?.close();
    // What broke the tunnel broke these too, though their ssh may not have noticed yet.
    closePreviews();
    const reached = await reachServer(host, {
      pair,
      install: params.install === true,
      version: typeof __T3_CODE_TAG__ === "string" ? __T3_CODE_TAG__.replace(/^v/, "") : "",
      ...(previous ? { preferredPort: previous.port } : {}),
      signal: attempt.signal,
      progress: (text) => connection("connecting", text),
      answers: answersAsT3,
    }).catch((error) => { throw sshError(error); });
    if (attempt.signal.aborted) {
      reached.close();
      throw new HelperError("The connection attempt was superseded.");
    }
    tunnel = { ...reached, address };
    code = reached.code;
  }
  const origin = localOrigin(tunnel!.port);
  if (previous) savedThreads = savedThreads.map((cursor) => cursor.origin === localOrigin(previous.port) ? { ...cursor, origin } : cursor);
  if (code !== undefined) {
    record = await pairServer({ origin, address, credential: code, authDir, ...(typeof params.clientLabel === "string" ? { clientLabel: params.clientLabel.trim() } : {}) });
    savedThreads = [];
  }
  return { ...await connect(origin, { kind: "dpop", authDir, record: record!, privateKey: createPrivateKey(record!.privateKeyPem) }), webOrigin: origin };
}

/** Exchange CREDENTIAL at ORIGIN for a session of our own, and keep it under ADDRESS. */
async function pairServer(input: { origin: string; address: string; credential: string; authDir: string; clientLabel?: string }): Promise<PairedAuthRecord> {
  const { origin, address, credential, authDir, clientLabel } = input;
  const descriptor = await fetchDescriptor(origin, AbortSignal.timeout(15_000));
  if (descriptor.capabilities.accessTokenRenewal !== true) {
    throw new DpopAuthError(
      "This T3 server does not support renewable pairing (requires T3 Code v0.1.11+). Use :auth bearer instead.",
      "unsupported_server",
    );
  }
  const keyPair = generateDpopKeyPair();
  const issued = await exchangePairingCredential({
    origin,
    credential,
    privateKey: keyPair.privateKey,
    publicJwk: keyPair.publicJwk,
    ...(clientLabel ? { clientLabel } : {}),
    signal: AbortSignal.timeout(15_000),
  });
  const nowIso = new Date().toISOString();
  const record: PairedAuthRecord = {
    version: 1,
    origin: address,
    environmentId: descriptor.environmentId,
    thumbprint: keyPair.thumbprint,
    privateKeyPem: keyPair.privateKeyPem,
    publicJwk: keyPair.publicJwk,
    accessToken: issued.accessToken,
    expiresAtEpochMs: issued.expiresAtEpochMs,
    pairedAt: nowIso,
    lastRenewedAt: nowIso,
  };
  await writeAuthRecord(authDir, record);
  return record;
}

type ConnectedSession = Session & { client: Client };

function attached(): ConnectedSession {
  const session = active;
  if (session === undefined || !session.connected || session.client === undefined) {
    throw new HelperError("Not connected to T3.");
  }
  return session as ConnectedSession;
}

function queuedPromptChoice(runId: RunId, message: OrchestrationV2ThreadProjection["messages"][number] | undefined) {
  const text = message?.context?.guest?.text ?? message?.text ?? "";
  const preview = isAttachmentOnlyBootstrapPrompt(text) ? "" :
    replaceComposerContextReferences(text, (reference) => reference.label).replace(/\s+/g, " ").trim();
  return { runId, preview: preview.slice(0, 120) || message?.attachments[0]?.name || "Queued prompt" };
}

function selectedThread(session: Session, threadId?: unknown): Detail & { projection: OrchestrationV2ThreadProjection } {
  // Never guess: a call that names no thread could act on the wrong one.
  if (typeof threadId !== "string" || threadId.trim() === "") throw new HelperError("This request names no T3 thread.");
  const id = ThreadId.make(threadId.trim());
  if (session.openings.has(id)) throw new HelperError("Wait for the T3 thread to finish opening.");
  const detail = session.details.get(id);
  if (detail?.projection === undefined) throw new HelperError("This T3 thread is not open.");
  return detail as Detail & { projection: OrchestrationV2ThreadProjection };
}

/** Wait for a thread that is still opening, as just after a reconnect; fail if it does not open. */
async function threadOpened(session: Session, threadId: unknown): Promise<void> {
  const opening = typeof threadId === "string" ? session.openings.get(ThreadId.make(threadId.trim())) : undefined;
  if (opening === undefined) return;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<void>((resolve) => { timer = setTimeout(resolve, OPENING_WAIT_MS); });
  try {
    await Promise.race([opening.initial.promise, late]);
  } finally {
    clearTimeout(timer);
  }
}

const threadSettings = ["modelSelection", "runtimeMode", "interactionMode"] as const;

/** The command that sets one composer setting of a thread; refuses a value T3 does not know. */
function threadSettingCommand(threadId: ThreadId, setting: typeof threadSettings[number], value: unknown): OrchestrationV2Command {
  const target = { commandId: CommandId.make(randomUUID()), threadId };
  if (setting === "interactionMode") {
    if (value !== "default" && value !== "plan") throw new HelperError("Unknown T3 interaction mode.");
    return { type: "thread.interaction-mode.set", ...target, interactionMode: value };
  }
  if (setting === "runtimeMode") {
    if (value !== "approval-required" && value !== "auto-accept-edits" && value !== "auto" && value !== "full-access") {
      throw new HelperError("Unknown T3 runtime mode.");
    }
    return { type: "thread.runtime-mode.set", ...target, runtimeMode: value };
  }
  let modelSelection;
  try {
    modelSelection = decodeModelSelection(value);
  } catch {
    throw new HelperError("T3 needs a valid model selection.");
  }
  return { type: "thread.model-selection.set", ...target, modelSelection };
}

const GUEST_MESSAGE_ANSWERED = "This guest's message was answered already, or the guest link ended.";

async function dispatch(session: ConnectedSession, command: OrchestrationV2Command, rewindOwner?: symbol) {
  const targets = "threadId" in command ? [command.threadId] :
    "sourceThreadId" in command && "targetThreadId" in command ? [command.sourceThreadId, command.targetThreadId] : [];
  for (const id of targets) {
    const lease = id && session.details.get(id)?.rewind;
    if (lease && !lease.allows(command.type, rewindOwner)) throw new HelperError("Wait for T3 to finish rewinding this thread.");
  }
  if (missingMethods(session.serverVersion ?? "").has(`command:${command.type}`)) {
    throw new HelperError(missingMessage(`command:${command.type}`, session.serverVersion ?? ""), "unsupported");
  }
  const ambiguous = "No acknowledgement from T3. Check the thread before trying again; the command may have committed.";
  try {
    return await Effect.runPromise(session.client[rpc.dispatchCommand](command).pipe(
      Effect.mapError((error) => {
        switch (tag(error)) {
          case "EnvironmentAuthorizationError":
            return new HelperError("The T3 session lacks permission to operate this thread.");
          case "OrchestrationV2DispatchCommandError":
            return new HelperError(command.type === "runtime-request.respond"
              ? "T3 rejected the approval response. The request may no longer be pending."
              : command.type === "thread.guest-message.dismiss" ||
                  (command.type === "message.dispatch" && command.guestMessageId !== undefined)
                ? "T3 did not accept this answer. The guest's message may have been answered already, or the guest link ended."
              : command.type === "message.dispatch"
                ? "T3 rejected this message. Check the thread state."
                : command.type === "thread.stop" || command.type === "run.interrupt"
                  ? "T3 rejected Stop. Check the thread state."
                  : "T3 rejected the thread change. Refresh and check the thread state.");
          default:
            return new HelperError(ambiguous);
        }
      }),
    ), { signal: AbortSignal.any([session.lifetime.signal, AbortSignal.timeout(INITIAL_TIMEOUT_MS)]) });
  } catch (error) {
    throw new HelperError(message(error, ambiguous));
  }
}

async function stopThread(session: ConnectedSession, id: ThreadId, projection?: OrchestrationV2ThreadProjection) {
  if (session.threadStop === true) {
    return dispatch(session, { type: "thread.stop", commandId: CommandId.make(randomUUID()), threadId: id });
  }
  const { runs } = projection ?? await runRpc(session, session.client[rpc.getThreadProjection]({ threadId: id }),
    "T3 could not read the thread to stop.");
  const run = runs.findLast(({ status }) =>
    status === "preparing" || status === "starting" || status === "running" || status === "waiting");
  if (run === undefined) throw new HelperError("No foreground T3 run to stop.");
  return dispatch(session, { type: "run.interrupt", commandId: CommandId.make(randomUUID()), threadId: id, runId: run.id,
    holdQueue: true });
}

function stringParam(params: Params, key: string): string {
  const value = params[key];
  if (typeof value !== "string" || value.trim() === "") throw new HelperError(`Missing or empty ${key}.`);
  return value;
}

function numberParam(params: Params, key: string): number {
  const value = params[key];
  if (typeof value !== "number" || !Number.isFinite(value) || value <= 0) throw new HelperError(`Missing or invalid ${key}.`);
  return value;
}

function optionalProjectId(params: Params): ProjectId | undefined {
  return params.projectId == null ? undefined : ProjectId.make(stringParam(params, "projectId"));
}

function requireProject(session: Session, id: ProjectId): OrchestrationProjectShell {
  const project = session.projects.get(id);
  if (!project) throw new HelperError("This T3 project is no longer available.");
  return project;
}

/** Resolves a server-minted URL; undefined unless it stays on the connected origin under `prefix`. */
function sessionUrl(session: Session, relativeUrl: string, prefix = "/"): URL | undefined {
  let url: URL;
  try {
    url = new URL(relativeUrl, session.origin);
  } catch {
    return undefined;
  }
  return url.origin === session.origin && url.pathname.startsWith(prefix) ? url : undefined;
}

/** A browser tab as Emacs lists it. */
function browserTab(tab: PreviewSessionSnapshot) {
  const nav = tab.navStatus;
  const openerTabId = (tab as typeof tab & { openerTabId?: string }).openerTabId;
  return {
    tabId: tab.tabId,
    status: nav._tag,
    ...(nav._tag === "Idle" ? {} : { url: nav.url, title: nav.title }),
    ...(nav._tag === "LoadFailed" ? { error: nav.description } : {}),
    ...(openerTabId === undefined ? {} : { openerTabId }),
  };
}

async function browserTabs(session: ConnectedSession, threadId: ThreadId) {
  const { sessions } = await runRpc(session, session.client[WS_METHODS.previewList]({ threadId }),
    "Could not list this thread's browser tabs.");
  return sessions.filter((tab) => tab.threadId === threadId).map(browserTab);
}

/** Streams a tab's pictures into DIRECTORY and tells Emacs what becomes of the tab. */
function watchBrowser(session: ConnectedSession, params: Params) {
  if (session.serverBrowser !== true) throw new HelperError("This T3 server cannot show its browser tabs elsewhere.");
  const subscriptionId = stringParam(params, "subscriptionId");
  const threadId = ThreadId.make(stringParam(params, "threadId"));
  const tabId = stringParam(params, "tabId");
  removeBrowserWatch(subscriptionId);
  const lifetime = new AbortController();
  const signal = AbortSignal.any([session.lifetime.signal, lifetime.signal]);
  const tell = (event: object) => emit({ event: "browser-watch", subscriptionId, ...event });
  let gone = false;
  const closed = (event: object) => {
    if (gone || signal.aborted) return;
    gone = true;
    lifetime.abort();
    watch.end();
    tell(event);
  };
  const watch = watchBrowserTab({
    threadId,
    tabId,
    directory: stringParam(params, "directory"),
    frameRate: Math.min(60, Math.max(0.1, numberParam(params, "frameRate"))),
    maxWidth: numberParam(params, "maxWidth"),
    maxHeight: numberParam(params, "maxHeight"),
    paused: params.paused === true,
    ready: () => !stdout.writableNeedDrain,
    describe: (error) => message(error, "Could not open the browser stream."),
    emit: tell,
    async access() {
      const httpBase = new URL("/api/preview-stream", session.origin).toString();
      const { ticket } = await fetchTicket(session, "media");
      return { httpBase, wsBase: httpBase.replace(/^http/, "ws"), query: { wsTicket: Redacted.value(ticket) }, credentials: false };
    },
    onGone() {
      // T3 lists a tab that only a desktop app draws, and has no picture of it.
      void browserTabs(session, threadId).then((tabs) => tabs.some((tab) => tab.tabId === tabId), () => false)
        .then((listed) => closed(listed
          ? { type: "failed", message: "Only the T3 desktop app that opened this tab can show it." }
          : { type: "closed" }));
    },
  });
  browserWatches.set(subscriptionId, { watch, lifetime });
  const popups = new Set<string>();
  let current = false;
  const page = (tab: object) => {
    current = true;
    tell({ type: "tab", tab });
  };
  void Effect.runPromise(session.client[WS_METHODS.subscribePreviewEvents]({}).pipe(Stream.runForEach((change) => Effect.sync(() => {
    if (change.threadId !== threadId) return;
    if ("snapshot" in change) {
      const tab = browserTab(change.snapshot);
      if (tab.tabId === tabId) page(tab);
      else if (tab.openerTabId === tabId && !popups.has(tab.tabId)) {
        popups.add(tab.tabId);
        tell({ type: "popup", tab });
      }
    } else if (change.tabId !== tabId) return;
    else if (change.type === "closed") closed({ type: "closed" });
    else if (change.type === "failed") {
      page({ tabId, status: "LoadFailed", url: change.url, title: change.title, error: change.description });
    }
  }))), { signal }).catch(() => {
    // The pictures go on without it; the page's title and address then stay as they were.
  });
  // The page may have loaded after Emacs was told of the tab and before the subscription began.
  void browserTabs(session, threadId).then((tabs) => {
    const tab = tabs.find((tab) => tab.tabId === tabId);
    if (tab !== undefined && !current && !signal.aborted) page(tab);
  }, () => {});
  return null;
}

function rpcSignal(session: Session, timeout = INITIAL_TIMEOUT_MS): AbortSignal {
  return AbortSignal.any([session.lifetime.signal, AbortSignal.timeout(timeout)]);
}

/** One request deadline, cancelled with its session; keep raw errors unless a handler supplies a public message. */
/** The T3 call [name, input, failure] behind a thread request that only some T3 versions have. */
function threadExtraCall(method: string, params: Params): [string, Record<string, unknown>, string] {
  switch (method) {
    case "force-stop":
      return ["orchestration.forceStopThread", { runId: RunId.make(stringParam(params, "runId")) },
        "T3 could not confirm the force stop. Check the thread before trying again."];
    case "mcp-sign-in":
    case "mcp-sign-in-complete": {
      const server = stringParam(params, "server");
      // A fork shows its source's notices; the agent session belongs to the item's own thread.
      const target = { providerThreadId: stringParam(params, "providerThreadId"), server,
        ...(params.itemThreadId == null ? {} : { threadId: ThreadId.make(stringParam(params, "itemThreadId")) }) };
      return method === "mcp-sign-in"
        ? ["provider.mcpSignIn.start", target, `T3 could not start the sign-in to ${server}.`]
        : ["provider.mcpSignIn.complete", { ...target, callbackUrl: stringParam(params, "callbackUrl").trim() },
          `T3 could not finish the sign-in to ${server}.`];
    }
    case "answer-feedback-request": {
      if (params.answer !== "send" && params.answer !== "decline") throw new HelperError("Unknown T3 feedback answer.");
      return ["agentFeedback.answerRequest", { turnItemId: TurnItemId.make(stringParam(params, "itemId")),
        answer: params.answer, includeConversation: params.includeConversation === true },
      "T3 could not confirm your answer. Check the card before trying again."];
    }
    case "handoff-options":
      return ["threadHandoff.options", {}, "T3 could not list the machines this thread can move to."];
    case "start-handoff":
      return ["threadHandoff.start", { ...(params.itemId == null ? {} : { turnItemId: TurnItemId.make(stringParam(params, "itemId")) }),
        environmentId: EnvironmentId.make(stringParam(params, "environmentId")),
        ...(params.projectId == null ? {} : { projectId: ProjectId.make(stringParam(params, "projectId")) }) },
      "T3 could not confirm the move. Check the thread before trying again."];
    case "adopt-handoff":
      return ["threadHandoff.adopt", {}, "T3 could not make this a normal thread."];
    default:
      return ["threadHandoff.cancel", { ...(params.itemId == null ? {} : { turnItemId: TurnItemId.make(stringParam(params, "itemId")) }),
        ...(params.handoffId == null ? {} : { handoffId: stringParam(params, "handoffId") }) },
        "T3 could not confirm your answer. Check the thread before trying again."];
  }
}

/** MCP servers that did not start in PROVIDER's agents, without those the user turned off. */
function mcpFailures(provider: unknown, settings: ServerSettings) {
  // T3 v0.1.11 has neither field.
  const { mcpStartupFailures = [] } = provider as { mcpStartupFailures?: ReadonlyArray<{ name: string; definedBy: string;
    projectId: string | null; signIn?: { threadId: string; providerThreadId: string } }> };
  const { disabledAgentMcpServers = [] } = settings as { disabledAgentMcpServers?: ReadonlyArray<string> };
  return mcpStartupFailures
    .filter(({ name, definedBy }) => definedBy !== "agent" || !disabledAgentMcpServers.includes(name))
    .map(({ name, projectId, signIn }) => ({ name, projectId, ...(signIn && { signIn }) }));
}

function runRpc<A, E>(session: Session, request: Effect.Effect<A, E>, failure?: string): Promise<A> {
  const result = Effect.runPromise(request, { signal: rpcSignal(session) });
  return failure === undefined ? result : result.catch(() => { throw new HelperError(failure); });
}

async function readServerConfig(session: ConnectedSession) {
  const config = await runRpc(session, session.client[WS_METHODS.serverGetConfig]({}),
    "Could not read the T3 environment configuration.");
  session.groupsEnabled = session.threadGroups && "threadGroupsEnabled" in config.settings &&
    config.settings.threadGroupsEnabled === true;
  setPromptSuggestions(session, config.settings.promptSuggestionsEnabled === true);
  // The pinned project/model settings functions accept full ServerSettings.
  return { ...config, settings: { ...config.settings, usageLimitSources: {} } };
}

function readProjectConfig(session: Session) {
  return session.projectConfig ??= readServerConfig(session as ConnectedSession).catch((error: unknown) => {
    session.projectConfig = undefined;
    throw error;
  });
}

function scratchProject(project: OrchestrationProjectShell, root: string | undefined): boolean {
  return root !== undefined && normalizeProjectPathForComparison(project.workspaceRoot) ===
    normalizeProjectPathForComparison(root);
}

function groupingPreferences(params: Params) {
  return params.grouping === undefined ? DEFAULT_CLIENT_SETTINGS : decodeProjectGrouping(params.grouping);
}

function projectGroupKey(project: OrchestrationProjectShell, environmentId: EnvironmentId, isScratch: boolean,
  grouping: ReturnType<typeof groupingPreferences>) {
  const { id, workspaceRoot, repositoryIdentity } = project;
  return deriveLogicalProjectKeyFromSettings({ id, workspaceRoot, repositoryIdentity, environmentId,
    ...(isScratch ? { isScratch: true as const } : {}) }, grouping,
    { groupScratchProjects: true });
}

async function readCheckoutRefs(session: ConnectedSession, cwd: string | undefined) {
  if (cwd === undefined) return { refs: [], isRepo: false };
  const signal = rpcSignal(session, 8_000);
  const refs = [];
  let cursor: number | undefined;
  do {
    const page = await Effect.runPromise(session.client[WS_METHODS.vcsListRefs]({ cwd, ...(cursor === undefined ? {} : { cursor }) }), { signal });
    if (!page.isRepo) return { refs: [], isRepo: false };
    refs.push(...page.refs);
    if (page.nextCursor === null) break;
    if (cursor !== undefined && page.nextCursor <= cursor) throw new HelperError("T3 returned an invalid branch page.");
    cursor = page.nextCursor;
  } while (true);
  return { refs, isRepo: true };
}

// From stock's providerClients registry (client-runtime/src/providerClients.ts), which the
// helper cannot bundle whole: it pulls in every provider's browser client.
const STOCK_MODEL_FAMILIES: Record<string, string[]> = { codex: ["GPT-", "GPT "], claudeAgent: ["Claude "], antigravity: ["Gemini "] };
const STOCK_PROVIDER_LABELS: Record<string, string> = { codex: "Codex", claudeAgent: "Claude", antigravity: "Antigravity" };

async function launchOptions(
  session: ConnectedSession, id: ProjectId | undefined,
  modelHint?: Parameters<typeof resolvePromptLinkModelSelection>[1],
) {
  const config = await readServerConfig(session);
  const project = id === undefined ? null : requireProject(session, id);
  if (project?.archivedAt != null) throw new HelperError("Unarchive this project before starting a thread.");
  const cwd = project && !scratchProject(project, config.scratchWorkspaceRoot) ? project.workspaceRoot : undefined;
  const inherited = resolveProjectSettings(config.settings, id ?? null, project).settings;
  const readProjectFile = cwd === undefined || inherited.defaultThreadEnvMode != null
    ? Promise.resolve(null)
    : Effect.runPromise(session.client[WS_METHODS.projectsReadFile]({ cwd, relativePath: T3_PROJECT_FILE_NAME, allowMissing: true }),
        { signal: rpcSignal(session, 6_000) }).then((file) => file.exists === false || file.truncated ? null : parseT3ProjectFile(file.contents), () => null);
  const [projectFile, refs] = await Promise.all([readProjectFile, readCheckoutRefs(session, cwd)]);
  const projectSettings = resolveProjectSettings(config.settings, id ?? null, project, projectFile);
  const { settings } = projectSettings;
  const catalog = config.providers.filter((provider) => provider.enabled &&
    resolveProjectProviderInstanceEnabled(config.settings, id ?? null, provider.instanceId));
  const places = modelPlaces(config.settings, catalog as readonly ServerProvider[]);
  const label = (provider: typeof catalog[number], model: typeof provider.models[number]) =>
    `${provider.displayName ?? provider.instanceId} / ${model.name}`;
  // Two providers can go by one name; their models are chosen by label, so it must tell them apart.
  const labels = catalog.flatMap((provider) => provider.models.map((model) => label(provider, model)));
  const unique = (text: string) => labels.indexOf(text) === labels.lastIndexOf(text);
  const models = catalog.flatMap((provider) => provider.models.map((model) => ({
    instanceId: provider.instanceId,
    model: model.slug,
    label: unique(label(provider, model)) ? label(provider, model) : `${label(provider, model)} (${provider.instanceId}, ${model.slug})`,
    // Stock's composer trigger names: the provider, and the model's short name within its family.
    providerName: provider.displayName ?? STOCK_PROVIDER_LABELS[provider.driver] ?? provider.instanceId,
    name: model.name,
    shortName: model.shortName ?? modelShortName(model.name, STOCK_MODEL_FAMILIES[provider.driver] ?? []),
    capabilities: model.capabilities,
    // Stock's composer fallback (resolveAppModelSelectionForInstance) needs these.
    isDefault: model.isDefault === true,
    aliases: model.aliases ?? [],
    driver: provider.driver,
    supportedRuntimeModes: provider.supportedRuntimeModes?.filter(Schema.is(RuntimeMode)),
    showInteractionModeToggle: provider.showInteractionModeToggle,
    ...places.get(model),
  })));
  const current = session.focus === undefined ? undefined : session.details.get(session.focus)?.projection?.thread;
  const carried = current?.modelSelection;
  const usableCarry = carried && catalog.some((provider) => provider.instanceId === carried.instanceId) ? carried : null;
  const fallbackProvider = catalog.find((provider) => provider.status === "ready" && provider.models.length > 0) ??
    catalog.find((provider) => provider.models.length > 0);
  const fallbackModel = fallbackProvider?.models.find((model) => model.isDefault) ?? fallbackProvider?.models[0];
  const linkedModel = modelHint === undefined ? null : resolvePromptLinkModelSelection(catalog, modelHint);
  const selection = linkedModel?.selection ?? resolveNewThreadModelSelection({
    defaultSelection: settings.defaultModelSelection ?? usableCarry ??
      (fallbackModel && fallbackProvider ? { instanceId: fallbackProvider.instanceId, model: fallbackModel.slug } : null),
    fallbackSelection: config.settings.fallbackModelSelection,
    // The pinned usage-limit resolver reads provider availability and usage, never the option descriptors.
    providers: config.providers as readonly ServerProvider[], settings: config.settings, projectId: id ?? null, now: Date.now(),
  }).selection;
  return {
    ...refs, models,
    // The Usage dashboard reads provider limits, not external limit sources.
    usageLimitInstances: catalog.filter(({ driver }) =>
      hasProviderUsageLimits(driver, config.providers as readonly ServerProvider[], [])).map(({ instanceId }) => instanceId),
    ...(modelHint === undefined || linkedModel?.exact ? {} : { promptLinkNotice: linkedModel === null
      ? "The linked provider is unavailable; using the configured model."
      : "The linked model is unavailable; using the provider’s default model." }),
    defaults: {
      modelSelection: selection,
      runtimeMode: settings.defaultRuntimeMode,
      // The stock composer always starts new threads in the default interaction mode.
      interactionMode: "default",
      workspaceMode: refs.isRepo ? resolveNewThreadEnvMode({
        projectSettings,
        workspaceRoot: cwd ?? null,
        newProjectsRoot: config.newProjectsRoot,
        projectHasThreads: Array.from(session.rows.values()).some(({ row }) => row.projectId === id) ||
          (session.olderSettled?.counts.some(({ projectId, count }) => projectId === id && count > 0) ?? false),
      }) : "local",
      startFromOrigin: settings.newWorktreesStartFromOrigin,
    },
  };
}

const decodeUpload = Schema.decodeUnknownSync(AttachmentCreateUploadUrlInput);
const decodeImageAttachment = Schema.decodeUnknownSync(ChatImageAttachment);
const decodeFileAttachment = Schema.decodeUnknownSync(ChatFileAttachment);

// Each upload gets the usual deadline plus time for its bytes at a slow 64 KiB/s.
const UPLOAD_MIN_BYTES_PER_SECOND = 64 * 1024;

/** Do what comes before the command that takes UPLOADS; a failure deletes them. */
async function claiming(session: ConnectedSession, uploads: readonly { readonly id: string }[], before: () => void | Promise<void>) {
  try { await before(); }
  catch (error) {
    await releaseUploads(session, uploads.map(({ id }) => id));
    throw error;
  }
}

/** Delete uploads that no launch or send took. */
async function releaseUploads(session: ConnectedSession, ids: readonly string[]) {
  // A fresh deadline: the upload's own may be what expired.
  const signal = rpcSignal(session);
  await Promise.allSettled(ids.map((attachmentId) => Effect.runPromise(
    session.client[WS_METHODS.attachmentsDelete]({ attachmentId }), { signal })));
}

async function uploadDraftFiles(session: ConnectedSession, files: readonly unknown[]) {
  if (files.length > PROVIDER_SEND_TURN_MAX_ATTACHMENTS) throw new HelperError("Too many T3 attachments.");
  const ids: string[] = [];
  const attachments = [];
  try {
    for (const file of files) {
      if (!file || typeof file !== "object" || !("path" in file) || typeof file.path !== "string" ||
          !isAbsolute(file.path) || !("mimeType" in file) || typeof file.mimeType !== "string") {
        throw new HelperError("T3 needs a local file and its MIME type to upload an attachment.");
      }
      const mimeType = file.mimeType;
      const body = await openAsBlob(file.path, { type: mimeType });
      const type = PROVIDER_SEND_TURN_SUPPORTED_IMAGE_MIME_TYPES.some((mime) => mime === mimeType) ? "image" : "file";
      const metadata = decodeUpload({ type, name: basename(file.path), mimeType, sizeBytes: body.size });
      const { attachmentId, relativeUrl } = await Effect.runPromise(
        session.client[WS_METHODS.attachmentsCreateUploadUrl](metadata), { signal: rpcSignal(session) });
      ids.push(attachmentId);
      const url = sessionUrl(session, relativeUrl);
      if (!url) throw new HelperError("T3 returned an invalid attachment upload URL.");
      const response = await fetch(url, {
        method: "POST", redirect: "error", headers: { "Content-Type": mimeType }, body,
        signal: rpcSignal(session, INITIAL_TIMEOUT_MS + Math.ceil(body.size / UPLOAD_MIN_BYTES_PER_SECOND * 1000)),
      });
      await response.body?.cancel();
      if (!response.ok) throw new HelperError(`T3 attachment upload failed (HTTP ${response.status}).`);
      const decodeAttachment = type === "image" ? decodeImageAttachment : decodeFileAttachment;
      attachments.push(decodeAttachment({ ...metadata, id: attachmentId }));
    }
    return attachments;
  } catch (error) {
    await releaseUploads(session, ids);
    throw error instanceof HelperError ? error : new HelperError("T3 could not upload the selected attachment. Check its type, size and server permissions.");
  }
}

async function readableThreadEnvironments(session: ConnectedSession, ids: Iterable<EnvironmentId>) {
  const allowed = new Set<EnvironmentId>([session.environmentId!]);
  if (![...ids].some((id) => !allowed.has(id))) return allowed;
  const config = await readServerConfig(session);
  if (config.environment.capabilities.peerLinks === true && config.managedPolicy?.limits?.linkedEnvironments !== false) {
    const listed = await runRpc(session, session.client[WS_METHODS.peerLinksList]({}))
      .catch(() => null);
    for (const peer of listed?.links ?? []) if (peer.status !== "expired") allowed.add(peer.environmentId);
  }
  return allowed;
}

const decodeMachines = Schema.decodeUnknownSync(Schema.Array(Schema.Struct({ environmentId: EnvironmentId, label: Schema.String })));

const composerItemAccess = (session: ConnectedSession): ComposerItemAccess => ({
  client: session.client, environmentId: session.environmentId!, config: () => readServerConfig(session),
  run: (request) => runRpc(session, request, "T3 could not read what this prompt can name."),
});

const composerQuery = ({ query }: Params) => typeof query === "string" ? query.trim().slice(0, 256) : "";

const composerShells = (session: ConnectedSession) =>
  [...session.rows.values()].map(({ row }) => presentThreadShell(session.environmentId!, row));

const decodeThreadContext = Schema.decodeUnknownSync(ThreadContextRecord);
const decodeResponseContext = Schema.decodeUnknownSync(ResponseContextRecord);
// Draft records Emacs keeps beside the text: the chips for threads, machines and pull requests,
// and the response a reply answers.
const DraftContextRecord = Schema.Union([ThreadContextRecord, ResponseContextRecord, EnvironmentContextRecord, ReviewCommentContextRecord]);
type DraftContextRecord = typeof DraftContextRecord.Type;
const decodeDraftContext = Schema.decodeUnknownSync(DraftContextRecord);
const isDraftContext = Schema.is(DraftContextRecord);

async function pastedThreadContext(session: ConnectedSession, params: Params) {
  const text = stringParam(params, "text");
  const fragment = decodeComposerContextClipboardHtml(typeof params.html === "string" ? params.html : null);
  const copied = new Map((fragment?.records ?? []).filter((record) => record.kind === "thread" && "threadId" in record)
    .map((record) => [record.contextId, decodeThreadContext(record)]));
  const localTitle = ({ environmentId, threadId }: { environmentId: EnvironmentId; threadId: ThreadId }) =>
    environmentId === session.environmentId ? session.rows.get(threadId)?.row.title : undefined;
  const links = threadLinkContextReferences(text, [...copied.values()], localTitle);
  const allowed = await readableThreadEnvironments(session, [
    ...links.records.map((record) => record.environmentId), ...[...copied.values()].map((record) => record.environmentId),
  ]);
  const records = new Map<string, typeof ThreadContextRecord.Type>();
  const normalize = (record: typeof ThreadContextRecord.Type) => {
    const local = threadContextRecord(record, localTitle(record) ?? record.title);
    const canonical = record.environmentId === session.environmentId ? local : {
      ...local, contextId: toKindScopedComposerContextId("thread", JSON.stringify([record.environmentId, record.threadId])),
    };
    records.set(canonical.contextId, canonical);
    return canonical;
  };
  const pasted = replaceComposerContextReferences(text, (occurrence) => {
    const record = copied.get(occurrence.contextId);
    return occurrence.kind === "thread" && record
      ? allowed.has(record.environmentId) ? formatComposerContextReference(normalize(record))
        : threadChipCopyTarget(record, record.title).value
      : occurrence.source;
  });
  const rewritten = threadLinkContextReferences(pasted, [...copied.values()], localTitle,
    (record) => allowed.has(record.environmentId) ? normalize(record).contextId : undefined);
  return { text: rewritten.text, records: [...records.values()] };
}

async function submittedThreadContext(session: ConnectedSession, text: string, raw: unknown) {
  if (!Array.isArray(raw) || !raw.length) return [];
  const used = new Set(collectComposerContextReferences(text).map(({ kind, contextId }) => `${kind}:${contextId}`));
  const records = new Map<string, DraftContextRecord>();
  for (const value of raw) {
    const record = decodeDraftContext(value);
    if (used.has(`${record.kind}:${record.contextId}`)) records.set(record.contextId, record);
  }
  const environments = [...records.values()].flatMap((record) => record.kind === "thread" ? [record.environmentId]
    : record.kind === "response" ? [record.citation.environmentId] : []);
  const allowed = await readableThreadEnvironments(session, environments);
  if (environments.some((environmentId) => !allowed.has(environmentId))) {
    throw new HelperError("Remove references to T3 environments this draft can no longer read.");
  }
  return [...records.values()];
}

// Ported from stock apps/web lib/assistantTextSelection.ts captureAssistantMessageOpening.
const RESPONSE_OPENING_LENGTH = 300;
// Ported from stock apps/web lib/composerContextRecords.ts responseContextLabel.
const RESPONSE_LABEL_MAX_CHARS = 64;

// Ported from stock apps/web state/entities.ts readResponseSubagents: the subagents whose results
// reached the inputs just before this response (notices naming a child or task, delegated completions).
function responseSubagents(session: Session, projection: OrchestrationV2ThreadProjection, itemId: string) {
  const items = projection.visibleTurnItems as ReadonlyArray<{ sourceItemId: string; item: any }>;
  const isInput = (index: number) =>
    items[index]?.item.type === "user_message" || items[index]?.item.type === "notification";
  let index = items.findIndex((projected) => projected.sourceItemId === itemId) - 1;
  while (index >= 0 && !isInput(index)) index -= 1;
  type Child = { threadId: string; title: string | null; environmentId?: string };
  const byTask = new Map<string, Child>();
  const local = new Map<string, Child>();
  const remember = (taskId: string, childThreadId: string | null | undefined, remote: any, title: string | null) => {
    if (childThreadId) {
      const child = { threadId: childThreadId, title };
      byTask.set(taskId, child);
      local.set(childThreadId, child);
    } else if (remote) {
      byTask.set(taskId, { threadId: remote.threadId, environmentId: remote.environmentId, title: title ?? remote.title });
    }
  };
  for (const { item } of items) if (item.type === "subagent") remember(item.subagentId, item.childThreadId, item.remoteChild, null);
  for (const subagent of ((projection as any).subagents ?? [])) {
    remember(subagent.id, subagent.childThreadId, subagent.remoteChild, subagent.title);
  }
  const found = new Map<string, Child>();
  const add = (child: Child | undefined) => { if (child) found.set(`${child.environmentId ?? ""}:${child.threadId}`, child); };
  for (; index >= 0 && isInput(index); index -= 1) {
    const item = items[index]!.item;
    if (item.type === "notification") {
      if (item.source && "childThreadId" in item.source && item.source.childThreadId !== undefined) {
        add(local.get(item.source.childThreadId) ?? { threadId: item.source.childThreadId, title: null });
      }
      for (const taskId of item.source && "taskIds" in item.source ? item.source.taskIds : []) add(byTask.get(taskId));
    } else {
      const message = projection.messages.find(({ id }) => id === item.messageId) as any;
      for (const taskId of message?.delegatedCompletion?.taskIds ?? []) add(byTask.get(taskId));
      if (item.senderThreadId !== undefined) add(local.get(item.senderThreadId));
    }
  }
  return [...found.values()].slice(0, 20).map(({ title, ...child }) => ({
    ...child,
    title: sanitizeComposerContextLabel(
      title?.trim() || session.rows.get(child.threadId as ThreadId)?.row.title.trim() || "Agent", "response"),
  }));
}

// Like stock AssistantReplyButton + responseContextRecord: the response's identity and opening.
// The citation names the open thread, as stock's threadRef does.
function buildResponseRecord(session: Session, params: Params) {
  const { id, projection } = selectedThread(session, params.openThreadId ?? params.threadId);
  if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
  const itemId = stringParam(params, "itemId");
  const messageId = stringParam(params, "messageId");
  const projected = projection.visibleTurnItems.find((row) => row.sourceItemId === itemId);
  if (projected?.item.type !== "assistant_message" || projected.item.messageId !== messageId) {
    throw new HelperError("Point is not on a T3 assistant response.");
  }
  const text = stringParam(params, "text");
  const rawStart = text.length - text.trimStart().length;
  let rawEnd = Math.min(text.trimEnd().length, rawStart + RESPONSE_OPENING_LENGTH);
  if (splitsSurrogatePair(text, rawEnd)) rawEnd -= 1;
  const selector = rawEnd > rawStart ? createAssistantTextSelector(text, rawStart, rawEnd) : null;
  const citation = selector === null ? undefined : Option.getOrUndefined(decodeAssistantCitation({
    version: 1, environmentId: session.environmentId, threadId: id, messageId, ...selector,
  }));
  if (citation === undefined) throw new HelperError("This T3 response has no text to reply to.");
  const last = citation.text.charCodeAt(RESPONSE_LABEL_MAX_CHARS - 1);
  const labelEnd = last >= 0xd800 && last <= 0xdbff ? RESPONSE_LABEL_MAX_CHARS - 1 : RESPONSE_LABEL_MAX_CHARS;
  const subagents = responseSubagents(session, projection, itemId);
  const record = decodeResponseContext({
    version: 1, kind: "response",
    contextId: toKindScopedComposerContextId("response", messageId),
    label: sanitizeComposerContextLabel(citation.text.slice(0, labelEnd), "response"),
    citation, itemId,
    ...(subagents.length ? { subagents } : {}),
  });
  return { record, reference: formatComposerContextReference(record) };
}

// Like the stock composer, every attachment is also a context record the provider can cite.
function attachmentContextRecords(attachments: readonly (ChatFileAttachment | ChatImageAttachment)[]) {
  return attachments.map((attachment): FileContextRecord | ImageContextRecord => {
    const fields = {
      version: 1 as const,
      contextId: toKindScopedComposerContextId(attachment.type, attachment.id),
      label: sanitizeComposerContextLabel(attachment.name, attachment.type),
      attachmentId: attachment.id, name: attachment.name, mimeType: attachment.mimeType, sizeBytes: attachment.sizeBytes,
    };
    return attachment.type === "image" ? { ...fields, kind: "image" } : { ...fields, kind: "file" };
  });
}

/** The id Emacs gave this prompt, by which it knows the row that arrives, or a new one. */
function newMessageId(params: Record<string, unknown>) {
  return MessageId.make(typeof params.messageId === "string" && params.messageId ? params.messageId : randomUUID());
}

function checkContextCount(references: number, uploads: number) {
  if (references + uploads > COMPOSER_CONTEXT_MAX_RECORDS) throw new HelperError("Too many T3 context references.");
}

// Preserve a deliberate empty context on edits; new messages can omit one.
function messageContext(records: Iterable<ComposerContextRecord>, uploads: Parameters<typeof attachmentContextRecords>[0] = [], keepEmpty = false) {
  const combined = [...records, ...attachmentContextRecords(uploads)];
  return combined.length || keepEmpty ? { context: { version: 1 as const, records: combined } } : {};
}

function checkMentionPath(path: unknown): asserts path is string {
  if (typeof path !== "string" || !path.trim() || path.length > 2048 || /^[~\\/]|^[a-z]:/i.test(path) || path.split(/[\\/]+/).includes("..")) {
    throw new HelperError("A file mention must be relative to the T3 workspace.");
  }
}

function fileMentionRecords(paths: readonly unknown[]): MentionContextRecord[] {
  if (paths.length > COMPOSER_CONTEXT_MAX_RECORDS) throw new HelperError("Too many T3 file mentions.");
  return paths.map((path): MentionContextRecord => {
    checkMentionPath(path);
    return { kind: "mention", version: 1, contextId: ComposerContextId.make(randomUUID()),
      label: sanitizeComposerContextLabel(posix.basename(path.replaceAll("\\", "/")), "mention"), path };
  });
}

// A typed `@path` token becomes its reference in place, like a stock composer chip;
// mentions without a token are appended after the text, as before.
function withMentionText(text: string, mentions: readonly MentionContextRecord[]): string {
  const appended: string[] = [];
  for (const mention of mentions) {
    const token = `@${mention.path}`;
    let at = -1;
    for (let from = 0; (from = text.indexOf(token, from)) !== -1; from += token.length) {
      const before = from === 0 ? "" : text[from - 1]!;
      const after = text[from + token.length] ?? "";
      if (/^\s?$/.test(before) && /^[\s.,;:!?)]?$/.test(after)) { at = from; break; }
    }
    const reference = formatComposerContextReference(mention);
    if (at === -1) appended.push(reference);
    else text = text.slice(0, at) + reference + text.slice(at + token.length);
  }
  return appended.length ? [text.trimEnd(), appended.join(" ")].filter(Boolean).join("\n\n") : text;
}

function withThreadMentions(
  session: Session, threadId: ThreadId, params: Params, text: string,
  records: { size: number; set: (key: MentionContextRecord["contextId"], value: MentionContextRecord) => unknown },
) {
  const paths = Array.isArray(params.mentions) ? [...new Set(params.mentions)] : [];
  if (paths.length) {
    if (params.mentionWorkspace !== selectedThreadWorkspace(session, threadId)) {
      throw new HelperError("The thread workspace changed; remove the file mentions and search again.");
    }
    const mentions = fileMentionRecords(paths);
    for (const record of mentions) records.set(record.contextId, record);
    text = withMentionText(text, mentions);
  }
  return text;
}

// A composer's workspace: its thread's checkout, or for a draft the chosen worktree or project root.
function draftWorkspace(session: Session, params: Params): string {
  if (params.threadId !== undefined) return selectedThreadWorkspace(session, params.threadId);
  const strategy = params.workspaceStrategy;
  const project = requireProject(session, ProjectId.make(stringParam(params, "projectId")));
  return strategy && typeof strategy === "object" && "type" in strategy && strategy.type === "existing_worktree" &&
    "worktreePath" in strategy && typeof strategy.worktreePath === "string" ? strategy.worktreePath : project.workspaceRoot;
}

/** Whether the thread's agent works on a turn, as opposed to one that waits in the queue. */
const isActiveRun = ({ status }: { readonly status: string }) => ["preparing", "starting", "running", "waiting"].includes(status);
const hasActiveRun = ({ runs }: { readonly runs: readonly { readonly status: string }[] }) => runs.some(isActiveRun);

function selectedThreadWorkspace(session: Session, expectedThreadId: unknown): string {
  const { id, projection: { thread } } = selectedThread(session, expectedThreadId);
  if (expectedThreadId !== id) throw new HelperError("Select the draft's T3 thread before using its workspace.");
  return thread.worktreePath ?? requireProject(session, thread.projectId).workspaceRoot;
}

/** The folder of `cwd` inside its repository, whose root a Git diff's paths start at. */
async function folderInRepository(session: ConnectedSession, cwd: string): Promise<string | undefined> {
  const status = await runRpc(session, session.client[WS_METHODS.vcsRefreshStatus]({ cwd, localOnly: true })).catch(() => null);
  if (!status || !("isRepo" in status) || !status.isRepo || status.workingTree.rootPath === undefined) return undefined;
  const root = `${normalizeProjectPathForComparison(status.workingTree.rootPath)}/`;
  const folder = normalizeProjectPathForComparison(cwd);
  return folder.startsWith(root) ? folder.slice(root.length) : undefined;
}

/** What is known now of a thread: open, listed, or on the page of older settled ones. */
function knownThread(session: Session, threadId: ThreadId) {
  const current = session.details.get(threadId)?.projection?.thread;
  return current?.id === threadId ? current : session.rows.get(threadId)?.row ?? session.settledPage?.rows.get(threadId);
}

function threadWorkspace(session: Session, threadId: ThreadId): string | undefined {
  const thread = knownThread(session, threadId);
  if (!thread) return undefined;
  return thread.worktreePath ?? session.projects.get(thread.projectId)?.workspaceRoot;
}

const MOVED = "This thread's project or checkout changed meanwhile. Look at it, then try again.";

/** Checks, for after each wait, that the thread still runs where it does now, and still belongs on this branch. */
function stayPut(session: Session, threadId: ThreadId) {
  const place = () => {
    const thread = knownThread(session, threadId);
    return [thread?.projectId, thread?.worktreePath, threadWorkspace(session, threadId)];
  };
  const currentBranch = () => knownThread(session, threadId)?.branch ?? null;
  const before = place();
  const branch = currentBranch();
  const still = () => { if (place().some((part, index) => part !== before[index])) throw new HelperError(MOVED); };
  // ADOPTED is the branch that this request gave the thread itself.
  return { branch, still, sameBranch(adopted: unknown = branch) {
    still();
    const now = currentBranch();
    if (now !== branch && now !== adopted) throw new HelperError("This thread's branch changed meanwhile. Look at it, then try again.");
  } };
}

/** Keep the branch of the checkout CWD as it is while a turn is on its way there. */
function startIn(session: Session, cwd: string): Disposable {
  const { changing, starting } = session.checkouts;
  const key = normalizeProjectPathForComparison(cwd);
  if (changing.has(key)) throw new HelperError("T3 is changing this checkout now. Try again in a moment.");
  starting.set(key, (starting.get(key) ?? 0) + 1);
  return { [Symbol.dispose]() {
    const left = starting.get(key)! - 1;
    if (left) starting.set(key, left); else starting.delete(key);
  } };
}

/** `startIn' for a turn of a thread, with a check that it is still there. */
function startTurn(session: Session, threadId: ThreadId): Disposable & ReturnType<typeof stayPut> {
  const cwd = threadWorkspace(session, threadId);
  return { ...(cwd === undefined ? { [Symbol.dispose]() {} } : startIn(session, cwd)), ...stayPut(session, threadId) };
}

/** Wait until no other send decides whether to compact this thread, and keep the next one waiting. */
async function sendAlone(session: Session, threadId: ThreadId): Promise<Disposable> {
  const before = session.sends.get(threadId);
  const { promise, resolve } = Promise.withResolvers<void>();
  session.sends.set(threadId, promise);
  const done = () => {
    resolve();
    if (session.sends.get(threadId) === promise) session.sends.delete(threadId);
  };
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<true>((resolve) => { timer = setTimeout(() => resolve(true), OPENING_WAIT_MS); });
  try {
    // Emacs gives up on a prompt after a while; it must not leave later.
    if (before !== undefined && await Promise.race([before, late]) === true) {
      void before.then(done);
      throw new HelperError("T3 is still taking the prompt before this one. Send it again in a moment.");
    }
  } finally {
    clearTimeout(timer);
  }
  return { [Symbol.dispose]: done };
}

/** Whether T3 took a compaction of this thread that its transcript does not show yet. */
function compactionPending(session: Session, { id, projection }: { readonly id: ThreadId; readonly projection: OrchestrationV2ThreadProjection }): boolean {
  const compaction = session.compactions.get(id);
  if (compaction === undefined) return false;
  if (Date.now() < compaction.until && !projection.runs.some(({ userMessageId }) => userMessageId === compaction.messageId)) return true;
  session.compactions.delete(id);
  return false;
}

/** Keep turns out of the checkout CWD while its branch or its thread changes. */
function changeCheckout(session: Session, cwd: string): Disposable {
  const { changing, starting } = session.checkouts;
  const key = normalizeProjectPathForComparison(cwd);
  if (changing.has(key)) throw new HelperError("T3 is changing this checkout now. Try again in a moment.");
  if (starting.has(key)) throw new HelperError("A prompt for this checkout is on its way to T3. Try again in a moment.");
  changing.add(key);
  return { [Symbol.dispose]() { changing.delete(key); } };
}

function validatedFilePathParam(params: Params): string {
  const value = stringParam(params, "path");
  if (/[\0\r\n]/.test(value)) throw new HelperError("The file path contains invalid control characters.");
  return value;
}

function optionalNonEmptyString(params: Params, key: string): string | undefined {
  if (params[key] == null) return undefined;
  const value = stringParam(params, key).trim();
  if (/[\0\r\n]/.test(value)) throw new HelperError(`Invalid ${key}.`);
  return value;
}

function mapFileReadError(error: unknown): HelperError {
  if (tag(error) === "EnvironmentAuthorizationError") {
    return new HelperError("The T3 session lacks the filesystem:read grant.", "auth");
  }
  const failure = error !== null && typeof error === "object" && "failure" in error ? error.failure : undefined;
  switch (failure) {
    case "binary_file":
      return new HelperError("This file contains binary data and cannot be viewed as text.", "binary_file");
    case "path_not_file":
      return new HelperError("This path is not a regular file.", "path_not_file");
    case "workspace_path_outside_root":
    case "resolved_path_outside_root":
      return new HelperError("This file path is outside the allowed T3 root.", "outside_root");
    default:
      return new HelperError("T3 could not read this file. Check that it exists and that the server may read it.");
  }
}

function mapAssetUrlError(error: unknown): HelperError {
  switch (tag(error)) {
    case "EnvironmentAuthorizationError":
      return new HelperError("The T3 session lacks permission to preview files.", "auth");
    case "AssetPreviewTypeValidationError":
      return new HelperError("This file type cannot be previewed directly in a browser.", "unsupported_type");
    case "AssetWorkspacePathValidationError":
      return new HelperError("This file path is outside the allowed T3 workspace.", "outside_workspace");
    case "AssetWorkspaceAssetNotFoundError":
      return new HelperError("T3 could not find that file on the server.", "not_found");
    default:
      return new HelperError("T3 could not create a preview URL for this file.");
  }
}

// The title seed only needs each attachment's kind, name, MIME type, and size; uploads are validated later.
function attachmentSeed(file: unknown) {
  const path = file && typeof file === "object" && "path" in file && typeof file.path === "string" ? file.path : "";
  const mimeType = file && typeof file === "object" && "mimeType" in file && typeof file.mimeType === "string"
    ? file.mimeType
    : "application/octet-stream";
  const sizeBytes = file && typeof file === "object" && "sizeBytes" in file && typeof file.sizeBytes === "number"
    ? file.sizeBytes
    : 0;
  return {
    name: basename(path),
    type: PROVIDER_SEND_TURN_SUPPORTED_IMAGE_MIME_TYPES.some((mime) => mime === mimeType) ? "image" as const : "file" as const,
    mimeType,
    sizeBytes,
  };
}

function secretRequestSources(config: Awaited<ReturnType<typeof readServerConfig>>) {
  return config.secretRequestReferences === true
    ? configuredSecretSources(config.settings.secretProviders ?? {})
    : [];
}

// Stock sends `fastMode: false` when a model has a Fast toggle and the user made no choice.
function withFastModeDefault(models: readonly { instanceId: string; model: string; capabilities: unknown }[], selection: unknown) {
  if (!selection || typeof selection !== "object" || !("instanceId" in selection) || !("model" in selection)) return selection;
  const model = models.find((entry) => entry.instanceId === selection.instanceId && entry.model === selection.model);
  if (!model?.capabilities) return selection;
  const current = "options" in selection && Array.isArray(selection.options) ? selection.options : undefined;
  const options = withImplicitFastModeDefault(model.capabilities as Parameters<typeof withImplicitFastModeDefault>[0], current);
  return options === undefined || options === current ? selection : { ...selection, options };
}

async function launchThread(session: ConnectedSession, params: Params) {
  const requestedProject = optionalProjectId(params);
  const rootOf = (id: ProjectId) => session.projects.get(id)?.workspaceRoot;
  const root = requestedProject && rootOf(requestedProject);
  // Without a strategy, what the project folder has checked out decides, so it is held as for a turn there.
  const strategy = params.workspaceStrategy;
  const elsewhere = strategy && typeof strategy === "object" && "type" in strategy && strategy.type === "worktree";
  using _start = requestedProject === undefined || elsewhere ? undefined : startIn(session, draftWorkspace(session, params));
  const { defaults, isRepo, refs, models } = await launchOptions(session, requestedProject);
  if (params.group != null && !session.groupsEnabled) throw new HelperError("Thread groups are disabled on this server.");
  const explicitTitle = typeof params.title === "string" ? params.title.trim() : "";
  const text = typeof params.text === "string" ? params.text : "";
  const files = Array.isArray(params.files) ? params.files : [];
  const paths = Array.isArray(params.mentions) ? [...new Set(params.mentions)] : [];
  if (!requestedProject && paths.length) throw new HelperError("File mentions require a project.");
  const mentions = fileMentionRecords(paths);
  const references = await submittedThreadContext(session, text, params.threadReferences);
  const records = [...mentions, ...references];
  checkContextCount(records.length, files.length);
  const typedText = mentions.length ? withMentionText(text, mentions) : text;
  const hasMessage = typedText.trim() !== "" || files.length > 0;
  // Like the stock composer, an attachment-only launch tells the provider why there is no text.
  const initialText = typedText.trim() === "" && files.length ? ATTACHMENT_ONLY_BOOTSTRAP_PROMPT : typedText;
  const baseRef = refs.find((ref) => ref.current)?.name ?? refs.find((ref) => ref.isDefault)?.name;
  const workspaceStrategy = params.workspaceStrategy ??
    (isRepo && defaults.workspaceMode === "worktree" && baseRef
      ? { type: "worktree", baseRef, startFromOrigin: defaults.startFromOrigin }
      : { type: "root" });
  if (!isRepo && (typeof workspaceStrategy !== "object" || workspaceStrategy === null ||
    !("type" in workspaceStrategy) || workspaceStrategy.type !== "root")) {
    throw new HelperError("Only a Git project can use worktrees.");
  }
  const pullRequest = typeof params.pullRequestUrl === "string" ? pullRequestLink(params.pullRequestUrl) : null;
  const issue = params.issue === undefined ? null : Schema.decodeUnknownSync(IssueRef)(params.issue);
  let input: OrchestrationV2ThreadLaunchInput;
  try {
    input = decodeLaunch({
      commandId: CommandId.make(randomUUID()),
      threadId: ThreadId.make(randomUUID()),
      projectId: requestedProject ?? ProjectId.make("scratch"),
      creationSource: "web",
      ...(params.group == null ? {} : { group: params.group }),
      title: explicitTitle || deriveThreadTitleSeed({ text: typedText,
        attachments: files.map((file) => attachmentSeed(file)) }),
      generateTitle: explicitTitle === "" && hasMessage,
      modelSelection: withFastModeDefault(models, params.modelSelection ?? defaults.modelSelection),
      runtimeMode: params.runtimeMode ?? defaults.runtimeMode,
      interactionMode: params.interactionMode ?? defaults.interactionMode,
      workspaceStrategy,
      ...(hasMessage ? { initialMessage: { messageId: newMessageId(params), text: initialText, attachments: [],
        ...messageContext(records),
      } } : {}),
    });
  } catch {
    throw new HelperError("T3 needs a valid model, mode and workspace to create a thread.");
  }
  if (requestedProject === undefined) {
    const { projectId } = await runRpc(session, session.client[WS_METHODS.projectsEnsureScratch]({}),
      "T3 could not prepare a projectless workspace.");
    input = { ...input, projectId };
  }
  const still = () => {
    if (requestedProject && rootOf(requestedProject) !== root) throw new HelperError("This project's folder changed meanwhile. Look at it, then try again.");
  };
  still();
  if (files.length && input.initialMessage) {
    const attachments = await uploadDraftFiles(session, files);
    await claiming(session, attachments, still);
    input = { ...input, initialMessage: { ...input.initialMessage, attachments, ...messageContext(records, attachments) } };
  }
  const result = await runRpc(session, session.client[rpc.launchThread](input).pipe(
    Effect.mapError((error) => new HelperError(tag(error) === "EnvironmentAuthorizationError"
      ? "The T3 session does not permit thread creation."
      : "T3 could not confirm thread creation. Refresh the thread list before retrying.",
      tag(error) === "EnvironmentAuthorizationError" ? undefined : "uncertain")))).catch((error) => {
      throw error instanceof HelperError ? error
        : new HelperError("T3 did not acknowledge thread creation. Refresh the thread list before retrying.", "uncertain");
    });
  if (pullRequest !== null) {
    try {
      await dispatch(session, { type: "thread.pull-request.link", commandId: CommandId.make(randomUUID()), threadId: result.threadId, ...pullRequest });
    } catch {
      return { threadId: result.threadId, warning: "T3 created the thread but did not confirm the pull-request link." };
    }
  }
  if (issue !== null) {
    try {
      await linkIssue(session, result.threadId, issue);
    } catch {
      return { threadId: result.threadId, warning: "T3 created the thread but did not confirm the issue link." };
    }
  }
  return { threadId: result.threadId };
}

async function loadEarlier(session: ConnectedSession, params: Params) {
  const detail = selectedThread(session, params.threadId);
  const throughEntryId = params.throughEntryId === undefined ? undefined : stringParam(params, "throughEntryId");
  const workAnchorId = params.workAnchorId === undefined ? undefined : stringParam(params, "workAnchorId");
  const found = () => throughEntryId === undefined || detail.projection.visibleTurnItems.some((row) =>
    row.sourceItemId === throughEntryId || row.item.id === throughEntryId ||
    ("messageId" in row.item && row.item.messageId === throughEntryId));
  if (throughEntryId !== undefined && found()) return { threadId: detail.id, history: detail.history, found: true };
  const initial = beginHistoryLoad({ projection: detail.projection, history: detail.history,
    epoch: detail.historyEpoch, throughEntryId, workAnchorId });
  if (initial._tag === "busy") throw new HelperError("T3 history is already loading.");
  if (initial._tag === "noop") return { threadId: detail.id, history: detail.history, found: found() };
  detail.history = initial.history;
  let request = initial.request;
  try {
    await publishDetail(session, detail);
    for (;;) {
      let nextCursor: string | null = null;
      for (const view of request.views) {
        const result = await loadHistoryPage({
          origin: session.origin,
          fetchAuthenticated: (url, init) => authedFetch(session, url, init),
          threadId: detail.id,
          cursor: request.cursor,
          throughEntryId: workAnchorId ?? throughEntryId,
          view,
          signal: detail.lifetime.signal,
        });
        if (active !== session || session.details.get(detail.id) !== detail || detail.lifetime.signal.aborted || !detail.projection) {
          throw new HelperError("The selected thread changed; no older history was added.");
        }
        if (result._tag !== "page") throw new HelperError(result._tag === "failed" ? result.message : "T3 no longer has this thread’s history.");
        const applied = applyHistoryPage({ projection: detail.projection, history: detail.history,
          epoch: detail.historyEpoch, request, view, page: result.page });
        detail.history = applied.history;
        if (applied._tag !== "applied") {
          throw new HelperError(applied._tag === "error" ? applied.message : "The T3 history window changed; try again.");
        }
        detail.projection = applied.projection;
        nextCursor = applied.continueCursor;
        await publishDetail(session, detail);
      }
      if (nextCursor === null && throughEntryId !== undefined && !found() && detail.history.hasMoreHistory) {
        nextCursor = detail.history.historyCursor;
        if (nextCursor !== null && nextCursor !== request.cursor) detail.history = { ...detail.history, loading: true };
      }
      if (nextCursor === null || nextCursor === request.cursor) break;
      request = advanceHistoryRequest(request, nextCursor);
    }
    return { threadId: detail.id, history: detail.history, found: found() };
  } catch (error) {
    const reason = message(error, "Could not load T3 history.");
    if (detail.projection !== undefined) {
      detail.history = historyLoadFailure({ projection: detail.projection, history: detail.history,
        epoch: detail.historyEpoch, request, message: reason });
      await publishDetail(session, detail);
    }
    throw new HelperError(reason, errorCode(error));
  }
}

type ThreadShelf = "pinned" | "active" | "working" | "snoozed" | "settled" | "archive";

function hasUnseenCompletion(row: OrchestrationV2ThreadShell): boolean {
  if (row.latestRunId === null || row.lastVisitedAt == null || row.status === "interrupted" || row.status === "cancelled") {
    return false;
  }
  // Match the desktop’s completion-time fallback when an older server omits the field.
  const completion = row.latestRunCompletedAt === undefined &&
    (row.status === "idle" || row.status === "completed" || row.status === "failed" || row.status === "rolled_back")
    ? row.updatedAt : row.latestRunCompletedAt;
  return completion != null && DateTime.toEpochMillis(completion) > DateTime.toEpochMillis(row.lastVisitedAt);
}

function requestAttention(row: OrchestrationV2ThreadShell): PendingSubagentRequest | null {
  const kind = row.pendingRuntimeRequest?.kind;
  if (kind === undefined || kind === "auth_refresh") return null;
  return kind === "user_input" ? "user_input" : "approval";
}

// Shared with the Emacs index: greater values take precedence across checkouts.
const enum ProjectActivity { None, Working, Unread, Failed, Attention }

function projectActivity(row: OrchestrationV2ThreadShell, child?: PendingSubagentRequest): ProjectActivity {
  if (child !== undefined || requestAttention(row) !== null || (row.pendingGuestMessageCount ?? 0) > 0) {
    return ProjectActivity.Attention;
  }
  if (row.status !== "failed" && row.pendingBackgroundTasks !== undefined &&
      backgroundWorkHoldsCompletion(row.pendingBackgroundTasks)) return ProjectActivity.None;
  const status = row.latestRunId === null ? null : row.activityRunStatus ?? row.status;
  switch (status) {
    case "running": return row.blockedOnThreadWait === true ? ProjectActivity.None : ProjectActivity.Working;
    case "queued": case "preparing": case "starting": case "waiting": return ProjectActivity.Working;
    case "idle": return ProjectActivity.None;
    case "failed": {
      if (row.lastErrorClass === "usage_limit") return ProjectActivity.Attention;
      const failedAt = (row.latestRunCompletedAt === undefined ? row.updatedAt : row.latestRunCompletedAt) ??
        row.latestRunStartedAt ?? row.latestRunRequestedAt;
      return row.status !== "failed" || failedAt == null || row.lastVisitedAt == null ||
        DateTime.toEpochMillis(failedAt) > DateTime.toEpochMillis(row.lastVisitedAt)
        ? ProjectActivity.Failed : ProjectActivity.None;
    }
    default: return hasUnseenCompletion(row) ? ProjectActivity.Unread : ProjectActivity.None;
  }
}

function childAttention(row: OrchestrationV2ThreadShell): PendingSubagentRequest | null {
  const request = requestAttention(row);
  if (request === null || row.lineage.parentThreadId === null) return null;
  if (row.lineage.sideChat === true) return request;
  if (row.lineage.relationshipToParent !== "subagent" || isProviderNativeSubagentThread(row)) return null;
  const live = row.activityRunStatus === undefined
    ? row.status === "preparing" || row.status === "starting" || row.status === "running" || row.status === "waiting"
    : row.activityRunStatus !== null;
  if (!live) return null;
  // A coordinator answers ordinary questions; only approvals and user-only cards reach its parent.
  return request === "approval" || row.pendingRuntimeRequest?.userOnly === true ? request : null;
}

function childAttentionChanged(before: OrchestrationV2ThreadShell, after: OrchestrationV2ThreadShell): boolean {
  return childAttention(before) !== childAttention(after) ||
    before.lineage.parentThreadId !== after.lineage.parentThreadId ||
    before.lineage.relationshipToParent !== after.lineage.relationshipToParent ||
    before.lineage.sideChat !== after.lineage.sideChat;
}

function addChildAttention(session: Session, row: OrchestrationV2ThreadShell, parents: Map<ThreadId, PendingSubagentRequest>) {
  const request = childAttention(row);
  if (request === null) return;
  let parentId = row.lineage.parentThreadId;
  let seen: Set<ThreadId> | undefined;
  while (parentId !== null && parentId !== row.id && !seen?.has(parentId)) {
    const parent = session.rows.get(parentId);
    if (parent?.location !== "active") break;
    if (parents.get(parentId) !== "approval") parents.set(parentId, request);
    if (row.lineage.sideChat === true) break;
    const lineage = parent.row.lineage;
    if (lineage.relationshipToParent !== "subagent" && lineage.sideChat !== true) break;
    (seen ??= new Set()).add(parentId);
    parentId = lineage.parentThreadId;
  }
}

type NavigatorClock = {
  groupsEnabled?: boolean;
  now: string; childAttention?: ReadonlyMap<ThreadId, PendingSubagentRequest>;
  /** Stock's Working shelf (on by default): placement and return times from its tracker. */
  working?: { isWorking: (row: OrchestrationV2ThreadShell) => boolean; returnedAt: (row: OrchestrationV2ThreadShell) => number | undefined };
};

// Stock Sidebar keeps one return tracker for the page; the helper keeps one per connection and
// refreshes the navigator when a finished thread's grace period ends.
function navigatorClock(session: Session, childAttention: Map<ThreadId, PendingSubagentRequest>, workingShelf: boolean): NavigatorClock {
  const environmentId = session.environmentId!;
  const clock: NavigatorClock = { now: new Date().toISOString(), childAttention, groupsEnabled: session.groupsEnabled };
  if (!session.inbox) {
    const inbox = createInboxReturnTracker();
    inbox.subscribe(() => { if (session.connected && active === session) emit({ event: "project-navigation-changed" }); });
    session.inbox = inbox;
  }
  const present = (row: OrchestrationV2ThreadShell) => presentThreadShell(environmentId, row, childAttention.get(row.id));
  if (!workingShelf) {
    session.inbox.observe(null);
    return clock;
  }
  const observation = session.inbox.observe(Array.from(session.rows.values())
    .filter(({ location, row }) => location === "active" && isListedThreadLineage(row.lineage)).map(({ row }) => present(row)));
  return { ...clock, working: { isWorking: (row) => observation.isWorking(present(row)),
    returnedAt: (row) => observation.returnedAt(present(row)) } };
}

function threadWakeAt(row: OrchestrationV2ThreadShell, environmentId: EnvironmentId, clock: NavigatorClock) {
  return row.snoozedUntil == null ? null : threadWokeAt(
    presentThreadShell(environmentId, row, clock.childAttention?.get(row.id)), clock);
}

function threadSnoozeChanged(before: OrchestrationV2ThreadShell, after: OrchestrationV2ThreadShell, environmentId: EnvironmentId) {
  if (!isDeepStrictEqual(before.snoozedUntil, after.snoozedUntil)) return true;
  if (after.snoozedUntil == null) return false;
  if (before.settledOverride !== after.settledOverride || !isDeepStrictEqual(before.lastVisitedAt, after.lastVisitedAt)) return true;
  const clock = { now: new Date().toISOString() };
  return threadWakeAt(before, environmentId, clock) !== threadWakeAt(after, environmentId, clock);
}

function threadShelf(row: OrchestrationV2ThreadShell, environmentId: EnvironmentId, clock: NavigatorClock): ThreadShelf {
  if (row.archivedAt != null) return "archive";
  if (row.pinnedAt != null) return "pinned";
  if (row.snoozedUntil != null && effectiveSnoozed(
    presentThreadShell(environmentId, row, clock.childAttention?.get(row.id)), clock)) return "snoozed";
  if (row.settledAt != null) return "settled";
  return clock.working?.isWorking(row) && !(clock.groupsEnabled && "group" in row && row.group) ? "working" : "active";
}

function orderedProjectThreads(threads: readonly OrchestrationV2ThreadShell[], environmentId: EnvironmentId, clock: NavigatorClock) {
  const shelves: Record<ThreadShelf, OrchestrationV2ThreadShell[]> = { pinned: [], active: [], working: [], snoozed: [], settled: [], archive: [] };
  const present = (row: OrchestrationV2ThreadShell) => ({ ...presentThreadShell(environmentId, row, clock.childAttention?.get(row.id)), row });
  for (const row of threads) shelves[threadShelf(row, environmentId, clock)].push(row);
  const sortTail = (rows: OrchestrationV2ThreadShell[], timestamp: (row: OrchestrationV2ThreadShell) => DateTime.Utc | null | undefined) =>
    rows.sort((left, right) => DateTime.toEpochMillis(timestamp(right) ?? right.updatedAt) -
      DateTime.toEpochMillis(timestamp(left) ?? left.updatedAt) || left.id.localeCompare(right.id));
  return [...sortPinnedThreadsByOrderKey(shelves.pinned.map((row) => ({ row, id: row.id,
    pinOrderKey: row.pinOrderKey, createdAt: DateTime.formatIso(row.createdAt) }))).map(({ row }) => row),
    // With the Working shelf on, stock orders the active list by when each thread came back.
    ...(clock.working ? sortInboxThreadsByReturn(shelves.active.map(present), (shell) => clock.working!.returnedAt(shell.row))
      .map(({ row }) => row)
      : sortActiveThreadsByOrderKey(shelves.active.map((row) => ({ row, id: row.id,
        activeOrderKey: row.activeOrderKey, createdAt: DateTime.formatIso(row.createdAt),
        unsettledAt: row.unsettledAt ? DateTime.formatIso(row.unsettledAt) : null }))).map(({ row }) => row)),
    ...sortWorkingThreadsBySend(shelves.working.map(present)).map(({ row }) => row),
    ...shelves.snoozed.sort((left, right) =>
      DateTime.toEpochMillis(left.snoozedUntil!) - DateTime.toEpochMillis(right.snoozedUntil!)),
    ...sortTail(shelves.settled, (row) => row.settledAt),
    ...sortTail(shelves.archive, (row) => row.archivedAt)];
}

function threadWorktree(session: Session, threadId: ThreadId) {
  const thread = session.details.get(threadId)?.projection?.thread ??
    (session.rows.get(threadId)?.row ?? session.settledPage?.rows.get(threadId));
  const path = thread?.worktreePath;
  const project = thread && session.projects.get(thread.projectId);
  if (!path || !project || normalizeProjectPathForComparison(path) === normalizeProjectPathForComparison(project.workspaceRoot)) {
    return undefined;
  }
  return { path, project };
}

async function worktreeHasOtherThreads(session: ConnectedSession, path: string, deleting?: ThreadId, keepSideChats = false) {
  const signal = rpcSignal(session);
  const [{ threadIds }, archive] = await Promise.all([
    Effect.runPromise(session.client[rpc.getWorktreeThreadIds]({ worktreePath: path }), { signal }),
    Effect.runPromise(session.client[rpc.getArchivedShellSnapshot]({}), { signal }),
  ]);
  const key = normalizeProjectPathForComparison(path);
  if (archive.threads.some((row) => row.id !== deleting && row.worktreePath != null &&
      normalizeProjectPathForComparison(row.worktreePath) === key)) return true;
  if (!threadIds.some((id) => id !== deleting)) return false;
  if (deleting === undefined || keepSideChats) return true;
  const family = await Effect.runPromise(session.client[rpc.getThreadFamily]({ threadId: deleting }), { signal });
  const sideChats = new Set(family.threads.filter(({ lineage }) =>
    lineage.sideChat === true && lineage.parentThreadId === deleting).map(({ id }) => id));
  return threadIds.some((id) => id !== deleting && !sideChats.has(id));
}

async function readAuthSession(session: Session) {
  const response = await authedFetch(session, "/api/auth/session", {
    method: "GET",
    signal: rpcSignal(session),
  });
  if (!response.ok) {
    await response.body?.cancel();
    return null;
  }
  return decodeAuthSession(await response.json());
}

/** Whether this session may put a pasted key in a file on the server, as the web's composer decides it. */
async function storesSecrets(session: ConnectedSession): Promise<boolean> {
  const [{ pastedSecretFiles }, auth] = await Promise.all([readServerConfig(session), readAuthSession(session)]);
  return pastedSecretFiles === true && auth !== null && sessionGrantsScope(auth, AuthOrchestrationOperateScope);
}

async function offerDeleteWorktree(session: ConnectedSession, threadId: ThreadId) {
  const worktree = threadWorktree(session, threadId);
  if (worktree === undefined) return null;
  const config = await readServerConfig(session);
  if (scratchProject(worktree.project, config.scratchWorkspaceRoot) ||
      resolveWorktreeCleanup(config.settings, worktree.project.id).worktreeOnDelete) return null;
  const auth = await readAuthSession(session);
  if (!auth || !sessionGrantsScope(auth, AuthSourceControlWriteScope)) return null;
  return await worktreeHasOtherThreads(session, worktree.path, threadId) ? null : worktree.path;
}

async function deleteThread(session: ConnectedSession, threadId: ThreadId, commandId: CommandId,
  confirmedPath: unknown) {
  const worktree = typeof confirmedPath === "string" ? threadWorktree(session, threadId) : undefined;
  const selected = session.details.get(threadId);
  const result = await dispatch(session, { type: "thread.delete", threadId, commandId });
  if (selected !== undefined && session.details.get(threadId) === selected) await Effect.runPromise(deleteDetail(session, selected));
  let warning: string | undefined;
  if (typeof confirmedPath === "string") {
    if (worktree?.path !== confirmedPath) {
      warning = "Thread deleted. The worktree changed and was kept.";
    } else {
      try {
        if (await worktreeHasOtherThreads(session, confirmedPath)) {
          warning = "Thread deleted. The worktree is still used by another thread and was kept.";
        } else {
          await runRpc(session, session.client[WS_METHODS.vcsRemoveWorktree]({
            cwd: worktree.project.workspaceRoot, path: confirmedPath, force: true,
          }));
        }
      } catch {
        warning = "Thread deleted. T3 could not confirm worktree removal; check the checkout before retrying.";
      }
    }
  }
  return { ...result, warning };
}

// Plans come from the row as it was before the action, as stock's useThreadActions does.
async function undoable<Result>(session: ConnectedSession, action: UndoAction, threadId: ThreadId,
  run: () => Promise<Result>): Promise<Result> {
  const row = session.rows.get(threadId)?.row;
  const plan = action === "archive" ? undefined
    : planThreadUndo(action, row && presentThreadShell(session.environmentId!, row));
  const result = await run();
  const now = Date.now();
  session.undos = [...(session.undos ?? []).filter(({ at }) => now - at < THREAD_UNDO_WINDOW_MS),
    { action, threadId, ...(plan ? { plan } : {}), at: now }];
  return result;
}

function undoCommand(threadId: ThreadId, step: ThreadUndoStep): OrchestrationV2Command {
  const target = { threadId, commandId: CommandId.make(randomUUID()) };
  switch (step.action) {
    case "unsettle": return { ...target, type: "thread.unsettle", reason: "user",
      ...(step.restoreUnsettledAt !== undefined ? { restoreUnsettledAt: step.restoreUnsettledAt } : {}) };
    case "unsnooze": return { ...target, type: "thread.unsnooze", reason: "user" };
    case "pin": return { ...target, type: "thread.pin", ...(step.orderKey != null ? { orderKey: step.orderKey } : {}) };
    case "reorderActive": return { ...target, type: "thread.active.reorder", orderKey: step.orderKey };
    case "snooze": return { ...target, type: "thread.snooze", snoozedUntil: step.snoozedUntil };
  }
}

async function undoThreads(session: ConnectedSession) {
  const now = Date.now();
  const live = (session.undos ?? []).filter(({ at }) => now - at < THREAD_UNDO_WINDOW_MS);
  const latest = live.at(-1);
  if (!latest) {
    session.undos = [];
    throw new HelperError("Nothing to undo.");
  }
  let start = live.length - 1;
  while (start > 0 && live[start - 1]!.action === latest.action) start--;
  const group = live.slice(start);
  // Claim before awaiting so a repeated Undo cannot restore the group twice.
  session.undos = live.slice(0, start);
  const failures: string[] = [];
  let undone = 0;
  await Promise.all(group.map(async ({ threadId, plan }) => {
    try {
      if (!plan) await dispatch(session, { type: "thread.unarchive", threadId, commandId: CommandId.make(randomUUID()) });
      else await executeThreadUndo(plan, async (step) => { await dispatch(session, undoCommand(threadId, step)); return true; }, (ok) => ok);
      undone++;
    } catch (error) {
      failures.push(message(error, "T3 could not undo this change."));
    }
  }));
  if (undone === 0 && failures.length) throw new HelperError(failures[0]!);
  return { action: latest.action, count: group.length, undone, failures };
}

async function moveThread(session: ConnectedSession, threadId: ThreadId, step: number, workingShelf: boolean) {
  const selected = session.rows.get(threadId)?.row;
  if (!selected) throw new HelperError("That T3 thread is no longer available.");
  const environmentId = session.environmentId!;
  const childAttention = new Map<ThreadId, PendingSubagentRequest>();
  for (const { row, location } of session.rows.values()) {
    if (location === "active") addChildAttention(session, row, childAttention);
  }
  const clock = navigatorClock(session, childAttention, workingShelf);
  const shelf = threadShelf(selected, environmentId, clock);
  if (shelf !== "active" && shelf !== "pinned") throw new HelperError("Only active and pinned threads can be reordered.");
  if (shelf === "active" && clock.working) {
    throw new HelperError("Active threads follow return order while the Working section is on.");
  }
  const projectRows: OrchestrationV2ThreadShell[] = [];
  const keysById = new Map<string, string | null | undefined>();
  for (const { row, location } of session.rows.values()) {
    keysById.set(row.id, shelf === "pinned" ? row.pinOrderKey : row.activeOrderKey);
    if (location === "active" && row.lineage.sideChat !== true && row.projectId === selected.projectId && threadShelf(row, environmentId, clock) === shelf) projectRows.push(row);
  }
  const order = orderedProjectThreads(projectRows, environmentId, clock).map(({ id }) => id);
  const index = order.indexOf(threadId);
  if (index === -1 || index + step < 0 || index + step >= order.length) throw new HelperError("The thread is already at the edge of its shelf.");
  order.splice(index, 1);
  order.splice(index + step, 0, threadId);
  for (const { id, orderKey } of planPinnedReorder({ orderedIds: order, keysById, movedId: threadId })) {
    await dispatch(session, { type: shelf === "pinned" ? "thread.pin.reorder" : "thread.active.reorder",
      commandId: CommandId.make(randomUUID()), threadId: ThreadId.make(id), orderKey });
  }
  return { threadId };
}

async function startProjectClone(session: ConnectedSession, remote: string, destination: string, title: string) {
  return runRpc(session, session.client[WS_METHODS.projectCloneStart]({
    projectId: ProjectId.make(randomUUID()), title,
    destinationPath: destination, remoteUrl: remote, createdAt: new Date().toISOString(),
  }),
    "T3 did not confirm the clone. Check the repository, destination, and source-control:write grant before trying again.");
}

async function waitForProjectClone(session: ConnectedSession, id: ProjectId) {
  const result = await Effect.runPromise(session.client[WS_METHODS.subscribeProjectClones]({}).pipe(
    Stream.map((clones) => clones.find((row) => row.projectId === id && row.phase !== "running")),
    Stream.filter((row) => row !== undefined),
    Stream.runHead,
  ), { signal: session.lifetime.signal }).catch(() => {
    throw new HelperError("Could not read T3 clone progress. Check the clone list before trying again.");
  });
  const row = Option.getOrUndefined(result);
  if (row?.phase !== "done") throw new HelperError(row?.error ?? "The T3 clone did not complete.");
  // The clone and shell subscriptions are independent; allow the registered row to arrive.
  const signal = rpcSignal(session);
  while (!session.projects.has(id)) {
    if (signal.aborted) throw new HelperError("The cloned project did not appear in the T3 project list.");
    await delay(50);
  }
  return requireProject(session, id);
}

// v0.1.14 adds repositoryPath to manual checkpoint scopes. A pinned .11 socket
// decoder drops that unknown field. Refresh ambiguous projections over HTTP with
// a forward-compatible codec before choosing a destructive rewind target.
const decodeRewindProjection = Schema.decodeUnknownSync(Schema.toCodecJson(
  OrchestrationV2ThreadProjectionJson.mapFields((fields) => ({
    ...fields, checkpointScopes: Schema.Array(OrchestrationV2CheckpointScopeJson.mapFields((scope) => ({
      ...scope, repositoryPath: Schema.optionalKey(Schema.String),
    }))),
  })),
));
function rewindSettled(run: OrchestrationV2ThreadProjection["runs"][number]) {
  return !run.delegatedTaskId && (run.status === "completed" || run.status === "failed" ||
    run.status === "interrupted" || (run.status === "cancelled" && run.startedAt !== null));
}

async function rewindTarget(session: ConnectedSession, detail: Detail & { projection: OrchestrationV2ThreadProjection }, params: Params) {
  const stale = "The T3 thread changed. Select the prompt to rewind again.";
  const itemId = TurnItemId.make(stringParam(params, "sourceItemId"));
  if (params.threadId !== detail.id) throw new HelperError(stale);
  const row = detail.projection.visibleTurnItems.find((row) => row.sourceThreadId === detail.id &&
    row.visibility === "local" && row.sourceItemId === itemId);
  const item = row?.item;
  if (item?.type !== "user_message" || item.runId === null ||
      (item.inputIntent !== "turn_start" && item.inputIntent !== "queued_turn")) {
    throw new HelperError("Select a prompt that started a turn in this T3 thread.");
  }
  let projection = detail.projection;
  let run = projection.runs.find(({ id }) => id === item.runId);
  const runOrdinal = run?.ordinal;
  const prior = runOrdinal === undefined ? undefined : projection.runs.find(({ ordinal }) => ordinal === runOrdinal - 1);
  const checkpointFor = (ordinal: number) => checkpointBefore(projection.checkpoints, projection.checkpointScopes, ordinal);
  // Timeline pages carry rows, not the runs and checkpoints to which they refer.
  if (!run || !rewindSettled(run) || (run.ordinal > 1 && (!prior || !rewindSettled(prior))) || !checkpointFor(run.ordinal - 1) ||
      projection.checkpointScopes.some((scope) => scope.kind === "manual" && !("repositoryPath" in scope))) {
    try {
      const url = new URL(`/api/orchestration/threads/${encodeURIComponent(detail.id)}`, session.origin);
      const response = await authedFetch(session, url, {
        method: "GET",
        signal: rpcSignal(session),
        headers: { [ORCHESTRATION_PROTOCOL_HEADER]: ORCHESTRATION_PROTOCOL_VERSION_TEXT },
      });
      if (!response.ok) { await response.body?.cancel(); throw new Error(); }
      projection = decodeRewindProjection((await response.json()).projection);
    } catch (error) {
      if (error instanceof DpopAuthError || error instanceof HelperError) throw error;
      throw new HelperError("T3 could not read the run and checkpoint for this prompt.");
    }
    if (projection.thread.id !== detail.id || session.details.get(detail.id) !== detail) {
      throw new HelperError(stale);
    }
    run = projection.runs.find(({ id }) => id === item.runId);
  }
  if (!run || run.userMessageId !== item.messageId || !rewindSettled(run)) throw new HelperError(stale);
  if (hasActiveRun(projection)) {
    throw new HelperError("Stop the active turn before rewinding.");
  }
  const provider = projection.providerThreads.find(({ id }) => id === projection.thread.activeProviderThreadId);
  if (!provider?.providerSessionId) throw new HelperError("No provider conversation is available to rewind.");
  const capabilities = projection.providerSessions.find(({ id }) => id === provider.providerSessionId)?.capabilities;
  if (capabilities && (!capabilities.threads.canRollbackThread || !capabilities.checkpointing.providerRollbackReturnsSnapshot ||
      (!capabilities.checkpointing.providerCanRollbackConversation && !capabilities.context.canConsumeHandoffSummaries))) {
    throw new HelperError("This provider does not support rewinding the conversation.");
  }
  let before = 0;
  let witness = run;
  for (const candidate of projection.runs) {
    if (!rewindSettled(candidate)) continue;
    if (candidate.ordinal < run.ordinal) before = Math.max(before, candidate.ordinal);
    if (candidate.ordinal > witness.ordinal) witness = candidate;
  }
  const checkpoint = checkpointFor(before);
  if (!checkpoint) throw new HelperError("There is no T3 checkpoint before this prompt.");
  const worktree = checkpoint.status === "ready" ? projection.thread.worktreePath : null;
  return { itemId, checkpoint, before, witness, provider, worktree,
    plan: { checkpointId: checkpoint.id, witnessId: witness.id, providerId: provider.id, ...(worktree ? { worktree } : {}) } };
}

async function recallRewindFiles(session: ConnectedSession, attachments: readonly ChatAttachment[], directory: string, signal: AbortSignal) {
  const files = [];
  for (const [index, attachment] of attachments.entries()) {
    if (attachment.type !== "file" && attachment.type !== "image") {
      throw new HelperError("This prompt has a T3 attachment that cannot be recalled.");
    }
    const folder = join(directory, String(index));
    const name = win32.basename(attachment.name);
    if (!name || name === "." || name === "..") throw new HelperError("T3 returned an invalid attachment name.");
    const path = join(folder, name);
    try {
      const { relativeUrl } = await Effect.runPromise(session.client[WS_METHODS.assetsCreateUrl]({
        resource: { _tag: "attachment", attachmentId: attachment.id, disposition: "attachment" },
      }), { signal });
      const url = sessionUrl(session, relativeUrl);
      if (!url) throw new Error();
      await mkdir(folder, { mode: 0o700 });
      const response = await fetch(url, { redirect: "error", signal });
      if (!response.ok || !response.body) { await response.body?.cancel(); throw new Error(); }
      await pipeline(response.body, createWriteStream(path, { flags: "wx", mode: 0o600 }), { signal });
      if ((await stat(path)).size !== attachment.sizeBytes) throw new Error();
    } catch { throw new HelperError(`T3 could not recall attachment ${name}. Nothing was rewound.`); }
    files.push({ path, mimeType: attachment.mimeType });
  }
  return files;
}

async function rewindPrompt(session: ConnectedSession, params: Params, method: string) {
  const detail = selectedThread(session, params.threadId);
  const lease = detail.rewind;
  if (method === "rewind-cancel") return { cancelled: lease.cancel(params.nonce) };
  if (method === "rewind-commit") {
    const prepared = lease.take(params.nonce);
    if (!prepared) throw new HelperError("No matching unexpired prepared rewind. Check the thread before trying again.");
    try { return { confirmed: true, unrestored: await prepared.commit(prepared.owner) }; }
    finally { lease.finish(prepared.owner); }
  }
  if (lease.busy) throw new HelperError("A rewind is already in progress for this thread.");
  if (method === "rewind-plan") return (await rewindTarget(session, detail, params)).plan;
  const owner = lease.begin();
  if (!owner) throw new HelperError("The selected T3 thread is no longer available.");
  try {
    const target = await rewindTarget(session, detail, params);
    const restoreFiles = params.restoreFiles === true;
    if (!isDeepStrictEqual(target.plan, params.plan) || (restoreFiles && !target.worktree)) {
      throw new HelperError("The confirmed rewind target is no longer available. Select the prompt again.");
    }
    const signal = AbortSignal.any([detail.lifetime.signal, rpcSignal(session)]);
    const { item } = await Effect.runPromise(session.client[rpc.getTurnItem]({ threadId: detail.id, itemId: target.itemId }),
      { signal }).catch(() => { throw new HelperError("T3 could not retrieve the prompt to recall."); });
    if (item?.type !== "user_message" || item.textOmitted) {
      throw new HelperError("T3 did not return the original prompt to recall.");
    }
    if (!Number.isSafeInteger(params.attachmentCount) || (params.attachmentCount as number) < 0 ||
        (params.attachmentCount as number) + item.attachments.length > PROVIDER_SEND_TURN_MAX_ATTACHMENTS) {
      throw new HelperError("Make room for this prompt's attachments before rewinding.");
    }
    const directory = stringParam(params, "directory");
    if (!isAbsolute(directory)) throw new HelperError("T3 needs a local directory for recalled attachments.");
    const files = await recallRewindFiles(session, item.attachments, directory, signal);
    const resolved = item.context ? { text: item.text, records: item.context.records } : upgradeLegacyContextMessage(item.text);
    const records = resolved.records.filter((record) => isDraftContext(record) || (record.kind === "mention" && "path" in record));
    const mentions = records.filter((record) => record.kind === "mention" && "path" in record);
    const mentionWorkspace = mentions.length ? selectedThreadWorkspace(session, detail.id) : null;
    for (const mention of mentions) checkMentionPath(mention.path);
    const supported = new Set(records.map((r) => r.kind + ":" + r.contextId));
    const text = isAttachmentOnlyBootstrapPrompt(resolved.text) ? "" : replaceComposerContextReferences(resolved.text,
      (ref) => {
        if (supported.has(ref.kind + ":" + ref.contextId)) return ref.source;
        if (ref.kind === "image" || ref.kind === "file") return ""; // restored as staged attachments
        throw new HelperError("This prompt contains context T3 Shell cannot restore.");
      }).trim();
    // Events that leave the target alone, such as our own read marker after a turn, do not count as a change.
    const assertCurrent = async () => {
      if (session.details.get(detail.id) !== detail ||
          !isDeepStrictEqual((await rewindTarget(session, detail, params)).plan, target.plan)) {
        throw new HelperError("The T3 thread changed while preparing the draft.");
      }
    };
    await assertCurrent();
    const commit = async (commitOwner: symbol) => {
      try { await assertCurrent(); }
      catch (error) {
        // Emacs says this itself when preparing fails, but cannot know it of a failed commit.
        throw error instanceof HelperError ? new HelperError(`${error.message} Nothing was rewound.`) : error;
      }
      const commandId = CommandId.make(randomUUID());
      const providerIds = new Set(detail.projection.providerThreads.map(({ id }) => id));
      await dispatch(session, { type: "checkpoint.rollback", commandId, threadId: detail.id,
        checkpointId: target.checkpoint.id, scopeId: target.checkpoint.scopeId, restoreFiles }, commitOwner);
      const deadline = Date.now() + 120_000;
      while (!detail.lifetime.signal.aborted && Date.now() < deadline) {
        const current = detail.projection;
        const failure = current?.thread.rollbackFailure;
        if (failure?.requestId === commandId) throw new HelperError(failure.message);
        if (current?.runs.some(({ id, status }) => id === target.witness.id && status === "rolled_back") &&
            current.providerThreads.some((provider) => provider.lastRunOrdinal === (target.before || null) &&
              (provider.id === target.provider.id || (target.before === 0 && provider.ownerNodeId === null &&
                provider.appThreadId === detail.id && provider.providerInstanceId === target.provider.providerInstanceId &&
                !providerIds.has(provider.id))))) {
          // Older T3 versions do not say which repositories had no snapshot to go back to.
          const { rollbackUnrestored: kept } = current.thread as typeof current.thread &
            { rollbackUnrestored?: { requestId: string; repositories: readonly string[] } | null };
          return kept?.requestId === commandId ? kept.repositories : [];
        }
        await delay(100);
      }
      throw new HelperError("T3 accepted the rewind but completion was not confirmed. Inspect the thread and files; do not repeat the rewind without checking.");
    };
    const nonce = randomUUID();
    if (!lease.prepare(owner, nonce, commit)) throw new HelperError("The selected T3 thread is no longer available.");
    return { text, files, records, mentionWorkspace, nonce };
  } finally {
    lease.finish(owner);
  }
}

/** One step of a provider's sign-in as Emacs shows it. A terminal's output is left out: it cannot be used there. */
function providerAuthView(state: ProviderAuthState) {
  const interaction = state.interaction ?? null;
  const view = {
    phase: state.phase, flowId: state.flowId, message: state.message,
    url: interaction && "url" in interaction ? interaction.url : state.authorizationUrl,
    methods: (state.methods ?? []).map(({ id, name, description, accountEmail }) => ({ id, name, description, accountEmail })),
    interaction: interaction?.type === "terminal" ? { type: interaction.type, id: interaction.id } : interaction,
  };
  return { ...view, revision: JSON.stringify(view) };
}

/** Read, wait for or change the sign-in of the provider in PARAMS; null when nothing new came in time. */
async function providerAuth(session: ConnectedSession, params: Params) {
  const { client } = session;
  const instanceId = ProviderInstanceId.make(stringParam(params, "instanceId"));
  const flow = () => ({ instanceId, flowId: stringParam(params, "flowId") });
  const call = () => {
    switch (params.action) {
      case "wait": return client[WS_METHODS.providerAuthSubscribe]({ instanceId }).pipe(
        Stream.filter((state) => providerAuthView(state).revision !== params.seen), Stream.runHead,
        Effect.timeoutOption("20 seconds"), Effect.map((state) => Option.getOrUndefined(Option.flatten(state))));
      case "start": return client[WS_METHODS.providerAuthStart]({ instanceId,
        // Whether the browser runs on the server's machine, so that the page can come back to it.
        callbackMode: params.callbackMode === "server" ? "server" : "client",
        ...(params.methodId == null ? {} : { methodId: stringParam(params, "methodId") }) });
      case "respond": return client[WS_METHODS.providerAuthRespond]({ ...flow(), interactionId: stringParam(params, "interactionId"),
        response: params.response as ProviderAuthResponse });
      case "complete": return client[WS_METHODS.providerAuthComplete]({ ...flow(), callbackUrl: stringParam(params, "callbackUrl").trim() });
      case "cancel": return client[WS_METHODS.providerAuthCancel](flow());
      case "logout": return client[WS_METHODS.providerAuthLogout]({ instanceId });
      default: throw new HelperError("Unknown T3 sign-in action.");
    }
  };
  const state = await runRpc<ProviderAuthState | undefined, unknown>(session, call()).catch((error: unknown) => {
    if (error instanceof HelperError || error instanceof DpopAuthError) throw error;
    // A setup error is written for the user and holds no code, address or token.
    throw new HelperError(tag(error) === "EnvironmentAuthorizationError" ? "This session lacks permission to manage providers."
      : tag(error) === "ProviderSetupError" && error instanceof Error && error.message ? error.message
      : "T3 could not confirm this step of the sign-in. Refresh settings before retrying.");
  });
  return state ? providerAuthView(state) : null;
}

function providerRevision(provider: ShellServerProvider) {
  return JSON.stringify([provider.instanceId, provider.driver, provider.displayName, provider.enabled]);
}

async function checkoutStatus(session: ConnectedSession, threadId: ThreadId, cwd: string) {
  const status = await runRpc(session, session.client[WS_METHODS.vcsRefreshStatus]({ cwd }),
    "Could not refresh this checkout's Git status on the server.");
  if (!("isRepo" in status)) throw new HelperError("T3 did not report this checkout's Git status.");
  const { isRepo, refName, isDefaultRef, hasUpstream, hasPrimaryRemote, aheadCount, behindCount, aheadOfDefaultCount,
    hasWorkingTreeChanges, workingTree, pr } = status;
  const actions: Array<GitStackedAction | "pull" | "init" | "publish"> = isRepo ? [] : ["init"];
  const complete = !("filesOmitted" in workingTree && workingTree.filesOmitted) &&
    (!("fileCount" in workingTree) || workingTree.fileCount === undefined || workingTree.files.length === workingTree.fileCount);
  // In a folder of a larger repository, both would take in what is outside the folder.
  const atRoot = workingTree.rootPath !== undefined && normalizeProjectPathForComparison(workingTree.rootPath) === normalizeProjectPathForComparison(cwd);
  const canCommit = hasWorkingTreeChanges && complete && workingTree.files.length > 0 && atRoot;
  if (refName) {
    if (canCommit) actions.push("commit");
    if (hasUpstream && behindCount > 0 && !aheadCount && !hasWorkingTreeChanges) actions.push("pull");
    if ((hasUpstream || hasPrimaryRemote) && !behindCount) {
      if (aheadCount > 0) actions.push("push");
      if (canCommit) actions.push("commit_push");
      if (!isDefaultRef && pr?.state !== "open") {
        if ((aheadOfDefaultCount ?? aheadCount) > 0) actions.push("create_pr");
        if (canCommit) actions.push("commit_push_pr");
      }
    }
    if (isRepo && !hasPrimaryRemote && atRoot) actions.push("publish");
  }
  // Keep the receipt small even for checkouts with thousands of changed files.
  const revision = createHash("sha256").update(JSON.stringify([threadId, cwd, isRepo, refName, isDefaultRef, hasUpstream,
    hasPrimaryRemote, aheadCount, behindCount, aheadOfDefaultCount, hasWorkingTreeChanges, workingTree,
    pr?.number, pr?.state, "refsDigest" in status ? status.refsDigest : null])).digest("hex");
  return { isRepo, refName, isDefaultRef, hasUpstream, hasPrimaryRemote, aheadCount, behindCount, aheadOfDefaultCount,
    hasWorkingTreeChanges, workingTree, pr, revision, actions, headSha: "headSha" in status ? status.headSha ?? null : null };
}

async function runGitAction(session: ConnectedSession, threadId: ThreadId, cwd: string, params: Params) {
  const action = stringParam(params, "action");
  if (action !== "pull" && !Schema.is(GitStackedAction)(action)) throw new HelperError("Unknown Git action.");
  const auth = await readAuthSession(session);
  if (!auth || !sessionGrantsScope(auth, AuthSourceControlWriteScope) ||
      ((action === "create_pr" || action === "commit_push_pr") && !sessionGrantsScope(auth, AuthOrchestrationReadScope))) {
    throw new HelperError("The T3 session does not have permission for this Git action.");
  }
  const status = await checkoutStatus(session, threadId, cwd);
  const { refName } = status;
  if (!refName || refName !== params.expectedBranch || params.revision !== status.revision ||
      !status.actions.includes(action) || selectedThreadWorkspace(session, threadId) !== cwd) {
    throw new HelperError("The checkout, branch or Git status changed. Refresh and review it again.");
  }
  const failed = "Git did not confirm completion. Check the branch and remote before trying again.";
  if (action === "pull") return runRpc(session, session.client[WS_METHODS.vcsPull]({ cwd }), failed);
  let commit;
  if (action.startsWith("commit")) {
    const paths = params.filePaths;
    const available = new Set(status.workingTree.files.map(file => file.path));
    if (!Array.isArray(paths) || !paths.length || paths.some(path => !available.has(path)) || new Set(paths).size !== paths.length) {
      throw new HelperError("Select one or more current files to commit.");
    }
    const commitMessage = stringParam(params, "commitMessage").trim();
    if (commitMessage.length > 10_000) throw new HelperError("The commit message exceeds 10,000 characters.");
    commit = { filePaths: paths, commitMessage };
  } else if (params.filePaths !== undefined || params.commitMessage !== undefined) {
    throw new HelperError("This action does not commit files.");
  }
  const actionId = randomUUID();
  const input = { actionId, cwd, action, expectedBranch: refName, ...commit, threadId,
    projectId: selectedThread(session, threadId).projection.thread.projectId };
  const last = await Effect.runPromise(session.client[WS_METHODS.gitRunStackedAction](input).pipe(Stream.runLast),
    { signal: rpcSignal(session, 120_000) }).catch(() => { throw new HelperError(failed); });
  const event = Option.getOrUndefined(last);
  if (!event || event.actionId !== actionId || event.cwd !== cwd || event.action !== action) throw new HelperError(failed);
  if (event.kind === "action_failed") {
    throw new HelperError("Git failed" + (event.phase ? " during " + event.phase : "") +
      ". Earlier steps may have completed. Check the branch and remote before retrying.");
  }
  if (event.kind !== "action_finished" || event.result.action !== action) throw new HelperError(failed);
  const { branch, commit: committed, push, pr } = event.result;
  return { branch, commit: committed, push, pr };
}

/** Start a repository in CWD, or publish the one there, if that is still what it needs. */
async function setUpRepository(session: ConnectedSession, threadId: ThreadId, cwd: string, action: "init" | "publish", params: Params) {
  const auth = await readAuthSession(session);
  if (!auth || !sessionGrantsScope(auth, AuthSourceControlWriteScope)) {
    throw new HelperError("The T3 session does not have permission for this Git action.");
  }
  const { refName, actions, headSha } = await checkoutStatus(session, threadId, cwd);
  // Not the revision: right after the first commit T3 may leave out the digest of the refs.
  if (!actions.includes(action) || refName !== (params.expectedBranch ?? null) || headSha !== (params.expectedHead ?? null) ||
      selectedThreadWorkspace(session, threadId) !== cwd) {
    throw new HelperError("The checkout or its Git status changed. Refresh and review it again.");
  }
  if (action === "publish") return publishRepository(sourceControlAccess(session), cwd, params);
  await runRpc(session, session.client[WS_METHODS.vcsInit]({ cwd }), "T3 did not confirm the new Git repository. Refresh before trying again.");
  return null;
}

/** Run RUN while no other Git action of this client works in CWD. */
async function gitWrite<T>(session: Session, cwd: string, run: () => Promise<T>): Promise<T> {
  const writes = session.gitWrites ??= new Set();
  const key = normalizeProjectPathForComparison(cwd);
  if (writes.has(key)) throw new HelperError("A Git action is already in progress in this checkout.");
  writes.add(key);
  try { return await run(); }
  finally { writes.delete(key); }
}

async function requireBranchPermission(session: ConnectedSession) {
  const auth = await readAuthSession(session);
  if (!auth || !sessionGrantsScope(auth, AuthSourceControlWriteScope) || !sessionGrantsScope(auth, AuthOrchestrationOperateScope)) {
    throw new HelperError("The T3 session does not have permission to change branches.");
  }
}

async function localCheckout(session: ConnectedSession, cwd: string) {
  const status = await runRpc(session, session.client[WS_METHODS.vcsRefreshStatus]({ cwd, localOnly: true }));
  return "isRepo" in status && status.isRepo ? { refName: status.refName, dirty: status.hasWorkingTreeChanges }
    : { refName: null, dirty: false };
}

async function switchBranch(session: ConnectedSession, cwd: string, refName: string) {
  const result = await runRpc(session, session.client[WS_METHODS.vcsSwitchRef]({ cwd, refName })).catch((error) => {
    throw new HelperError(tag(error) === "EnvironmentAuthorizationError" ? "Switching branches requires source-control:write."
      : "T3 could not switch to that branch. Check the checkout for changes or another worktree using the branch.");
  });
  if (result.refName === null) throw new HelperError("T3 did not report a branch after switching refs.");
  return result.refName;
}

function createBranch(session: ConnectedSession, cwd: string, name: string) {
  const refName = sanitizeNewRefName(name);
  if (!refName) throw new HelperError("Enter a name for the new branch.");
  return runRpc(session, session.client[WS_METHODS.vcsCreateRef]({ cwd, refName, switchRef: true })).catch((error) => {
    throw new HelperError(tag(error) === "EnvironmentAuthorizationError"
      ? "Creating a branch requires source-control:write."
      : "T3 could not create and switch to that branch. Check the ref name and current checkout.");
  });
}

function listedRef(refs: readonly VcsRef[], refName: string, params: Params): VcsRef {
  const ref = refs.find(({ name, isRemote }) => name === refName && !!isRemote === (params.remote === true));
  if (!ref) throw new HelperError("This branch is no longer listed by T3.");
  return ref;
}

/** Where REF runs for a thread or draft of the project at ROOT that is in worktree CURRENT, or null for ROOT itself. */
async function placeRef(session: ConnectedSession, root: string, ref: VcsRef, current: string | null, keepCheckout: boolean) {
  let reused = null;
  if (ref.worktreePath) {
    const claimed = await runRpc(session, session.client[WS_METHODS.vcsListRefs]({
      cwd: ref.worktreePath, query: ref.name, refKind: "local", limit: 1,
    })).catch(() => null);
    if (claimed?.refs.some(({ name, current }) => name === ref.name && current)) reused = ref.worktreePath;
  }
  const next = reused ? (workspaceRelativeFilePath(root, reused) === null ? reused : null)
    : ref.isDefault ? null : current;
  if (keepCheckout && next !== current && (!next || !current || !sameFolder(next, current))) {
    throw new HelperError("Remove workspace file mentions before changing checkouts.");
  }
  return { next, reused };
}

const workerIn = (session: Session, cwd: string) =>
  workingIn(Array.from(session.rows.values(), ({ row }) => row), cwd, (row) => threadWorkspace(session, row.id));

/** Who works in CWD, unless the user already agreed to change the branch under that very turn. */
function workerToConfirm(session: Session, cwd: string, params: Params) {
  const worker = workerIn(session, cwd);
  const turn = worker && (worker.activeRunId ?? worker.id);
  return worker && params.busy !== turn ? { working: worker.title, turn } : undefined;
}

/** Put a started thread on another branch, in the checkout that has it.  Answers {working} when someone works there. */
async function switchThreadBranch(session: ConnectedSession, threadId: ThreadId, cwd: string, params: Params) {
  const { thread } = selectedThread(session, threadId).projection;
  const { still, sameBranch } = stayPut(session, threadId);
  using _here = changeCheckout(session, cwd);
  const root = requireProject(session, thread.projectId).workspaceRoot;
  const { refs } = await readCheckoutRefs(session, cwd);
  const ref = listedRef(refs, stringParam(params, "refName"), params);
  const { next, reused } = await placeRef(session, root, ref, thread.worktreePath, params.keepCheckout === true);
  const moves = next !== thread.worktreePath;
  const row = session.rows.get(threadId)?.row;
  if (moves && row && threadRuntimeIsActive(shellRuntime(row))) throw new HelperError("Stop the current turn to switch worktrees.");
  still();
  if (reused) {
    // Nothing changes in that worktree, and nothing may until the thread is there.
    using _there = sameFolder(next ?? root, cwd) ? undefined : startIn(session, next ?? root);
    await updateThread(session, threadId, { branch: ref.name, worktreePath: next, expectedBranch: thread.branch });
    return { refName: ref.name, worktreePath: next };
  }
  await requireBranchPermission(session);
  sameBranch();
  const target = next ?? root;
  const planned = ref.isRemote ? deriveLocalBranchNameFromRemoteRef(ref.name, ref.remoteName) : ref.name;
  // While it moves, the thread is as it was or as planned.
  const elsewhere = () => {
    const now = knownThread(session, threadId);
    return now?.projectId !== thread.projectId || !([[thread.worktreePath, thread.branch], [next, planned]] as const)
      .some(([path, branch]) => now.worktreePath === path && (now.branch ?? null) === (branch ?? null));
  };
  const working = workerToConfirm(session, target, params);
  if (working) return working;
  using _there = sameFolder(target, cwd) ? undefined : changeCheckout(session, target);
  return await gitWrite(session, target, async () => {
    if (moves) {
      await updateThread(session, threadId, { branch: planned, worktreePath: next, expectedBranch: thread.branch }).catch((error) => {
        const reason = message(error, "T3 did not move this thread.");
        throw new HelperError(reason.startsWith("T3 rejected")
          ? "T3 did not move this thread. Background work keeps a thread in its worktree: wait for it, or stop it." : reason);
      });
    }
    let branch;
    try {
      if (elsewhere() || session.projects.get(thread.projectId)?.workspaceRoot !== root) throw new HelperError(MOVED);
      branch = await switchBranch(session, target, ref.name);
    } catch (error) {
      if (moves && !elsewhere()) {
        await updateThread(session, threadId, { branch: thread.branch, worktreePath: thread.worktreePath,
          expectedBranch: planned, expectedWorktreePath: next }).catch(() => {
          throw new HelperError(`${message(error, "The switch failed.")} The thread now runs in ${target}.`);
        });
      }
      throw error;
    }
    if (!moves) {
      still();
      await recordBranch(session, threadId, branch, thread.branch);
    } else if (branch !== planned) await recordBranch(session, threadId, branch, planned, { expectedWorktreePath: next });
    return { refName: branch, worktreePath: next };
  });
}

/** Give a started thread a new branch in its own checkout.  Answers {working} when someone works there. */
async function createThreadBranch(session: ConnectedSession, threadId: ThreadId, cwd: string, params: Params) {
  const { worktreePath, branch } = selectedThread(session, threadId).projection.thread;
  const { still, sameBranch } = stayPut(session, threadId);
  using _here = changeCheckout(session, cwd);
  await requireBranchPermission(session);
  sameBranch();
  const working = workerToConfirm(session, cwd, params);
  if (working) return working;
  return await gitWrite(session, cwd, async () => {
    const { refName } = await createBranch(session, cwd, stringParam(params, "refName"));
    still();
    await recordBranch(session, threadId, refName, branch);
    return { refName, worktreePath };
  });
}

function moveTarget(value: unknown): ThreadWorkspaceDestination {
  const target = value !== null && typeof value === "object" ? value as Params : {};
  switch (target.type) {
    case "project": return { type: "project", projectId: ProjectId.make(stringParam(target, "projectId")) };
    case "scratch": return { type: "scratch" };
    case "directory":
    case "project-directory": return { type: target.type, path: stringParam(target, "path").trim() };
    default: throw new HelperError("Unknown destination for this thread.");
  }
}

/** Move a thread that is still where the user saw it, while nothing else changes its checkout. */
async function relocateThread<T>(session: ConnectedSession, params: Params, unknown: string, move: (threadId: ThreadId) => Promise<T>): Promise<T> {
  const threadId = ThreadId.make(stringParam(params, "threadId"));
  const thread = knownThread(session, threadId);
  if (!thread || thread.projectId !== params.projectId || thread.worktreePath !== (params.worktreePath ?? null)) {
    throw new HelperError(MOVED);
  }
  const run = () => moveWorkspace(move(threadId), unknown);
  const cwd = threadWorkspace(session, threadId);
  if (cwd === undefined) return run();
  using _here = changeCheckout(session, cwd);
  return await gitWrite(session, cwd, run);
}

/** The answer of a call that moves a thread.  T3 writes the reasons of these refusals for users. */
const moveWorkspace = <T>(answer: Promise<T>, unknown: string): Promise<T> => answer.catch((error) => {
  throw new HelperError(error instanceof OrchestrationDispatchCommandError ? error.message
    : tag(error) === "EnvironmentAuthorizationError" ? "The T3 session does not have permission to move threads." : unknown);
});

/** Put a project checkout back on its thread's branch. */
async function restoreBranch(session: ConnectedSession, threadId: ThreadId, cwd: string, params: Params) {
  const { thread } = selectedThread(session, threadId).projection;
  if (!thread.branch || thread.worktreePath !== null) throw new HelperError("This thread's branch did not change.");
  if (thread.branch !== params.branch) throw new HelperError(`This thread now belongs on ${thread.branch}. Look at it, then try again.`);
  const { still, sameBranch } = stayPut(session, threadId);
  using _here = changeCheckout(session, cwd);
  await requireBranchPermission(session);
  const { refName, dirty } = await localCheckout(session, cwd);
  sameBranch();
  // The question the user answered was about this branch and these changes.
  if (refName !== (params.current ?? null)) throw new HelperError(`This checkout is now on ${refName ?? "no branch"}. Check it, then try again.`);
  if (dirty && params.dirty !== true) throw new HelperError("This checkout now has uncommitted changes. Try again to confirm.");
  const worker = workerIn(session, cwd);
  if (worker) {
    throw new HelperError(worker.id === threadId ? "Wait for this thread's turn to end, or stop it, before restoring its branch."
      : `"${worker.title}" is working in this checkout. Wait for its turn to end, or stop it, before restoring the branch.`);
  }
  const branch = await switchBranch(session, cwd, thread.branch);
  still();
  if (branch !== thread.branch) await recordBranch(session, threadId, branch, thread.branch);
  return { refName: branch };
}

const updateThread = (session: ConnectedSession, threadId: ThreadId,
  fields: Partial<Extract<OrchestrationV2Command, { type: "thread.metadata.update" }>>) =>
  dispatch(session, { type: "thread.metadata.update", commandId: CommandId.make(randomUUID()), threadId, ...fields });

async function workflowRuns(session: ConnectedSession) {
  const snapshot = await runRpc(session, session.client[WS_METHODS.workflowsSubscribe]({}).pipe(Stream.runHead),
    "T3 could not list the workflow runs. Check the server and session permissions.");
  if (Option.isNone(snapshot) || "_tag" in snapshot.value) throw new HelperError("The list of workflow runs ended before its first update.");
  return snapshot.value;
}

/** Run REQUEST; T3 words its refusals of workflow requests for people. */
function workflowRequest<A, E>(session: ConnectedSession, request: Effect.Effect<A, E>, failure: string): Promise<A> {
  return runRpc(session, request).catch((error: unknown) => {
    throw new HelperError(error instanceof WorkflowRequestError ? error.message : failure);
  });
}

/** Record BRANCH, which is checked out now, as the thread's in place of WAS.  T3 does so for a worktree by itself and may be first. */
const recordBranch = (session: ConnectedSession, threadId: ThreadId, branch: string, was: string | null, more: { expectedWorktreePath?: string | null } = {}) =>
  updateThread(session, threadId, { branch, expectedBranch: was, ...more }).catch((error) => {
    if (!message(error, "").startsWith("T3 rejected")) throw error;
    return updateThread(session, threadId, { branch, expectedBranch: branch, ...more });
  });

/** Stock: a prompt sent after the checkout changed branch makes that branch the thread's, unless that changed since START. */
async function adoptBranch(session: ConnectedSession, threadId: ThreadId, params: Params, start: ReturnType<typeof stayPut>) {
  start.sameBranch(params.branch ?? undefined);
  // An earlier prompt, or another client, may have recorded it.
  if (params.branch == null || knownThread(session, threadId)?.branch === params.branch) return;
  await recordBranch(session, threadId, stringParam(params, "branch"), start.branch);
}

async function scheduledTasks(session: ConnectedSession) {
  const snapshot = await runRpc(session, session.client[WS_METHODS.scheduledTasksSubscribe]({}).pipe(Stream.runHead),
    "T3 could not list scheduled tasks. Check the server and session permissions.");
  if (Option.isNone(snapshot)) throw new HelperError("The scheduled task stream ended before its first update.");
  return snapshot.value;
}

function scheduledView(task: ScheduledTask) {
  // An endpoint URL is a webhook credential. Never put it in the task buffer.
  const { webhook, id, updatedAt, createdAt, lastRunAt, nextRunAt, lastRunStatus, lastRunError,
    runCount, blockedByPolicy, createdBy, creationSource, ...editable } = task;
  return { id, updatedAt, lastRunAt, nextRunAt, lastRunStatus, lastRunError, runCount, blockedByPolicy,
    title: task.title, projectId: task.projectId, schedule: task.schedule, enabled: task.enabled,
    threadId: task.threadId, webhook: webhook !== undefined, edit: JSON.stringify(editable) };
}

// T3 writes these for the user; they hold no code, address or token.
const WRITTEN_ERRORS = new Set(["ProviderSetupError", "ServerProviderUpdateError", "ServerSelfUpdateError", "ServerNpmReleaseError",
  "ProviderMcpSignInError", "PeerLinkError", "UsageLimitSourceError"]);

function adminAccess(session: ConnectedSession): AdminAccess {
  return { client: session.client, origin: session.origin,
    auth: () => readAuthSession(session),
    server: { version: session.serverVersion ?? "", capabilities: session.capabilities ?? { repositoryIdentity: false } },
    config: () => readServerConfig(session) as ReturnType<AdminAccess["config"]>, emit,
    tasks: async () => (await scheduledTasks(session)).tasks,
    run: (request, failure, timeout) => {
      const signal = rpcSignal(session, timeout);
      return Effect.runPromise(request, { signal }).catch((error: unknown) => {
        if (error instanceof HelperError) throw error;
        const kind = tag(error);
        if (kind === "EnvironmentAuthorizationError") throw new HelperError("This session lacks permission for this.");
        if (typeof kind === "string" && WRITTEN_ERRORS.has(kind) && error instanceof Error && error.message) throw new HelperError(error.message);
        // A closing connection interrupts its requests, before its session is known to be over.
        const lost = session.lifetime.signal.aborted || kind === "RpcClientError" || kind === undefined && !signal.aborted;
        throw new HelperError(failure, lost ? "lost" : undefined);
      });
    },
    lost: (error) => error instanceof HelperError && error.code === "lost",
    fetch: (path, init, timeout) => authedFetch(session, path, { ...init, signal: rpcSignal(session, timeout) }),
    async post(path, body, schema, failure) {
      try {
        const response = await authedFetch(session, path, { method: "POST", signal: rpcSignal(session), headers: { "Content-Type": "application/json" },
          ...(body === undefined ? {} : { body: JSON.stringify(body) }) });
        if (response.ok) return Schema.decodeUnknownSync(Schema.toCodecJson(schema))(await response.json());
        const { reason } = await response.json().catch(() => ({})) as { reason?: unknown };
        throw new HelperError(reason === "current_session_revoke_not_allowed" ? "The server keeps the session you are using. Unpair Emacs to give it up."
          : response.status === 403 ? "This session lacks permission for this." : failure);
      } catch (error) {
        if (error instanceof HelperError || error instanceof DpopAuthError) throw error;
        throw new HelperError(failure);
      }
    },
    reaches: (url, environmentId) => fetchDescriptor(url, rpcSignal(session, 8_000)).then((found) => found.environmentId === environmentId, () => false),
    error: (text) => new HelperError(text) };
}

function pullRequestAccess(session: ConnectedSession) {
  if (!session.pullRequests) throw new HelperError("This server does not support pull requests.");
  return { client: session.client,
    run: <A, E>(request: Effect.Effect<A, E>, timeout?: number) => Effect.runPromise(request, { signal: rpcSignal(session, timeout) }),
    // A large diff takes longer than a request that is only acknowledged.
    fetch: (path: string, init: RequestInit) => authedFetch(session, path, { ...init, signal: rpcSignal(session, 60_000) }),
    folder: (cwd: string) => folderInRepository(session, cwd), error: (text: string, code?: string) => new HelperError(text, code) };
}

const fileAccess = (session: ConnectedSession) => ({ client: session.client,
  run: <A, E>(request: Effect.Effect<A, E>, failure?: string) => runRpc(session, request, failure),
  error: (text: string, code?: string) => new HelperError(text, code) });
const sourceControlAccess = (session: ConnectedSession): IssueAccess => ({
  client: session.client, run: (request, timeout) => Effect.runPromise(request, { signal: rpcSignal(session, timeout) }),
  error: (text, code) => new HelperError(text, code) });

function issueAccess(session: ConnectedSession): IssueAccess {
  if (!session.issues) throw new HelperError("This server does not support issues.");
  return sourceControlAccess(session);
}

const linkIssue = async (session: ConnectedSession, threadId: ThreadId, ref: IssueRef) =>
  dispatch(session, { type: "thread.issue.link", commandId: CommandId.make(randomUUID()), threadId, ...await issueLink(issueAccess(session), ref) });

const threadProject = (session: ConnectedSession, threadId: ThreadId) =>
  session.details.get(threadId)?.projection?.thread.projectId ?? session.rows.get(threadId)?.row.projectId;

async function handle(method: unknown, params: Params) {
  switch (method) {
    case "connect": {
      if (stringParam(params, "url").startsWith("ssh:")) return connectOverSsh(stringParam(params, "url"), params);
      const origin = endpoint(stringParam(params, "url"), params.allowHttp === true);
      const authMode = params.authMode === "pairing" ? "pairing" : "bearer";
      if (authMode === "pairing") {
        const authDir = stringParam(params, "authDir").trim();
        if (!authDir) throw new HelperError("Enter an auth storage directory.");
        const record = await readAuthRecord(authDir, origin);
        if (record === null) {
          throw new HelperError("This T3 server is not paired yet. Run M-x t3-shell-pair.", "unpaired");
        }
        if (record.accessToken === null) {
          throw new HelperError("The paired T3 session expired or was revoked. Re-pair with M-x t3-shell-pair.", "re-pair");
        }
        return connect(origin, {
          kind: "dpop",
          authDir,
          record,
          privateKey: createPrivateKey(record.privateKeyPem),
        });
      }
      return connect(origin, { kind: "bearer", token: stringParam(params, "token").trim() });
    }
    case "pair": {
      const pairingUrl = typeof params.pairingUrl === "string" ? params.pairingUrl : undefined;
      const rawUrl = typeof params.url === "string" ? params.url : undefined;
      const code = typeof params.code === "string" ? params.code : undefined;
      const { origin: parsedOrigin, credential } = parsePairingInput({ pairingUrl, url: rawUrl, code });
      const safeOrigin = endpoint(parsedOrigin, params.allowHttp === true);
      const authDir = stringParam(params, "authDir").trim();
      if (!authDir) throw new HelperError("Enter an auth storage directory.");
      const clientLabel = typeof params.clientLabel === "string" ? params.clientLabel.trim() : undefined;

      const record = await pairServer({ origin: safeOrigin, address: safeOrigin, credential, authDir, ...(clientLabel ? { clientLabel } : {}) });
      // New authorization need not grant access to the old threads, even on
      // the same environment. Do not restore old projection/replay cursors.
      if (active?.origin === safeOrigin) disconnect(active, "T3 pairing replaced.");
      savedThreads = savedThreads.filter((cursor) => cursor.origin !== safeOrigin);
      return {
        origin: safeOrigin,
        environmentId: record.environmentId,
        expiresAtEpochMs: record.expiresAtEpochMs,
        thumbprint: record.thumbprint,
      };
    }
    case "unpair": {
      const host = sshHost(stringParam(params, "url"));
      const origin = host ? sshAddress(host) : endpoint(stringParam(params, "url"), true);
      const authDir = stringParam(params, "authDir").trim();
      if (!authDir) throw new HelperError("Enter an auth storage directory.");
      const session = active && (active.auth.kind === "dpop" ? active.auth.record.origin : active.origin) === origin ? active : undefined;
      const thumbprint = session?.auth.kind === "dpop" ? session.auth.record.thumbprint : undefined;
      const removed = await deleteAuthRecord(authDir, origin, thumbprint);
      if (session) disconnect(session, "Unpaired from T3.", "unpaired");
      if (tunnel?.address === origin) closeTunnel();
      savedThreads = savedThreads.filter((cursor) => cursor.origin !== origin);
      return { origin, removed };
    }
    case "ssh-stop": {
      const host = sshHost(stringParam(params, "url"));
      if (!host) throw new HelperError("T3 Shell reaches this server without SSH.");
      await stopRemoteServer(host, AbortSignal.timeout(60_000)).catch((error) => { throw sshError(error); });
      return null;
    }
    case "ssh-forward": {
      // A page the host serves only to itself, such as a development server.
      const host = sshHost(stringParam(params, "url"));
      const page = new URL(stringParam(params, "page"));
      if (!host || !tunnel?.open()) throw new HelperError("Not connected over SSH.");
      const port = Number(page.port || (page.protocol === "https:" ? 443 : 80));
      const target = page.hostname === "0.0.0.0" ? "127.0.0.1" : page.hostname === "[::]" ? "[::1]" : page.hostname;
      const key = `${target}:${port}`;
      let forward = await previewForwards.get(key)?.catch(() => undefined);
      if (!forward?.open()) {
        const opening = forwardPort(host, target, port, AbortSignal.timeout(60_000), port);
        previewForwards.set(key, opening);
        forward = await opening.catch((error) => { throw sshError(error); });
      }
      page.hostname = page.hostname === "localhost" ? "localhost" : "127.0.0.1";
      page.port = String(forward.port);
      return { url: page.toString() };
    }
    case "renew-auth": {
      const session = attached();
      if (session.auth.kind !== "dpop") {
        throw new HelperError("Only paired DPoP sessions support access token renewal.");
      }
      await ensureDpopToken(session, { force: true, signal: rpcSignal(session) });
      return {
        expiresAtEpochMs: session.auth.record.expiresAtEpochMs,
        thumbprint: session.auth.record.thumbprint,
      };
    }
    case "set-token": {
      const session = attached();
      if (session.auth.kind !== "bearer") {
        throw new HelperError("This T3 server uses pairing authentication. Run M-x t3-shell-pair to re-pair.");
      }
      const token = stringParam(params, "token").trim();
      if (!token) throw new HelperError("Enter a session token.");
      session.auth.token = token;
      return { updated: true };
    }
    case "helper-info":
      return helperMeta();
    case "detach": {
      const session = active;
      active = undefined;
      if (session !== undefined) closeSession(session, "Detached from T3.");
      connection("disconnected");
      return null;
    }
    case "projects": {
      const session = attached();
      const { scratchWorkspaceRoot } = await readProjectConfig(session);
      const grouping = groupingPreferences(params);
      const environmentId = session.environmentId!;
      return Array.from(session.projects.values(), (project) => {
        const scratch = scratchProject(project, scratchWorkspaceRoot);
        return { ...project, scratch, archived: project.archivedAt != null,
          physicalKey: derivePhysicalProjectKeyFromPath(environmentId, project.workspaceRoot),
          groupKey: projectGroupKey(project, environmentId, scratch, grouping) };
      });
    }
    case "preferences":
    case "preference-save":
    case "provider-enable": {
      const session = attached();
      const config = await readServerConfig(session);
      const settings = preferenceRows(config.settings, { ...session.capabilities, threadGroups: session.threadGroups === true });
      const places = modelPlaces(config.settings, config.providers as readonly ServerProvider[]);
      if (method === "preferences") {
        const programs = await providerPrograms(adminAccess(session), config.providers as readonly ServerProvider[], config.settings.providerInstances);
        return {
        settings,
        providers: config.providers.map(provider => ({
          instanceId: provider.instanceId, displayName: provider.displayName, enabled: provider.enabled,
          installed: provider.installed, version: provider.version, status: provider.status, auth: provider.auth.status,
          revision: providerRevision(provider),
          models: provider.models.map(model => ({ name: model.name, model: model.slug, ...places.get(model) })),
          mcpFailures: mcpFailures(provider, config.settings),
          canSignIn: provider.enabled && provider.installed && provider.setup?.canAuthenticate === true,
          canSignOut: provider.auth.status === "authenticated" && (provider.auth.canLogout ?? provider.setup?.canAuthenticate) === true,
          // These are checked with a stored key, so nobody "signs in".
          usesKey: provider.auth.type === "gemini-api-key" || provider.auth.type === "agent-platform",
          program: programs.get(provider.instanceId),
        })),
        };
      }
      const auth = await readAuthSession(session);
      const failure = "T3 did not confirm the change. Refresh settings before retrying.";
      if (method === "provider-enable") {
        const provider = config.providers.find(item => item.instanceId === params.instanceId);
        if (!provider || params.revision !== providerRevision(provider)) {
          throw new HelperError("The provider changed. Refresh settings first.");
        }
        if (!auth || !sessionGrantsScope(auth, AuthProvidersManageScope)) {
          throw new HelperError("This session lacks permission to manage providers.");
        }
        if (typeof params.enabled !== "boolean") throw new HelperError("Choose enabled or disabled.");
        const { instanceId, driver } = provider;
        const current = Object.hasOwn(config.settings.providerInstances, instanceId)
          ? config.settings.providerInstances[instanceId] : undefined;
        if (current && current.driver !== driver) throw new HelperError("The provider driver changed. Refresh settings first.");
        const instance = { ...current, driver, enabled: params.enabled };
        // Some drivers also store the switch inside their opaque configuration.
        if (instance.config && typeof instance.config === "object" && "enabled" in instance.config &&
            typeof instance.config.enabled === "boolean") {
          instance.config = { ...instance.config, enabled: params.enabled };
        }
        if (params.enabled && !resolveProjectProviderInstanceEnabled({
          providerInstances: { [instanceId]: instance }, projectSettingsOverrides: {},
        }, null, instanceId)) throw new HelperError("This driver cannot be enabled here.");
        await runRpc(session, session.client[WS_METHODS.serverUpdateSettings]({ patch: {},
          providerInstanceMutation: { operation: "upsert", instanceId, instance } }), failure);
      } else {
        const row = settings.find(item => item.key === params.key);
        if (!row) throw new HelperError("Unsupported server preference.");
        if (params.revision !== row.revision) throw new HelperError("The setting changed. Refresh settings first.");
        if (params.value === undefined) throw new HelperError("Missing preference value.");
        let patch;
        try {
          patch = Schema.decodeUnknownSync(ClientServerSettingsPatch)(preferencePatch(config.settings, row.key, params.value), { onExcessProperty: "error" });
        } catch {
          throw new HelperError("Invalid value for " + row.label + ".");
        }
        if (!auth || requiredScopesForServerSettingsPatch(patch).some(scope => !sessionGrantsScope(auth, scope))) {
          throw new HelperError("This session lacks permission to change this setting.");
        }
        await runRpc(session, session.client[WS_METHODS.serverUpdateSettings]({ patch }), failure);
      }
      return null;
    }
    case "model-favorite": {
      const session = attached();
      const { providers, settings } = await readServerConfig(session);
      const provider = providers.find(({ instanceId }) => instanceId === params.instanceId);
      const model = provider?.models.find(({ slug }) => slug === params.model);
      if (!provider || !model) throw new HelperError("T3 no longer lists this model.");
      const patch = { setModelFavorites: modelFavoriteChanges(providers as readonly ServerProvider[], resolveModelPreferences(settings).favorites,
        { provider: provider.instanceId, model: model.slug }, params.favorite === true) };
      const auth = await readAuthSession(session);
      if (!auth || requiredScopesForServerSettingsPatch(patch).some((scope) => !sessionGrantsScope(auth, scope))) {
        throw new HelperError("This session lacks permission to change favorite models.");
      }
      await runRpc(session, session.client[WS_METHODS.serverUpdateSettings]({ patch }),
        "T3 did not confirm the change. Check the model list before retrying.");
      return null;
    }
    case "provider-auth": return providerAuth(attached(), params);
    case "previews": {
      const session = attached();
      const projectId = optionalProjectId(params);
      const choices = new Map<string, { name: string; pid?: number; port?: number }>();
      if (projectId) {
        const { settings } = await readServerConfig(session);
        for (const script of resolveProjectScripts(settings, requireProject(session, projectId))) {
          if (script.previewUrl) choices.set(script.previewUrl, { name: script.name });
        }
      }
      const snapshot = await runRpc(session, session.client[WS_METHODS.subscribeDiscoveredLocalServers]({}).pipe(Stream.runHead),
        "Could not discover preview servers. Use a prefix argument to enter a URL.");
      for (const server of Option.getOrUndefined(snapshot)?.servers ?? []) {
        const owner = server.agent?.threadId ?? server.terminal?.threadId;
        if (owner && owner !== params.threadId) continue;
        choices.set(server.url, { name: choices.get(server.url)?.name ?? server.processName ?? "Local server",
          // Only what this thread started is this thread's to stop.
          ...(owner && server.pid !== null && session.localServerStop ? { pid: server.pid, port: server.port } : {}) });
      }
      return Array.from(choices, ([url, choice]) => ({ url, ...choice }));
    }
    case "preview-stop": {
      const session = attached();
      await runRpc(session, session.client[WS_METHODS.previewStopLocalServer]({ pid: numberParam(params, "pid"), port: numberParam(params, "port") }))
        .catch((error: unknown) => {
          throw new HelperError(error instanceof PreviewStopLocalServerError ? error.message
            : "T3 could not stop this server. Check terminal:operate access.");
        });
      return null;
    }
    case "browser-tabs":
      return browserTabs(attached(), ThreadId.make(stringParam(params, "threadId")));
    case "browser-watch":
      return watchBrowser(attached(), params);
    case "browser-watch-update": {
      browserWatches.get(stringParam(params, "subscriptionId"))?.watch.update({
        ...(typeof params.paused === "boolean" ? { paused: params.paused } : {}),
        ...(params.maxWidth === undefined ? {} : { maxWidth: numberParam(params, "maxWidth") }),
        ...(params.maxHeight === undefined ? {} : { maxHeight: numberParam(params, "maxHeight") }),
      });
      return null;
    }
    case "browser-unwatch":
      removeBrowserWatch(stringParam(params, "subscriptionId"));
      return null;
    case "project-scripts":
    case "project-scripts-save": {
      const session = attached();
      const id = ProjectId.make(stringParam(params, "projectId"));
      const project = requireProject(session, id);
      const { settings } = await readServerConfig(session);
      const scripts = resolveProjectScripts(settings, project);
      const current = settings.projectSettingsOverrides[id] ?? {};
      const revision = JSON.stringify([scripts, current]);
      if (method === "project-scripts") return { scripts, revision, edit: JSON.stringify(scripts) };
      if (params.revision !== revision) throw new HelperError("Project scripts or overrides changed. Reopen the editor.");
      const updated = Schema.decodeUnknownSync(Schema.Array(ProjectScript))(params.value, { onExcessProperty: "error" });
      if (new Set(updated.map(item => item.id)).size !== updated.length) throw new HelperError("Use a different ID for each script.");
      const patch = Schema.decodeUnknownSync(ClientServerSettingsPatch)({
        projectSettingsOverrides: { [id]: { ...current, defaultProjectScripts: updated } },
      }, { onExcessProperty: "error" });
      const auth = await readAuthSession(session);
      if (!auth || requiredScopesForServerSettingsPatch(patch).some(scope => !sessionGrantsScope(auth, scope))) {
        throw new HelperError("The T3 session does not permit saving scripts.");
      }
      await runRpc(session, session.client[WS_METHODS.serverUpdateSettings]({ patch }), "T3 could not save project scripts.");
      return null;
    }
    case "workflows": {
      const session = attached();
      const { settings } = await readServerConfig(session);
      if (settings.workflowsEnabled !== true) return { enabled: false };
      const [snapshot, definitions] = await Promise.all([workflowRuns(session),
        // The folder needs filesystem:read, which the runs do not.
        runRpc(session, session.client[WS_METHODS.workflowsGetDefinition]({})).catch(() => null)]);
      return { enabled: true, ...workflowsView(snapshot, definitions) };
    }
    case "workflow-run": {
      const session = attached();
      const runId = stringParam(params, "runId");
      const [snapshot, detail] = await Promise.all([workflowRuns(session),
        workflowRequest(session, session.client[WS_METHODS.workflowsGet]({ runId }), "T3 could not read this workflow run.")]);
      return workflowRunView(snapshot, detail);
    }
    case "workflow-answer": {
      const session = attached();
      const reason = typeof params.reason === "string" ? params.reason.trim() : "";
      await workflowRequest(session, session.client[WS_METHODS.workflowsAnswer]({ runId: stringParam(params, "runId"),
        name: stringParam(params, "name"), choice: stringParam(params, "choice"), ...(reason ? { reason } : {}) }),
        "T3 could not confirm the answer. Refresh the run before you answer again.");
      return null;
    }
    case "workflow-resume":
    case "workflow-cancel": {
      const session = attached();
      const runId = stringParam(params, "runId");
      await workflowRequest(session, session.client[method === "workflow-resume" ? WS_METHODS.workflowsResume : WS_METHODS.workflowsCancel]({ runId }),
        `T3 could not confirm the ${method === "workflow-resume" ? "resume" : "cancellation"}. Refresh the run before you try again.`);
      return null;
    }

    case "scheduled-tasks": {
      const result = await scheduledTasks(attached());
      return { tasks: result.tasks.map(scheduledView), timeZone: result.timeZone };
    }
    case "scheduled-save":
    case "scheduled-enable":
    case "scheduled-delete":
    case "scheduled-run": {
      const session = attached();
      const id = params.id;
      const existing = id == null ? undefined : (await scheduledTasks(session)).tasks.find(task => task.id === id);
      if ((id != null || method !== "scheduled-save") && (!existing || existing.updatedAt !== params.revision)) {
        throw new HelperError("This scheduled task changed or was deleted. Refresh before editing.");
      }
      const failed = "The task change was not acknowledged. Refresh before retrying.";
      if (method === "scheduled-save") {
        if (!params.value || typeof params.value !== "object" || Array.isArray(params.value)) throw new HelperError("Expected a task object.");
        if ("id" in params.value || "commandId" in params.value || "requireExisting" in params.value) {
          throw new HelperError("Task identity is fixed by the editor.");
        }
        const input = Schema.decodeUnknownSync(ScheduledTaskUpsertInput)({ ...params.value,
          commandId: CommandId.make(randomUUID()), ...(existing && { id: existing.id, requireExisting: true }) },
          { onExcessProperty: "error" });
        if (input.schedule.type === "once" && !session.scheduling?.once) throw new HelperError("One-time tasks are unavailable here.");
        if (input.threadMode && !session.scheduling?.modes) throw new HelperError("Thread modes are unavailable here.");
        if ("gateScript" in input && !session.scheduling?.gate) throw new HelperError("Gate scripts are unavailable here.");
        requireProject(session, input.projectId);
        return scheduledView((await runRpc(session, session.client[WS_METHODS.scheduledTasksUpsert](input), failed)).task);
      }
      if (!existing) throw new HelperError("Select an existing task.");
      const target = { id: existing.id };
      if (method === "scheduled-delete") return runRpc(session, session.client[WS_METHODS.scheduledTasksDelete](target), failed);
      if (existing.blockedByPolicy && (method === "scheduled-run" || params.enabled === true)) throw new HelperError(existing.blockedByPolicy);
      if (method === "scheduled-run") {
        return scheduledView((await runRpc(session, session.client[WS_METHODS.scheduledTasksRunNow](target), failed)).task);
      }
      if (typeof params.enabled !== "boolean") throw new HelperError("Select enabled or disabled.");
      return scheduledView((await runRpc(session, session.client[WS_METHODS.scheduledTasksSetEnabled]({
        ...target, enabled: params.enabled }), failed)).task);
    }
    case "issue-list":
    case "issue-detail":
    case "issue-comments":
    case "issue-state":
    case "issue-comment": {
      const session = attached();
      if (!session.issues) throw new HelperError("This server does not support issues.");
      if (method === "issue-list") {
        const input = Schema.decodeUnknownSync(IssueListInput)(params);
        return runRpc(session, session.client[WS_METHODS.issuesList](input), "Could not list issues on this server.");
      }
      const ref = Schema.decodeUnknownSync(IssueRef)(params);
      if (method === "issue-detail") {
        const input = { ...ref, refresh: true };
        const [detail, auth] = await Promise.all([runRpc(session, session.client[WS_METHODS.issuesDetail](input), "Could not read this issue."),
          readAuthSession(session)]);
        return issuePage(issueAccess(session), detail, session.issueLinkedThreads === true, auth !== null && sessionGrantsScope(auth, AuthSourceControlWriteScope));
      }
      if (method === "issue-comments") {
        const input = Schema.decodeUnknownSync(IssueCommentsPageInput)(params);
        return runRpc(session, session.client[WS_METHODS.issuesComments](input), "Could not load older comments.");
      }
      if (method === "issue-comment") {
        const input = Schema.decodeUnknownSync(IssueCommentInput)({ ...ref, body: stringParam(params, "body"),
          ...(params.audience === undefined ? {} : { audience: params.audience }) }, { onExcessProperty: "error" });
        await runRpc(session, session.client[WS_METHODS.issuesComment](input), "Comment not acknowledged. Refresh before trying again.");
      } else {
        const input = Schema.decodeUnknownSync(IssueSetStateInput)(params);
        await runRpc(session, session.client[WS_METHODS.issuesSetState](input), "Issue change not acknowledged. Refresh before trying again.");
      }
      return null;
    }
    case "thread-pr-link":
    case "thread-pr-unlink":
    case "thread-pr-watch": {
      const session = attached();
      const target = { commandId: CommandId.make(randomUUID()), threadId: ThreadId.make(stringParam(params, "threadId")) };
      if (method === "thread-pr-link") {
        const projectId = threadProject(session, target.threadId);
        const resolved = resolvePullRequestLink(stringParam(params, "reference"),
          projectId == null ? null : session.projects.get(projectId)?.repositoryIdentity);
        if ("error" in resolved) throw new HelperError(resolved.error);
        return dispatch(session, { ...target, type: "thread.pull-request.link", ...resolved.link });
      }
      const key = Schema.decodeUnknownSync(ThreadPullRequestKey)(params);
      if (method === "thread-pr-unlink") return dispatch(session, { ...target, type: "thread.pull-request.unlink", ...key });
      if (!session.threadPullRequestWatch) throw new HelperError("This T3 server cannot watch pull requests.");
      return dispatch(session, { ...target, type: "thread.pull-request.watch", ...key, watching: params.watching === true });
    }
    case "thread-issue-link": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const access = issueAccess(session);
      const ref = params.issue === undefined
        ? await resolveIssueReference(access, stringParam(params, "reference"), session.environmentId!, session.projects, threadProject(session, threadId))
        : Schema.decodeUnknownSync(IssueRef)(params.issue);
      return linkIssue(session, threadId, ref);
    }
    case "thread-issue-unlink":
      return dispatch(attached(), { type: "thread.issue.unlink", commandId: CommandId.make(randomUUID()),
        threadId: ThreadId.make(stringParam(params, "threadId")), ...Schema.decodeUnknownSync(ThreadIssueKey)(params) });
    case "pr-list":
    case "pr-detail":
    case "pr-comment": {
      const session = attached();
      if (!session.pullRequests) throw new HelperError("This server does not support pull requests.");
      if (method === "pr-list") {
        const input = Schema.decodeUnknownSync(PullRequestListInput)(params);
        return runRpc(session, session.client[WS_METHODS.pullRequestsList](input), "Could not list pull requests on this server.");
      }
      const ref = Schema.decodeUnknownSync(PullRequestRef)(params);
      if (method === "pr-detail") {
        const detail = await runRpc(session, session.client[WS_METHODS.pullRequestsDetail](ref), "Could not read this pull request.");
        const activity = await runRpc(session, session.client[WS_METHODS.pullRequestsActivity](ref)).catch(() => null);
        return pullRequestPage(detail, activity);
      }
      const input = Schema.decodeUnknownSync(PullRequestCommentInput)({ ...ref, body: stringParam(params, "body") });
      await runRpc(session, session.client[WS_METHODS.pullRequestsComment](input),
        "Comment not acknowledged. Refresh before trying again.");
      return null;
    }
    case "usage": {
      const session = attached();
      const input = Schema.decodeUnknownSync(UsageSummaryInput)({
        sinceDay: stringParam(params, "sinceDay"), untilDay: stringParam(params, "untilDay"),
        timeZone: params.timeZone ?? Intl.DateTimeFormat().resolvedOptions().timeZone,
        resolution: "day", awaitRefresh: true,
      });
      const [summary, config] = await Promise.all([
        runRpc(session, session.client[WS_METHODS.serverGetUsageSummary](input).pipe(Effect.mapError((error) =>
          new HelperError(tag(error) === "EnvironmentAuthorizationError" ? "This session lacks permission to read usage (diagnostics:read)."
            : "T3 could not read usage for this date range.")))),
        readServerConfig(session),
      ]);
      return { ...summary, ...await usageLimits(adminAccess(session), session.environmentId!, config.providers as readonly ServerProvider[]) };
    }
    case "project-settings":
    case "project-settings-preflight":
    case "project-settings-save": {
      const session = attached();
      if (!Array.isArray(params.projectIds) || params.projectIds.length === 0 ||
          !params.projectIds.every((id) => typeof id === "string")) {
        throw new HelperError("Select at least one T3 checkout.");
      }
      const ids = Array.from(new Set<string>(params.projectIds)).sort().map((id) => ProjectId.make(id));
      for (const id of ids) requireProject(session, id);
      const { settings } = await readServerConfig(session);
      const snapshot = (all: typeof settings.projectSettingsOverrides) => {
        const entries = ids.map((id) => [id, all[id] ?? {}] as const);
        const common = Object.fromEntries(Object.entries(entries[0]![1]).filter(([name, value]) =>
          entries.every(([, entry]) => isDeepStrictEqual(value, (entry as Record<string, unknown>)[name]))));
        return { entries, baseline: JSON.stringify(common), revision: JSON.stringify(entries) };
      };
      const current = snapshot(settings.projectSettingsOverrides);
      if (method === "project-settings") return { baseline: current.baseline, revision: current.revision };
      if (params.revision !== current.revision) {
        throw new HelperError("Project settings changed on the server. Reopen the editor before saving.");
      }
      const baseline = JSON.parse(stringParam(params, "baseline")) as Record<string, unknown>;
      if (params.overrides === null || typeof params.overrides !== "object" || Array.isArray(params.overrides)) {
        throw new HelperError("Project overrides must be a JSON object.");
      }
      const proposed = params.overrides as Record<string, unknown>;
      const changes = Object.fromEntries(Object.entries(proposed).filter(([name, value]) =>
        !Object.hasOwn(baseline, name) || !isDeepStrictEqual(value, baseline[name])));
      const removed = Object.keys(baseline).filter((name) => !Object.hasOwn(proposed, name));
      if (Object.keys(changes).length === 0 && removed.length === 0) {
        return { baseline: current.baseline, revision: current.revision };
      }
      let patch;
      try {
        const updates = current.entries.map(([id, entry]) => {
          const next: Record<string, unknown> = { ...entry, ...changes };
          for (const name of removed) delete next[name];
          return [id, Object.keys(next).length === 0 ? null : next];
        });
        patch = Schema.decodeUnknownSync(ClientServerSettingsPatch)(
          { projectSettingsOverrides: Object.fromEntries(updates) }, { onExcessProperty: "error" });
      } catch {
        throw new HelperError("The overrides do not match T3's project settings schema.");
      }
      if (method === "project-settings-preflight") {
        const auth = await readAuthSession(session);
        if (!auth || requiredScopesForServerSettingsPatch(patch).some((scope) => !sessionGrantsScope(auth, scope))) {
          throw new HelperError("The T3 session does not permit saving these project settings.");
        }
        return null;
      }
      const updated = await runRpc(session, session.client[WS_METHODS.serverUpdateSettings]({ patch }),
        "T3 did not save project settings. Check the session's settings permissions.");
      const saved = snapshot(updated.projectSettingsOverrides);
      return { baseline: saved.baseline, revision: saved.revision };
    }
    case "clone-watch": {
      const session = attached();
      if (!session.watchingClones) {
        session.watchingClones = true;
        void Effect.runPromise(session.client[WS_METHODS.subscribeProjectClones]({}).pipe(
          Stream.runForEach((clones) => Effect.sync(() => {
            session.cloneFrame = { event: "project-clones", clones: clones.map(
              ({ projectId, destinationPath, phase, stage, percent, stalled }) =>
                ({ projectId, destinationPath, phase, stage, percent, stalled })) };
            emit(session.cloneFrame);
          })),
        ), { signal: session.lifetime.signal }).catch(() => {
          if (!session.lifetime.signal.aborted) emit({ event: "project-clones", error: "Could not read T3 clone progress." });
        }).finally(() => { session.watchingClones = false; });
      } else if (session.cloneFrame) emit(session.cloneFrame);
      return null;
    }
    case "clone-hosts": {
      const session = attached();
      const discovery = await runRpc(session, session.client[WS_METHODS.serverDiscoverSourceControl]({}),
        "T3 could not discover source-control hosts.");
      return discovery.sourceControlProviders.map(({ kind, label, status, auth }) => ({ kind, label, status, auth: auth.status }));
    }
    case "clone-lookup": {
      const session = attached();
      const input = Schema.decodeUnknownSync(SourceControlRepositoryLookupInput)({ provider: params.provider, repository: params.repository });
      const result = await runRpc(session, session.client[WS_METHODS.sourceControlLookupRepository](input),
        "T3 could not look up this repository. Check the full owner/repository name and the host credentials configured on the server.");
      return { name: result.nameWithOwner, remote: getDefaultCloneUrl(result) };
    }
    case "clone-start": {
      const session = attached();
      const result = await startProjectClone(session, stringParam(params, "remote"),
        stringParam(params, "destination"), stringParam(params, "title"));
      return { projectId: result.projectId };
    }
    case "clone-cancel":
    case "clone-retry": {
      const session = attached();
      return runRpc(session, session.client[method === "clone-cancel" ? WS_METHODS.projectCloneCancel : WS_METHODS.projectCloneRetry]({
        projectId: ProjectId.make(stringParam(params, "projectId")),
      }),
        "T3 did not accept the clone action.");
    }
    case "session-scan": {
      const session = attached();
      return runRpc(session, session.client[WS_METHODS.agentSessionsScan]({}),
        "T3 could not scan provider session history.");
    }
    case "session-import": {
      const session = attached();
      const path = stringParam(params, "path");
      const key = normalizeProjectPathForComparison(path);
      const signal = rpcSignal(session);
      const requestedId = optionalProjectId(params);
      let project = requestedId !== undefined ? requireProject(session, requestedId)
        : Array.from(session.projects.values()).find(({ workspaceRoot }) => normalizeProjectPathForComparison(workspaceRoot) === key);
      if (!project) {
        project = await Effect.runPromise(session.client[WS_METHODS.projectsMutate]({
          type: "project.create", commandId: CommandId.make(randomUUID()), projectId: ProjectId.make(randomUUID()),
          title: stringParam(params, "title"), workspaceRoot: path, createWorkspaceRootIfMissing: false,
        }), { signal }).catch(() => {
          throw new HelperError("T3 did not confirm registration of the discovered project. Refresh and scan again.");
        });
        if (!session.projects.has(project.id)) session.projects.set(project.id, project);
      }
      const projectId = project.id;
      return Effect.runPromise(session.client[WS_METHODS.agentSessionsImport]({ projectId, expectedWorkspaceRoot: path })
        .pipe(Effect.mapError((error) => new HelperError(tag(error) === "AgentSessionImportProjectChangedError"
          ? "The project changed directories. Scan again before importing its history."
          : "T3 could not import the project's sessions. Check the project and orchestration:operate grant."))),
        { signal }).then((result) => ({ ...result, projectId }));
    }
    case "acp-instances": {
      // ACP registry instances and what their agent advertised, as the stock provider settings show.
      const session = attached();
      return (await readServerConfig(session)).providers.filter((provider) => provider.driver === "acpRegistry")
        .map(({ instanceId, displayName, enabled, status, nativeSessions }) =>
          ({ instanceId, displayName: displayName ?? null, enabled, status, nativeSessions: nativeSessions ?? null }));
    }
    case "acp-sessions":
    case "acp-session-import":
    case "acp-session-delete": {
      const session = attached();
      const instanceId = ProviderInstanceId.make(stringParam(params, "instanceId"));
      const projectId = requireProject(session, ProjectId.make(stringParam(params, "projectId"))).id;
      const optionalText = (key: string) => typeof params[key] === "string" && params[key].trim() !== ""
        ? params[key] as string : null;
      const fallback = method === "acp-sessions" ? "T3 could not list the ACP agent's sessions."
        : method === "acp-session-import" ? "T3 could not import the ACP session." : "T3 could not delete the ACP session.";
      const call = method === "acp-sessions"
        ? session.client[WS_METHODS.serverListAcpRegistrySessions]({ instanceId, projectId,
          ...(optionalText("cursor") === null ? {} : { cursor: optionalText("cursor")! }) })
        : method === "acp-session-import"
          ? session.client[WS_METHODS.serverImportAcpRegistrySession]({ instanceId, projectId,
            sessionId: stringParam(params, "sessionId"), title: optionalText("title"), updatedAt: optionalText("updatedAt") })
          : session.client[WS_METHODS.serverDeleteAcpRegistrySession]({ instanceId, projectId,
            sessionId: stringParam(params, "sessionId") });
      // Every call spawns the agent; an import also reads the whole session back.
      return Effect.runPromise((call as Effect.Effect<unknown, unknown>).pipe(Effect.mapError((error) =>
        new HelperError(tag(error) === "AcpRegistryOperationError" && typeof (error as Error).message === "string"
          ? (error as Error).message
          : tag(error) === "EnvironmentAuthorizationError" ? `${fallback} Check the session's orchestration grants.` : fallback))),
      { signal: rpcSignal(session, 150_000) });
    }
    case "project-browse": {
      const session = attached();
      const path = stringParam(params, "path");
      return runRpc(session, session.client[WS_METHODS.filesystemBrowse]({ partialPath: path }),
        "T3 could not browse this folder. Check the server-side path and filesystem:read scope.");
    }
    case "thread-move-workspace": {
      const session = attached();
      const target = moveTarget(params.target);
      return relocateThread(session, params, "T3 could not confirm the move. Check the thread's project before retrying.",
        (threadId) => runRpc(session, session.client[WS_METHODS.threadsMoveWorkspace]({ threadId, target })));
    }
    case "project-promote": {
      const session = attached();
      const { projectId } = await relocateThread(session, params, "T3 could not confirm project creation. Refresh the project list before retrying.",
        (threadId) => runRpc(session, session.client[WS_METHODS.projectsCreateFromThread]({ threadId })));
      return { id: projectId };
    }
    case "project-create": {
      const session = attached();
      const result = await runRpc(session, session.client[WS_METHODS.projectsCreateNew]({ name: stringParam(params, "title").trim() }),
        "T3 could not confirm project creation. Refresh the project list before retrying.");
      return { id: result.projectId, ...("commitError" in result ? { commitError: result.commitError } : {}) };
    }
    case "project-group-preflight": {
      const session = attached();
      if (params.organize === true && session.projectOrganization !== true) {
        throw new HelperError("This T3 server does not support project pinning or archiving.");
      }
      const auth = await readAuthSession(session).catch(() => null);
      if (!auth || !sessionGrantsScope(auth, AuthOrchestrationOperateScope)) {
        throw new HelperError("The T3 session does not permit project changes.");
      }
      return null;
    }
    case "project-remove": {
      const session = attached();
      const projectId = ProjectId.make(stringParam(params, "id"));
      requireProject(session, projectId);
      await runRpc(session, session.client[WS_METHODS.projectsMutate]({
        type: "project.delete", commandId: CommandId.make(randomUUID()), projectId, force: true,
      }),
        "T3 could not confirm removal. Refresh the project list before retrying.");
      session.projects.delete(projectId);
      return { id: projectId };
    }
    case "project-add":
    case "project-update": {
      const session = attached();
      const commandId = CommandId.make(randomUUID());
      const result = await runRpc(session, session.client[WS_METHODS.projectsMutate](method === "project-add" ? {
        type: "project.create", commandId, projectId: ProjectId.make(randomUUID()),
        title: stringParam(params, "title").trim(), workspaceRoot: stringParam(params, "workspaceRoot").trim(),
      } : {
        type: "project.update", commandId, projectId: ProjectId.make(stringParam(params, "id")),
        ...(typeof params.title === "string" ? { title: stringParam(params, "title").trim() } : {}),
        ...(typeof params.pinned === "boolean" ? { pinned: params.pinned } : {}),
        ...(typeof params.archived === "boolean" ? { archived: params.archived } : {}),
      }),
        "T3 could not confirm the project change. Refresh the project list before retrying.");
      // The mutation can complete before the shell publishes it; don't overwrite a newer shell row.
      const existing = session.projects.get(result.id);
      if (existing === undefined || existing.updatedAt <= result.updatedAt) session.projects.set(result.id, result);
      return { id: result.id };
    }
    case "threads": {
      const session = attached();
      const filter = optionalProjectId(params);
      // T3 Shell refreshes live rows often; it reads the archive only when asked.
      const archived = params.archived === false ? { threads: [] as OrchestrationV2ThreadShell[] }
        : await runRpc(session, session.client[rpc.getArchivedShellSnapshot]({}),
          "T3 could not read archived threads.");
      const olderPages = typeof params.olderPages === "number" ? params.olderPages : undefined;
      if (session.olderSettled && session.olderCountsDirty) {
        const snapshot = session.olderSettled;
        const page = await runRpc(session, session.client[rpc.getOlderSettledThreads]({
          before: { settledAt: snapshot.before }, limit: 0,
        }), "T3 could not refresh older settled counts.");
        if (session.olderSettled === snapshot) {
          session.olderSettled = { before: snapshot.before, counts: page.counts, asOfSequence: page.snapshotSequence };
          session.olderCountsDirty = session.shellSequence > page.snapshotSequence;
        }
      }
      const cut = session.olderSettled;
      let more = cut !== undefined;
      let older: Map<ThreadId, OrchestrationV2ThreadShell> | undefined;
      let cursor: OrchestrationV2OlderSettledCursor | undefined;
      const wanted = olderPages ?? Infinity;
      if (cut !== undefined && more && wanted > 0) {
        const pageSize = 25;
        const signal = rpcSignal(session);
        const sequence = session.shellSequence;
        const cached = session.settledPage;
        // Explicit completion still lists all threads; only the navigator is bounded.
        const canCache = olderPages !== undefined;
        const state: Omit<SettledPageState, "project"> = canCache && cached && cached.project === filter && cached.sequence === sequence && cached.pages <= wanted
          ? cached : { sequence, rows: new Map<ThreadId, OrchestrationV2ThreadShell>(),
            before: { settledAt: cut.before }, pages: 0, more };
        while (state.pages < wanted && state.more) {
          const index = state.pages;
          const page = await Effect.runPromise(session.client[rpc.getOlderSettledThreads]({
            before: state.before, ...(filter === undefined ? {} : { projectIds: [filter] }), limit: pageSize,
          }), { signal }).catch(() => { throw new HelperError("T3 could not read older settled threads."); });
          if (index !== state.pages) continue;
          for (const row of page.threads) state.rows.set(row.id, row);
          const last = page.threads.at(-1);
          state.pages++;
          state.more = page.threads.length === pageSize && last?.settledAt != null;
          if (last?.settledAt != null) state.before = { settledAt: DateTime.formatIso(last.settledAt), threadId: last.id };
        }
        if (canCache && session.shellSequence === sequence) session.settledPage = { ...state, project: filter };
        older = state.rows;
        more = state.more;
        if (more) cursor = state.before;
      }
      const rows = [];
      const seen = new Set<ThreadId>();
      for (const row of archived.threads) {
        if (filter === undefined || row.projectId === filter) {
          rows.push(row);
          seen.add(row.id);
        }
      }
      const childAttention = new Map<ThreadId, PendingSubagentRequest>();
      for (const { row, location } of session.rows.values()) {
        if (location !== "active") continue;
        addChildAttention(session, row, childAttention);
        if (!seen.has(row.id) && (filter === undefined || row.projectId === filter)) rows.push(row);
      }
      if (older !== undefined) for (const row of older.values()) {
        if (!seen.has(row.id) && !session.rows.has(row.id)) rows.push(row);
      }
      const environmentId = session.environmentId!;
      const clock = navigatorClock(session, childAttention, params.workingShelf !== false);
      const activeRows = rows.filter(row => threadShelf(row, environmentId, clock) === "active").map(row =>
        ({ ...presentThreadShell(environmentId, row, childAttention.get(row.id)), row }));
      const keys = inboxOrder(activeRows, clock.working && (item => clock.working!.returnedAt(item.row)));
      const order = new Map(activeRows.map(item => [item.id, keys.get(item)]));
      const threads = orderedProjectThreads(rows, environmentId, clock).map((row) => {
        const local = requestAttention(row);
        const child = childAttention.get(row.id);
        const shelf = threadShelf(row, environmentId, clock);
        return { ...jsonObject(encodeThreadRow(row)),
          ...(session.groupsEnabled ? { canGroup: isListedThreadLineage(row.lineage) } : { group: null }),
          ...(session.threadAutoSettleOptOut ? { canSetAutoSettle: true } : {}),
          location: seen.has(row.id) ? "archive" : "active", shelf, inboxOrderKey: order.get(row.id),
          // Stock hides bulk Snooze unless every selected thread passes canSnooze.
          canSnooze: canSnooze(presentThreadShell(environmentId, row, child), clock),
          projectActivity: (shelf === "active" || shelf === "working") && isListedThreadLineage(row.lineage) ? projectActivity(row, child) : ProjectActivity.None,
          wokeAt: threadWakeAt(row, environmentId, clock), unread: hasUnseenCompletion(row),
          attention: local === "approval" || child === "approval" ? "approval" : local ?? child ?? null };
      });
      if (olderPages === undefined) return threads;
      if (!cut) return { threads, more: false };
      // Counts cover *all* eligible rows, including older rows sent with the shell.
      const before = Date.parse(cut.before);
      const remaining = new Map(cut.counts.map(({ projectId, count }) => [projectId, count]));
      for (const row of rows) {
        if (!seen.has(row.id) && isOlderSettledThreadShell(row, before)) {
          remaining.set(row.projectId, (remaining.get(row.projectId) ?? 0) - 1);
        }
      }
      const counts = Array.from(remaining, ([projectId, count]) => ({ projectId, count }))
        .filter(({ projectId, count }) => count > 0 && (filter === undefined || filter === projectId));
      return { threads, more: more && counts.length > 0, olderSettled: { before: cut.before, counts, cursor } };
    }
    case "search": {
      const session = attached();
      const query = Array.from(stringParam(params, "query").trim()).slice(0, 200).join("");
      if (query.length < 2) return { matches: [] };
      const projectId = optionalProjectId(params);
      const signal = rpcSignal(session);
      const [result, archived] = await Promise.all([
        Effect.runPromise(session.client[rpc.searchThreads]({ query, limit: 50,
          ...(session.olderSettled === undefined ? {} : { olderSettledBefore: session.olderSettled.before,
            ...(projectId === undefined ? {} : { projectIds: [projectId] }) }),
        }), { signal }),
        Effect.runPromise(session.client[rpc.getArchivedShellSnapshot]({}), { signal }),
      ]).catch(() => { throw new HelperError("T3 could not search threads."); });
      const rows = new Map<ThreadId, OrchestrationV2ThreadShell>();
      for (const row of result.threads ?? []) rows.set(row.id, row);
      for (const { row, location } of session.rows.values()) if (location === "active") rows.set(row.id, row);
      for (const row of archived.threads) rows.set(row.id, row);
      const subjectOf = (row: OrchestrationV2ThreadShell) => ({
        id: row.id, title: row.title, branch: row.branch,
        projectTitle: session.projects.get(row.projectId)?.title ?? null, environmentLabel: null,
        pullRequests: threadSearchPullRequests(row),
        activityAt: DateTime.toEpochMillis(row.latestUserMessageAt ?? row.updatedAt), opens: row.opens ?? null,
      });
      const inScope = (id: ProjectId) => projectId === undefined || projectId === id;
      const normalized = foldSearchQuery(query);
      const now = Date.now();
      const subjects = new Map(Array.from(rows.values()).filter((row) => inScope(row.projectId))
        .map((row) => [row.id, subjectOf(row)] as const));
      const titleMatches = rankSearchItems([...subjects.values()],
        (subject, options) => scoreThreadSearch(normalized, subject, now, options))
        .slice(0, PALETTE_THREAD_LIMIT);
      const messageMatches = result.matches.filter((match) => inScope(match.projectId));
      const rankedMessages = rankMessageMatches(messageMatches, (match) => subjects.get(match.threadId), normalized, now);
      const threads = [...new Set([...titleMatches.map(({ item }) => item.id), ...messageMatches.map((match) => match.threadId)])]
        .flatMap((id) => {
          const row = rows.get(id);
          return row ? [{ id, title: row.title, projectId: row.projectId,
            projectTitle: session.projects.get(row.projectId)?.title ?? null }] : [];
        });
      return { titleIds: titleMatches.map(({ item }) => item.id), threads,
        matches: rankedMessages.concat(messageMatches.filter((match) => !subjects.has(match.threadId))) };
    }
    case "composer-commands": {
      // Slash commands and skills for a composer's workspace, fetched on demand like the stock composer.
      const session = attached();
      const cwd = draftWorkspace(session, params);
      const instanceId = ProviderInstanceId.make(stringParam(params, "instanceId"));
      const result = await runRpc(session, session.client[WS_METHODS.serverRefreshProviders]({ instanceId, cwd }),
        "T3 could not list this provider's commands.");
      const provider = result.providers.find((entry) => entry.instanceId === instanceId);
      const snapshot = provider?.workspaceSnapshots?.find((entry) => entry.cwd === cwd);
      const skills = dedupeProviderSkillsByName((snapshot?.skills ?? provider?.skills ?? []).filter(isProviderSkillUserInvocable));
      const slashCommands = provider
        ? getProviderSlashCommandsForSlashMenu(
            snapshot?.slashCommands ?? provider.slashCommands ?? [],
            skills,
            provider.driver,
          )
        : [];
      return { cwd, pending: snapshot?.slashCommandsPending === true,
        slashCommands: slashCommands.map(({ name, description, input }) => ({ name, description: description ?? null,
          hint: input?.hint ?? null })),
        skills: skills.map(({ name, description, shortDescription, displayName }) => ({ name,
          description: shortDescription ?? description ?? null, displayName: displayName ?? null })) };
    }
    case "draft-search-files": {
      const session = attached();
      const cwd = draftWorkspace(session, params);
      const query = typeof params.query === "string" ? params.query.trim().slice(0, 256) : "";
      const result = await runRpc(session, session.client[WS_METHODS.projectsSearchEntries]({ cwd, query, limit: 100, kind: "file" }),
        "T3 could not search files in this workspace. Check filesystem:read access.");
      return { cwd, paths: result.entries.map(({ path }) => path), truncated: result.truncated };
    }
    case "composer-mentions": {
      const session = attached();
      const query = composerQuery(params);
      const { scratchWorkspaceRoot } = await readProjectConfig(session);
      return mentionItems(composerItemAccess(session), {
        query, threadId: params.threadId === undefined ? null : ThreadId.make(stringParam(params, "threadId")),
        machines: decodeMachines(params.machines ?? []), shells: composerShells(session),
        projects: [...session.projects.values()].map((project) => ({ ...project, ...(scratchProject(project, scratchWorkspaceRoot) ? { isScratch: true as const } : {}) })),
      });
    }
    case "composer-linked-threads": {
      const session = attached();
      return { items: threadItems({ query: composerQuery(params), shells: composerShells(session),
        environmentId: session.environmentId!, home: EnvironmentId.make(stringParam(params, "home")), machine: stringParam(params, "machine") }) };
    }
    case "composer-pull-requests": {
      const session = attached();
      const known = params.threadId === undefined ? undefined : knownThread(session, ThreadId.make(stringParam(params, "threadId")));
      const projectId = known?.projectId ?? optionalProjectId(params);
      if (!session.pullRequests || projectId === undefined) return { items: [] };
      const items = await pullRequestItems(composerItemAccess(session), composerQuery(params),
        requireProject(session, projectId), known?.pullRequests ?? []);
      return items === null ? { items: [], superseded: true } : { items };
    }
    case "draft-list-refs":
    case "draft-switch-ref": {
      const session = attached();
      const project = requireProject(session, ProjectId.make(stringParam(params, "projectId")));
      if (project.archivedAt != null) throw new HelperError("Unarchive this project before choosing a branch.");
      const cwd = project.workspaceRoot;
      const { refs } = await readCheckoutRefs(session, cwd);
      if (method === "draft-list-refs") return refs;
      const refName = stringParam(params, "refName");
      const ref = listedRef(refs, refName, params);
      const stillThere = () => {
        if (session.projects.get(project.id)?.workspaceRoot !== cwd) throw new HelperError("This project's folder changed meanwhile. Look at it, then try again.");
      };
      stillThere();
      if (params.base === true) return { refName: ref.name };
      const current = params.worktreePath === undefined ? null : stringParam(params, "worktreePath");
      const { next, reused } = await placeRef(session, cwd, ref, current, params.keepCheckout === true);
      stillThere();
      if (reused) return { refName: ref.name, worktreePath: next };
      using _here = changeCheckout(session, next ?? cwd);
      return await gitWrite(session, next ?? cwd, async () => ({ refName: await switchBranch(session, next ?? cwd, refName), worktreePath: next }));
    }
    case "draft-create-ref": {
      const session = attached();
      const project = requireProject(session, ProjectId.make(stringParam(params, "projectId")));
      if (project.archivedAt != null) throw new HelperError("Unarchive this project before creating a branch.");
      const worktreePath = params.worktreePath === undefined ? undefined : stringParam(params, "worktreePath");
      const cwd = worktreePath ?? project.workspaceRoot;
      using _here = changeCheckout(session, cwd);
      return await gitWrite(session, cwd, () => createBranch(session, cwd, stringParam(params, "refName")));
    }
    case "launch-options":
      return launchOptions(attached(), optionalProjectId(params));
    case "launch":
      return launchThread(attached(), params);
    case "history":
      return loadEarlier(attached(), params);
    case "find": {
      const session = attached();
      const { id: threadId } = selectedThread(session, params.openThreadId ?? params.threadId);
      const query = Array.from(stringParam(params, "query").trim()).slice(0, 200).join("");
      const start = params.start;
      return runRpc(session, session.client[rpc.searchThread]({ threadId, query,
        ...(typeof params.index === "number" && Number.isSafeInteger(params.index) && params.index >= 0 ? { index: params.index } : {}),
        ...(typeof params.offset === "number" && Number.isSafeInteger(params.offset) ? { offset: params.offset } : {}),
        ...(start !== null && typeof start === "object" && "entryId" in start && "occurrence" in start && typeof start.entryId === "string" && typeof start.occurrence === "number" &&
          Number.isSafeInteger(start.occurrence) && start.occurrence >= 0 ? { start: { entryId: start.entryId, occurrence: start.occurrence } } : {}),
      }),
        "T3 could not search this transcript.");
    }
    case "watch-command-output": {
      const session = attached();
      const subscriptionId = stringParam(params, "subscriptionId");
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const itemId = TurnItemId.make(stringParam(params, "itemId"));
      commandOutputSubscriptions.get(subscriptionId)?.abort();
      const lifetime = new AbortController();
      const signal = AbortSignal.any([session.lifetime.signal, lifetime.signal]);
      commandOutputSubscriptions.set(subscriptionId, lifetime);
      let view = EMPTY_COMMAND_OUTPUT;
      void Effect.runPromise(session.client[rpc.subscribeCommandOutput]({ threadId, itemId }).pipe(
        Stream.runForEach((frame) => Effect.sync(() => {
          view = applyCommandOutputFrame(view, frame);
          emit({ event: "command-output", subscriptionId, running: view.running,
            text: view.output.text, truncated: view.output.truncated });
        })),
      ), { signal }).catch(() => {
        if (!lifetime.signal.aborted && !session.lifetime.signal.aborted) emit({ event: "command-output", subscriptionId,
          error: "T3 command output is no longer available." });
      }).finally(() => {
        if (commandOutputSubscriptions.get(subscriptionId) === lifetime) commandOutputSubscriptions.delete(subscriptionId);
      });
      return null;
    }
    case "unwatch-command-output": {
      commandOutputSubscriptions.get(stringParam(params, "subscriptionId"))?.abort();
      return null;
    }
    case "terminal-list": {
      const session = attached();
      const threadId = typeof params.threadId === "string" && params.threadId.trim()
        ? ThreadId.make(params.threadId.trim())
        : undefined;
      const first = await runRpc(
        session,
        session.client[WS_METHODS.subscribeTerminalMetadata]({}).pipe(Stream.runHead),
        "Could not list T3 terminals.",
      );
      const event = Option.getOrUndefined(first);
      const terminals = event?.type === "snapshot" ? event.terminals : [];
      return threadId === undefined
        ? terminals
        : terminals.filter((entry) => entry.threadId === threadId);
    }
    case "terminal-attach": {
      const session = attached();
      const subscriptionId = stringParam(params, "subscriptionId");
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const terminalId = typeof params.terminalId === "string" && params.terminalId.trim()
        ? params.terminalId.trim()
        : DEFAULT_TERMINAL_ID;
      const clampInt = (value: unknown, min: number, max: number) =>
        typeof value === "number" && Number.isFinite(value)
          ? Math.max(min, Math.min(max, Math.round(value)))
          : undefined;
      const cols = clampInt(params.cols, 1, 1000);
      const rows = clampInt(params.rows, 1, 500);
      const cwd = typeof params.cwd === "string" && params.cwd.trim() ? params.cwd.trim() : undefined;
      const worktreePath = params.worktreePath === null
        ? null
        : typeof params.worktreePath === "string" && params.worktreePath.trim()
          ? params.worktreePath.trim()
          : undefined;
      const providerInstanceId = typeof params.providerInstanceId === "string" && params.providerInstanceId.trim()
        ? ProviderInstanceId.make(params.providerInstanceId.trim())
        : undefined;
      const afterSequence = typeof params.afterSequence === "number" && Number.isSafeInteger(params.afterSequence) && params.afterSequence >= 0
        ? params.afterSequence
        : undefined;
      const sessionGeneration = typeof params.sessionGeneration === "string" && params.sessionGeneration.trim()
        ? params.sessionGeneration.trim()
        : undefined;
      terminalSubscriptions.get(subscriptionId)?.abort();
      const lifetime = new AbortController();
      const signal = AbortSignal.any([session.lifetime.signal, lifetime.signal]);
      terminalSubscriptions.set(subscriptionId, lifetime);
      const input = buildTerminalAttachInput({
        threadId,
        terminalId,
        ...(cwd !== undefined ? { cwd } : {}),
        ...(worktreePath !== undefined ? { worktreePath } : {}),
        ...(cols !== undefined ? { cols } : {}),
        ...(rows !== undefined ? { rows } : {}),
        ...(providerInstanceId !== undefined ? { providerInstanceId } : {}),
        ...(params.resume === true ? { resume: true } : {}),
        ...(params.restartIfNotRunning === true ? { restartIfNotRunning: true } : {}),
        maxHistoryBytes: DEFAULT_MAX_TERMINAL_BUFFER_BYTES,
        ...(afterSequence !== undefined ? { afterSequence } : {}),
        ...(sessionGeneration !== undefined ? { sessionGeneration } : {}),
      });
      void Effect.runPromise(
        session.client[WS_METHODS.terminalAttach](input).pipe(
          Stream.runForEach((ev) =>
            Effect.sync(() => {
              switch (ev.type) {
                case "snapshot":
                case "restarted": {
                  const snap = ev.snapshot;
                  emit({
                    event: "terminal",
                    subscriptionId,
                    type: ev.type,
                    threadId: snap.threadId,
                    terminalId: snap.terminalId,
                    cwd: snap.cwd,
                    worktreePath: snap.worktreePath,
                    status: snap.status,
                    pid: snap.pid,
                    exitCode: snap.exitCode,
                    exitSignal: snap.exitSignal,
                    label: snap.label,
                    updatedAt: snap.updatedAt,
                    ...(snap.sequence !== undefined ? { sequence: snap.sequence } : {}),
                    ...("sessionGeneration" in snap && snap.sessionGeneration !== undefined
                      ? { sessionGeneration: snap.sessionGeneration }
                      : {}),
                    ...("incremental" in snap && snap.incremental !== undefined
                      ? { incremental: snap.incremental }
                      : {}),
                    ...(snap.cols !== undefined ? { cols: snap.cols } : {}),
                    ...(snap.rows !== undefined ? { rows: snap.rows } : {}),
                    ...(snap.error !== undefined ? { error: snap.error } : {}),
                    historyBase64: Buffer.from(snap.history, "utf8").toString("base64"),
                  });
                  break;
                }
                case "output":
                  emit({
                    event: "terminal",
                    subscriptionId,
                    type: "output",
                    threadId: ev.threadId,
                    terminalId: ev.terminalId,
                    ...(ev.sequence !== undefined ? { sequence: ev.sequence } : {}),
                    dataBase64: Buffer.from(ev.data, "utf8").toString("base64"),
                  });
                  break;
                case "activity":
                  emit({
                    event: "terminal",
                    subscriptionId,
                    type: "activity",
                    threadId: ev.threadId,
                    terminalId: ev.terminalId,
                    ...(ev.sequence !== undefined ? { sequence: ev.sequence } : {}),
                    hasRunningSubprocess: ev.hasRunningSubprocess,
                    label: ev.label,
                    ...(ev.cols !== undefined ? { cols: ev.cols } : {}),
                    ...(ev.rows !== undefined ? { rows: ev.rows } : {}),
                  });
                  break;
                case "exited":
                  emit({
                    event: "terminal",
                    subscriptionId,
                    type: "exited",
                    threadId: ev.threadId,
                    terminalId: ev.terminalId,
                    ...(ev.sequence !== undefined ? { sequence: ev.sequence } : {}),
                    exitCode: ev.exitCode,
                    exitSignal: ev.exitSignal,
                  });
                  break;
                case "closed":
                  emit({
                    event: "terminal",
                    subscriptionId,
                    type: "closed",
                    threadId: ev.threadId,
                    terminalId: ev.terminalId,
                    ...(ev.sequence !== undefined ? { sequence: ev.sequence } : {}),
                  });
                  break;
                case "cleared": {
                  const pendingControl =
                    "pendingControlSequence" in ev && typeof ev.pendingControlSequence === "string"
                      ? ev.pendingControlSequence
                      : undefined;
                  emit({
                    event: "terminal",
                    subscriptionId,
                    type: "cleared",
                    threadId: ev.threadId,
                    terminalId: ev.terminalId,
                    ...(ev.sequence !== undefined ? { sequence: ev.sequence } : {}),
                    ...(pendingControl !== undefined
                      ? { pendingControlSequenceBase64: Buffer.from(pendingControl, "utf8").toString("base64") }
                      : {}),
                  });
                  break;
                }
                case "error":
                  emit({
                    event: "terminal",
                    subscriptionId,
                    type: "error",
                    threadId: ev.threadId,
                    terminalId: ev.terminalId,
                    ...(ev.sequence !== undefined ? { sequence: ev.sequence } : {}),
                    message: ev.message,
                  });
                  break;
              }
            }),
          ),
        ),
        { signal },
      )
        .catch(() => {
          if (!lifetime.signal.aborted && !session.lifetime.signal.aborted) {
            emit({
              event: "terminal",
              subscriptionId,
              type: "stream-error",
              threadId,
              terminalId,
              message: "T3 terminal stream ended.",
            });
          }
        })
        .finally(() => {
          if (terminalSubscriptions.get(subscriptionId) === lifetime) {
            terminalSubscriptions.delete(subscriptionId);
          }
        });
      return { subscriptionId, terminalId };
    }
    case "terminal-detach": {
      const subscriptionId = stringParam(params, "subscriptionId");
      terminalSubscriptions.get(subscriptionId)?.abort();
      terminalSubscriptions.delete(subscriptionId);
      return null;
    }
    case "terminal-write": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const terminalId = stringParam(params, "terminalId");
      const rawBase64 = typeof params.dataBase64 === "string" ? params.dataBase64 : "";
      const buf = Buffer.from(rawBase64, "base64");
      if (buf.length === 0) return null;
      const utf8 = buf.toString("utf8");
      const isUtf8 = Buffer.from(utf8, "utf8").equals(buf);
      const data = isUtf8 ? utf8 : buf.toString("latin1");
      const binary = isUtf8 ? undefined : true;
      const reply = params.reply === true ? true : undefined;
      const queueKey = `${threadId}\0${terminalId}`;
      const prev = terminalWriteQueues.get(queueKey) ?? Promise.resolve();
      const task = prev.catch(() => {}).then(async () => {
        for (const chunk of chunkTerminalWrite(data)) {
          await runRpc(
            session,
            session.client[WS_METHODS.terminalWrite]({
              threadId,
              terminalId,
              data: chunk,
              ...(binary ? { binary: true } : {}),
              ...(reply ? { reply: true } : {}),
            }),
            "Could not write to T3 terminal.",
          );
        }
      });
      // The caller awaits `task`; `tracked` only orders the queue, so its copy of a
      // failure must not become an unhandled rejection that ends the helper.
      const tracked = task.catch(() => {}).finally(() => {
        if (terminalWriteQueues.get(queueKey) === tracked) {
          terminalWriteQueues.delete(queueKey);
        }
      });
      terminalWriteQueues.set(queueKey, tracked);
      await task;
      return null;
    }
    case "terminal-resize": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const terminalId = stringParam(params, "terminalId");
      const clamp = (value: unknown, fallback: number, min: number, max: number) =>
        typeof value === "number" && Number.isFinite(value)
          ? Math.max(min, Math.min(max, Math.round(value)))
          : fallback;
      const cols = clamp(params.cols, 80, 1, 1000);
      const rows = clamp(params.rows, 24, 1, 500);
      await runRpc(
        session,
        session.client[WS_METHODS.terminalResize]({ threadId, terminalId, cols, rows }),
        "Could not resize T3 terminal.",
      );
      return null;
    }
    case "terminal-clear": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const terminalId = stringParam(params, "terminalId");
      await runRpc(
        session,
        session.client[WS_METHODS.terminalClear]({ threadId, terminalId }),
        "Could not clear T3 terminal.",
      );
      return null;
    }
    case "terminal-close": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const terminalId = typeof params.terminalId === "string" && params.terminalId.trim()
        ? params.terminalId.trim()
        : undefined;
      const deleteHistory = params.deleteHistory === true;
      await runRpc(
        session,
        session.client[WS_METHODS.terminalClose]({
          threadId,
          ...(terminalId !== undefined ? { terminalId } : {}),
          ...(deleteHistory ? { deleteHistory: true } : {}),
        }),
        "Could not close T3 terminal.",
      );
      return null;
    }
    case "download-html-render": {
      // Stock frames the page in a sandboxed iframe; Emacs saves it locally so it never runs on the server's origin.
      const session = attached();
      const { id, projection } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
      const projected = projection.visibleTurnItems.find((row) => row.sourceItemId === params.sourceItemId);
      const page = projected?.item.type === "dynamic_tool" && projected.item.status === "completed"
        ? htmlRenderFromToolItem(projected.item) : undefined;
      if (page === undefined) throw new HelperError("This T3 item has no rendered page.");
      const directory = stringParam(params, "directory");
      if (!isAbsolute(directory)) throw new HelperError("The download directory must be absolute.");
      const path = join(directory, htmlRenderFileName(page.title));
      try {
        const { relativeUrl } = await runRpc(session, session.client[WS_METHODS.assetsCreateUrl]({
          resource: { _tag: "attachment", attachmentId: page.attachmentId, fileName: htmlRenderFileName(page.title),
            mimeType: "text/html", disposition: "attachment" },
        }));
        const url = sessionUrl(session, relativeUrl);
        if (!url) throw new Error();
        const response = await fetch(url, { redirect: "error", signal: rpcSignal(session) });
        if (!response.ok || !response.body) { await response.body?.cancel(); throw new Error(); }
        await pipeline(response.body, createWriteStream(path, { flags: "wx", mode: 0o600 }));
      } catch { throw new HelperError("T3 could not download the rendered page."); }
      return { path };
    }
    case "tool-image-url":
    case "attachment-url": {
      const session = attached();
      const index = params.index;
      if (method === "tool-image-url" && (typeof index !== "number" || !Number.isSafeInteger(index) || index < 0)) {
        throw new HelperError("Missing or invalid index.");
      }
      const resource: AssetResource = method === "tool-image-url"
        ? { _tag: "tool-output-image", threadId: ThreadId.make(stringParam(params, "threadId")),
          itemId: TurnItemId.make(stringParam(params, "itemId")), index: index as number }
        : { _tag: "attachment", attachmentId: stringParam(params, "attachmentId"), disposition: "attachment" };
      const { relativeUrl } = await runRpc(session, session.client[WS_METHODS.assetsCreateUrl]({ resource }),
        "T3 could not open this attachment.");
      const url = sessionUrl(session, relativeUrl, "/api/assets/");
      if (!url) throw new HelperError("T3 could not open this attachment.");
      return { url: url.href };
    }
    case "build-prompt-link": {
      const text = stringParam(params, "text").trim();
      const prompt = isAttachmentOnlyBootstrapPrompt(text) ? ""
        : replaceComposerContextReferences(text, (reference) => reference.label).trim();
      if (prompt.length === 0) throw new HelperError("There is no prompt text to share.");
      if (prompt.length > PROMPT_LINK_MAX_PROMPT_LENGTH) throw new HelperError("This prompt is too long for a T3 link.");
      if (params.withContext !== true) return buildNewThreadLink({ prompt });
      const session = attached();
      const thread = params.threadId == null ? undefined : selectedThread(session, params.openThreadId ?? params.threadId).projection.thread;
      if (thread !== undefined && thread.id !== params.threadId) {
        throw new HelperError("The selected T3 thread changed before copying the prompt link.");
      }
      const projectId = thread?.projectId ?? optionalProjectId(params);
      const identity = projectId === undefined ? undefined : requireProject(session, projectId).repositoryIdentity;
      const key = identity == null ? "" : repositoryGroupingKeyOf(identity);
      const repository = key.startsWith("github.com/") ? parsePromptLinkRepository(key.slice("github.com/".length)) : null;
      if (repository === null) throw new HelperError("This T3 project does not have a GitHub repository to share.");
      const instanceId = thread === undefined ? params.instanceId : thread.modelSelection?.instanceId;
      const model = thread === undefined ? params.model : thread.modelSelection?.model;
      const provider = typeof instanceId === "string" ? (await readServerConfig(session)).providers
        .find((candidate) => candidate.instanceId === instanceId)?.driver : undefined;
      return buildNewThreadLink({ prompt, repository, provider: provider ?? null,
        model: provider !== undefined && typeof model === "string" ? model : null });
    }
    case "prepare-prompt-link": {
      const session = attached();
      const path = promptLinkAppPath(stringParam(params, "link").trim());
      if (path == null || !path.startsWith("/new?")) throw new HelperError("That is not a T3 new-thread prompt link.");
      const decoded = parseNewThreadLink(path.slice("/new?".length));
      if (!decoded.ok) throw new HelperError(decoded.error);
      const link = decoded.value;
      const pr = link.kind === "pull-request" ? link.pullRequest : null;
      const repository = link.kind === "new" ? link.repository : pullRequestRepository(link.pullRequest);
      const confirmation = optionalProjectId(params);
      const modelHint = link.kind === "new" && link.provider !== null ? { provider: link.provider, model: link.model } : undefined;
      if (link.kind === "new" && modelHint === undefined && link.model !== null) {
        throw new HelperError("A model hint must name its T3 provider.");
      }
      let project: OrchestrationProjectShell | undefined;
      if (repository !== null && params.withoutProject !== true) {
        if (pr !== null) {
          const visible = findPromptLinkPullRequestThread(
            Array.from(session.rows.values()).filter(({ location }) => location === "active")
              .map(({ row }) => ({ ...row, updatedAt: DateTime.formatIso(row.updatedAt),
                archivedAt: row.archivedAt === null ? null : DateTime.formatIso(row.archivedAt) })), pr);
          if (visible) return { threadId: visible.id, prompt: link.prompt };
        }
        const candidates = findPromptLinkProjects([...session.projects.values()], repository)
          .filter((row) => row.archivedAt == null);
        if (confirmation !== undefined && !candidates.some((row) => row.id === confirmation)) {
          throw new HelperError("The confirmed checkout is no longer available in this T3 environment.");
        }
        if (candidates.length === 0) {
          const path = repositoryPath(repository);
          const name = path.slice(path.lastIndexOf("/") + 1);
          const remote = `https://github.com/${path}.git`;
          if (typeof params.cloneDestination === "string") {
            const clone = await startProjectClone(session, remote, params.cloneDestination, name);
            project = await waitForProjectClone(session, clone.projectId);
          } else {
            const { settings, newProjectsRoot } = await readServerConfig(session);
            const destination = newProjectsRoot === undefined ? null : getCloneDestinationPath(
              settings.ghqCloneLayout ? getAddProjectInitialQuery(settings.addProjectBaseDirectory) : newProjectsRoot,
              getCloneDirectoryPath(remote, settings.ghqCloneLayout === true),
            );
            return { missingRepository: path, cloneDestination: destination };
          }
        }
        if (candidates.length > 1) {
          const latest = new Map<ProjectId, number>(candidates.map((row) => [row.id, -Infinity]));
          for (const { row, location } of session.rows.values()) {
            const time = latest.get(row.projectId);
            if (location !== "active" || time === undefined) continue;
            const updated = DateTime.toEpochMillis(row.updatedAt);
            if (updated > time) latest.set(row.projectId, updated);
          }
          const activity = (row: OrchestrationProjectShell) => {
            const time = latest.get(row.id);
            return time === undefined || time === -Infinity ? Date.parse(row.updatedAt) : time;
          };
          candidates.sort((a, b) => activity(b) - activity(a) || a.title.localeCompare(b.title) || a.id.localeCompare(b.id));
        }
        if (pr !== null) {
          for (const candidate of candidates) {
            const found = await runRpc(session, session.client[WS_METHODS.pullRequestsLinkedThreads]({
              projectId: candidate.id, repository: repositoryPath(pullRequestRepository(pr)), number: pr.number,
            })).catch(() => null);
            const thread = found?.threads.find((row) => row.archivedAt === null);
            if (thread !== undefined) return { threadId: thread.id, prompt: link.prompt };
          }
        }
        project ??= confirmation === undefined ? candidates[0] : requireProject(session, confirmation);
      }
      const reference = pr === null ? null : promptLinkPullRequestUrl(pr);
      if (reference !== null && project !== undefined) {
        if (confirmation === undefined) {
          return { confirmPullRequest: reference, project };
        }
        // The explicit Send/Launch RPC runs project setup once for this worktree.
        const checkout = await Effect.runPromise(session.client[WS_METHODS.gitPreparePullRequestThread]({
          cwd: project.workspaceRoot, reference, mode: "worktree",
        }), { signal: rpcSignal(session, 55_000) }).catch((error) => {
          throw new HelperError(message(error, "T3 could not prepare the pull-request worktree."));
        });
        if (checkout.worktreePath === null) throw new HelperError("T3 did not return a pull-request worktree.");
        return { prompt: link.prompt, project, options: await launchOptions(session, project.id),
          workspaceStrategy: { type: "existing_worktree", branch: checkout.branch, worktreePath: checkout.worktreePath },
          pullRequestUrl: reference, offHead: !checkout.isOnPullRequestHead };
      }
      const options = await launchOptions(session, project?.id, modelHint);
      const prompt = reference === null ? link.prompt : {
        text: [link.prompt?.text, reference].filter(Boolean).join("\n\n"),
        hiddenCharacters: link.prompt?.hiddenCharacters ?? 0,
      };
      return { prompt, project: project ?? null, options };
    }
    case "thread-link": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const environmentId = session.environmentId!;
      const current = session.details.get(threadId)?.projection?.thread;
      const title = current?.id === threadId ? current.title : session.rows.get(threadId)?.row.title;
      const target = threadChipCopyTarget({ environmentId, threadId }, title ?? (await runRpc(session, session.client[rpc.getThreadProjection]({ threadId }),
        "T3 could not find this thread to copy.")).thread.title);
      const fragment = target.fragment && encodeComposerContextFragment(target.fragment);
      return { text: target.value, ...(fragment ? { html: encodeComposerContextClipboardHtml(target.value, fragment) } : {}) };
    }
    case "build-assistant-citation": {
      const session = attached();
      const text = stringParam(params, "text");
      const { start, end } = params;
      if (typeof start !== "number" || typeof end !== "number" || !Number.isSafeInteger(start) ||
        !Number.isSafeInteger(end) || start < 0 || end > text.length || start >= end ||
        splitsSurrogatePair(text, start) || splitsSurrogatePair(text, end)) {
        throw new HelperError("Select text in one complete assistant response.");
      }
      const selector = createAssistantTextSelector(text, start, end);
      const comment = typeof params.comment === "string" ? params.comment.trim() : "";
      const citation = selector === null ? undefined : Option.getOrUndefined(decodeAssistantCitation({
        version: 1, environmentId: session.environmentId, threadId: stringParam(params, "threadId"),
        messageId: stringParam(params, "messageId"), ...selector, ...(comment ? { comment } : {}),
      }));
      if (citation === undefined) throw new HelperError("The T3 assistant quote is empty or too long.");
      return serializeAssistantCitation(citation);
    }
    case "build-response-record":
      return buildResponseRecord(attached(), params);
    case "resolve-assistant-citation": {
      const citation = parseAssistantCitationHref(stringParam(params, "href").trim());
      if (citation === null) throw new HelperError("That is not a recognized T3 assistant quote.");
      return citation;
    }
    case "resolve-thread-link": {
      const session = attached();
      const environment = session.environmentId!;
      const text = stringParam(params, "link").trim();
      const path = promptLinkAppPath(text);
      const query = path?.indexOf("?") ?? -1;
      const route = path === null ? null : (query === -1 ? path : path.slice(0, query)).replace(/\/$/, "");
      const link = parseThreadLinkHref(route === null ? text : `${DEFAULT_HOSTED_APP_URL}/threads${route}`);
      if (link === null) throw new HelperError("That is not a recognized T3 thread link.");
      const environmentId = link.environmentId ?? environment;
      if (environmentId !== environment) return { environmentId };
      const decoded = parseThreadLinkPrompt(query === -1 ? "" : path!.slice(query));
      if (!decoded.ok) throw new HelperError(decoded.error);
      const candidates = threadLinkCandidates(link, environment);
      const { threadId } = candidates.find(({ threadId }) => session.rows.has(threadId)) ?? candidates[0]!;
      return { environmentId, threadId, prompt: decoded.value };
    }
    case "thread-transcript": {
      const session = attached();
      const threadId = stringParam(params, "threadId");
      const url = new URL(`/api/orchestration/threads/${encodeURIComponent(threadId)}/transcript`, session.origin);
      const response = await authedFetch(session, url, {
        method: "GET",
        signal: rpcSignal(session, 55_000),
        headers: { [ORCHESTRATION_PROTOCOL_HEADER]: ORCHESTRATION_PROTOCOL_VERSION_TEXT, Accept: "application/json" },
      }).catch((error) => {
        if (error instanceof DpopAuthError || error instanceof HelperError) throw error;
        throw new HelperError("Could not reach T3 to read the transcript.");
      });
      if (!response.ok) {
        await response.body?.cancel();
        throw new HelperError(`T3 could not read this transcript (HTTP ${response.status}).`);
      }
      const { title, updatedAt, items, threadId: actual } = await response.json();
      if (actual !== threadId || !Array.isArray(items) || typeof title !== "string" || typeof updatedAt !== "string") {
        throw new HelperError("T3 returned an invalid transcript.");
      }
      return [JSON.stringify({ title, threadId, environmentId: session.environmentId, updatedAt }),
        ...items.map((row) => JSON.stringify(row))].join("\n") + "\n";
    }
    case "git-status":
    case "git-action":
    case "git-init":
    case "git-publish-hosts":
    case "git-publish":
    case "review-checkout-diff":
    case "review-commits":
    case "checkout-branch":
    case "restore-branch":
    case "thread-list-refs":
    case "thread-switch-ref":
    case "thread-create-ref":
    case "workspace-folder":
    case "review-worktree-cleanup": {
      // Resolve this on the owning server. The path from the review menu is an
      // assertion against a stale selection, never the cwd of an arbitrary query.
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      // The shell can already display its cached row while the full thread opens.
      // Only read-only views may wait for that subscription to synchronize.
      if (method === "git-status" || method === "review-checkout-diff" || method === "review-commits" || method === "checkout-branch" ||
          method === "review-worktree-cleanup" || method === "thread-list-refs") {
        const opening = session.openings.get(threadId);
        if (opening) await opening.initial.promise;
      }
      const cwd = selectedThreadWorkspace(session, threadId);
      if (cwd !== params.checkout) throw new HelperError("The checkout changed. Open this again.");
      if (method === "git-status") return checkoutStatus(session, threadId, cwd);
      if (method === "git-action") {
        // A pull puts other files in the checkout; the other actions leave them, and may take minutes.
        using _here = params.action === "pull" ? changeCheckout(session, cwd) : undefined;
        return await gitWrite(session, cwd, () => runGitAction(session, threadId, cwd, params));
      }
      if (method === "git-init" || method === "git-publish") {
        // T3 looks for a repository when a turn starts.
        using _here = method === "git-init" ? changeCheckout(session, cwd) : undefined;
        return await gitWrite(session, cwd, () => setUpRepository(session, threadId, cwd, method === "git-init" ? "init" : "publish", params));
      }
      if (method === "git-publish-hosts") {
        const { settings } = await readServerConfig(session);
        return publishHosts(sourceControlAccess(session), cwd, settings.offeredSourceControlProviders);
      }
      if ((method === "restore-branch" || method === "thread-switch-ref" || method === "thread-create-ref") &&
          selectedThread(session, threadId).projection.thread.archivedAt !== null) {
        throw new HelperError("Unarchive this thread before changing its branch.");
      }
      if (method === "restore-branch") return gitWrite(session, cwd, () => restoreBranch(session, threadId, cwd, params));
      if (method === "checkout-branch") return localCheckout(session, cwd);
      if (method === "workspace-folder") {
        const { entries } = await runRpc(session, session.client[WS_METHODS.filesystemGetMetadata]({ paths: [cwd] }),
          "T3 could not check this folder.");
        return { missing: entries[0]?.kind !== "directory" };
      }
      if (method === "thread-list-refs") return (await readCheckoutRefs(session, cwd)).refs;
      if (method === "thread-switch-ref" || method === "thread-create-ref") {
        return (method === "thread-switch-ref" ? switchThreadBranch : createThreadBranch)(session, threadId, cwd, params);
      }
      // Without a base the server picks it, as for stock's branch changes.
      const baseRef = typeof params.baseRef === "string" ? { baseRef: params.baseRef } : {};
      if (method === "review-commits") {
        return runRpc(session, session.client[WS_METHODS.reviewGetBranchCommits]({ cwd, ...baseRef }), "Could not list the commits of this branch.");
      }
      if (method === "review-checkout-diff") {
        const commitSha = typeof params.commit === "string" ? params.commit : undefined;
        const sourceKind = commitSha ? "commit" : params.base === true ? "branch-range" : "working-tree";
        const [preview, folder] = await Promise.all([
          runRpc(session, session.client[WS_METHODS.reviewGetDiffPreview]({ cwd,
            ...(sourceKind === "commit" ? { commitSha } : { sourceKind, ...baseRef }),
            ...(params.ignoreWhitespace === true ? { ignoreWhitespace: true } : {}) }),
            "Could not read the current checkout diff on this server."),
          folderInRepository(session, cwd),
        ]);
        const source = preview.sources.find((s) => s.kind === sourceKind);
        if (preview.cwd !== cwd || !source) throw new HelperError("T3 did not return these changes of this checkout.");
        // Avoid unbounded NDJSON or an apparently empty patch when only metadata arrived.
        const limit = 512 * 1024;
        const end = splitsSurrogatePair(source.diff, limit) ? limit - 1 : limit;
        const diff = source.diff.slice(0, end);
        return { diff, folder, ...withTestFiles(diff),
          partial: preview.incomplete === true || source.truncated === true || source.patchesDeferred === true ||
            (!source.diff && !!source.files?.length) || source.diff.length > limit,
          ...(commitSha ? { commit: source.commitSubject } : params.base === true ? { base: source.baseRef } : {}) };
      }
      // Assessment only. This thread remains open, so unlike cascade deletion even
      // its own side chats count as other users. Unknown is never reported as clean.
      if (!threadWorktree(session, threadId)) return { status: "root" };
      const shared = await worktreeHasOtherThreads(session, cwd, threadId, true).catch(() => null);
      if (shared === null) return { status: "unknown" };
      if (shared) return { status: "shared" };
      const status = await runRpc(session, session.client[WS_METHODS.vcsRefreshStatus]({ cwd, localOnly: true }),
        "Could not check the worktree. No files were removed.");
      if (!("isRepo" in status) || !status.isRepo || status.workingTree.rootPath === undefined ||
          normalizeProjectPathForComparison(status.workingTree.rootPath) !== normalizeProjectPathForComparison(cwd)) {
        return { status: "unknown" };
      }
      return { status: status.hasWorkingTreeChanges ? "dirty" : "clean" };
    }
    case "checkpoint-diff": {
      const session = attached();
      const detail = selectedThread(session, params.openThreadId);
      const source = ThreadId.make(stringParam(params, "threadId"));
      const run = stringParam(params, "runId");
      const signal = rpcSignal(session);
      const frame = detail.id === source ? detail.projection : undefined;
      const readyForRun = (checkpoint: OrchestrationV2ThreadProjection["checkpoints"][number]) =>
        checkpoint.runId === run && checkpoint.status === "ready" && checkpoint.appRunOrdinal !== null;
      let count = frame?.checkpoints.findLast(readyForRun)?.appRunOrdinal;
      if (count == null) {
        const projection = await Effect.runPromise(session.client[rpc.getThreadProjection]({ threadId: source }), { signal })
          .catch(() => { throw new HelperError("T3 could not look up the source run's checkpoint."); });
        count = projection.checkpoints.findLast(readyForRun)?.appRunOrdinal;
      }
      if (count == null || count <= 0) throw new HelperError("This run has no ready T3 file checkpoint.");
      const cwd = threadWorkspace(session, source);
      const [diff, folder] = await Promise.all([
        Effect.runPromise(session.client[rpc.getTurnDiff]({
          threadId: source, fromTurnCount: count - 1, toTurnCount: count,
          ...(params.ignoreWhitespace === true ? { ignoreWhitespace: true } : {}),
        }), { signal }).catch(() => { throw new HelperError("T3 could not read this run's recorded file diff."); }),
        cwd === undefined ? undefined : folderInRepository(session, cwd),
      ]);
      return { ...diff, folder, ...withTestFiles(diff.diff) };
    }
    case "refresh-provider-status": {
      const session = attached();
      const instanceId = ProviderInstanceId.make(stringParam(params, "instanceId"));
      await runRpc(session, session.client[WS_METHODS.serverRefreshProviders]({ instanceId, refreshModels: true }),
        "T3 could not refresh the selected provider.");
      return null;
    }
    case "pasted-secret-name": {
      const name = pastedSecretName(stringParam(params, "text"));
      return { name: name === null || await storesSecrets(attached()) ? name : null };
    }
    case "store-secret": {
      const session = attached();
      const secret = pastedSecret(stringParam(params, "name"), stringParam(params, "value"), typeof params.prompt === "string" ? params.prompt : "");
      if ("error" in secret) throw new HelperError(secret.error);
      if (!await storesSecrets(session)) throw new HelperError("T3 does not store secrets for this session. Check its access permissions.");
      // T3 names the file after the thread.  A draft has none yet, and any id does.
      const threadId = ThreadId.make(params.threadId === undefined ? randomUUID() : stringParam(params, "threadId"));
      const { file } = await runRpc(session, session.client[WS_METHODS.secretsStorePasted]({ threadId, value: secret.value }),
        "T3 could not store this secret.");
      return { name: secret.name, text: pastedSecretReference(secret.name, file) };
    }
    case "secret-request-options":
    case "answer-secret-request": {
      const session = attached();
      const { id } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
      const turnItemId = TurnItemId.make(stringParam(params, "itemId"));
      if (method === "secret-request-options") {
        const { item } = await runRpc(session, session.client[rpc.getTurnItem]({ threadId: id, itemId: turnItemId }),
          "T3 could not read this secret request.");
        if (item?.type !== "secret_request" || item.secretStatus !== "pending") {
          throw new HelperError("This T3 secret request is no longer pending.");
        }
        const config = await readServerConfig(session);
        return { link: secretRequestLink(item), sources: secretRequestSources(config)
          .map(({ id, label, referencePlaceholder }) => ({ id, label, referencePlaceholder })) };
      }
      const action = params.action;
      let answer;
      if (action === "decline") answer = { type: "decline" } as const;
      else if (action === "save") answer = { type: "save", secret: stringParam(params, "secret").trim() } as const;
      else if (action === "reference") {
        const config = await readServerConfig(session);
        const source = secretRequestSources(config).find(({ id }) => id === params.source);
        const reference = source && secretRequestReference(source, stringParam(params, "reference"));
        if (!reference) throw new HelperError("That reference is not valid for the chosen T3 secret provider.");
        answer = { type: "reference", reference } as const;
      } else throw new HelperError("Unknown T3 secret request action.");
      // Do not forward RPC or decoder errors: they can contain the submitted value.
      await runRpc(session, session.client[WS_METHODS.secretsAnswerRequest]({ threadId: id, turnItemId, answer })).catch((error) => {
          throw new HelperError(tag(error) === "EnvironmentAuthorizationError" ? "This T3 session cannot answer secret requests."
            : "T3 could not confirm the secret request response. Check the card before trying again.");
        });
      return null;
    }
    case "mint-link-request-code": {
      const session = attached();
      if (params.environmentId !== session.environmentId) throw new HelperError("The target T3 environment changed.");
      if (isLocalLoopbackHost(new URL(session.origin).hostname)) {
        throw new HelperError("The source T3 server cannot reach a connected peer through loopback.");
      }
      const access = params.access;
      if (!Schema.is(AuthMcpClientAccess)(access)) throw new HelperError("Choose a T3 peer access level.");
      try {
        const response = await authedFetch(session, "/api/auth/pairing-token", {
          method: "POST",
          signal: rpcSignal(session, 8_000),
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ label: "T3 Code link", purpose: "peer-link", access }),
        });
        if (!response.ok) {
          await response.body?.cancel();
          throw new Error("Pairing code refused");
        }
        const issued = Schema.decodeUnknownSync(Schema.toCodecJson(AuthPairingCredentialResult))(await response.json());
        if (issued.purpose !== "peer-link" || issued.access !== access || active !== session) throw new Error("Pairing code mismatch");
        return { url: session.origin, code: issued.credential };
      } catch (error) {
        if (error instanceof DpopAuthError || error instanceof HelperError) throw error;
        throw new HelperError("The target could not mint a pairing code. Check its access permissions or use a code from that environment.");
      }
    }
    case "t3-tool-labels":
      // Stock's work-log names for T3's own MCP tools: [action, running, completed, detail].
      return Object.fromEntries([...T3_MCP_TOOL_NAMES].map((name) => [name, resolveT3McpToolDefinition(name)?.labels ?? null]));
    case "link-request-peers": {
      const session = attached();
      return runRpc(session, session.client[WS_METHODS.peerLinksList]({}))
        .then(({ links }) => links.filter((link) => link.status !== "expired")
          .map(({ environmentId, label, access }) => ({ environmentId, label, access })))
        .catch(() => { throw new HelperError("T3 could not list linked environments."); });
    }
    case "answer-link-request": {
      const session = attached();
      const { id } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
      const turnItemId = TurnItemId.make(stringParam(params, "itemId"));
      let answer: PeerLinkRequestAnswerInput["answer"];
      switch (params.action) {
        case "decline": answer = { type: "decline" }; break;
        case "use-existing": answer = { type: "use-existing", environmentId: EnvironmentId.make(stringParam(params, "environmentId")) }; break;
        case "link": {
          const url = URL.parse(stringParam(params, "url").trim());
          if (!url || !["http:", "https:"].includes(url.protocol) || url.username || url.password || url.search || url.hash) {
            throw new HelperError("Enter a trusted HTTP(S) environment base URL without credentials, query or fragment.");
          }
          const access = params.access;
          if (!Schema.is(AuthMcpClientAccess)(access)) throw new HelperError("Choose a T3 peer access level.");
          const expected = params.environmentId;
          answer = { type: "link", urls: [url.href], access, pairingCode: stringParam(params, "pairingCode").trim(),
            ...(typeof expected === "string" ? { environmentId: EnvironmentId.make(expected) } : {}) };
          break;
        }
        default: throw new HelperError("Unknown T3 link request action.");
      }
      return runRpc(session, session.client[WS_METHODS.peerLinksAnswerRequest]({ threadId: id, turnItemId, answer })).catch((error) => {
          throw new HelperError(tag(error) === "EnvironmentAuthorizationError" ? "This T3 session cannot manage access."
            : "T3 could not confirm the link request answer. Check the card before trying again.");
        });
    }
    case "force-stop":
    case "mcp-sign-in":
    case "mcp-sign-in-complete":
    case "answer-feedback-request":
    case "handoff-options":
    case "start-handoff":
    case "cancel-handoff":
    case "adopt-handoff": {
      const session = attached();
      const { id } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
      const [name, input, failed] = threadExtraCall(method, params);
      // Older T3 versions lack some of these, so they are looked up by name.
      const call = (session.client as unknown as Record<string, ((input: unknown) => Effect.Effect<unknown, unknown>) | undefined>)[name];
      if (!call) throw new HelperError("This T3 Shell helper was built from a T3 version without this action.");
      return Effect.runPromise(call({ threadId: id, ...input }), { signal: rpcSignal(session, 60_000) }).catch((error) => {
        if (error instanceof HelperError || error instanceof DpopAuthError) throw error;
        // These errors are written for the user and hold no address, code or token.
        throw new HelperError(tag(error) === "EnvironmentAuthorizationError" ? "This T3 session may not do that."
          : ["AgentFeedbackRequestError", "ThreadHandoffError", "ProviderMcpSignInError", "OrchestrationV2ForceStopThreadError"].includes(String(tag(error)))
            && error instanceof Error && error.message ? error.message : failed);
      });
    }
    case "set-interaction-mode": {
      const session = attached();
      const { id, rewind } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
      if (rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      return dispatch(session, threadSettingCommand(id, "interactionMode", params.interactionMode));
    }
    case "set-runtime-mode":
    case "set-model-selection": {
      const session = attached();
      const { id, rewind } = selectedThread(session, params.threadId);
      if (rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      const setting = method === "set-runtime-mode" ? "runtimeMode" : "modelSelection";
      return dispatch(session, threadSettingCommand(id, setting, params[setting]));
    }
    case "save-plan-workspace": {
      const session = attached();
      const cwd = selectedThreadWorkspace(session, params.threadId);
      return runRpc(session, session.client[WS_METHODS.projectsWriteFile]({
        cwd, relativePath: stringParam(params, "relativePath").trim(), contents: stringParam(params, "contents"),
      })).catch((error) => {
        throw new HelperError(tag(error) === "EnvironmentAuthorizationError"
          ? "This T3 session lacks permission to write workspace files."
          : "T3 could not confirm saving the plan. Check the workspace path and file before trying again.");
      });
    }
    case "plan-export":
    case "copy-user-message":
    case "turn-item": {
      const session = attached();
      const detail = selectedThread(session, params.openThreadId);
      const threadId = params.threadId == null ? detail.id : ThreadId.make(stringParam(params, "threadId"));
      const itemId = TurnItemId.make(stringParam(params, "itemId"));
      const { item } = await runRpc(session, session.client[rpc.getTurnItem]({ threadId, itemId }),
        "T3 could not load this transcript item.");
      if (method === "turn-item") return { item: item === null ? null : encodeTurnItem(item) };
      if (method === "plan-export") {
        if (item?.type !== "proposed_plan" || item.streaming) throw new HelperError("T3 did not return a finished plan.");
        const stem = (proposedPlanTitle(item.markdown) ?? "plan").toLowerCase()
          .replace(/[`'".,!?()[\]{}]+/g, "").replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
        return { filename: `${stem || "plan"}.md`, contents: `${item.markdown.trimEnd()}\n` };
      }
      if (item?.type !== "user_message" || item.textOmitted) {
        throw new HelperError("T3 did not return the original user message.");
      }
      const presentation = resolveUserMessagePresentation({ ...item, role: "user", id: item.messageId });
      const resolved = item.context
        ? { text: presentation.text, records: item.context.records }
        : upgradeLegacyContextMessage(presentation.text);
      let { text, records } = resolved;
      if (!text.trim()) {
        // For a media-only message, stock T3 copies only context for media actually attached.
        if (presentation.attribution === "agent" || presentation.attribution === "guest" ||
            !item.attachments.every((file) => file.type === "image" ||
              (file.type === "file" && file.mimeType.startsWith("video/")))) {
          throw new HelperError("This T3 message has no copyable text.");
        }
        const media = new Set<string>(item.attachments.filter((file) =>
          file.type !== "image" || !file.name.startsWith("preview-annotation-")).map((file) => file.id));
        records = records.filter((record) => (record.kind === "image" || record.kind === "file") &&
          "attachmentId" in record && media.has(record.attachmentId));
        text = records.map(formatComposerContextReference).join("\n");
        if (!text) throw new HelperError("This T3 message has no copyable text.");
      }
      const fragment = records.length && session.environmentId
        ? encodeComposerContextFragment({ version: 1,
          source: { environmentId: session.environmentId, threadId: detail.id, messageId: item.messageId }, records })
        : null;
      return fragment ? { text, html: encodeComposerContextClipboardHtml(text, fragment) }
        : { text: replaceComposerContextReferences(text, (reference) => reference.label) };
    }
    case "workspace-file": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const cwd = threadWorkspace(session, threadId);
      if (!cwd) throw new HelperError("T3 does not have the source thread's workspace. Open that thread first.");
      const hostPath = cwd.startsWith("\\\\") || /^[a-z]:[\\/]/i.test(cwd) ? win32 : posix;
      const raw = stringParam(params, "path");
      const position = params.markdown === true ? parseMarkdownFileLink(raw) : { path: raw };
      if (!position) throw new HelperError("The Markdown destination is not a T3 workspace file.");
      const { path } = position;
      const relativePath = hostPath.isAbsolute(path) ? hostPath.relative(cwd, path) : path;
      if (!relativePath || /^[~\\]/.test(relativePath) || /^[a-z]:/i.test(relativePath) ||
          hostPath.isAbsolute(relativePath) || relativePath.split(/[\\/]+/).includes("..") ||
          path.split(/[\\/]+/).includes("..")) {
        throw new HelperError("The reference is not a file in the source thread's workspace.");
      }
      return runRpc(session, session.client[WS_METHODS.projectsReadFile]({ cwd, relativePath })).then((result) => ({ ...result, ...position })).catch(() => {
        throw new HelperError("T3 could not read this text file from the source workspace. Check that it exists and filesystem:read is granted.");
      });
    }
    case "file-read": {
      const session = attached();
      const rawPath = validatedFilePathParam(params);
      const threadIdRaw = optionalNonEmptyString(params, "threadId");
      const threadId = threadIdRaw === undefined ? undefined : ThreadId.make(threadIdRaw);
      const cwd = optionalNonEmptyString(params, "cwd") ?? (threadId === undefined ? undefined : threadWorkspace(session, threadId));
      if (!cwd) throw new HelperError("No workspace is available to read this file.");
      const auth = readAuthSession(session).catch(() => null);
      const outcome = await runRpc(
        session,
        session.client[WS_METHODS.projectsReadFile]({
          cwd,
          relativePath: rawPath,
          allowMissing: false,
        }).pipe(
          Effect.match({
            onSuccess: (result) => ({ ok: true as const, result }),
            onFailure: (error) => ({ ok: false as const, error: mapFileReadError(error) }),
          }),
        ),
        "T3 could not read this file.",
      );
      if (!outcome.ok) throw outcome.error;
      const result = outcome.result;
      return {
        relativePath: result.relativePath,
        contents: result.contents,
        byteLength: result.byteLength,
        truncated: result.truncated,
        exists: "exists" in result && typeof result.exists === "boolean" ? result.exists : true,
        readOnly: "readOnly" in result && typeof result.readOnly === "boolean" ? result.readOnly : false,
        revision: fileContentRevision(result.contents),
        // A server that does not say what this session may do refuses the save itself.
        refusal: editRefusal(rawPath, result, await auth.then((state) => state === null || sessionGrantsScope(state, AuthFilesystemWriteScope))),
      };
    }
    case "files-find":
      return findFiles(fileAccess(attached()), stringParam(params, "cwd"), typeof params.query === "string" ? params.query : "");
    case "files-search":
      return searchFiles(fileAccess(attached()), stringParam(params, "cwd"), stringParam(params, "query"),
        { regexp: params.regexp === true, caseSensitive: params.caseSensitive === true, wholeWord: params.wholeWord === true });
    case "file-write": {
      const session = attached();
      if (typeof params.contents !== "string") throw new HelperError("There is nothing to save.");
      return saveFile(fileAccess(session), { cwd: stringParam(params, "cwd"), path: validatedFilePathParam(params), contents: params.contents,
        revision: optionalNonEmptyString(params, "revision"), checks: serverAtLeast(session.serverVersion ?? "", "0.1.18") });
    }
    case "file-download": {
      const session = attached();
      const path = stringParam(params, "destination");
      if (!isAbsolute(path)) throw new HelperError("The name of the local file must be absolute.");
      const { url } = await handle("file-asset-url", { ...params, download: true }) as { url: string };
      try { await saveDownload(await fetch(url, { redirect: "error", signal: session.lifetime.signal }), path); }
      catch { throw new HelperError("T3 could not download this file."); }
      return { path };
    }
    case "file-asset-url": {
      const session = attached();
      const rawPath = validatedFilePathParam(params);
      const threadIdRaw = optionalNonEmptyString(params, "threadId");
      const threadId = threadIdRaw === undefined ? undefined : ThreadId.make(threadIdRaw);
      const cwd = optionalNonEmptyString(params, "cwd") ?? (threadId === undefined ? undefined : threadWorkspace(session, threadId));
      const insideWorkspace = params.insideWorkspace === true;
      const download = params.download === true;
      const createAssetUrl = async (resource: AssetResource) => {
        const outcome = await runRpc(
          session,
          session.client[WS_METHODS.assetsCreateUrl]({ resource }).pipe(
            Effect.match({
              onSuccess: (result) => ({ ok: true as const, result }),
              onFailure: (error) => ({ ok: false as const, error: mapAssetUrlError(error) }),
            }),
          ),
          "T3 could not create a preview URL for this file.",
        );
        if (!outcome.ok) throw outcome.error;
        const url = sessionUrl(session, outcome.result.relativeUrl, "/api/assets/");
        if (!url) throw new HelperError("T3 returned an invalid asset URL.");
        const sourcePath = "sourcePath" in outcome.result && typeof outcome.result.sourcePath === "string"
          ? outcome.result.sourcePath : null;
        return { url: url.href, expiresAt: outcome.result.expiresAt, sourcePath };
      };
      if (threadId !== undefined) {
        if (insideWorkspace && !download) {
          try {
            return await createAssetUrl({ _tag: "workspace-file", threadId, path: rawPath });
          } catch (error) {
            if (!(error instanceof HelperError) || (error.code !== "unsupported_type" && error.code !== "outside_workspace")) {
              throw error;
            }
          }
        }
        return createAssetUrl({
          _tag: "media-file",
          threadId,
          path: rawPath,
          ...(download ? { disposition: "attachment" as const } : {}),
        });
      }
      if (cwd !== undefined) {
        return createAssetUrl({
          _tag: "draft-workspace-file",
          cwd,
          path: rawPath,
          ...(download ? { disposition: "attachment" as const } : {}),
        });
      }
      throw new HelperError("No thread or workspace is available to preview this file.");
    }
    case "side-chat-list": {
      const session = attached();
      const { id } = selectedThread(session, params.openThreadId ?? params.threadId);
      const { threads } = await runRpc(session, session.client[rpc.getThreadFamily]({ threadId: id }),
        "Could not load T3 side chats.");
      return threads.filter((thread) => thread.lineage.sideChat === true && thread.lineage.parentThreadId === id)
        .map(({ id, title }) => ({ threadId: id, title }));
    }
    case "side-chat-create": {
      const session = attached();
      const { id } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (id !== params.threadId) throw new HelperError("The parent thread is no longer open.");
      using start = startTurn(session, id);
      const files = Array.isArray(params.files) ? params.files : [];
      let text = typeof params.text === "string" ? params.text : "";
      const paths = Array.isArray(params.mentions) ? [...new Set(params.mentions)] : [];
      const mentions = paths.length ? fileMentionRecords(paths) : [];
      if (mentions.length) {
        // A side chat runs in its parent's workspace.
        if (params.mentionWorkspace !== selectedThreadWorkspace(session, id)) {
          throw new HelperError("The thread workspace changed; remove the file mentions and search again.");
        }
        text = withMentionText(text, mentions);
      }
      if (!text.trim()) {
        if (!files.length) throw new HelperError("Missing or empty text.");
        text = ATTACHMENT_ONLY_BOOTSTRAP_PROMPT;
      }
      // Pasted thread and response references ride along, as they do on an ordinary send.
      const references = await submittedThreadContext(session, text, params.threadReferences);
      checkContextCount(mentions.length + references.length, files.length);
      const attachments = files.length ? await uploadDraftFiles(session, files) : [];
      const threadId = ThreadId.make(randomUUID());
      // The fork takes its parent's settings; the caller sends those it chose for the side chat.
      const settings = threadSettings.filter((setting) => params[setting] !== undefined)
        .map((setting) => threadSettingCommand(threadId, setting, params[setting]));
      await claiming(session, attachments, async () => {
        start.sameBranch();
        await dispatch(session, { type: "thread.fork", commandId: CommandId.make(randomUUID()),
          createdBy: "user", creationSource: "web", sourceThreadId: id, targetThreadId: threadId,
          sourcePoint: { type: "latest_stable" }, sideChat: true, title: "Side chat" });
      });
      try {
        await claiming(session, attachments, async () => { for (const setting of settings) await dispatch(session, setting); });
        await dispatch(session, { type: "message.dispatch", commandId: CommandId.make(randomUUID()),
          threadId, messageId: newMessageId(params), text, attachments,
          ...messageContext([...mentions, ...references], attachments),
          createdBy: "user",
          creationSource: "web", dispatchMode: { type: "start_immediately" } });
      } catch {
        throw new HelperError(`T3 created side chat ${threadId} but did not confirm the first message. Open it from the parent before retrying.`);
      }
      return { threadId };
    }
    case "fork-response": {
      const session = attached();
      const { projection } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (projection.thread.id !== params.threadId) throw new HelperError("The source thread is no longer open.");
      const sourceThreadId = ThreadId.make(stringParam(params, "sourceThreadId"));
      const sourceItemId = TurnItemId.make(stringParam(params, "sourceItemId"));
      const row = projection.visibleTurnItems.find((row) => row.sourceThreadId === sourceThreadId && row.sourceItemId === sourceItemId);
      const capabilities = sourceThreadId === projection.thread.id
        ? resolveV2ItemSupport(projection, sourceItemId).providerSession?.capabilities : undefined;
      if (!row || row.item.runId === null || !canForkProjectedAssistantItem({ projectedItem: row, capabilities })) {
        throw new HelperError("This response cannot be forked. Select a completed assistant response from a supported provider.");
      }
      const run = sourceThreadId === projection.thread.id ? projection.runs.find(({ id }) => id === row.item.runId) : undefined;
      if (run && !["completed", "waiting", "failed", "interrupted", "cancelled"].includes(run.status)) {
        throw new HelperError(run.status === "rolled_back" ? "A rolled-back run cannot be forked." : "Wait for the response's run to settle before forking.");
      }
      const threadId = ThreadId.make(randomUUID());
      await dispatch(session, { type: "thread.fork", commandId: CommandId.make(randomUUID()),
        createdBy: "user", creationSource: "web", sourceThreadId, targetThreadId: threadId,
        sourcePoint: { type: "run", runId: row.item.runId }, title: `${projection.thread.title} fork` });
      return { threadId };
    }
    case "merge-back": {
      const session = attached();
      const { projection } = selectedThread(session, params.openThreadId ?? params.threadId);
      const { thread } = projection;
      if (thread.id !== params.threadId) throw new HelperError("The fork is no longer open.");
      // Stock resolveMergeBackTargetThreadId: a run fork merges into its run's thread, else its parent.
      const targetThreadId = thread.lineage.relationshipToParent !== "fork" ? null
        : thread.forkedFrom?.type === "run" ? thread.forkedFrom.threadId : thread.lineage.parentThreadId;
      if (!targetThreadId) throw new HelperError("Only a fork can be merged back into its source conversation.");
      const run = resolveLatestMergeBackRun(projection);
      if (!run) throw new HelperError("Complete a run in this fork before merging it back.");
      await dispatch(session, { type: "thread.merge_back", commandId: CommandId.make(randomUUID()),
        createdBy: "user", creationSource: "web", sourceThreadId: thread.id, targetThreadId,
        sourcePoint: { type: "run", runId: run.id } });
      return { threadId: targetThreadId };
    }
    case "thread-delete-worktree": {
      const session = attached();
      return offerDeleteWorktree(session, ThreadId.make(stringParam(params, "threadId"))).catch(() => null);
    }
    case "thread-snooze-presets": {
      const { settings } = await readServerConfig(attached());
      return resolveSnoozePresets(new Date(), { presets: settings.snoozePresets }).map((preset) => ({
        ...preset,
        minutes: preset.id.startsWith("after:") ? Number(preset.id.slice(6)) : undefined,
      }));
    }
    case "thread-organize": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      const commandId = CommandId.make(randomUUID());
      const action = stringParam(params, "action");
      const target = { threadId, commandId };
      switch (action) {
        case "delete": return deleteThread(session, threadId, commandId, params.worktreePath);
        case "archive": return undoable(session, "archive", threadId, () => dispatch(session, { ...target, type: "thread.archive" }));
        case "restore": return dispatch(session, { ...target, type: "thread.unarchive" });
        case "pin": return dispatch(session, { ...target, type: "thread.pin" });
        case "unpin": return undoable(session, "unpin", threadId, () => dispatch(session, { ...target, type: "thread.unpin" }));
        case "move-up": return moveThread(session, threadId, -1, params.workingShelf !== false);
        case "move-down": return moveThread(session, threadId, 1, params.workingShelf !== false);
        case "settle": return undoable(session, "settle", threadId, () => dispatch(session, { ...target, type: "thread.settle" }));
        case "unsettle": return dispatch(session, { ...target, type: "thread.unsettle", reason: "user" });
        case "group": {
          if (!session.threadGroups) throw new HelperError("This T3 server or helper does not support thread groups.");
          if (!session.groupsEnabled) throw new HelperError("Enable thread groups in the server settings first.");
          if (params.expectedGroup === undefined) throw new HelperError("Refresh the group before changing its members.");
          const command = Schema.decodeUnknownSync(OrchestrationV2Command)({ ...target,
            type: "thread.group.set", group: params.group, expectedGroup: params.expectedGroup });
          return dispatch(session, command);
        }
        case "auto-settle": {
          if (!session.threadAutoSettleOptOut) throw new HelperError("This T3 server does not support per-thread auto-settle settings.");
          if (typeof params.enabled !== "boolean") throw new HelperError("Choose a per-thread auto-settle setting.");
          return dispatch(session, { ...target, type: "thread.auto-settle.set", enabled: params.enabled });
        }
        case "snooze": {
          const until = new Date(stringParam(params, "snoozedUntil"));
          if (!(until.valueOf() > Date.now())) throw new HelperError("Choose a future wake time.");
          return undoable(session, "snooze", threadId,
            () => dispatch(session, { ...target, type: "thread.snooze", snoozedUntil: until.toISOString() }));
        }
        case "wake": return dispatch(session, { ...target, type: "thread.unsnooze", reason: "user" });
        case "unread": return dispatch(session, { ...target, type: "thread.mark-unread" });
        case "dismiss-wake": return dispatch(session, { ...target, type: "thread.visit", visitedAt: stringParam(params, "wokeAt") });
        case "visit": return dispatch(session, { ...target, type: "thread.visit", visitedAt: new Date().toISOString(), opened: true,
          ...(typeof params.searchQuery === "string" && params.searchQuery ? { searchQuery: params.searchQuery.slice(0, 200) } : {}) });
        case "limit-recovery": {
          // Stock's usage-limit notice: resume the run at the provider's reset, or snooze until then.
          const flag = (value: unknown) => typeof value === "boolean" ? value : undefined;
          const autoResume = flag(params.autoResume), snooze = flag(params.snooze);
          const command = Schema.decodeUnknownSync(OrchestrationV2Command)({ ...target, type: "thread.metadata.update",
            limitRecovery: { runId: params.runId, resetAt: params.resetAt,
              ...(autoResume === undefined ? {} : { autoResume }), ...(snooze === undefined ? {} : { snooze }) } });
          return dispatch(session, command);
        }
        case "rename": return dispatch(session, { ...target, type: "thread.metadata.update", title: stringParam(params, "title").trim() });
        case "regenerate-title": return dispatch(session, { ...target, type: "thread.metadata.update", regenerateTitle: true });
        default: throw new HelperError("Unknown T3 thread action.");
      }
    }
    case "thread-undo":
      return undoThreads(attached());
    case "rewind-plan":
    case "rewind-prepare":
    case "rewind-cancel":
    case "rewind-commit":
      return rewindPrompt(attached(), params, method);
    case "open": {
      const session = attached();
      const id = ThreadId.make(stringParam(params, "threadId").trim());
      if (session.details.get(id)?.rewind.busy || (params.keep !== true && session.focus !== undefined &&
          session.details.get(session.focus)?.rewind.busy)) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      await subscribeThread(session, id, undefined, params.keep === true, params.focus !== false);
      return { threadId: id };
    }
    case "worktree-setup-cancel": {
      const session = attached();
      const threadId = ThreadId.make(stringParam(params, "threadId"));
      return runRpc(session, session.client[WS_METHODS.worktreeSetupCancel]({ threadId }), "T3 could not cancel the worktree setup.");
    }
    case "close": {
      const session = attached();
      const id = ThreadId.make(stringParam(params, "threadId").trim());
      for (const detail of [session.openings.get(id), session.details.get(id)]) {
        if (detail === undefined) continue;
        detail.initial.reject(new HelperError("The thread was closed."));
        detail.lifetime.abort();
      }
      session.openings.delete(id);
      session.details.delete(id);
      if (session.focus === id) session.focus = undefined;
      return { threadId: id };
    }
    case "watch-rows": {
      // T3 Shell reads thread rows (status, requests, last message) for every thread, so it
      // asks for a debounced rows-changed event on any row change, not just navigation changes.
      const session = attached();
      session.watchRows = params.enabled !== false;
      return { watching: session.watchRows };
    }
    case "paste-thread-context":
      return pastedThreadContext(attached(), params);
    case "send": {
      await threadOpened(attached(), params.openThreadId ?? params.threadId);
      const session = attached();
      const { id, rewind } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      using start = startTurn(session, id);
      const fresh = params.freshContext === true;
      if (fresh && session.freshContext !== true) throw new HelperError("This T3 server cannot start a fresh session.");
      // Stock ChatView.logic: a fresh session neither steers nor restarts; it queues.
      const mode = fresh && params.mode === "steer" ? "queue" : params.mode;
      if (mode !== undefined && mode !== "queue" && mode !== "steer") {
        throw new HelperError("Unknown T3 message delivery mode.");
      }
      const children = Array.isArray(params.sideChats) ? [...new Set(params.sideChats)] : [];
      let text = typeof params.text === "string" ? params.text : "";
      // Stock withReplyReference: the reply leads the message unless the text already cites it.
      const replyTo = params.replyTo == null ? undefined : decodeResponseContext(params.replyTo);
      if (replyTo && !collectComposerContextReferences(text).some(({ contextId }) => contextId === replyTo.contextId)) {
        text = `${formatComposerContextReference(replyTo)} ${text}`;
      }
      const references = [...(Array.isArray(params.threadReferences) ? params.threadReferences : []), ...(replyTo ? [replyTo] : [])];
      const records = new Map<string, DraftContextRecord | MentionContextRecord>(
        (await submittedThreadContext(session, text, references)).map((record) => [record.contextId, record]),
      );
      if (children.length) {
        if (children.length > COMPOSER_CONTEXT_MAX_RECORDS || !session.environmentId) throw new HelperError("Too many side-chat references.");
        const { threads } = await runRpc(session, session.client[rpc.getThreadFamily]({ threadId: id }));
        const byId = new Map(threads.filter(({ lineage }) => lineage.sideChat === true && lineage.parentThreadId === id)
          .map((thread) => [thread.id, thread]));
        const sideChats = children.map((child) => {
          const row = typeof child === "string" ? byId.get(ThreadId.make(child)) : undefined;
          if (!row) throw new HelperError("A referenced side chat does not belong to this T3 thread.");
          return threadContextRecord({ environmentId: session.environmentId!, threadId: row.id }, row.title);
        });
        for (const record of sideChats) records.set(record.contextId, record);
        text = [text.trimEnd(), sideChats.map(formatComposerContextReference).join(" ")].filter(Boolean).join("\n\n");
      }
      text = withThreadMentions(session, id, params, text, records);
      const files = Array.isArray(params.files) ? params.files : [];
      checkContextCount(records.size, files.length);
      if (!text.trim()) {
        if (!files.length) throw new HelperError("The T3 Code prompt is empty.");
        text = ATTACHMENT_ONLY_BOOTSTRAP_PROMPT;
      }
      const attachments = files.length ? await uploadDraftFiles(session, files) : [];
      let compacted: Awaited<ReturnType<typeof tokensToCompact>> = null;
      let behind = mode === "queue";
      const ready = () => {
        if (selectedThread(session, id).rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
        start.sameBranch(params.branch ?? undefined);
      };
      // An explicit mode sends into the context as it is.
      using _alone = !fresh && mode === undefined ? await sendAlone(session, id).catch(async (error: unknown) => {
        await releaseUploads(session, attachments.map((attachment) => attachment.id));
        throw error;
      }) : undefined;
      await claiming(session, attachments, async () => {
        ready();
        await adoptBranch(session, id, params, start);
        if (!fresh && mode === undefined) {
          behind = compactionPending(session, selectedThread(session, id));
          if (!behind) {
            compacted = await tokensToCompact(() => selectedThread(session, id).projection, text, async () => {
              const { providers, settings } = await readServerConfig(session);
              return { providers: providers as readonly ServerProvider[], settings };
            });
          }
        }
        ready();
        if (compacted !== null) {
          const compaction = compactOnReturn(id);
          await dispatch(session, compaction);
          session.compactions.set(id, { messageId: compaction.messageId, until: Date.now() + COMPACTION_SHOWS_MS });
          behind = true;
          ready();
        }
      });
      const sent = await dispatch(session, {
        type: "message.dispatch",
        commandId: CommandId.make(randomUUID()),
        messageId: newMessageId(params),
        threadId: id,
        text,
        ...messageContext(records.values(), attachments),
        attachments,
        createdBy: "user",
        creationSource: "web", // The upstream interactive-client provenance; no Emacs variant exists.
        ...(fresh ? { freshContext: true } : {}),
        ...(behind || mode === "queue" ? {} : { deliveryIntent: mode ?? "auto" }),
        dispatchMode: { type: behind ? "queue_after_active" : "start_immediately" },
      });
      return compacted === null ? sent : { ...sent, compacted };
    }
    case "resume-turn": {
      // As the web client's Resume: go on with the stopped turn, then let the queue behind it follow.
      const session = attached();
      const { id, projection, rewind } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      const runId = resumableRun(projection);
      if (runId === undefined || runId !== params.runId) throw new HelperError("This turn can no longer be resumed.");
      using start = startTurn(session, id);
      // Stock useComposerResume: it goes on as a new prompt would, on this branch, in the default mode, with the model it shows.
      const modelSelection = params.modelSelection == null ? projection.thread.modelSelection : decodeModelSelection(params.modelSelection);
      await adoptBranch(session, id, params, start);
      if (projection.thread.interactionMode !== "default") {
        start.sameBranch(params.branch ?? undefined);
        await dispatch(session, threadSettingCommand(id, "interactionMode", "default"));
      }
      start.sameBranch(params.branch ?? undefined);
      const result = await dispatch(session, { type: "message.dispatch", commandId: CommandId.make(randomUUID()),
        messageId: MessageId.make(randomUUID()), threadId: id, manualContinuationOfRunId: runId, modelSelection,
        // Only a server that cannot continue a turn itself reads the text.
        text: "Continue where you left off.", attachments: [], createdBy: "user", creationSource: "web",
        dispatchMode: { type: "start_immediately" } });
      return queueHeld(projection)
        ? await dispatch(session, { type: "queue.resume", commandId: CommandId.make(randomUUID()), threadId: id }) : result;
    }
    case "restart-agent": {
      // As the web client's Restart agent session: the next message starts a new process for the same conversation.
      const session = attached();
      const { id, projection, rewind } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      // The user agreed to stop these runs, not one that started since.
      const agreed = Array.isArray(params.runs) ? params.runs : [];
      if (projection.runs.some((run) => isActiveRun(run) && !agreed.includes(run.id))) {
        throw new HelperError("The agent has started to work. Restart it again to stop that.");
      }
      for (const { id: providerSessionId } of projection.providerSessions) {
        await dispatch(session, { type: "provider-session.detach", commandId: CommandId.make(randomUUID()), threadId: id,
          providerSessionId, reason: "client-requested" });
      }
      const instanceId = deriveThreadStructureRuntime(projection)?.providerInstanceId ?? projection.thread.modelSelection.instanceId;
      // The agent restarts even when its skills cannot be listed again now.
      const refreshed = await runRpc(session, session.client[WS_METHODS.serverRefreshProviders]({
        instanceId, cwd: selectedThreadWorkspace(session, id), fresh: true }), "").then(() => true, () => false);
      return { refreshed };
    }
    case "queued-prompt-edit":
    case "save-queued-prompt": {
      const session = attached();
      const { id, projection, rewind } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
      if (rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      const runId = RunId.make(stringParam(params, "runId"));
      const run = getUserQueuedThreadRuns(projection).find((entry) => entry.id === runId);
      const message = run && projection.messages.find(({ id }) => id === run.userMessageId);
      if (!message || message.context?.guest !== undefined) throw new HelperError("That T3 prompt is no longer editable.");
      const updatedAt = DateTime.formatIso(message.updatedAt);
      if (method === "queued-prompt-edit") {
        return { runId, updatedAt, attachments: message.attachments,
          text: isAttachmentOnlyBootstrapPrompt(message.text) ? "" : message.text };
      }
      if (params.updatedAt !== updatedAt) throw new HelperError("The queued prompt changed on T3. Your edit was not sent.");
      const keptIds = new Set(Array.isArray(params.keptAttachments) ? params.keptAttachments : []);
      const kept = message.attachments.filter(({ id }) => keptIds.has(id));
      const files = Array.isArray(params.files) ? params.files : [];
      if (kept.length + files.length > PROVIDER_SEND_TURN_MAX_ATTACHMENTS) throw new HelperError("Too many T3 attachments.");
      let text = typeof params.text === "string" ? params.text.trim() : "";
      const named = (text: string) => new Set(collectComposerContextReferences(text).map(({ contextId }) => contextId));
      const [before, used] = [named(message.text), named(text)];
      // A record goes when the edit took its reference out of the text.
      const records = new Map((message.context?.records ?? [])
        .filter((record) => (!("attachmentId" in record) || keptIds.has(record.attachmentId)) &&
          (record.kind !== "thread" && record.kind !== "environment" && record.kind !== "mention" && !before.has(record.contextId) || used.has(record.contextId)))
        .map((record) => [record.contextId, record]));
      for (const record of await submittedThreadContext(session, text, params.threadReferences)) records.set(record.contextId, record);
      text = withThreadMentions(session, id, params, text, records);
      checkContextCount(records.size, files.length);
      if (!text && !kept.length && !files.length) throw new HelperError("The queued draft is empty.");
      return finishQueuedEdit(files.length ? uploadDraftFiles(session, files) : [], () => {
        const latest = selectedThread(session, id);
        const latestRun = getUserQueuedThreadRuns(latest.projection).find((entry) => entry.id === runId);
        const latestMessage = latestRun && latest.projection.messages.find((entry) => entry.id === latestRun.userMessageId);
        return !latest.rewind.busy && !!latestMessage && latestMessage.id === message.id && latestMessage.context?.guest === undefined &&
          DateTime.formatIso(latestMessage.updatedAt) === updatedAt;
      }, () => new HelperError("The queued prompt changed on T3. Your edit was not sent."), (uploads) => dispatch(session, {
        type: "queued-run.edit", commandId: CommandId.make(randomUUID()), threadId: id, runId,
        text: text || ATTACHMENT_ONLY_BOOTSTRAP_PROMPT,
        ...(uploads.length || kept.length !== message.attachments.length ? { attachments: [...kept, ...uploads] } : {}),
        ...messageContext(records.values(), uploads, message.context !== undefined),
      }));
    }
    case "queued-prompts":
    case "start-queued-prompt":
    case "resume-queue":
    case "promote-queued-prompt":
    case "cancel-queued-prompt": {
      const session = attached();
      const detail = selectedThread(session, params.openThreadId ?? params.threadId);
      const { id, projection } = detail;
      if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
      if (method !== "queued-prompts" && detail.rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      const starts = method === "start-queued-prompt" || method === "resume-queue";
      using _start = starts ? startTurn(session, id) : undefined;
      if (starts) {
        if (resolveActiveThreadRun(projection) !== null || projection.thread.archivedAt !== null) {
          throw new HelperError("Queued prompts can only be started here while the thread is idle and not archived.");
        }
        if (method === "resume-queue") {
          if (!queueHeld(projection)) {
            throw new HelperError("This T3 thread has no held queue to resume.");
          }
          return await dispatch(session, { type: "queue.resume", commandId: CommandId.make(randomUUID()), threadId: id });
        }
      }
      if (method === "promote-queued-prompt" || (method === "queued-prompts" && params.forPromotion === true)) {
        const { activeRun, canPromoteToSteer, promoteSkipsCompaction, queuedRuns } = deriveThreadQueueWorkflowState(projection);
        if (detail.rewind.busy || projection.thread.archivedAt !== null || projection.thread.deletedAt !== null ||
            activeRun === null || !canPromoteToSteer) {
          throw new HelperError("This T3 run cannot accept a queued prompt now.");
        }
        const eligible = ({ run }: typeof queuedRuns[number]) =>
          run.steerWhenReadyRunId === undefined && (run.freshContext !== true || promoteSkipsCompaction);
        if (method === "promote-queued-prompt") {
          if (params.targetRunId !== activeRun.id) throw new HelperError("The active T3 run changed.");
          const queuedRunId = RunId.make(stringParam(params, "runId"));
          if (!queuedRuns.some((entry) => entry.run.id === queuedRunId && eligible(entry))) {
            throw new HelperError("That T3 prompt is no longer eligible for steering.");
          }
          return dispatch(session, { type: "queued-message.promote-to-steer", commandId: CommandId.make(randomUUID()),
            threadId: id, targetRunId: activeRun.id, queuedRunId });
        }
        return queuedRuns.filter(eligible).map(({ run, message }) => ({
          ...queuedPromptChoice(run.id, message), targetRunId: activeRun.id,
        }));
      }
      const queued = getUserQueuedThreadRuns(projection);
      if (method !== "queued-prompts") {
        const runId = RunId.make(stringParam(params, "runId"));
        if (!queued.some((run) => run.id === runId)) throw new HelperError("That T3 prompt is no longer queued.");
        const target = { commandId: CommandId.make(randomUUID()), threadId: id, runId };
        return await dispatch(session, method === "start-queued-prompt" ? { ...target, type: "queued-run.start" }
          : { ...target, type: "queued-run.cancel" });
      }
      const messages = new Map(projection.messages.map((message) => [message.id, message]));
      return queued.toSorted((a, b) => (a.queuePosition ?? a.ordinal) - (b.queuePosition ?? b.ordinal) || a.ordinal - b.ordinal)
        .flatMap((run) => {
          const message = messages.get(run.userMessageId);
          return params.forEdit === true && (!message || message.context?.guest !== undefined)
            ? [] : [queuedPromptChoice(run.id, message)];
        });
    }
    case "reorder-queued-prompt": {
      const session = attached();
      const { id, projection, rewind } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      const queued = new Set(getUserQueuedThreadRuns(projection).map((run) => run.id));
      const runId = RunId.make(stringParam(params, "runId"));
      if (!queued.has(runId)) throw new HelperError("That T3 prompt is no longer queued.");
      // Null moves the prompt to the end.
      const beforeRunId = params.beforeRunId === null ? null : RunId.make(stringParam(params, "beforeRunId"));
      if (beforeRunId !== null && !queued.has(beforeRunId)) throw new HelperError("The queue changed; check it again.");
      return dispatch(session, { type: "queued-run.reorder", commandId: CommandId.make(randomUUID()), threadId: id, runId, beforeRunId });
    }
    case "stop-subagent": {
      const session = attached();
      const { id, projection } = selectedThread(session, stringParam(params, "threadId"));
      const agent = projection.subagents.find(agent => agent.id === params.subagentId && agent.runId === params.runId);
      if (!agent?.runId || !["running", "waiting", "pending"].includes(agent.status)) {
        throw new HelperError("That subagent is no longer running.");
      }
      const stopped = dispatch(session, { type: "subagent.stop", commandId: CommandId.make(randomUUID()),
        threadId: id, runId: agent.runId, subagentId: agent.id });
      const child = agent.origin === "app_owned" ? agent.childThreadId : null;
      if (child === null) return stopped;
      // T3 leaves the end of such a task to a stop of its own thread, and older servers refuse the first command.
      await stopped.catch(() => undefined);
      return stopThread(session, child);
    }
    case "stop-workflow": {
      const session = attached();
      const { id, projection } = selectedThread(session, stringParam(params, "threadId"));
      const agent = projection.subagents.find((agent) => agent.id === params.subagentId);
      if (agent?.workflow === undefined || agent.status !== "running" || agent.runId !== params.runId) throw new HelperError("This workflow is no longer running.");
      return runRpc(session, session.client[rpc.stopWorkflow]({ threadId: id, subagentId: agent.id }).pipe(Effect.mapError((error) =>
        // Its message is a plain sentence that says why.
        new HelperError(error._tag === "OrchestrationV2StopWorkflowError" ? error.message : "T3 could not stop the workflow."))));
    }
    case "native-child-work": {
      const session = attached();
      return runRpc(session, session.client[rpc.getNativeChildWork]({ threadId: ThreadId.make(stringParam(params, "childThreadId")) }),
        "T3 could not read the subagent's steps.");
    }
    case "stop": {
      const session = attached();
      const { id, projection } = selectedThread(session, params.openThreadId ?? params.threadId);
      return stopThread(session, id, projection);
    }
    case "dismiss-question":
    case "answer-questions": {
      const session = attached();
      const { id, projection } = selectedThread(session, params.openThreadId ?? params.threadId);
      if (params.threadId !== id) throw new HelperError("The selected T3 thread changed.");
      const requestId = RuntimeRequestId.make(stringParam(params, "requestId"));
      const request = projection.runtimeRequests.find((entry) => entry.id === requestId);
      const answering = session.answering ??= new Set();
      if (answering.has(requestId)) throw new HelperError("Your last choice for this question is still on its way to T3.");
      // Its files can take a while: a later choice must not overtake it.
      answering.add(requestId);
      using _answering = { [Symbol.dispose]() { answering.delete(requestId); } };
      if (method === "dismiss-question") {
        if (request?.kind !== "user_input" || request.status !== "pending" || request.responseCapability.type !== "message") {
          throw new HelperError("This T3 question cannot be dismissed. Answer it or stop the turn if it is still live.");
        }
        return await dispatch(session, { type: "thread.user-input.dismiss", commandId: CommandId.make(randomUUID()), threadId: id, requestId });
      }
      if (request?.kind !== "user_input" || request.status !== "pending" || request.responseCapability.type === "not_resumable") {
        throw new HelperError("This T3 question is no longer answerable.");
      }
      const item = projection.turnItems.findLast((entry) => entry.type === "user_input_request" && entry.requestId === requestId);
      if (item?.type !== "user_input_request") throw new HelperError("The active T3 question could not be loaded.");
      // The turn that asked has ended: this answer starts another.
      using start = request.responseCapability.type === "message" ? startTurn(session, id) : undefined;
      const answers = new Map<string, string | string[]>();
      const typed = Object.values(params.answers ?? {}).filter((answer) => typeof answer === "string").join("\n");
      const references = await submittedThreadContext(session, typed, params.threadReferences);
      const filesByQuestionId = new Map<string, readonly unknown[]>();
      const input = params.answers;
      const files = params.files;
      for (const question of item.questions) {
        const answer = input && typeof input === "object" && Object.hasOwn(input, question.id)
          ? (input as Params)[question.id] : undefined;
        // Stock buildPendingUserInputAnswers: an optional choice left open gets no entry.
        if (answer === undefined && "required" in question && question.required === false) continue;
        if (typeof answer !== "string" && !(Array.isArray(answer) && answer.every((value) => typeof value === "string"))) {
          throw new HelperError("Each T3 question requires an answer.");
        }
        answers.set(question.id, typeof answer === "string" ? answerText(answer, references) : answer);
        const entries = files && typeof files === "object" && Object.hasOwn(files, question.id)
          ? (files as Params)[question.id] : undefined;
        if (Array.isArray(entries) && entries.length) filesByQuestionId.set(question.id, entries);
      }
      const attachments = new Map<string, Awaited<ReturnType<typeof uploadDraftFiles>>>();
      try {
        for (const [questionId, files] of filesByQuestionId) {
          attachments.set(questionId, await uploadDraftFiles(session, files));
        }
        start?.sameBranch();
      } catch (error) {
        await releaseUploads(session, [...attachments.values()].flat().map((attachment) => attachment.id));
        throw error;
      }
      return await dispatch(session, { type: "runtime-request.respond", commandId: CommandId.make(randomUUID()), threadId: id,
        requestId, answers: Object.fromEntries(answers),
        ...(attachments.size ? { attachmentsByQuestionId: Object.fromEntries(attachments) } : {}),
      });
    }
    case "respond": {
      const session = attached();
      const { id, projection } = selectedThread(session, params.openThreadId ?? params.threadId);
      const requestId = RuntimeRequestId.make(stringParam(params, "requestId").trim());
      let decision: ProviderApprovalDecision;
      try {
        decision = decodeDecision(params.decision);
      } catch {
        throw new HelperError("Unknown T3 approval decision.");
      }
      const request = projection.runtimeRequests.find((candidate) => candidate.id === requestId);
      if (request?.status !== "pending") throw new HelperError("The T3 request is no longer pending.");
      if (request.responseCapability.type !== "live" || request.kind === "user_input" ||
        request.kind === "auth_refresh" || request.kind === "dynamic_tool_call") {
        throw new HelperError("This T3 request does not accept a live approval response.");
      }
      const item = projection.turnItems.findLast((candidate) =>
        candidate.type === "approval_request" && candidate.requestId === requestId);
      if (item?.type === "approval_request" && item.options !== undefined &&
        !item.options.some((option) => option.decision === decision)) {
        throw new HelperError("That decision is not offered for this T3 approval request.");
      }
      // Stock sendApprovalFeedback: a decline may carry the composer's text when the request takes it.
      const feedback = typeof params.feedback === "string" ? params.feedback.trim() : "";
      if (feedback && (decision !== "decline" || request.responseCapability.supportsFeedback !== true)) {
        throw new HelperError("This T3 request does not take feedback.");
      }
      return dispatch(session, {
        type: "runtime-request.respond",
        commandId: CommandId.make(randomUUID()),
        threadId: id,
        requestId,
        decision,
        ...(feedback ? { feedback } : {}),
      });
    }
    case "answer-guest-message": {
      // As the web client's Send and Dismiss: the server supplies the guest's words and files.
      const session = attached();
      const { id, projection, rewind } = selectedThread(session, params.openThreadId ?? params.threadId);
      const { decision } = params;
      if (decision !== "send" && decision !== "dismiss") throw new HelperError("Unknown answer to a guest's message.");
      const waiting = projection.thread.guestShare?.messages.find((entry) =>
        entry.id === params.guestMessageId && entry.status === "pending");
      if (waiting === undefined) throw new HelperError(GUEST_MESSAGE_ANSWERED);
      if (waiting.text !== params.text ||
          !isDeepStrictEqual((waiting.attachments ?? []).map((file) => file.id), params.attachmentIds)) {
        throw new HelperError("This guest's message changed. Read it again before you answer it.");
      }
      const target = { commandId: CommandId.make(randomUUID()), threadId: id, guestMessageId: waiting.id };
      if (decision === "send" && rewind.busy) throw new HelperError("Wait for T3 to finish rewinding this thread.");
      // Sent, it is a turn as any other prompt.
      using _start = decision === "send" ? startTurn(session, id) : undefined;
      return await dispatch(session, decision === "dismiss" ? { type: "thread.guest-message.dismiss", ...target } :
        { type: "message.dispatch", ...target, messageId: MessageId.make(randomUUID()), text: "", attachments: [],
          dispatchMode: { type: "queue_after_active" }, createdBy: "user", creationSource: "web" });
    }
    default:
      if (isConnectMethod(method)) return connectRequest(method, params, (text, code) => new HelperError(text, code));
      if (isAdminMethod(method)) return adminRequest(adminAccess(attached()), method, params);
      if (isIssueMethod(method)) return issueRequest(issueAccess(attached()), method, params);
      if (isPullRequestMethod(method)) return pullRequestRequest(pullRequestAccess(attached()), method, params);
      throw new HelperError("Unknown helper method.");
  }
}

// T3 Code v0.1.17 copy helpers (thread titles, links, snooze presets) read gt-i18n's
// config and throw until it is initialized; the web and mobile clients do this at startup.
// Older T3 Code releases bundle a gt-i18n without initializeGT and need no setup.
const initializeGT = (gtI18n as { initializeGT?: (config: { defaultLocale: string }) => unknown }).initializeGT;
if (initializeGT) await initializeGT({ defaultLocale: "en" });

const input = createInterface({ input: stdin, crlfDelay: Infinity });
input.on("line", (line) => {
  let request: typeof Request.Type;
  try {
    request = decodeRequest(line);
  } catch {
    return; // No trustworthy request id to associate with the parse failure.
  }
  const { id, method } = request;
  let params: Params;
  try {
    params = decodeParams(request.params);
  } catch {
    emit({ id, error: "Expected a params object." });
    return;
  }
  void handle(method, params).then(
    (result) => emit({ id, result }),
    (error: unknown) => emit({
      id,
      error: message(error, "The T3 helper could not complete the request."),
      ...(errorCode(error) !== undefined ? { errorCode: errorCode(error) } : {}),
    }),
  );
});

function shutdown(): void {
  if (closing) return;
  closing = true;
  const session = active;
  active = undefined;
  if (session !== undefined) closeSession(session, "The T3 helper closed.");
  for (const subscriptionId of [...browserWatches.keys()]) removeBrowserWatch(subscriptionId);
  reaching?.abort();
  endConnectSignIn();
  closeTunnel();
  input.close();
  stdin.pause();
}

input.on("close", shutdown);
input.on("error", shutdown);
stdout.on("error", shutdown);
// Emacs sends SIGHUP when it exits; without a handler the pictures would stay behind.
for (const [signal, code] of [["SIGHUP", 129], ["SIGINT", 130], ["SIGTERM", 143]] as const) {
  process.once(signal, () => {
    shutdown();
    process.exit(code);
  });
}
