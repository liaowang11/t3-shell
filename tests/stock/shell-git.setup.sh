# Use a disposable checkout and file-based remote. No provider turn is needed.
source "$(dirname "${BASH_SOURCE[0]}")/shell-lifecycle-branches.setup.sh"
T3_SCOPES+=" settings:write providers:manage"
export T3_TEST_GIT_SEED=$FIXTURE/seed T3_TEST_GIT_REMOTE=$FIXTURE/remote.git
