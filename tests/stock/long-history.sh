# Source from a NAME.setup.sh (it runs in $FIXTURE) for scenarios that build a long thread history.
#   source "$(dirname "${BASH_SOURCE[0]}")/long-history.sh"; long_history_project [DIR]
# Creates a Git project DIR (default: project) with one commit, starts the scripted fake provider
# with $FIXTURE/fake-script.json (write it first, or a default text reply is used), registers DIR
# at startup, and exports T3_TEST_HISTORY_ROOT. History itself is seeded from the Emacs side with
# the scenario, through real scripted turns.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
long_history_project() {
  local dir=${1:-project}
  git init -q -b main "$dir"
  (cd "$dir" && echo readme > README.md && git add . && git commit -qm init)
  [[ -f fake-script.json ]] || printf '%s\n' '{"default": "Scripted fixture reply.", "rules": []}' > fake-script.json
  fake_provider_start fake-script.json
  T3_BOOTSTRAP_DIR=$FIXTURE/$dir
  export T3_TEST_HISTORY_ROOT=$FIXTURE/$dir
}
