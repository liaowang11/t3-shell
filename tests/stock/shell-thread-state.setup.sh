# T3 Shell and the state of a thread's agent: a prompt on its way, favorite models, queue order,
# a stopped turn that resumes, and a restarted agent.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main state-app
(cd state-app && echo '# State app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "STATE-DONE from the scripted model.",
  "rules": [
    { "match": "Run the slow step",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 20; touch slow-finished", "description": "Run the slow step" } },
      "afterTool": "SLOW-DONE" },
    { "match": "STATE one", "text": "ONE-DONE" },
    { "match": "STATE two", "text": "TWO-DONE" },
    { "match": "After the restart", "text": "RESTART-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/state-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read settings:write providers:manage"
export T3_TEST_STATE=$FIXTURE/state-app
