# T3 Shell project index across two stock servers: octocat/Spoon-Knife checked out on both
# (origin only, never fetched), a subdirectory project of the first checkout, and an unrelated
# project. The main server's scripted provider runs `sleep 7` for the activity check.
for d in group-first group-second; do
  git init -q -b main "$d"
  (cd "$d" && mkdir sub && echo "$d" > README.md && echo sub > sub/README.md && git add . && git commit -qm init &&
   git remote add origin https://github.com/octocat/Spoon-Knife.git)
done
git init -q -b main unrelated
(cd unrelated && echo unrelated > README.md && git add . && git commit -qm init)
source "$here/fake-provider.sh"
# The second server sits 50 ports up, so both stay in one 100-port range.
second_port=$((port + 50)); mkdir -p second-home
printf '{"default": "Scripted second-server reply.", "rules": []}\n' > second-script.json
fake_provider_start second-script.json "$FIXTURE/second-home"
"${t3[@]}" auth session issue --base-dir "$FIXTURE/second-home" --scope orchestration:read --scope orchestration:operate \
  --ttl 1h --token-only > "$FIXTURE/second-token" 2>/dev/null
chmod 600 "$FIXTURE/second-token"
(cd "$FIXTURE/group-second" && exec "${t3[@]}" --no-browser --host 127.0.0.1 --port "$second_port" \
   --base-dir "$FIXTURE/second-home" --auto-bootstrap-project-from-cwd) > "$FIXTURE/second-server.log" 2>&1 </dev/null &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 120); do curl -sf -o /dev/null "http://127.0.0.1:$second_port/" && break; sleep 0.5; done
curl -sf -o /dev/null "http://127.0.0.1:$second_port/" || { echo "second stock server did not start" >&2; exit 1; }
cat > fake-script.json <<'JSON'
{ "default": "PROJECTS-DONE from the scripted model.",
  "rules": [
    { "match": "Run the shell command sleep 7 exactly once",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 7", "description": "Wait seven seconds" } },
      "afterTool": "SLEPT" } ] }
JSON
# Last, so the scenario's fake-provider exports name the main server's fake.
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/group-first
export T3_TEST_GROUP_FIRST=$FIXTURE/group-first T3_TEST_UNRELATED=$FIXTURE/unrelated \
  T3_TEST_SECOND_URL=http://127.0.0.1:$second_port T3_TEST_SECOND_TOKEN_FILE=$FIXTURE/second-token
