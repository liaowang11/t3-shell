// The server settings Emacs may show and change, under the web's headings and in its words. Only these cross
// the helper boundary: provider environments, driver configuration and credential maps stay on the T3 side.
import { RuntimeMode } from "@t3tools/contracts";
import { globalIdleCompaction, IDLE_COMPACTION_MODES, idleCompactionPatch, readsIdleCompactionModes } from "@t3tools/contracts/settings";
import type { IdleCompactionMode, ServerSettings } from "@t3tools/contracts/settings";

type Choice = { readonly value: string; readonly label: string };
type Settings = Record<string, unknown>;
interface Preference {
  /** A setting's key, or "group.key" inside a group of settings. */
  readonly key: string;
  readonly label: string;
  /** Default "toggle". A "nullable" is a choice, and a "days" a number, that can be unset. */
  readonly kind?: "toggle" | "choice" | "nullable" | "model" | "required-model" | "days" | "text";
  readonly choices?: readonly Choice[];
  readonly minimum?: number;
  readonly maximum?: number;
  /** What an unset value or an empty text means. */
  readonly empty?: string;
  /** The capability without which the server ignores the setting. */
  readonly needs?: string;
  readonly shown?: (settings: Settings) => boolean;
}

const words = (labels: Record<string, string>): Choice[] => Object.entries(labels).map(([value, label]) => ({ value, label }));
const age = { kind: "days", minimum: 1, maximum: 3650, needs: "storageCleanup" } as const;

