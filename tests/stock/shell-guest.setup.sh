# A guest's messages on a shared thread. T3 makes a guest link only over a T3 Connect tunnel, so
# the scenario writes the share into the fixture's own database; stock handles the answers.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main guest-app
(cd guest-app && echo '# Guest app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "GUEST-DEFAULT from the scripted model.",
  "rules": [
    { "match": "Start the shared work", "text": "OWNER-DONE" },
    { "match": "Try tabs instead", "text": "GUEST-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/guest-app
export T3_TEST_GUEST=$FIXTURE/guest-app
