# T3 Shell queue picker on a held queue: three prompts queued behind a slow command, the turn
# stopped (T3 holds the queue), then [Resume queue] and [Remove all] from the picker.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main queue-app
(cd queue-app && echo '# Queue app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "QUEUE-DONE from the scripted model.",
  "rules": [
    { "match": "Run the slow step",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 20; touch slow-finished", "description": "Run the slow step" } },
      "afterTool": "SLOW-DONE" },
    { "match": "QUEUE one",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 10; touch one-finished", "description": "Run queue one" } },
      "afterTool": "ONE-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/queue-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_QUEUE=$FIXTURE/queue-app
