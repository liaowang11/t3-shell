# T3 Shell recall, queue picker and program status against stock T3 and the scripted Claude
# provider: one project, a reply with a unique word to search for, and a slow command to queue behind.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main recall-app
(cd recall-app && echo '# Recall app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "RECALL-DONE from the scripted model.",
  "rules": [
    { "match": "RECALL alpha", "text": "The alpha answer names the zebracorn ledger. RECALL-DONE" },
    { "match": "Run the slow step",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 12; touch slow-finished", "description": "Run the slow step" } },
      "afterTool": "SLOW-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/recall-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_RECALL=$FIXTURE/recall-app
