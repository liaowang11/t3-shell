# T3 Shell's annotated thread picker (t3-shell-resume) and the switcher against stock T3: three
# finished threads in one project; the scenario keeps one shell open, closes one and archives one.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main resume-app
(cd resume-app && echo '# Resume app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "RESUME-DONE from the scripted model.", "rules": [] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/resume-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_RESUME=$FIXTURE/resume-app
