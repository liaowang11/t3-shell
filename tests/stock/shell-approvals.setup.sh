# T3 Shell permission requests on an approval-required thread: decline, always allow, view, a typed message that declines, and a steer that waits to be
# read while an approved command runs.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main approvals
(cd approvals && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Plain fixture reply.",
  "rules": [
    { "match": "APPROVAL redirect",
      "toolUse": { "name": "Bash", "input": { "command": "printf r > redirect-file", "description": "Write the redirect file" } },
      "afterTool": "REDIRECT-AFTER" },
    { "match": "APPROVAL view",
      "toolUse": { "name": "Bash", "input": { "command": "printf v > view-file\nprintf w >> view-file", "description": "Write the view file" } },
      "afterTool": "VIEW-AFTER" },
    { "match": "APPROVAL always",
      "toolUse": { "name": "Bash", "input": { "command": "printf a > always-file", "description": "Write the always file" } },
      "afterTool": "ALWAYS-ONE" },
    { "match": "APPROVAL slow",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 10; touch slow-file", "description": "Run the slow step" } },
      "afterTool": "SLOW-AFTER" },
    { "match": "APPROVAL decline",
      "toolUse": { "name": "Bash", "input": { "command": "printf x > declined-file", "description": "Write the declined file" } },
      "afterTool": "DECLINE-AFTER" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/approvals
export T3_TEST_APPROVALS=$FIXTURE/approvals
