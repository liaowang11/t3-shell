# A new worktree whose setup script waits for a file, prints and fails, on stock T3 with the scripted
# Claude provider.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project; echo readme > README.md; git add .; git commit -qm init)
printf '{"default": "SETUP-REPLY from the scripted model.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
T3_SCOPES="orchestration:read orchestration:operate settings:write"
export T3_TEST_ROOT=$FIXTURE/project T3_TEST_GO=$FIXTURE/go
