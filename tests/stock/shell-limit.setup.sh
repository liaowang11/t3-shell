# A provider usage limit with a known reset: the fake answers 429 with a gateway's cooldown text,
# which is how stock learns the reset time without a subscription login.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main limit-app
(cd limit-app && echo '# Limit app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "LIMIT-REPLY from the scripted model.",
  "rules": [
    { "match": "LIMIT hit",
      "error": { "status": 429, "type": "rate_limit_error", "retry": false,
                 "message": "All credentials for model fixture are cooling down (reset after 2h)" } } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/limit-app
export T3_TEST_LIMIT=$FIXTURE/limit-app
