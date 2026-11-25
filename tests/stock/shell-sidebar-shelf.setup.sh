# T3 Shell sidebar shelves against stock T3 and the scripted Claude provider: a quick thread, a
# thread whose turn runs a slow command (the Working shelf), and title regeneration answered
# through stock's StructuredOutput tool.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main shelf-app
(cd shelf-app && echo '# Shelf app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "SHELF-DONE from the scripted model.",
  "rules": [ { "match": "SHELF slow",
               "toolUse": { "name": "Bash", "input": { "command": "sleep 20", "description": "Wait for the fixture" } },
               "afterTool": "SLOW-DONE after the command." },
             { "match": "Regenerate the title for an existing T3 Code thread",
               "toolUse": { "name": "StructuredOutput", "input": { "title": "Bulk Retitled", "needsRefinement": false } },
               "afterTool": "Done." } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/shelf-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_SHELF=$FIXTURE/shelf-app
