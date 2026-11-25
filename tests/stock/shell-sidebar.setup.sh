# T3 Shell sidebar against stock T3 and the scripted Claude provider: two finished threads and
# one waiting for a Bash approval (approval-required mode), across the agent-view sections.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main sidebar-app
(cd sidebar-app && echo '# Sidebar app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "SIDEBAR-DONE from the scripted model.",
  "rules": [ { "match": "SIDEBAR gamma",
               "toolUse": { "name": "Bash", "input": { "command": "printf gamma > gamma-written", "description": "Write the gamma file" } },
               "afterTool": "GAMMA-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/sidebar-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_SIDEBAR=$FIXTURE/sidebar-app
