# Who can connect to a server, and a second stock server (port + 50) to link it to.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
printf '{"default": "Scripted fixture reply.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
mkdir -p peer-home peer-cwd
peer_port=$((port + 50))
(fake_provider_start fake-script.json "$FIXTURE/peer-home")
(cd peer-cwd && T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false exec "${t3[@]}" --no-browser --host 127.0.0.1 \
   --port "$peer_port" --base-dir "$FIXTURE/peer-home") > "$FIXTURE/peer-server.log" 2>&1 </dev/null &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 120); do curl -sf -o /dev/null "http://127.0.0.1:$peer_port/" && break; sleep 0.5; done
curl -sf -o /dev/null "http://127.0.0.1:$peer_port/" || { echo "peer stock server did not start" >&2; exit 1; }
umask 077
"${t3[@]}" auth pairing create --base-dir "$FIXTURE/peer-home" --ttl 1h --json > "$FIXTURE/peer-pairing.json"
T3_SCOPES="orchestration:read orchestration:operate settings:write source-control:write filesystem:read access:read access:write"
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_PEER_URL=http://127.0.0.1:$peer_port T3_TEST_PEER_PAIRING_FILE=$FIXTURE/peer-pairing.json
