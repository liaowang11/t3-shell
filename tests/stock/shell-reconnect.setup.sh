# T3 Shell across a dropped connection: one project, a scripted fake provider, and
# $FIXTURE/server-ctl.sh stop|start, which stops the stock server run.sh started and starts it
# again on the same port with the same --base-dir (the scenario restarts it mid-session).
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Scripted fixture reply.",
  "rules": [
    { "match": "reconnect: away", "text": "AWAY-TURN-REPLY from the other client." },
    { "match": "reconnect: kept", "text": "KEPT-PROMPT-REPLY after the reconnect." },
    { "match": "reconnect: helper", "text": "AFTER-HELPER-REPLY on the new helper." },
    { "match": "reconnect: restart", "text": "AFTER-RESTART-REPLY on the restarted server." } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
# Mirrors run.sh's serve line: same cwd, bootstrap flag, port and base dir.
{
  echo '#!/usr/bin/env bash'
  echo 'set -euo pipefail'
  printf 'port=%q fixture=%q\n' "$port" "$FIXTURE"
  printf 't3=('; printf '%q ' "${t3[@]}"; echo ')'
  cat <<'SH'
listener() { lsof -nP -iTCP:"$port" -sTCP:LISTEN -t 2>/dev/null || true; }
case ${1:?stop or start} in
  stop)
    # Wait for the process itself to exit: it holds the base dir's server lock past the port.
    pids=$(listener); [[ -n $pids ]] && kill $pids
    for _ in $(seq 1 300); do alive=""; for p in $pids; do kill -0 "$p" 2>/dev/null && alive=1; done
      [[ -z $alive && -z $(listener) ]] && exit 0; sleep 0.1; done
    echo "the stock server did not stop" >&2; exit 1 ;;
  start)
    (cd "$fixture/project" && T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=true exec "${t3[@]}" --no-browser --host 127.0.0.1 \
       --port "$port" --base-dir "$fixture/t3-home" --auto-bootstrap-project-from-cwd) >> "$fixture/server-restart.log" 2>&1 </dev/null &
    echo $! >> "$fixture/pids"
    for _ in $(seq 1 120); do curl -sf -o /dev/null "http://127.0.0.1:$port/" && exit 0; sleep 0.5; done
    echo "the stock server did not restart" >&2; exit 1 ;;
esac
SH
} > server-ctl.sh
chmod +x server-ctl.sh
export T3_TEST_RECONNECT_ROOT=$FIXTURE/project T3_TEST_SERVER_CTL=$FIXTURE/server-ctl.sh
