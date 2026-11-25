# T3 Shell launch payloads: a project, a file to attach, a slow command to steer into. Side
# requests (title generation) fail, so each thread keeps the title seed the client sent.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "LAUNCH-REPLY",
  "rules": [
    { "match": "Run the slow step",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 8; touch slow-finished", "description": "Run the slow step" } },
      "afterTool": "SLOW-DONE" },
    { "noTools": true, "error": { "status": 400, "type": "invalid_request_error", "message": "fixture: no side requests" } } ] }
JSON
fake_provider_start fake-script.json
printf 'attachment bytes\n' > notes.txt
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_LAUNCH_ROOT=$FIXTURE/project T3_TEST_LAUNCH_FILE=$FIXTURE/notes.txt
