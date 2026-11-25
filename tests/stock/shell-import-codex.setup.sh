# T3 Shell Codex import: a Git project with one native Codex session that T3 never ran, plus an
# unrelated bootstrapped project. The session is a rollout transcript in the codex instance's
# home ($FIXTURE/codex-home/sessions/YYYY/MM/DD/rollout-*.jsonl), the layout stock's import
# scanner reads. Import reads files only; the fake Codex binary (fake-codex.mjs) only keeps the
# web client from covering the thread with a "Could not start Codex CLI" banner.
export FAKE_PROVIDER_CODEX_HOME=$FIXTURE/codex-home FAKE_PROVIDER_CODEX_BIN=fake
source "$here/fake-provider.sh"
git init -q -b main import-root
(cd import-root && echo readme > README.md && git add . && git commit -qm init)
printf '{"default": "Scripted fixture reply.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
# Dated today, so the scanner's 30-day window keeps it; the id is in the name and session_meta.
session=019a5f00-0000-7000-8000-00000000c0de
day=$(date -u +%Y/%m/%d); stamp=$(date -u +%Y-%m-%dT%H-%M-%S)
mkdir -p "codex-home/sessions/$day"
ROOT=$FIXTURE/import-root SESSION=$session node -e '
  const now = Date.now(), at = (s) => new Date(now - s * 1000).toISOString();
  const line = (record) => JSON.stringify(record);
  process.stdout.write([
    line({ type: "session_meta", timestamp: at(120), payload: { id: process.env.SESSION, cwd: process.env.ROOT } }),
    line({ type: "event_msg", timestamp: at(90),
           payload: { type: "user_message", message: "Codex native session: codex-import-history-marker" } }),
    line({ type: "response_item", timestamp: at(60),
           payload: { type: "message", role: "assistant",
                      content: [{ type: "output_text", text: "IMPORTED-CODEX-REPLY from the native transcript." }] } }),
  ].join("\n") + "\n");' > "codex-home/sessions/$day/rollout-$stamp-$session.jsonl"
export T3_TEST_IMPORT_ROOT=$FIXTURE/import-root T3_TEST_OLD_TEXT=codex-import-history-marker
mkdir home && echo home > home/README.md
T3_BOOTSTRAP_DIR=$FIXTURE/home
