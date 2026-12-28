// The MCP servers T3 gives to every agent: reading, saving and signing in to them.  No secret leaves this file.
import { initialDraft, draftProblem, draftProblemCopy, type McpServerDraft, type McpServerFormMode, newVariableDraft,
  saveServerDraft, takenServerNames, transportHasStoredSecrets } from "@t3tools/client-runtime/mcp-server-form";
import { formatAgentSourcesDetail, GATEWAY_OFF_MESSAGES, gatewayOffImpact, groupMcpServers, isAgentMcpServerInT3, MCP_SERVER_GROUP_LABELS,
  type McpServerCommands, mcpServerNote, mcpServerNoteCopy, offersMcpSignIn, removeMcpServer, removeMcpServerCopy } from "@t3tools/client-runtime/tools-settings";
import { type AgentMcpServer, type McpGatewayServer, McpServerName, type McpServerConfig, mcpServerTransportSummary, type ServerSettings, suggestMcpServerName,
  WS_METHODS } from "@t3tools/contracts";
import { mcpServerStartsEagerly } from "@t3tools/shared/agentTools";
import * as Schema from "effect/Schema";
import { mSource } from "gt-i18n";
import type { AdminAccess, AdminMethods } from "./server-admin.ts";

const UNSAVED = "T3 did not confirm the change. Refresh before trying again.";

const commands = ({ client, run }: AdminAccess): McpServerCommands => {
  // A failure throws, so that no caller goes on.
  const done = { _tag: "Success" } as never;
  return { signOut: async (input) => { await run(client[WS_METHODS.mcpGatewaySignOut](input), "T3 could not sign out of this server."); return done; },
    save: async (patch) => { await run(client[WS_METHODS.serverUpdateSettings]({ patch }), UNSAVED); return done; } };
};

function serverView(name: string, config: McpServerConfig, settings: ServerSettings) {
  const { transport } = config;
  const oauth = transport.type === "http" ? transport.oauth : undefined;
  return { name, enabled: config.enabled, summary: mcpServerTransportSummary(transport), removal: mSource(removeMcpServerCopy({ transport })),
    ...(transport.type === "stdio"
      ? { command: [transport.command, ...transport.args], eager: mcpServerStartsEagerly(settings, undefined, name) } : { url: transport.url }),
    variables: (transport.type === "stdio" ? transport.env : transport.headers).map(({ name: variable, value, sensitive }) =>
      ({ name: variable, secret: sensitive, ...(sensitive ? {} : { value }) })),
    ...(oauth && { oauth: { clientId: oauth.clientId, issuer: oauth.issuer ?? "", tokenEndpoint: oauth.tokenEndpoint ?? "",
      secret: transportHasStoredSecrets({ type: "http", url: "", headers: [], oauth }) } }) };
}

const agentKey = (server: AgentMcpServer) => JSON.stringify([server.name, server.transport && mcpServerTransportSummary(server.transport)]);

async function readAgentServers({ client, run }: AdminAccess) {
  return (await run(client[WS_METHODS.toolsAgentMcpServers]({}), "T3 could not read the servers your agents have.")).servers;
}

function required(access: AdminAccess, settings: ServerSettings, name: unknown) {
  const config = typeof name === "string" && Object.hasOwn(settings.mcpServers, name) ? settings.mcpServers[name as McpServerName] : undefined;
  if (!config) throw access.error("T3 no longer has this MCP server. Refresh the list.");
  return { name: name as McpServerName, config };
}

const ChangesInput = Schema.Struct({
  command: Schema.optionalKey(Schema.NonEmptyArray(Schema.String)),
  url: Schema.optionalKey(Schema.String),
  variables: Schema.optionalKey(Schema.Array(Schema.Struct({ name: Schema.String, value: Schema.String, secret: Schema.Boolean }))),
  remove: Schema.optionalKey(Schema.String),
  eager: Schema.optionalKey(Schema.Boolean),
  oauth: Schema.optionalKey(Schema.NullOr(Schema.Struct({ clientId: Schema.String, clientSecret: Schema.optionalKey(Schema.String),
    issuer: Schema.String, tokenEndpoint: Schema.String }))),
});

function changed(draft: McpServerDraft, changes: typeof ChangesInput.Type): McpServerDraft {
  const { command, url, oauth, eager } = changes;
  let variables = draft.variables.filter(({ name }) => name !== changes.remove);
  for (const { name, value, secret } of changes.variables ?? []) {
    const old = variables.find((variable) => variable.name === name);
    const next = { ...(old ?? newVariableDraft()), name, value, sensitive: secret };
    variables = old ? variables.map((variable) => variable === old ? next : variable) : [...variables, next];
  }
  return { ...draft, variables,
    ...(command && { kind: "stdio" as const, command: command[0], args: command.slice(1).map((value, id) => ({ id: String(id), value })) }),
    ...(url !== undefined && { kind: "http" as const, url }),
    ...(eager !== undefined && { eager }),
    ...(oauth !== undefined && { oauth: oauth === null ? { ...draft.oauth, manual: false }
      : { ...draft.oauth, ...oauth, manual: true, clientSecret: oauth.clientSecret ?? "" } }) };
}

