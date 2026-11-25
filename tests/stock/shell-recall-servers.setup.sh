# T3 Shell recall across two stock servers (the second on port + 50), each with a thread whose
# answer holds the word zebracorn; the main thread gets enough turns to push that answer out of
# its first history window.
source "$here/fake-provider.sh"
git init -q -b main recall-main
(cd recall-main && echo main > README.md && git add . && git commit -qm init)
cat > main-script.json <<'JSON'
{ "default": "RECALL-DONE from the main server.",
  "rules": [ { "match": "RECALL main", "text": "The main answer names the **zebracorn** ledger. RECALL-DONE" } ] }
JSON
fake_provider_start main-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/recall-main
git init -q -b main recall-second
(cd recall-second && echo second > README.md && git add . && git commit -qm init)
second_port=$((port + 50)); mkdir -p second-home
cat > second-script.json <<'JSON'
{ "default": "SECOND-DONE from the second server.",
  "rules": [ { "match": "RECALL second", "text": "The second answer names the zebracorn atlas. SECOND-DONE" } ] }
JSON
fake_provider_start second-script.json "$FIXTURE/second-home"
"${t3[@]}" auth session issue --base-dir "$FIXTURE/second-home" --scope orchestration:read --scope orchestration:operate \
  --ttl 1h --token-only > "$FIXTURE/second-token" 2>/dev/null
chmod 600 "$FIXTURE/second-token"
(cd "$FIXTURE/recall-second" && exec "${t3[@]}" --no-browser --host 127.0.0.1 --port "$second_port" \
   --base-dir "$FIXTURE/second-home" --auto-bootstrap-project-from-cwd) > "$FIXTURE/second-server.log" 2>&1 </dev/null &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 120); do curl -sf -o /dev/null "http://127.0.0.1:$second_port/" && break; sleep 0.5; done
curl -sf -o /dev/null "http://127.0.0.1:$second_port/" || { echo "second stock server did not start" >&2; exit 1; }
export T3_TEST_MAIN=$FIXTURE/recall-main T3_TEST_SECOND=$FIXTURE/recall-second \
  T3_TEST_SECOND_URL=http://127.0.0.1:$second_port T3_TEST_SECOND_TOKEN_FILE=$FIXTURE/second-token