const preferences: Record<string, readonly Preference[]> = {
  Providers: [
    { key: "autoUpdateProviders", label: "Automatically update provider CLIs" },
    { key: "compactIdleThreads", label: "Compact idle threads", kind: "choice", choices: IDLE_COMPACTION_MODES },
  ],
  Threads: [
    { key: "defaultModelSelection", label: "Default model", kind: "model", empty: "Automatic" },
    { key: "fallbackModelSelection", label: "Fallback model", kind: "model" },
    { key: "defaultRuntimeMode", label: "Permissions", kind: "choice", choices: words({ "approval-required": "Supervised",
      "auto-accept-edits": "Auto-accept edits", auto: "Auto", "full-access": "Full access" } satisfies Record<RuntimeMode, string>) },
    { key: "defaultThreadEnvMode", label: "New threads", kind: "nullable", choices: words({ local: "Current checkout", worktree: "New worktree" }) },
    { key: "textGenerationModelSelection", label: "Text generation model", kind: "required-model" },
    { key: "promptSuggestionsEnabled", label: "Suggest next prompt" },
    { key: "responseStreamingMode", label: "Response streaming", kind: "choice",
      choices: words({ turn: "Wait for the full response", paragraph: "Show finished paragraphs" }) },
    { key: "snoozeLimitedThreads", label: "Snooze until limits reset" },
    { key: "autoResumeLimitedThreads", label: "Resume after usage limits" },
    { key: "sidebarAutoSettleOnMerge", label: "Auto-settle merged threads" },
    { key: "sidebarAutoSettleAfterDays", label: "Auto-settle inactive threads", kind: "days", minimum: 1, maximum: 90 },
    { key: "sidebarAutoSettleKeepPullRequests", label: "Keep threads with a PR" },
  ],
  "Source control & issues": [
    { key: "defaultAutoPull", label: "Automatically pull" },
    { key: "removeAgentCreditsOnMerge", label: "Remove agent credits when merging" },
    { key: "pullRequestMergeMethod", label: "Default merge method", kind: "nullable",
      choices: words({ merge: "Merge", squash: "Squash and merge", rebase: "Rebase and merge", "fast-forward": "Fast-forward merge" }) },
    { key: "reviewGuidesEnabled", label: "Review guides (beta)" },
    { key: "reviewGuideModelSelection", label: "Review guide model", kind: "model", empty: "Writer model" },
  ],
  Worktrees: [
    { key: "worktreesDirectory", label: "Worktree location", kind: "text", empty: "Default", needs: "worktreesDirectory" },
    { key: "newWorktreesStartFromOrigin", label: "Start from remote" },
    { key: "worktreeSubmodules", label: "Submodules", kind: "nullable",
      choices: words({ recursive: "Recursive", "top-level": "Top level only", none: "Skip" }) },
    { key: "branchNamingMode", label: "Worktree branch naming", kind: "choice",
      choices: words({ static: "Static prefix", semantic: "Semantic prefix", custom: "Custom instructions" }) },
    { key: "branchNamePrefix", label: "Branch prefix", kind: "text", empty: "No prefix", shown: ({ branchNamingMode }) => branchNamingMode === "static" },
    { key: "branchNameInstructions", label: "Branch naming instructions", kind: "text", empty: "None",
      shown: ({ branchNamingMode }) => branchNamingMode === "custom" },
    { key: "storageCleanup.worktreeOnDelete", label: "Delete worktrees with deleted threads", needs: "storageCleanup" },
    { key: "storageCleanup.worktreeOnMerge", label: "Delete merged worktrees", needs: "storageCleanup" },
    { key: "storageCleanup.worktreeAfterDays", label: "Delete inactive worktrees", ...age },
    { key: "storageCleanup.worktreeSettledAfterDays", label: "Delete settled worktrees", ...age, minimum: 0, needs: "settledWorktreeCleanup" },
    { key: "storageCleanup.worktreeUnchanged", label: "Delete unchanged worktrees", needs: "storageCleanup" },
    { key: "storageCleanup.worktreeKeepWhen", label: "Keep worktrees with local changes", kind: "choice", needs: "storageCleanupRun",
      choices: words({ "any-local-files": "Any local files", "uncommitted-changes": "Uncommitted changes", "tracked-changes": "Edited tracked files" }) },
  ],
  Environments: [
    { key: "environmentName", label: "Environment name", kind: "text", empty: "The machine's name", needs: "environmentName" },
  ],
  Maintenance: [
    { key: "enableProviderUpdateChecks", label: "Provider update checks" },
    { key: "continueThreadsAfterServerUpdate", label: "Continue threads after restarts" },
    { key: "keepAwakeWhileAgentsWork", label: "Keep awake while agents work" },
    { key: "storageCleanup.browserArtifactsAfterDays", label: "Delete old browser artifacts", ...age },
    { key: "storageCleanup.logsAfterDays", label: "Delete old rotated logs", ...age },
  ],
  Labs: [
    { key: "threadGroupsEnabled", label: "Thread groups", needs: "threadGroups" },
    { key: "guestSharingEnabled", label: "Guest links" },
    { key: "workflowsEnabled", label: "Workflows" },
    { key: "backgroundCompactionEnabled", label: "Background compaction" },
    { key: "fastWorktreeCheckout", label: "Fast worktree checkout", needs: "fastWorktreeCheckout" },
    { key: "deleteOldToolCalls", label: "Delete old tool calls", needs: "deleteOldToolCalls" },
  ],
};

/** The rows for SETTINGS of a server that supports what CAPABILITIES names. */
export function preferenceRows(settings: ServerSettings, capabilities: Record<string, unknown>) {
  const all: Settings = settings;
  return Object.entries(preferences).flatMap(([section, rows]) => rows.flatMap(({ needs, shown, kind = "toggle", ...row }) => {
    const [name, field] = row.key.split(".") as [string, string?];
    const owner = field === undefined ? all : all[name] as Settings | undefined;
    if (!owner || !Object.hasOwn(owner, field ?? name) || (needs && capabilities[needs] !== true) || shown?.(all) === false) return [];
    const idle = name === "compactIdleThreads";
    // A server from before the modes has only a switch, which cannot say "Never".
    const choices = idle && !readsIdleCompactionModes(settings) ? row.choices?.filter(({ value }) => value !== "off") : row.choices;
    const value = idle ? globalIdleCompaction(settings) : owner[field ?? name];
    return [{ ...row, section, kind, choices, value, revision: JSON.stringify(value) }];
  }));
}

/** The change to SETTINGS that gives the preference KEY this VALUE. */
export function preferencePatch(settings: ServerSettings, key: string, value: unknown): Settings {
  if (key === "compactIdleThreads") return idleCompactionPatch(settings, value as IdleCompactionMode);
  const [name, field] = key.split(".") as [string, string?];
  return { [name]: field === undefined ? value : { [field]: value } };
}
