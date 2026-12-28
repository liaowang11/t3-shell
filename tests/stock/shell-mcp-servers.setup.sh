# An MCP server that wants a sign-in, and one that an agent has in its own config.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
echo '{ "default": "READY-DONE", "rules": [] }' > fake-script.json
fake_provider_start fake-script.json
node "$(dirname "${BASH_SOURCE[0]}")/fake-mcp-oauth.mjs" "$FIXTURE/mcp-url" </dev/null > "$FIXTURE/mcp.log" 2>&1 &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 50); do [[ -s $FIXTURE/mcp-url ]] && break; sleep 0.1; done
[[ -s $FIXTURE/mcp-url ]] || { echo "fake-mcp-oauth did not start; see $FIXTURE/mcp.log" >&2; exit 1; }
export T3_TEST_MCP_URL=$(cat "$FIXTURE/mcp-url")
# The server reads the agents' configs below its home; give it one of its own.
mkdir -p home
echo '{ "mcpServers": { "Pet Files": { "command": "pet-files", "args": ["--stdio"], "env": { "PET_KEY": "agent-secret" } } } }' |
  tee home/.claude.json > claude-home/.claude.json
echo "export HOME='$FIXTURE/home'" > server-env
T3_SCOPES="orchestration:read orchestration:operate settings:write providers:manage"
git init -q -b main mcp-app
(cd mcp-app && echo '# MCP app' > README.md && git add . && git commit -qm init)
T3_BOOTSTRAP_DIR=$FIXTURE/mcp-app
