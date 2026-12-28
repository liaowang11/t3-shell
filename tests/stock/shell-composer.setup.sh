# T3 Shell's newer composer features: a Git project that several models can work on, an agent that
# asks a question, and a file to answer it with.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main composer
(cd composer && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "COMPOSER-REPLY",
  "rules": [
    { "match": "Compare with", "text": "COMPOSER-REPLY" },
    { "match": "Ask where it is",
      "toolUse": { "name": "AskUserQuestion", "input": { "questions": [
        { "question": "Where is it?", "header": "Where", "multiSelect": false,
          "options": [ { "label": "Here", "description": "First" }, { "label": "There", "description": "Second" } ] } ] } },
      "afterTool": "ANSWER-PROOF" },
    { "noTools": true, "error": { "status": 400, "type": "invalid_request_error", "message": "fixture: no side requests" } } ] }
JSON
fake_provider_start fake-script.json
printf 'map bytes\n' > map.txt
T3_BOOTSTRAP_DIR=$FIXTURE/composer
export T3_TEST_COMPOSER=$FIXTURE/composer T3_TEST_COMPOSER_FILE=$FIXTURE/map.txt
