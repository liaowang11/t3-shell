# T3 Shell switcher against stock T3 and the scripted Claude provider: three finished threads in
# one project; the scenario closes one shell so its thread is listed without a buffer.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main switch-app
(cd switch-app && echo '# Switch app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "SWITCH-DONE from the scripted model.", "rules": [] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/switch-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_SWITCH=$FIXTURE/switch-app
