# T3 Shell prompt composition against stock T3 and the scripted Claude provider: a Git project
# with files to mention, a local file to attach, and a slow command to queue behind.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main compose
(cd compose && echo readme > README.md && mkdir -p src lib && echo '(main)' > src/main.el \
   && echo '(format)' > lib/format.el && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Compose reply.",
  "rules": [
    { "match": "QUEUED-EDITED", "text": "QUEUED-EDITED-DONE" },
    { "match": "Run the slow step",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 8; touch slow-finished", "description": "Run the slow step" } },
      "afterTool": "SLOW-DONE" } ] }
JSON
fake_provider_start fake-script.json
printf 'attachment bytes\n' > notes.txt
T3_BOOTSTRAP_DIR=$FIXTURE/compose
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_COMPOSE=$FIXTURE/compose T3_TEST_COMPOSE_FILE=$FIXTURE/notes.txt
