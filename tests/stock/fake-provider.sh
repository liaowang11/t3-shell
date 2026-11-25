# Source from a NAME.setup.sh (it runs in $FIXTURE) to back stock T3's Claude provider with the
# real `claude` CLI talking to tests/stock/fake-anthropic.mjs instead of Anthropic.
#   source "$here/fake-provider.sh"; fake_provider_start SCRIPT.json [BASE_DIR]
# BASE_DIR is the server's --base-dir (default $FIXTURE/t3-home). Call it once per extra stock
# server a setup starts, before starting that server, so no server can reach a real provider.
# It starts the fake on a 39900-39999 port (pid appended to $FIXTURE/pids for run.sh to stop),
# and writes $FIXTURE/t3-home/userdata/settings.json before the server starts so that:
#   - the `claudeAgent` instance spawns claude with ANTHROPIC_BASE_URL at the fake, a dummy
#     ANTHROPIC_API_KEY, CLAUDE_CONFIG_DIR=$FIXTURE/claude-home (homePath), and every proxy
#     variable pointed at a closed port with NO_PROXY=127.0.0.1, so any other outbound request fails;
#   - every other built-in provider is disabled, so Claude is the only (default) provider.
# ~/.claude and the user's login are never read: claude authenticates with the dummy key.
# Exports for the scenario: T3_TEST_FAKE_ANTHROPIC_LOG (JSON lines, one per request),
# T3_TEST_FAKE_ANTHROPIC_SCRIPT (re-read per request; a scenario may rewrite it),
# T3_TEST_FAKE_ANTHROPIC_URL, T3_TEST_FAKE_ANTHROPIC_KEY.
# Opt-in Codex instance (default: disabled): set FAKE_PROVIDER_CODEX_HOME=DIR before the call to
# enable the `codex` instance with homePath DIR (stock's session import scans DIR/sessions).
# Its binaryPath is FAKE_PROVIDER_CODEX_BIN, default $FIXTURE/no-codex (absent: the instance is
# enabled but not installed); FAKE_PROVIDER_CODEX_BIN=fake uses tests/stock/fake-codex.mjs, which
# answers stock's app-server probe so the instance turns ready with a two-model catalog.
# Opt-in: with FAKE_PROVIDER_ACP_STATE set to a stub-acp.mjs state file, the settings also add an
# `acpStub` acpRegistry instance (local source) running tests/stock/stub-acp.mjs on that state,
# logging its requests to FAKE_PROVIDER_ACP_LOG when set. Unset, the settings are unchanged.

fake_provider_start() {
  local script=${1:?fake_provider_start SCRIPT.json [BASE_DIR]} base=${2:-$FIXTURE/t3-home}
  local stock dir key=sk-ant-fake-dummy-key port=""
  stock=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
  dir=$FIXTURE/fake-anthropic${2:+-$(basename "$base")}
  mkdir -p "$dir" "$FIXTURE/claude-home" "$base/userdata"
  local codex_bin=${FAKE_PROVIDER_CODEX_BIN:-$FIXTURE/no-codex}
  if [[ -n ${FAKE_PROVIDER_CODEX_HOME:-} && $codex_bin == fake ]]; then
    codex_bin=$FIXTURE/fake-codex-bin/codex
    mkdir -p "$FIXTURE/fake-codex-bin"
    printf '#!/bin/sh\nexec node %q "$@"\n' "$stock/fake-codex.mjs" > "$codex_bin"
    chmod 755 "$codex_bin"
  fi
  cp "$script" "$dir/script.json"
  : > "$dir/requests.jsonl"
  FAKE_ANTHROPIC_EXPECT_KEY=$key node "$stock/fake-anthropic.mjs" --script "$dir/script.json" \
    --log "$dir/requests.jsonl" --port-file "$dir/port" --port-range 39900-39999 \
    </dev/null >"$dir/server.log" 2>&1 &
  echo $! >> "$FIXTURE/pids"
  for _ in $(seq 1 50); do [[ -s $dir/port ]] && break; sleep 0.1; done
  port=$(cat "$dir/port" 2>/dev/null) || true
  [[ -n $port ]] || { echo "fake-anthropic did not start; see $dir/server.log" >&2; return 1; }
  FAKE_URL="http://127.0.0.1:$port" FAKE_KEY=$key CLAUDE_HOME="$FIXTURE/claude-home" \
    CODEX_HOME_DIR=${FAKE_PROVIDER_CODEX_HOME:-} CODEX_BIN=$codex_bin \
    ACP_STUB=${FAKE_PROVIDER_ACP_STATE:+$stock/stub-acp.mjs} ACP_STATE=${FAKE_PROVIDER_ACP_STATE:-} \
    ACP_LOG=${FAKE_PROVIDER_ACP_LOG:-} node -e '
    const env = (name, value) => ({ name, value, sensitive: false });
    const off = (driver) => [driver, { driver, enabled: false }];
    const deadProxy = "http://127.0.0.1:9";
    const deadProxies = ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "all_proxy"]
      .map((name) => env(name, deadProxy)).concat([env("NO_PROXY", "127.0.0.1,localhost"), env("no_proxy", "127.0.0.1,localhost")]);
    const codex = process.env.CODEX_HOME_DIR ? { codex: { driver: "codex", enabled: true, displayName: "Codex (fake)",
      environment: deadProxies, config: { homePath: process.env.CODEX_HOME_DIR, binaryPath: process.env.CODEX_BIN } } } : {};
    const settings = { providerInstances: {
      claudeAgent: { driver: "claudeAgent", enabled: true, displayName: "Claude (fake)",
        environment: [
          env("ANTHROPIC_BASE_URL", process.env.FAKE_URL), env("ANTHROPIC_API_KEY", process.env.FAKE_KEY),
          env("ANTHROPIC_AUTH_TOKEN", ""), env("CLAUDE_CODE_USE_BEDROCK", ""), env("CLAUDE_CODE_USE_VERTEX", ""),
          env("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1"), env("DISABLE_AUTOUPDATER", "1"),
          env("CLAUDE_CODE_ENABLE_TELEMETRY", "0"),
          env("HTTPS_PROXY", deadProxy), env("HTTP_PROXY", deadProxy), env("ALL_PROXY", deadProxy),
          env("https_proxy", deadProxy), env("http_proxy", deadProxy), env("all_proxy", deadProxy),
          env("NO_PROXY", "127.0.0.1,localhost"), env("no_proxy", "127.0.0.1,localhost")],
        config: { homePath: process.env.CLAUDE_HOME } },
      ...Object.fromEntries(["codex", "cursor", "opencode", "grok", "fx", "kiro", "muse", "pi", "antigravity",
        "acpRegistry"].map(off)), ...codex } };
    if (process.env.ACP_STUB) settings.providerInstances.acpStub = { driver: "acpRegistry", enabled: true,
      displayName: "Stub ACP", config: { source: "local", commandPath: process.execPath,
        commandArgs: [process.env.ACP_STUB, process.env.ACP_STATE, ...(process.env.ACP_LOG ? [process.env.ACP_LOG] : [])] } };
    process.stdout.write(JSON.stringify(settings, null, 2));' > "$base/userdata/settings.json"
  export T3_TEST_FAKE_ANTHROPIC_LOG=$dir/requests.jsonl T3_TEST_FAKE_ANTHROPIC_SCRIPT=$dir/script.json \
    T3_TEST_FAKE_ANTHROPIC_URL="http://127.0.0.1:$port" T3_TEST_FAKE_ANTHROPIC_KEY=$key
}
