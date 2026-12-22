# T3 Shell's command sweep against stock T3 and the scripted Claude provider: a Git project, a
# plain reply, and a command that waits for approval.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main sweep
(cd sweep && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "SWEEP reply with `code`, a [link](https://example.com) and README.md.",
  "rules": [
    { "match": "SWEEP approval",
      "toolUse": { "name": "Bash", "input": { "command": "printf x > swept", "description": "Write a file" } },
      "afterTool": "SWEEP-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/sweep
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_SWEEP=$FIXTURE/sweep
