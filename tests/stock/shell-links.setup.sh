# T3 Shell links, copy and quote against two stock servers on the scripted Claude provider.
# The main server (run.sh's PORT) gets a Git project whose long thread the scenario builds; a
# second server on an explicit port (T3_TEST_LINKS_SECOND_PORT, default 38720) gets its own
# checkout. Both ports must stay in this scenario's range, 38700-38749.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && printf 'first line\nMention fixture bytes\n' > 'mention fixture.txt' &&
   git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "LINKS-ACK reply.",
  "rules": [ { "match": "links: give the token",
               "text": "amber-01 is the citation token.\n\nIt is quoted from a later thread." } ] }
JSON
fake_provider_start fake-script.json
# The second fake below re-exports T3_TEST_FAKE_ANTHROPIC_SCRIPT; keep the main server's script path.
export T3_TEST_LINKS_FAKE_SCRIPT=$T3_TEST_FAKE_ANTHROPIC_SCRIPT
T3_BOOTSTRAP_DIR=$FIXTURE/project

second_port=${T3_TEST_LINKS_SECOND_PORT:-38720}
if (( second_port < 38700 || second_port > 38749 || second_port == port )); then
  echo "second server port $second_port is outside 38700-38749 or equals the main port" >&2; exit 1
fi
git init -q -b main second
(cd second && echo second > README.md && git add . && git commit -qm init)
mkdir -p second-home
printf '{"default": "SECOND-SERVER-REPLY", "rules": []}\n' > second-script.json
fake_provider_start second-script.json "$FIXTURE/second-home"
"${t3[@]}" auth session issue --base-dir "$FIXTURE/second-home" --scope orchestration:read --scope orchestration:operate \
  --ttl 1h --token-only > "$FIXTURE/second-token" 2>/dev/null
chmod 600 "$FIXTURE/second-token"
(cd "$FIXTURE/second" && exec "${t3[@]}" --no-browser --host 127.0.0.1 --port "$second_port" \
   --base-dir "$FIXTURE/second-home" --auto-bootstrap-project-from-cwd) > "$FIXTURE/second-server.log" 2>&1 </dev/null &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 120); do curl -sf -o /dev/null "http://127.0.0.1:$second_port/" && break; sleep 0.5; done
curl -sf -o /dev/null "http://127.0.0.1:$second_port/" || { echo "second stock server did not start" >&2; exit 1; }
export T3_TEST_LINKS=$FIXTURE/project T3_TEST_SECOND=$FIXTURE/second \
  T3_TEST_SECOND_URL=http://127.0.0.1:$second_port T3_TEST_SECOND_TOKEN_FILE=$FIXTURE/second-token
