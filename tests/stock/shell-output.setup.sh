# T3 Shell live command output: a Bash call that prints a line a second.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Scripted fixture reply.",
  "rules": [
    { "match": "output: stream",
      "toolUse": { "name": "Bash", "input": { "command": "for i in 1 2 3 4 5 6; do printf 'out-step%s\\n' \"$i\"; sleep 1; done; printf 'out-after\\n'",
                                              "description": "Print slowly" } },
      "afterTool": "OUTPUT-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_OUTPUT_ROOT=$FIXTURE/project
