# T3 Shell delegated attention (`delegatedFrom`). Two stock servers with linked environments on:
# the main one, and a peer (port + 50) with its own checkout and scripted fake provider. The main
# agent links the peer through a link card (address and a peer pairing code the peer mints), then
# calls delegate_task with target.environmentId = the peer; the scenario writes that rule once it
# knows the peer's environment and project ids. The task runs on the peer, supervised through the
# link, and asks to run a command.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
git init -q -b main peer-project
(cd peer-project && echo peer > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Scripted fixture reply.",
  "rules": [
    { "match": "link: peer",
      "toolUse": { "name": "mcp__t3-code__t3_environment_link",
                   "input": { "reason": "Link the fixture peer server.", "hint": "peer" } },
      "afterTool": "LINK-PEER-ASKED" } ] }
JSON
links_on() {  # BASE_DIR: turn linked environments on in that server's settings
  node -e 'const fs = require("fs"); const f = process.argv[1]; const s = JSON.parse(fs.readFileSync(f, "utf8"));
    s.linkedEnvironmentsEnabled = true; fs.writeFileSync(f, JSON.stringify(s, null, 2));' "$1/userdata/settings.json"
}
fake_provider_start fake-script.json
main_fake=$(env | grep '^T3_TEST_FAKE')
mkdir -p peer-home
peer_port=$((port + 50))
cat > peer-script.json <<'JSON'
{ "default": "Peer reply.",
  "rules": [
    { "match": "DLG-TASK",
      "toolUse": { "name": "Bash", "input": { "command": "touch delegated-file", "description": "Touch the delegated file" } },
      "afterTool": "DELEGATED-DONE" } ] }
JSON
fake_provider_start peer-script.json "$FIXTURE/peer-home"
peer_log=$T3_TEST_FAKE_ANTHROPIC_LOG
while IFS='=' read -r name value; do export "$name=$value"; done <<< "$main_fake"   # the main server's fake
links_on "$FIXTURE/t3-home"
links_on "$FIXTURE/peer-home"
"${t3[@]}" auth session issue --base-dir "$FIXTURE/peer-home" --ttl 1h --token-only > "$FIXTURE/peer-token" 2>/dev/null
chmod 600 "$FIXTURE/peer-token"
(cd "$FIXTURE/peer-project" && exec "${t3[@]}" --no-browser --host 127.0.0.1 --port "$peer_port" \
   --base-dir "$FIXTURE/peer-home" --auto-bootstrap-project-from-cwd) > "$FIXTURE/peer-server.log" 2>&1 </dev/null &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 120); do curl -sf -o /dev/null "http://127.0.0.1:$peer_port/" && break; sleep 0.5; done
curl -sf -o /dev/null "http://127.0.0.1:$peer_port/" || { echo "peer stock server did not start" >&2; exit 1; }
# The peer mints a one-time peer-link pairing code; the token goes in a header file, not argv.
umask 077
printf 'Authorization: Bearer %s\n' "$(cat "$FIXTURE/peer-token")" > "$FIXTURE/peer-auth-header"
curl -sf -X POST -H @"$FIXTURE/peer-auth-header" -H 'Content-Type: application/json' \
  --data '{"label":"T3 Code link","purpose":"peer-link","access":"approval-required"}' \
  "http://127.0.0.1:$peer_port/api/auth/pairing-token" > "$FIXTURE/peer-code.json" \
  || { echo "the peer did not mint a pairing code" >&2; exit 1; }
# A browser pairing credential for the peer, so the stock web client can save the peer as a
# second environment (Settings › Connections › Add environment) for the paired shots.
"${t3[@]}" auth pairing create --base-dir "$FIXTURE/peer-home" --ttl 1h --json > "$FIXTURE/peer-pairing.json" \
  || { echo "the peer did not mint a web pairing credential" >&2; exit 1; }
T3_SCOPES="orchestration:read orchestration:operate settings:write access:read access:write"
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_DLG_ROOT=$FIXTURE/project T3_TEST_DLG_PEER_ROOT=$FIXTURE/peer-project \
  T3_TEST_PEER_URL=http://127.0.0.1:$peer_port T3_TEST_PEER_TOKEN_FILE=$FIXTURE/peer-token \
  T3_TEST_PEER_CODE_FILE=$FIXTURE/peer-code.json T3_TEST_PEER_FAKE_LOG=$peer_log \
  T3_TEST_PEER_PAIRING_FILE=$FIXTURE/peer-pairing.json
