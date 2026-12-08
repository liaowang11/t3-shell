# Renewable pairing scenario: one project, scripted ACP stub (no Claude CLI
# required), and $FIXTURE/auth-ctl.sh to mint pairing links and revoke sessions.
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
T3_BOOTSTRAP_DIR=$FIXTURE/project
mkdir -p "$FIXTURE/shell-auth" t3-home/userdata
chmod 700 "$FIXTURE/shell-auth"
cat > "$FIXTURE/acp-state.json" <<'JSON'
{
  "sessions": [],
  "models": {
    "currentModelId": "stub-acp-model",
    "availableModels": [{ "modelId": "stub-acp-model", "name": "Stub ACP Model" }]
  }
}
JSON
ACP_STUB="$here/stub-acp.mjs" FIXTURE_DIR="$FIXTURE" node --input-type=module <<'JS' > t3-home/userdata/settings.json
const drivers = [
  'codex', 'claudeAgent', 'cursor', 'opencode', 'grok', 'fx',
  'kiro', 'muse', 'pi', 'antigravity', 'acpRegistry',
];
const providerInstances = Object.fromEntries(drivers.map((driver) => [driver, { driver, enabled: false }]));
providerInstances.acpStub = {
  driver: 'acpRegistry',
  enabled: true,
  displayName: 'Stub ACP',
  config: {
    source: 'local',
    commandPath: process.execPath,
    commandArgs: [process.env.ACP_STUB, `${process.env.FIXTURE_DIR}/acp-state.json`],
  },
};
console.log(JSON.stringify({ providerInstances }, null, 2));
JS
{
  echo '#!/usr/bin/env bash'
  echo 'set -euo pipefail'
  printf 'fixture=%q\n' "$FIXTURE"
  printf 't3=('; printf '%q ' "${t3[@]}"; echo ')'
  cat <<'SH'
case ${1:?create-pairing or revoke-paired} in
  create-pairing)
    base_url=${2:?base url}
    "${t3[@]}" auth pairing create --base-dir "$fixture/t3-home" --base-url "$base_url" --json ;;
  revoke-paired)
    FIXTURE="$fixture" node -e '
      const { execFileSync } = require("node:child_process");
      const [t3Bin, ...rest] = process.argv.slice(1);
      const list = JSON.parse(execFileSync(t3Bin, [...rest, "auth", "session", "list", "--base-dir", process.env.FIXTURE + "/t3-home", "--json"], { encoding: "utf8" }));
      const dpop = list.filter((s) => s.method === "dpop-access-token");
      if (dpop.length === 0) throw new Error("No active dpop session to revoke");
      for (const s of dpop) {
        execFileSync(t3Bin, [...rest, "auth", "session", "revoke", "--base-dir", process.env.FIXTURE + "/t3-home", s.sessionId], { stdio: "inherit" });
      }
    ' "${t3[@]}" ;;
esac
SH
} > "$FIXTURE/auth-ctl.sh"
chmod +x "$FIXTURE/auth-ctl.sh"
export T3_TEST_PROJECT_ROOT=$FIXTURE/project \
  T3_TEST_AUTH_DIR=$FIXTURE/shell-auth \
  T3_TEST_AUTH_CTL=$FIXTURE/auth-ctl.sh
