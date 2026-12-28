// Looking after a server: what its scheduled tasks, providers and own version need from the user.
import { providerRuntimeState, vendorInstallerNote } from "@t3tools/client-runtime/provider-install";
import { providerVersionRow } from "@t3tools/client-runtime/provider-page-text";
import { readProviderConfigString } from "@t3tools/client-runtime/provider-settings-form";
import { providerVersionState } from "@t3tools/client-runtime/provider-update";
import { webhookAddress } from "@t3tools/client-runtime/webhook-address";
import { AuthProvidersManageScope, type AuthSessionState, ProviderInstallCancelInput, type ProviderInstallState, ProviderInstanceId,
  type ServerProvider, sessionGrantsScope, type ScheduledTask, ScheduledTaskGetWebhookDeliveryInput, ScheduledTaskListWebhookDeliveriesInput,
  type ScheduledTaskWebhookEndpoint, WS_METHODS } from "@t3tools/contracts";
import * as Effect from "effect/Effect";
import * as Option from "effect/Option";
import * as Schema from "effect/Schema";
import * as Stream from "effect/Stream";
import { mSource } from "gt-i18n";
import type { Client } from "./helper.ts";

export interface AdminAccess {
  readonly client: Client;
  readonly origin: string;
  /** FAILURE replaces an error that T3 did not write for the user. */
  readonly run: <A, E>(request: Effect.Effect<A, E>, failure: string, timeout?: number) => Promise<A>;
  readonly auth: () => Promise<AuthSessionState | null>;
  readonly providers: () => Promise<readonly ServerProvider[]>;
  readonly tasks: () => Promise<readonly ScheduledTask[]>;
  /** Makes the kind of error whose message reaches the user. */
  readonly error: (message: string) => Error;
}

type Params = Readonly<Record<string, unknown>>;

// The web client's words for what became of a request.
const DELIVERY_LABELS: Readonly<Record<string, string>> = {
  dispatch_failed: "Run failed", duplicate: "Duplicate", coalesced: "Coalesced", filtered: "Filtered",
  rejected_signature: "Bad signature", disabled: "Task paused", rate_limited: "Rate limited", expired: "Too old",
};

const deliveryView = <Delivery extends { readonly outcome: string; readonly pendingWindow?: boolean | undefined }>(delivery: Delivery) => ({
  ...delivery, label: delivery.outcome === "accepted" ? (delivery.pendingWindow ? "Opened window" : "Ran")
    : DELIVERY_LABELS[delivery.outcome] ?? delivery.outcome.replaceAll("_", " "),
});

const address = ({ origin }: AdminAccess, endpoint: ScheduledTaskWebhookEndpoint) => {
  const { address: url, note } = webhookAddress(endpoint, origin);
  return { url, note };
};

const megabytes = new Intl.NumberFormat("en", { minimumFractionDigits: 1, maximumFractionDigits: 1 });
const UPDATE_TIMEOUT_MS = 600_000;

/** What a provider's page says of its program, and the one thing to do about it; null while there is nothing to say. */
function programView(provider: ServerProvider, installation: ProviderInstallState | null, config: unknown, manage: boolean) {
  const { enabled } = provider;
  const name = provider.displayName ?? provider.driver;
  const row = providerVersionRow(provider, { enabled, locked: !manage, dispatching: false, error: null, environment: "the server" });
  const version = providerVersionState(provider, { enabled, dispatching: false });
  const runtime = installation && providerRuntimeState(provider, installation,
    { name, enabled, customBinary: readProviderConfigString(config, "binaryPath").trim() !== "", managedRuntime: provider.driver === "antigravity" }, megabytes);
  const note = vendorInstallerNote(provider, installation);
  // A version update is offered once: by the row above when it can, else by the installer.
  const install = manage && runtime?.install && (enabled || runtime.installed) && !(runtime.install.isUpdate && version.run) ? runtime.install : null;
  const view = {
    ...(row && { update: { ...row, title: version.advisory?.title, detail: version.advisory?.detail, progress: version.progress } }),
    ...(version.restartNotice && { restart: version.restartNotice }),
    ...(runtime && { install: { status: runtime.status, running: runtime.running !== null, operationId: installation.operationId,
      failed: runtime.failed, message: runtime.message, installed: runtime.installed, canRemove: manage && runtime.canRemove,
      offer: install && { ...install, note: note && mSource(note) } } }),
  };
  return Object.keys(view).length ? view : null;
}

/** The view of each provider's program that has something to say, by instance. */
export async function providerPrograms(access: AdminAccess, providers: readonly ServerProvider[],
  instances: Readonly<Record<string, { readonly config?: unknown } | undefined>>) {
  const auth = await access.auth().catch(() => null);
  const manage = auth !== null && sessionGrantsScope(auth, AuthProvidersManageScope);
  return new Map(await Promise.all(providers.map(async (provider) => {
    const { instanceId } = provider;
    const installation = manage && provider.setup ? await installState(access, instanceId, undefined, "3 seconds").catch(() => undefined) : undefined;
    return [instanceId, programView(provider, installation ?? null, instances[instanceId]?.config, manage)] as const;
  })));
}

