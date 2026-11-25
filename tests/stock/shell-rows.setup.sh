# T3 Shell special rows: an html_render page, a send_to_user message and a Claude subagent.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Scripted fixture reply.",
  "rules": [
    { "match": "SUBAGENT-TASK-PROMPT", "text": "SUBAGENT-RESULT from the scripted child." },
    { "match": "rows: delegate",
      "toolUse": { "name": "Agent", "input": { "description": "Scripted child", "prompt": "SUBAGENT-TASK-PROMPT: report back.",
                                               "subagent_type": "general-purpose" } },
      "afterTool": "PARENT-DONE after the subagent returned." },
    { "match": "rows: send",
      "toolUse": { "name": "mcp__t3-code__send_to_user",
                   "input": { "message": "SENT-DRAFT heading\n\n```sh\necho sent-code\n```" } },
      "afterTool": "FINAL-AFTER-SEND done." },
    { "match": "rows: render",
      "toolUse": { "name": "mcp__t3-code__html_render",
                   "input": { "title": "Render Fixture", "height": 120,
                              "html": "<!doctype html><html><body><h1>HTML-RENDER-BODY</h1></body></html>" } },
      "afterTool": "AFTER-RENDER done." } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_ROWS_ROOT=$FIXTURE/project
