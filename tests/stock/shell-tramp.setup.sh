# A checkout reached through TRAMP: one Git project and a scripted Claude reply.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main tramp-app
(cd tramp-app && echo '# TRAMP app' > README.md && git add . && git commit -qm init)
echo '{ "default": "READY-DONE", "rules": [] }' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/tramp-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_TRAMP_APP=$FIXTURE/tramp-app
