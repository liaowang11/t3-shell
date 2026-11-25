# T3 Shell import: a Git project with one native Claude Code session that T3 never ran, plus an
# unrelated bootstrapped project so the server has one before the import. The real `claude` CLI
# runs here directly (print mode) against the scripted fake API, writing its transcript into the
# fixture's CLAUDE_CONFIG_DIR ($FIXTURE/claude-home), which is the claudeAgent instance's homePath.
source "$here/fake-provider.sh"
git init -q -b main import-root
(cd import-root && echo readme > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "Scripted fixture reply.",
  "rules": [ { "match": "import-fixture-history-marker", "text": "IMPORTED-CLAUDE-REPLY from the scripted model." } ] }
JSON
fake_provider_start fake-script.json
dead=http://127.0.0.1:9
(cd import-root && env CLAUDE_CONFIG_DIR="$FIXTURE/claude-home" ANTHROPIC_BASE_URL="$T3_TEST_FAKE_ANTHROPIC_URL" \
   ANTHROPIC_API_KEY="$T3_TEST_FAKE_ANTHROPIC_KEY" CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1 \
   CLAUDE_CODE_ENABLE_TELEMETRY=0 HTTPS_PROXY=$dead HTTP_PROXY=$dead ALL_PROXY=$dead https_proxy=$dead http_proxy=$dead \
   all_proxy=$dead NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost \
   claude -p "Native session: import-fixture-history-marker, reply briefly." </dev/null > "$FIXTURE/native-claude.out" 2>&1)
grep -q IMPORTED-CLAUDE-REPLY "$FIXTURE/native-claude.out" || { echo "native claude run failed: $(cat "$FIXTURE/native-claude.out")" >&2; exit 1; }
export T3_TEST_IMPORT_ROOT=$FIXTURE/import-root T3_TEST_OLD_TEXT=import-fixture-history-marker
mkdir home && echo home > home/README.md
T3_BOOTSTRAP_DIR=$FIXTURE/home
