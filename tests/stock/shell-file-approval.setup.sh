# A Git project, and two agents that ask to change its src/a.el: a fake Codex (fake-codex.mjs)
# and an ACP agent (stub-acp.mjs).
export FAKE_PROVIDER_CODEX_HOME=$FIXTURE/codex-home FAKE_PROVIDER_CODEX_BIN=fake
source "$here/fake-provider.sh"
mkdir -p codex-home
git init -q -b main edit-app
(cd edit-app && mkdir src && printf '(defun one ()\n  1)\n' > src/a.el && git add . && git commit -qm init)
printf '{"default": "Scripted fixture reply.", "rules": []}\n' > fake-script.json
printf '{ "sessions": [], "models": { "currentModelId": "stub-model", "availableModels": [ { "modelId": "stub-model", "name": "Stub Model" } ] } }\n' > acp-state.json
FAKE_PROVIDER_ACP_STATE=$FIXTURE/acp-state.json FAKE_PROVIDER_ACP_LOG=$FIXTURE/acp-requests.jsonl \
  fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/edit-app
export T3_TEST_EDIT=$FIXTURE/edit-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
