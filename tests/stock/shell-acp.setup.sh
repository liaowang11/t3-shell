# T3 Shell ACP sessions: a Git project and stock's acpRegistry driver running tests/stock/stub-acp.mjs
# (local source) beside the fake Claude provider. The stub lists two native sessions with history
# in any cwd, replays one on session/load, and deletes them from its state file.
cat > acp-state.json <<'JSON'
{ "sessions": [
  { "sessionId": "stub-session-alpha", "title": "Alpha native session", "updatedAt": "2026-11-20T10:00:00.000Z",
    "history": [ { "role": "user", "text": "acp-alpha-history-question" },
                 { "role": "assistant", "text": "ACP-ALPHA-REPLAYED-ANSWER from the stub agent." } ] },
  { "sessionId": "stub-session-beta", "title": "Beta native session", "updatedAt": "2026-11-21T09:30:00.000Z",
    "history": [ { "role": "user", "text": "acp-beta-history-question" },
                 { "role": "assistant", "text": "Beta answer." } ] } ] }
JSON
: > acp-requests.jsonl
printf '{"default": "Scripted fixture reply.", "rules": []}\n' > fake-script.json
source "$here/fake-provider.sh"
FAKE_PROVIDER_ACP_STATE=$FIXTURE/acp-state.json FAKE_PROVIDER_ACP_LOG=$FIXTURE/acp-requests.jsonl \
  fake_provider_start fake-script.json
git init -q -b main acp-root
(cd acp-root && echo readme > README.md && git add . && git commit -qm init)
export T3_TEST_ACP_STATE=$FIXTURE/acp-state.json T3_TEST_ACP_LOG=$FIXTURE/acp-requests.jsonl \
  T3_TEST_ACP_ROOT=$FIXTURE/acp-root
T3_BOOTSTRAP_DIR=$FIXTURE/acp-root
