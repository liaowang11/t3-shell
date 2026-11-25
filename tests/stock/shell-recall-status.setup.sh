# T3 Shell program status against stock T3: a permission request (blocked) on an approval-required
# thread, and a provider error (error) on another.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main status-app
(cd status-app && echo '# Status app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "STATUS-DONE from the scripted model.",
  "rules": [
    { "match": "STATUS ask",
      "toolUse": { "name": "Bash", "input": { "command": "printf a > asked-file", "description": "Write the asked file" } },
      "afterTool": "ASKED-DONE" },
    { "match": "STATUS fail",
      "error": { "status": 400, "type": "invalid_request_error", "message": "Scripted fixture failure." } } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/status-app
export T3_TEST_STATUS=$FIXTURE/status-app