/** How the installation of INSTANCE-ID stands once it differs from SEEN; undefined when it did not in time. */
const installState = (access: AdminAccess, instanceId: ProviderInstanceId, seen: unknown, wait: "3 seconds" | "20 seconds") =>
  access.run(access.client[WS_METHODS.providerInstallSubscribe]({ instanceId }).pipe(
    Stream.filter((state) => JSON.stringify(state) !== seen), Stream.runHead,
    Effect.timeoutOption(wait), Effect.map((state) => Option.getOrUndefined(Option.flatten(state)))),
  "T3 could not say how the installation stands. Refresh settings.");

const installStep = (state: ProviderInstallState | undefined) => state ? {
  phase: state.phase, operationId: state.operationId, message: state.message, seen: JSON.stringify(state),
  running: state.phase === "downloading" || state.phase === "extracting" || state.phase === "verifying",
  percent: state.phase === "downloading" && state.totalBytes ? Math.min(100, Math.round(state.downloadedBytes / state.totalBytes * 100)) : null,
  downloaded: state.phase === "downloading" ? `${megabytes.format(state.downloadedBytes / 1_000_000)} MB` : null,
} : null;

const METHODS: Readonly<Record<string, (access: AdminAccess, params: Params) => Promise<unknown>>> = {
  async "provider-update"(access, params) {
    const instanceId = Schema.decodeUnknownSync(ProviderInstanceId)(params.instanceId);
    const provider = (await access.providers()).find((item) => item.instanceId === instanceId);
    if (!provider) throw access.error("T3 no longer lists this provider.");
    await access.run(access.client[WS_METHODS.serverUpdateProvider]({ provider: provider.driver, instanceId,
      ...(typeof params.targetVersion === "string" ? { targetVersion: params.targetVersion } : {}) }),
    "T3 did not confirm the update. Refresh settings before trying again.", UPDATE_TIMEOUT_MS);
    return null;
  },
  async "provider-install"(access, params) {
    const instanceId = Schema.decodeUnknownSync(ProviderInstanceId)(params.instanceId);
    const failure = "T3 did not confirm this. Refresh settings before trying again.";
    switch (params.action) {
      case "start": return installStep(await access.run(access.client[WS_METHODS.providerInstallStart]({ instanceId }), failure));
      case "wait": return installStep(await installState(access, instanceId, params.seen, "20 seconds"));
      case "cancel": return installStep(await access.run(access.client[WS_METHODS.providerInstallCancel](
        Schema.decodeUnknownSync(ProviderInstallCancelInput)({ instanceId, operationId: params.operationId })), failure));
      case "remove": return installStep(await access.run(access.client[WS_METHODS.providerInstallRemove]({ instanceId }), failure));
      default: throw access.error("Unknown installation action.");
    }
  },
  async "webhook-url"(access, { id }) {
    const endpoint = (await access.tasks()).find((task) => task.id === id)?.webhook;
    if (!endpoint) throw access.error("This task has no webhook URL.");
    return address(access, endpoint);
  },
  async "webhook-renew"(access, { id }) {
    const { id: task } = Schema.decodeUnknownSync(ScheduledTaskListWebhookDeliveriesInput)({ id });
    const { task: { webhook } } = await access.run(access.client[WS_METHODS.scheduledTasksRotateWebhookToken]({ id: task }),
      "T3 did not confirm the new URL. Refresh before trying again.");
    if (!webhook) throw access.error("This task has no webhook URL.");
    return address(access, webhook);
  },
  async "webhook-deliveries"(access, { id }) {
    const input = Schema.decodeUnknownSync(ScheduledTaskListWebhookDeliveriesInput)({ id, acceptAnyOutcome: true });
    const { deliveries } = await access.run(access.client[WS_METHODS.scheduledTasksListWebhookDeliveries](input),
      "T3 could not list the requests to this webhook.");
    return deliveries.map(deliveryView);
  },
  async "webhook-delivery"(access, { id, deliveryId }) {
    const input = Schema.decodeUnknownSync(ScheduledTaskGetWebhookDeliveryInput)({ id, deliveryId, acceptAnyOutcome: true });
    const { delivery } = await access.run(access.client[WS_METHODS.scheduledTasksGetWebhookDelivery](input),
      "T3 could not read this request. It may have been removed.");
    return deliveryView(delivery);
  },
};

export const isAdminMethod = (method: unknown): method is string => typeof method === "string" && Object.hasOwn(METHODS, method);

export const adminRequest = (access: AdminAccess, method: string, params: Params) => METHODS[method]!(access, params);
