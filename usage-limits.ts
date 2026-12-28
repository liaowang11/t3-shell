// The limits of every account a server knows: its providers' and those of its pooled usage sources.
import { AuthProvidersManageScope, EnvironmentId, ProviderConsumeResetCreditInput, sessionGrantsScope, WS_METHODS } from "@t3tools/contracts";
import type { ProviderConsumeResetCreditOutcome, ServerProvider, UsageLimitSourceSnapshots } from "@t3tools/contracts";
import { withProviderUsageAccess } from "@t3tools/contracts/providerInstance";
import { collectHttpQuotaSources, collectLimitAccounts } from "@t3tools/shared/usageLimits";
import { collectLimitNotices, resetCreditChoices } from "@t3tools/shared/usageLimitsCopy";
import * as Effect from "effect/Effect";
import * as Option from "effect/Option";
import * as Schema from "effect/Schema";
import * as Stream from "effect/Stream";
import type { AdminAccess, AdminMethods } from "./server-admin.ts";

/** The accounts of the server's pooled usage sources; none when it has none or does not answer in time. */
async function readSources({ client, run, server }: AdminAccess): Promise<UsageLimitSourceSnapshots> {
  if (server.capabilities.usageLimitSources !== true) return [];
  const event = await run(client[WS_METHODS.subscribeServerConfig]({ usageLimitSources: true, omitKeybindings: true }).pipe(
    Stream.filter(({ type }) => type === "usageLimitSourcesUpdated"), Stream.runHead,
    Effect.timeoutOption("5 seconds"), Effect.map((found) => Option.getOrUndefined(Option.flatten(found)))),
  "T3 could not read the usage sources.");
  return event?.type === "usageLimitSourcesUpdated" ? event.payload.sources : [];
}

/** Each account's windows and reset credits, and what to say of the sources that could not be read. */
export async function usageLimits(access: AdminAccess, environmentId: string, providers: readonly ServerProvider[]) {
  const [sources, auth] = await Promise.all([readSources(access).catch(() => null), access.auth().catch(() => null)]);
  const manage = auth !== null && sessionGrantsScope(auth, AuthProvidersManageScope);
  const view = (providers: readonly ServerProvider[]) => new Map([[EnvironmentId.make(environmentId),
    { entry: { target: { label: "" } }, serverConfig: { providers, usageLimitSources: sources ?? [] } }]]);
  const accounts = collectLimitAccounts(view(providers));
  const credits = (account: (typeof accounts)[number] | undefined) => {
    const { redeem, limits: { resetCredits } } = account ?? { limits: {} };
    return !redeem || !resetCredits?.availableCount ? [] : resetCreditChoices(resetCredits, redeem.input, Date.now())
      .map(({ summary, actionLabel, confirmDescription, availableCount, input }) => ({ summary, description: confirmDescription, input,
        action: manage && availableCount > 0 ? actionLabel : null }));
  };
  const limits = [
    ...providers.flatMap((provider) => {
      const usage = provider.usageLimits;
      // Two providers can use one account, whose credits are then listed once.
      return usage ? [{ name: provider.displayName || provider.instanceId, windows: usage.windows, unavailable: usage.unavailable,
        needsUsageAccess: usage.needsUsageAccess === true, zeroSpendCap: usage.zeroSpendCap === true, via: null,
        credits: credits(accounts.find(({ namedBy }) => namedBy?.instanceId === provider.instanceId)) }] : [];
    }),
    ...accounts.filter(({ environments }) => environments.length === 0).map((account) => ({
      name: account.email ?? account.displayName ?? account.driver, plan: account.plan, via: account.sourceLabel, windows: account.limits.windows,
      zeroSpendCap: account.limits.zeroSpendCap === true, credits: credits(account) })),
    ...collectHttpQuotaSources(view([])).flatMap(({ label, quotaAccounts = [] }) =>
      quotaAccounts.map((account) => ({ name: account.label, via: label, windows: account.windows, credits: [] }))),
  ];
  return { limits, manage, notices: sources ? collectLimitNotices(view([])) : ["The usage sources could not be read."] };
}

// The web client's words for what became of a reset credit.
const OUTCOMES: Record<ProviderConsumeResetCreditOutcome, string> = {
  reset: "Reset applied. Your windows have cleared.", nothingToReset: "Nothing to reset right now.",
  noCredit: "No reset credit left.", alreadyRedeemed: "That credit was already redeemed.",
};

export const USAGE_METHODS: AdminMethods = {
  "usage-reset": async ({ client, run }, { input }) => {
    const { outcome, warning } = await run(client[WS_METHODS.providerConsumeResetCredit](Schema.decodeUnknownSync(ProviderConsumeResetCreditInput)(input)),
      "T3 did not confirm this. Refresh usage before trying again.");
    return warning ?? OUTCOMES[outcome];
  },
  /** Lets T3 read a provider's history and sign-in, which its usage and limits come from. */
  "usage-allow": async (access, { instanceId }) => {
    const { providers, settings } = await access.config();
    const provider = providers.find((item) => item.instanceId === instanceId);
    if (!provider) throw access.error("T3 no longer lists this provider.");
    const instance = withProviderUsageAccess(settings.providerInstances[provider.instanceId], provider.driver, "allowed");
    await access.run(access.client[WS_METHODS.serverUpdateSettings]({ patch: {},
      providerInstanceMutation: { operation: "upsert", instanceId: provider.instanceId, instance } }), "T3 did not confirm the change. Refresh usage before trying again.");
    return null;
  },
};
