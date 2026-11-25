# T3 Shell conversation controls against stock T3 and the scripted Claude provider:
# a pick-one question, a slow command to steer into, a slow command to queue behind and to stop,
# and short filler replies that push the first prompt out of the first history window.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main convo
(cd convo && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Filler reply.",
  "rules": [
    { "match": "QUEUED-NEXT", "text": "QUEUED-NEXT-DONE" },
    { "match": "Ask a free question",
      "toolUse": { "name": "AskUserQuestion", "input": { "questions": [
        { "question": "Name the fixture?", "header": "Name", "multiSelect": false,
          "options": [ { "label": "Fixture Gamma", "description": "Third" },
                       { "label": "Fixture Delta", "description": "Fourth" } ] } ] } },
      "afterTool": "TYPED-ANSWER-PROOF" },
    { "match": "Ask the fixture question",
      "toolUse": { "name": "AskUserQuestion", "input": { "questions": [
        { "question": "Which fixture option?", "header": "Fixture", "multiSelect": false,
          "options": [ { "label": "Fixture Alpha", "description": "First" },
                       { "label": "Fixture Beta", "description": "Second" } ] } ] } },
      "afterTool": "ANSWER-PROOF" },
    { "match": "Run the slow step",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 8; touch slow-finished", "description": "Run the slow step" } },
      "afterTool": "SLOW-DONE" },
    { "match": "Run the stoppable step",
      "toolUse": { "name": "Bash", "input": { "command": "for i in $(seq 40); do sleep 1; done; touch stopped-late", "description": "Wait a long time" } },
      "afterTool": "SHOULD-NOT-FINISH" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/convo
export T3_TEST_CONVO=$FIXTURE/convo
