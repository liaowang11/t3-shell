# The files of a checkout that Emacs does not reach by a path: one Git project and a scripted reply.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main files-app
(cd files-app && mkdir -p src/deep && printf '# Files app\n' > README.md && printf 'one\nNeedle two\nthree\n' > src/deep/notes.txt \
  && printf 'needle in code\n' > src/code.txt && printf 'ignored.log\n' > .gitignore && git add . && git commit -qm init \
  && printf '\000\001\002' > src/blob.bin)
echo '{ "default": "READY-DONE", "rules": [] }' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/files-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read filesystem:write"
export T3_TEST_FILES_APP=$FIXTURE/files-app
