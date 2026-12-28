// What T3 added after v0.1.11, the oldest server T3 Shell supports.  An old server can
// answer an unknown method by ending every request of the connection, so the helper
// refuses such a call itself.  `scripts/new-server-methods.mjs OLD NEW` prints a new entry;
// OLD and NEW must be releases that follow each other, or a server in between is refused too much.
const ADDED: Readonly<Record<string, readonly string[]>> = {
  "0.1.12": `agentFeedback.answerRequest command:run.output-submitted command:run.output.submit
    peerLinks.names peerLinks.pairClient peerLinks.pairLink peerLinks.subscribeThread
    peerLinks.threadHistoryPage peerLinks.threadItem provider.mcpSignIn.complete provider.mcpSignIn.start
    workflows.answer workflows.cancel workflows.counts workflows.deleteDefinition workflows.get
    workflows.getDefinition workflows.resume workflows.saveDefinition workflows.subscribe
    workspace.addTaskFolderRepository workspace.approveLayoutCommands workspace.layoutCommands
    workspace.listFolders workspace.scanFolders workspace.taskFolder`.split(/\s+/),
  "0.1.13": ["server.getProviderRuntimeModeLimits", "workflows.about"],
  "0.1.14": `command:thread.handoff.update command:thread.link-origin.adopt command:thread.tool-overrides.set
    command:thread.workspace.move mcpGateway.serverIcons mcpGateway.servers mcpGateway.signIn.complete
    mcpGateway.signIn.start mcpGateway.signOut subscribeHtmlPreviewTheme threadHandoff.adopt
    threadHandoff.cancel threadHandoff.options threadHandoff.start threads.moveWorkspace
    tools.agentMcpServers tools.list`.split(/\s+/),
  "0.1.16": ["command:thread.group.set"],
  "0.1.17": `homeWidgets.applyEdits homeWidgets.delete homeWidgets.subscribe issues.summaries
    pullRequests.artifacts secrets.storePasted sourceControl.publishHost`.split(/\s+/),
  "0.1.18": "server.getWrappedHistory server.reportClientError server.setTelemetryTier".split(" "),
  "0.1.19": ["guestShare.list"],
};

function release(version: string): readonly number[] | undefined {
  const match = /^v?(\d+)\.(\d+)\.(\d+)/.exec(version);
  return match ? match.slice(1).map(Number) : undefined;
}

function older(a: readonly number[], b: readonly number[]): boolean {
  const index = a.findIndex((part, i) => part !== b[i]);
  return index >= 0 && a[index]! < b[index]!;
}

// A nightly counts as its release.  A version that does not read as one lacks nothing.
export function missingMethods(serverVersion: string): ReadonlySet<string> {
  const server = release(serverVersion);
  if (!server) return new Set();
  return new Set(Object.entries(ADDED).flatMap(([version, names]) => older(server, release(version)!) ? names : []));
}

/** Whether a server is at least VERSION; one whose own version does not read as such is new. */
export function serverAtLeast(serverVersion: string, version: string): boolean {
  const server = release(serverVersion);
  return !server || !older(server, release(version)!);
}

export function missingMessage(name: string, serverVersion: string): string {
  const since = Object.keys(ADDED).find((version) => ADDED[version]!.includes(name));
  return `This T3 server runs T3 Code ${serverVersion}. This needs ${since ?? "a newer version"} or later; update the server.`;
}

// CLIENT, but a method the server lacks throws ERROR's error instead of being sent.
export function guardClient<Client extends object>(client: Client, missing: ReadonlySet<string>,
  error: (name: string) => Error): Client {
  if (missing.size === 0) return client;
  return new Proxy(client, {
    get(target, name, receiver) {
      if (typeof name === "string" && missing.has(name)) throw error(name);
      return Reflect.get(target, name, receiver);
    },
  });
}
