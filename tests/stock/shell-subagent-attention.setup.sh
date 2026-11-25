# T3 Shell nested subagent attention. The scripted agent calls T3's own delegate_task tool (not
# Claude's native Agent tool, whose children stock skips): a coordinator child that delegates a
# grandchild. In one chain the grandchild runs supervised and asks to run a command; in the other
# it asks a question. Tokens live only in task texts, so wake messages never re-match a rule.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Scripted fixture reply.",
  "rules": [
    { "match": "nest: approval",
      "toolUse": { "name": "mcp__t3-code__delegate_task", "input": { "task": "NEST-A coordinate", "title": "Child A" } },
      "afterTool": "Parent delegated." },
    { "match": "NEST-A coordinate",
      "toolUse": { "name": "mcp__t3-code__delegate_task",
                   "input": { "task": "NEST-B work", "title": "Child B", "runtimeMode": "approval-required" } },
      "afterTool": "Coordinator delegated." },
    { "match": "NEST-B work",
      "toolUse": { "name": "Bash", "input": { "command": "touch nested-file", "description": "Touch the nested file" } },
      "afterTool": "Grandchild done." },
    { "match": "nest: question",
      "toolUse": { "name": "mcp__t3-code__delegate_task", "input": { "task": "NESTQ-A coordinate", "title": "Child QA" } },
      "afterTool": "Parent delegated." },
    { "match": "NESTQ-A coordinate",
      "toolUse": { "name": "mcp__t3-code__delegate_task", "input": { "task": "NESTQ-B ask", "title": "Child QB" } },
      "afterTool": "Coordinator delegated." },
    { "match": "NESTQ-B ask",
      "toolUse": { "name": "AskUserQuestion", "input": { "questions": [
        { "question": "Which nested option?", "header": "Nested", "multiSelect": false,
          "options": [ { "label": "Nested Alpha", "description": "First" },
                       { "label": "Nested Beta", "description": "Second" } ] } ] } },
      "afterTool": "Answered." } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_NEST_ROOT=$FIXTURE/project
