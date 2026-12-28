# Set the model, stop a subagent, save a scheduled task and jump to the thread that needs you,
# on stock T3 with the scripted Claude provider. The subagent is one of T3's own delegate_task
# children, which waits in a long command until it is stopped.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Scripted fixture reply.",
  "rules": [
    { "match": "actions: delegate",
      "toolUse": { "name": "mcp__t3-code__delegate_task", "input": { "task": "SLOW-CHILD work", "title": "Slow child" } },
      "afterTool": "Parent delegated." },
    { "match": "SLOW-CHILD work",
      "toolUse": { "name": "Bash", "input": { "command": "for i in $(seq 60); do sleep 1; done; touch child-finished", "description": "Wait a long time" } },
      "afterTool": "SHOULD-NOT-FINISH" },
    { "match": "actions: question",
      "toolUse": { "name": "AskUserQuestion", "input": { "questions": [
        { "question": "Which fixture option?", "header": "Fixture", "multiSelect": false,
          "options": [ { "label": "Alpha", "description": "First" }, { "label": "Beta", "description": "Second" } ] } ] } },
      "afterTool": "Answered." } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_ACTIONS_ROOT=$FIXTURE/project
