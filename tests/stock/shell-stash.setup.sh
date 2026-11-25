# T3 Shell prompt stash: a project with a file to mention and a local file to attach.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && mkdir -p src && echo '(main)' > src/main.el && git add . && git commit -qm init)
printf '{"default": "STASH-REPLY", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
printf 'Keep exactly these attachment bytes.\n' > stashed-attachment.txt
mkdir -p stash
T3_BOOTSTRAP_DIR=$FIXTURE/project
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_STASH_ROOT=$FIXTURE/project T3_TEST_STASH_FILE=$FIXTURE/stashed-attachment.txt T3_TEST_STASH_DIR=$FIXTURE/stash
