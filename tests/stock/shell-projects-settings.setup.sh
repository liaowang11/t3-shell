# T3 Shell shared project settings and group changes across two stock servers: two checkouts of
# one non-local repository (first on the main server, second on a second server), a third
# same-origin checkout for the removal steps, and an unrelated checkout. Every root holds kept.txt.
# The second server sits 50 ports up. T3_TEST_GROUP_UPDATES_VARIANT=read-only reconnects the
# second server with a read-only token at the end instead of removing checkouts.
for d in update-first update-second update-extra update-unrelated; do
  git init -q -b main "$d"
  origin=https://github.com/octocat/Spoon-Knife.git; [[ $d == update-unrelated ]] && origin=https://github.com/octocat/Hello-World.git
  (cd "$d" && echo kept > kept.txt && git add . && git commit -qm init && git remote add origin "$origin")
done
mkdir -p second-cwd second-home
second_port=$((port + 50)); second_scopes=(--scope orchestration:read --scope orchestration:operate --scope settings:write)
printf '{"default": "Scripted fixture reply.", "rules": []}\n' > second-script.json
source "$here/fake-provider.sh"; fake_provider_start second-script.json "$FIXTURE/second-home"
"${t3[@]}" auth session issue --base-dir "$FIXTURE/second-home" "${second_scopes[@]}" --ttl 1h --token-only > "$FIXTURE/second-token" 2>/dev/null
"${t3[@]}" auth session issue --base-dir "$FIXTURE/second-home" --scope orchestration:read --ttl 1h --token-only > "$FIXTURE/read-only-token" 2>/dev/null
chmod 600 "$FIXTURE/second-token" "$FIXTURE/read-only-token"
# A neutral cwd and no startup project: the scenario adds the second checkout itself.
(cd "$FIXTURE/second-cwd" && T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false exec "${t3[@]}" --no-browser --host 127.0.0.1 \
   --port "$second_port" --base-dir "$FIXTURE/second-home") > "$FIXTURE/second-server.log" 2>&1 </dev/null &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 120); do curl -sf -o /dev/null "http://127.0.0.1:$second_port/" && break; sleep 0.5; done
curl -sf -o /dev/null "http://127.0.0.1:$second_port/" || { echo "second stock server did not start" >&2; exit 1; }
T3_SCOPES="orchestration:read orchestration:operate settings:write"
T3_BOOTSTRAP_DIR=$FIXTURE/update-first
export T3_TEST_GROUP_UPDATE_ROOT=$FIXTURE/update-first T3_TEST_GROUP_UPDATE_PEER=$FIXTURE/update-second \
  T3_TEST_GROUP_UPDATE_UNRELATED=$FIXTURE/update-unrelated T3_TEST_GROUP_REMOVE_EXTRA=$FIXTURE/update-extra \
  T3_TEST_GROUP_SETTINGS=1 T3_TEST_GROUP_UPDATE_READ_ONLY_FILE=$FIXTURE/read-only-token \
  T3_TEST_SECOND_URL=http://127.0.0.1:$second_port T3_TEST_SECOND_TOKEN_FILE=$FIXTURE/second-token
