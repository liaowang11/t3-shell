# T3 Shell secret and link request cards. The scripted agent asks for two secrets (one saved,
# one declined) and for two machine links (one declined, one linked by address to a second stock
# server 50 ports up, using a peer pairing code that server mints). Links are on in both servers.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Scripted fixture reply.",
  "rules": [
    { "match": "secret: save",
      "toolUse": { "name": "mcp__t3-code__request_secret",
                   "input": { "label": "Fixture token", "placeholder": "fx_token",
                              "reason": "The fixture needs it. Create one at https://example.com/tokens." } },
      "afterTool": "SECRET-SAVED-REPLY" },
    { "match": "secret: decline",
      "toolUse": { "name": "mcp__t3-code__request_secret",
                   "input": { "label": "Declined token", "reason": "A second token the user declines." } },
      "afterTool": "SECRET-DECLINED-REPLY" },
    { "match": "link: decline",
      "toolUse": { "name": "mcp__t3-code__t3_environment_link",
                   "input": { "reason": "Decline this fixture link.", "hint": "nowhere" } },
      "afterTool": "LINK-DECLINE-ASKED" },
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
mkdir -p peer-cwd peer-home
peer_port=$((port + 50))
printf '{"default": "Peer reply.", "rules": []}\n' > peer-script.json
fake_provider_start peer-script.json "$FIXTURE/peer-home"
while IFS='=' read -r name value; do export "$name=$value"; done <<< "$main_fake"   # the main server's fake log
links_on "$FIXTURE/t3-home"
links_on "$FIXTURE/peer-home"
"${t3[@]}" auth session issue --base-dir "$FIXTURE/peer-home" --ttl 1h --token-only > "$FIXTURE/peer-token" 2>/dev/null
chmod 600 "$FIXTURE/peer-token"
(cd "$FIXTURE/peer-cwd" && T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false exec "${t3[@]}" --no-browser --host 127.0.0.1 \
   --port "$peer_port" --base-dir "$FIXTURE/peer-home") > "$FIXTURE/peer-server.log" 2>&1 </dev/null &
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
T3_SCOPES="orchestration:read orchestration:operate settings:write access:read access:write"
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_REQUESTS_ROOT=$FIXTURE/project T3_TEST_PEER_URL=http://127.0.0.1:$peer_port \
  T3_TEST_PEER_CODE_FILE=$FIXTURE/peer-code.json
