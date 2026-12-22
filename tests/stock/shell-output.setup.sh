# T3 Shell tool output: a Bash call that prints a line a second, an agent that
# reads a picture, and one whose tool returns a picture.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md \
  && printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==' | base64 -d > shot.png && git add . && git commit -qm init)
cat > fake-script.json <<JSON
{ "default": "Scripted fixture reply.",
  "rules": [
    { "match": "output: stream",
      "toolUse": { "name": "Bash", "input": { "command": "for i in 1 2 3 4 5 6; do printf 'out-step%s\\\\n' \\"\$i\\"; sleep 1; done; printf 'out-after\\\\n'",
                                              "description": "Print slowly" } },
      "afterTool": "OUTPUT-DONE" },
    { "match": "output: silent",
      "toolUse": { "name": "Bash", "input": { "command": "sleep 9", "description": "Say nothing" } },
      "afterTool": "SILENT-DONE" },
    { "match": "output: picture",
      "toolUse": { "name": "Read", "input": { "file_path": "$FIXTURE/project/shot.png" } },
      "afterTool": "PICTURE-DONE" } ] }
JSON
printf '{ "sessions": [], "models": { "currentModelId": "stub-model", "availableModels": [ { "modelId": "stub-model", "name": "Stub Model" } ] } }\n' > acp-state.json
FAKE_PROVIDER_ACP_STATE=$FIXTURE/acp-state.json fake_provider_start fake-script.json
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_OUTPUT_ROOT=$FIXTURE/project
