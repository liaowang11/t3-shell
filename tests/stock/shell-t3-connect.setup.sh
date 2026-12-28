# A fake T3 Connect whose one machine is the scenario's own server, and a code to pair with it.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
printf '{"default": "Scripted fixture reply.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
umask 077
"${t3[@]}" auth pairing create --base-dir "$FIXTURE/t3-home" --ttl 1h --json > "$FIXTURE/code.json"
printf '[]' > "$FIXTURE/machines.json"
node "$here/../fake-t3-connect.mjs" "$FIXTURE/machines.json" > "$FIXTURE/t3-connect-settings.json" 2> "$FIXTURE/t3-connect.log" </dev/null &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 50); do [[ -s $FIXTURE/t3-connect-settings.json ]] && break; sleep 0.1; done
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_CONNECT_SETTINGS=$FIXTURE/t3-connect-settings.json T3_TEST_MACHINES=$FIXTURE/machines.json T3_TEST_CODE_FILE=$FIXTURE/code.json
