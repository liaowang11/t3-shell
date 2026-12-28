// Looking after a server: what its scheduled tasks, providers and own version need from the user.
import { webhookAddress } from "@t3tools/client-runtime/webhook-address";
import { type ScheduledTask, ScheduledTaskGetWebhookDeliveryInput, ScheduledTaskListWebhookDeliveriesInput,
  type ScheduledTaskWebhookEndpoint, WS_METHODS } from "@t3tools/contracts";
import type * as Effect from "effect/Effect";
import * as Schema from "effect/Schema";
import type { Client } from "./helper.ts";

export interface AdminAccess {
  readonly client: Client;
  readonly origin: string;
  /** FAILURE replaces an error that T3 did not write for the user. */
  readonly run: <A, E>(request: Effect.Effect<A, E>, failure: string, timeout?: number) => Promise<A>;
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

const METHODS: Readonly<Record<string, (access: AdminAccess, params: Params) => Promise<unknown>>> = {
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
