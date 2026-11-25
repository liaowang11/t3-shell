# T3 Shell sidebar wake and attention against stock T3 and the scripted Claude provider: a turn
# that leaves a background `sleep 6` whose automatic notification turn fails (HTTP 400), and a
# side chat that asks a question with AskUserQuestion.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main attention-app
(cd attention-app && echo '# Attention app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "ATTENTION-DONE from the scripted model.",
  "rules": [
    { "match": "early-wake: start",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 6", "description": "early wake background wait",
                                              "run_in_background": true } },
      "afterTool": "Started in the background." },
    { "match": "early wake background wait",
      "error": { "status": 400, "type": "invalid_request_error", "message": "Scripted fixture failure." } },
    { "match": "child-wake: ask",
      "toolUse": { "name": "AskUserQuestion", "input": { "questions": [
        { "question": "Which fixture option?", "header": "Fixture", "multiSelect": false,
          "options": [ { "label": "Fixture Alpha", "description": "First" },
                       { "label": "Fixture Beta", "description": "Second" } ] } ] } },
      "afterTool": "Answered." } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/attention-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_ATTENTION=$FIXTURE/attention-app
