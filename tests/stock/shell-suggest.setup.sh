# The real `claude` CLI asks its model for the user's next prompt after a turn; the script answers.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main suggest-app
(cd suggest-app && echo '# Suggest app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "SUGGEST-REPLY from the scripted model.",
  "rules": [ { "match": "SUGGESTION MODE", "text": "run the unit tests" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/suggest-app
export T3_TEST_SUGGEST=$FIXTURE/suggest-app
