# An MCP server that T3 runs for its agents and that wants a sign-in, with the real `claude` CLI.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main mcp-app
(cd mcp-app && echo '# MCP app' > README.md && git add . && git commit -qm init)
echo '{ "default": "READY-DONE", "rules": [] }' > fake-script.json
fake_provider_start fake-script.json
node "$(dirname "${BASH_SOURCE[0]}")/fake-mcp-oauth.mjs" "$FIXTURE/mcp-url" </dev/null > "$FIXTURE/mcp.log" 2>&1 &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 50); do [[ -s $FIXTURE/mcp-url ]] && break; sleep 0.1; done
[[ -s $FIXTURE/mcp-url ]] || { echo "fake-mcp-oauth did not start; see $FIXTURE/mcp.log" >&2; exit 1; }
export T3_TEST_MCP_URL=$(cat "$FIXTURE/mcp-url")
node -e '
const fs = require("fs"), file = process.argv[1], settings = JSON.parse(fs.readFileSync(file, "utf8"));
Object.assign(settings, { mcpGatewayEnabled: true,
  mcpServers: { tracker: { enabled: true, transport: { type: "http", url: `${process.env.T3_TEST_MCP_URL}/mcp` } } } });
fs.writeFileSync(file, JSON.stringify(settings))' "$FIXTURE/t3-home/userdata/settings.json"
T3_BOOTSTRAP_DIR=$FIXTURE/mcp-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read providers:manage"
export T3_TEST_MCP_APP=$FIXTURE/mcp-app
