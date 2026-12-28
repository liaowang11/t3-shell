// Who can connect to a server, and which machines it is linked to.
import { accessScopeCountLabel, accessUnavailableMessage, clientSessionName, delegatableScopes, environmentAccessLists, isClientSessionLive,
  pairingScopePreset, pairingScopeWarning, resolveDirectPairingUrl, revokeClientConsequence, revokedOtherClientsMessage } from "@t3tools/client-runtime/environment-access";
import { AuthAccessWriteScope, AuthClientSessionRevokeResult, AuthCreatePairingCredentialInput, AuthOtherClientSessionsRevokeResult, AuthPairingCredentialResult,
  AuthPairingLinkRevokeResult, EnvironmentId, PeerLinkCreateInput, sessionGrantsScope, WS_METHODS } from "@t3tools/contracts";
import { AUTH_SCOPE_OPTIONS } from "@t3tools/shared/authScopeOptions";
import { isLocalLoopbackHost } from "@t3tools/shared/hostClassification";
import * as DateTime from "effect/DateTime";
import * as Effect from "effect/Effect";
import * as Option from "effect/Option";
import * as Schema from "effect/Schema";
import * as Stream from "effect/Stream";
import { mSource } from "gt-i18n";
import { parsePairingInput } from "./dpop-auth.ts";
import type { AdminAccess, AdminMethods } from "./server-admin.ts";

const UNSURE = "T3 did not confirm this. Refresh before trying again.";
const iso = (time: DateTime.DateTime) => DateTime.formatIso(time);

/** Why a linked machine cannot hand out a pairing, in words for the user. */
const PAIR_REFUSALS = {
  link_access: "The link to it needs full access to pair Emacs with it.",
  version: "It runs a T3 from before this.",
  refused: "It refused to pair a client over the link.",
  unreachable: "The server could not reach it.",
} as const;

async function readMachines({ client, run, server }: AdminAccess) {
  if (server.capabilities.peerLinks !== true) return null;
  const { links } = await run(client[WS_METHODS.peerLinksList]({}), "T3 could not list the linked machines.");
  return links.map((link) => ({ id: link.environmentId, label: link.label, urls: link.urls, access: link.access, status: link.status,
    expiresAt: iso(link.expiresAt), problem: link.lastError }));
}

async function readClients({ client, run, config }: AdminAccess) {
  const snapshot = await run(client[WS_METHODS.subscribeAuthAccess]({}).pipe(
    Stream.filter(({ type }) => type === "snapshot"), Stream.runHead, Effect.map(Option.getOrUndefined)), "T3 could not say who has access.");
  if (snapshot?.type !== "snapshot") throw new Error("No access snapshot");
  const lists = environmentAccessLists(snapshot.payload);
  const { requireConnectDeviceApproval } = (await config()).settings;
  return {
    clients: lists.clientSessions.map((session) => ({ id: session.sessionId, name: clientSessionName(session), current: session.current,
      live: isClientSessionLive(session), seenAt: session.lastConnectedAt, expiresAt: session.expiresAt,
      permissions: accessScopeCountLabel(session.scopes), consequence: revokeClientConsequence(session, null, requireConnectDeviceApproval) })),
    links: lists.pairingLinks.map((link) => ({ id: link.id, name: link.label ?? "Pairing link", expiresAt: link.expiresAt,
      permissions: accessScopeCountLabel(link.scopes) })),
  };
}

export const ACCESS_METHODS: AdminMethods = {
  async access(access) {
    const session = await access.auth().catch(() => null);
    const unavailable = accessUnavailableMessage({ connected: true, session, sessionFailed: session === null });
    const delegatable = delegatableScopes(session);
    const [lists, machines] = await Promise.all([unavailable ? { clients: [], links: [] } : readClients(access),
      // Reading the links needs access too; without it the page says so once.
      unavailable ? null : readMachines(access)]);
    return { unavailable, ...lists, machines, canLink: machines !== null, canChange: session !== null && sessionGrantsScope(session, AuthAccessWriteScope),
      presets: (["standard", "read-only"] as const).map((preset) => ({ label: preset === "standard" ? "Standard" : "Read-only",
        scopes: pairingScopePreset(preset, delegatable) })),
      scopes: AUTH_SCOPE_OPTIONS.filter(({ scope }) => delegatable.includes(scope)).map(({ scope, title, description }) =>
        ({ scope, title: mSource(title), description: pairingScopeWarning(scope) ?? mSource(description) })) };
  },
  async "access-create-link"({ post, origin }, { name, scopes }) {
    const input = Schema.decodeUnknownSync(AuthCreatePairingCredentialInput)({ ...(typeof name === "string" && name.trim() ? { label: name.trim() } : {}), scopes });
    const { credential, expiresAt } = await post("/api/auth/pairing-token", input, AuthPairingCredentialResult, "T3 could not create a pairing link.");
    return { url: resolveDirectPairingUrl(origin, credential), expiresAt: iso(expiresAt), local: isLocalLoopbackHost(new URL(origin).hostname) };
  },
  async "access-revoke-link"({ post }, { id }) {
    return post("/api/auth/pairing-links/revoke", { id }, AuthPairingLinkRevokeResult, UNSURE);
  },
  async "access-revoke-client"({ post }, { id }) {
    return post("/api/auth/clients/revoke", { sessionId: id }, AuthClientSessionRevokeResult, UNSURE);
  },
  async "access-revoke-others"({ post }) {
    const { revokedCount } = await post("/api/auth/clients/revoke-others", undefined, AuthOtherClientSessionsRevokeResult, UNSURE);
    return { text: revokedOtherClientsMessage(revokedCount) };
  },
  /** ADDRESS is a pairing link, or a server's address that CODE belongs to. */
  async "machine-link"({ client, run }, { address, code, access }) {
    const { origin, credential } = parsePairingInput(typeof code === "string" && code ? { url: String(address), code } : { pairingUrl: String(address) });
    const input = Schema.decodeUnknownSync(PeerLinkCreateInput)({ url: origin, pairingCode: credential, access });
    return { label: (await run(client[WS_METHODS.peerLinksLink](input), "T3 did not confirm the link. Refresh before trying again.", 60_000)).label };
  },
  async "machine-unlink"({ client, run }, { id }) {
    const { endedThere } = await run(client[WS_METHODS.peerLinksUnlink]({ environmentId: Schema.decodeUnknownSync(EnvironmentId)(id) }), UNSURE, 60_000);
    return { endedThere: endedThere !== false };
  },
  /** What Emacs needs to pair with a linked machine: a one-time code, or TEXT that says why there is none. */
  async "machine-pair"({ client, run, reaches }, { id }) {
    const environmentId = Schema.decodeUnknownSync(EnvironmentId)(id);
    const result = await run(client[WS_METHODS.peerLinksPairClient]({ environmentId }), "T3 could not get a pairing code from that machine.", 60_000);
    // Only one address uses the code up: take the first that answers as that machine, one that keeps it private if any does.
    const urls = [...result.urls].sort((a, b) => Number(b.startsWith("https:")) - Number(a.startsWith("https:")));
    const reached = await Promise.all(urls.map((url) => reaches(url, environmentId)));
    const url = urls.find((_, index) => reached[index]);
    if (result.type === "unsupported") return { label: result.label, url: url ?? urls[0], text: PAIR_REFUSALS[result.reason] };
    return url ? { label: result.label, url, code: result.credential }
      : { label: result.label, url: urls[0], text: "This computer cannot reach it at any address the server knows." };
  },
};
