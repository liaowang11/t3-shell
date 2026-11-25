# Two stock servers, each with its own project and scripted fake provider: the main one, and a
# second (port + 50) that registers its own checkout at startup.
source "$here/fake-provider.sh"
git init -q -b main first
(cd first && echo first > README.md && git add . && git commit -qm init)
printf '{"default": "FIRST-SERVER-REPLY", "rules": []}\n' > first-script.json
fake_provider_start first-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/first
git init -q -b main second
(cd second && echo second > README.md && git add . && git commit -qm init)
second_port=$((port + 50)); mkdir -p second-home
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
export T3_TEST_FIRST=$FIXTURE/first T3_TEST_SECOND=$FIXTURE/second \
  T3_TEST_SECOND_URL=http://127.0.0.1:$second_port T3_TEST_SECOND_TOKEN_FILE=$FIXTURE/second-token
