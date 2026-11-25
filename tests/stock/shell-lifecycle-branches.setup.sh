# T3 Shell draft branches on stock T3 with the scripted Claude provider: a bare remote with
# remote-only branches, a clone registered as the project (with a local `shadow' distinct from
# origin/shadow), and a linked worktree on wt-branch that two threads will share.
# Ports branch-picker, new-on-branch (existing branch) and delete-orphaned-worktree.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q --bare -b main remote.git
git init -q -b main seed
(cd seed
 echo readme > README.md; git add .; git commit -qm init
 for b in remote-only base-src shadow wt-branch; do git checkout -qb "$b" main; echo "$b" > "$b.txt"; git add .; git commit -qm "$b"; done
 git checkout -q main; git remote add origin ../remote.git; git push -q origin main remote-only base-src shadow wt-branch)
git clone -q remote.git project
(cd project
 git branch -q --no-track shadow main      # a local 'shadow' distinct from origin/shadow
 git branch -q wt-branch origin/wt-branch
 git worktree add -q ../linked wt-branch)
printf '{"default": "BRANCHES-REPLY from the scripted model.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
T3_SCOPES="orchestration:read orchestration:operate source-control:write filesystem:read"
export T3_TEST_BRANCHES_ROOT=$FIXTURE/project T3_TEST_BRANCHES_WORKTREE=$FIXTURE/linked
