# The real `claude` CLI meets API errors: retries, a failed run and a failed compaction.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main errors-app
(cd errors-app && echo '# Errors app' > README.md && git add . && git commit -qm init)
echo '{ "default": "READY-DONE", "rules": [] }' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/errors-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read providers:manage"
export T3_TEST_ERRORS_APP=$FIXTURE/errors-app
# An MCP server that Claude must sign in to.
node "$(dirname "${BASH_SOURCE[0]}")/fake-mcp-oauth.mjs" "$FIXTURE/mcp-url" </dev/null > "$FIXTURE/mcp.log" 2>&1 &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 50); do [[ -s $FIXTURE/mcp-url ]] && break; sleep 0.1; done
[[ -s $FIXTURE/mcp-url ]] || { echo "fake-mcp-oauth did not start; see $FIXTURE/mcp.log" >&2; exit 1; }
printf '{"mcpServers": {"wiki": {"type": "http", "url": "%s/mcp"}}}\n' "$(cat "$FIXTURE/mcp-url")" > "$FIXTURE/claude-home/.claude.json"
