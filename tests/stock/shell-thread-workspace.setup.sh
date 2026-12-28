# Where a started thread runs, on stock T3 with the scripted Claude provider: a repository with two
# branches and a linked worktree on a third.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project
 echo readme > README.md; git add .; git commit -qm init
 git branch topic; git branch in-tree
 git worktree add -q ../tree in-tree)
mkdir beta gamma
printf '{"default": "WORKSPACE-REPLY from the scripted model.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
T3_SCOPES="orchestration:read orchestration:operate source-control:write filesystem:read"
export T3_TEST_ROOT=$FIXTURE/project T3_TEST_TREE=$FIXTURE/tree T3_TEST_BETA=$FIXTURE/beta T3_TEST_GAMMA=$FIXTURE/gamma