export const MCP_METHODS: AdminMethods = {
  async "mcp-servers"(access) {
    const { client, run } = access;
    // First: a T3 without this method has no MCP servers of its own either, and is refused here.
    const [gateway, { settings }, agents] = await Promise.all([
      run(client[WS_METHODS.mcpGatewayServers]({}), "T3 could not tell which servers need a sign-in.", 30_000).catch(() => null),
      access.config(), readAgentServers(access).catch(() => null)]);
    const configs = settings.mcpServers;
    // A server that cannot say how its sign-ins stand still has its list.
    const states: readonly McpGatewayServer[] = gateway?.servers ?? [];
    const { groups } = groupMcpServers(states.filter(({ name }) => Object.hasOwn(configs, name)));
    const listed = groups.flatMap(({ group, servers }) => servers.map((state) => {
      const config = configs[state.name]!;
      const note = mcpServerNote(state, config);
      const copy = note && mcpServerNoteCopy(note, false);
      return { ...serverView(state.name, config, settings), group: mSource(MCP_SERVER_GROUP_LABELS[group]),
        note: copy && mSource(copy.label), detail: copy && mSource(copy.detail),
        signIn: state.signIn === "signed-in" ? "in" : gateway?.enabled && offersMcpSignIn(state) ? "offered" : null };
    }));
    const rest = Object.entries(configs).filter(([name]) => !states.some((state) => state.name === name))
      .map(([name, config]) => ({ ...serverView(name, config, settings), group: mSource(MCP_SERVER_GROUP_LABELS.other), note: null, detail: null, signIn: null }));
    const off = gateway && gatewayOffImpact(gateway.enabled, gateway.servers);
    const taken = new Set(Object.keys(configs));
    return { servers: [...listed, ...rest], notice: off && mSource(GATEWAY_OFF_MESSAGES[off]),
      agents: agents?.map((server) => ({ key: agentKey(server), name: server.name, as: suggestMcpServerName(server.name, taken),
        summary: server.transport ? mcpServerTransportSummary(server.transport) : "", supported: server.transport !== undefined,
        added: isAgentMcpServerInT3(server, configs), from: formatAgentSourcesDetail(server.sources).replaceAll("\n", ", "),
        enter: server.valuesToEnter, dropped: server.dropped })) ?? null };
  },
  /** Adds a server, imports one from an agent, or changes a saved one. */
  async "mcp-server-save"(access, params) {
    const changes = Schema.decodeUnknownSync(ChangesInput)(params.changes);
    const { settings } = await access.config();
    let mode: McpServerFormMode;
    if (typeof params.import === "string") {
      const server = (await readAgentServers(access)).find((item) => agentKey(item) === params.import);
      if (!server?.transport) throw access.error("That agent no longer has this server. Refresh the list.");
      mode = { kind: "import", name: String(params.name), server };
    } else mode = params.add === true ? { kind: "add" } : { kind: "edit", ...required(access, settings, params.name) };
    const draft = changed({ ...initialDraft(mode, settings), name: String(params.name) }, changes);
    const problem = draftProblem(draft, takenServerNames(mode, Object.keys(settings.mcpServers)));
    if (problem) throw access.error(mSource(draftProblemCopy(problem)));
    const { signOut, save } = commands(access);
    let present = true;
    const { result } = await saveServerDraft(mode, draft, { save, canSetStartup: true, hasServer: () => present,
      signOut: async (input) => {
        const signedOut = await signOut(input);
        present = Object.hasOwn((await access.config()).settings.mcpServers, draft.name);
        return signedOut;
      } });
    if (result === null) throw access.error("Someone removed this MCP server meanwhile. Refresh the list.");
    return { name: draft.name };
  },
  async "mcp-server-enable"(access, params) {
    const { name, config } = required(access, (await access.config()).settings, params.name);
    await commands(access).save({ mcpServers: { [name]: { ...config, enabled: params.enabled === true } } });
    return null;
  },
  async "mcp-server-remove"(access, params) {
    const { name, config } = required(access, (await access.config()).settings, params.name);
    await removeMcpServer(name, { transport: config.transport }, commands(access));
    return null;
  },
  async "mcp-server-sign-in"({ client, run }, params) {
    const server = Schema.decodeUnknownSync(McpServerName)(params.name);
    return { url: (await run(client[WS_METHODS.mcpGatewaySignInStart]({ server }), "T3 could not start the sign-in.")).authorizationUrl };
  },
  async "mcp-server-sign-in-complete"({ client, run }, params) {
    const server = Schema.decodeUnknownSync(McpServerName)(params.name);
    await run(client[WS_METHODS.mcpGatewaySignInComplete]({ server, callbackUrl: String(params.callbackUrl) }), "T3 did not confirm the sign-in.");
    return null;
  },
  async "mcp-server-sign-out"(access, params) {
    await commands(access).signOut({ server: Schema.decodeUnknownSync(McpServerName)(params.name) });
    return null;
  },
};
