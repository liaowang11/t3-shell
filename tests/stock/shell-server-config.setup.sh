git init -q -b main fixture
git -C fixture commit -qm init --allow-empty
T3_BOOTSTRAP_DIR=$FIXTURE/fixture
export T3_TEST_CONFIG_PROJECT=$T3_BOOTSTRAP_DIR

cat > acp-state.json <<'JSON'
{
  "sessions": [],
  "models": {
    "currentModelId": "stub-acp-model",
    "availableModels": [{ "modelId": "stub-acp-model", "name": "Stub ACP Model" }]
  },
  "configOptions": [
    {
      "id": "session_mode",
      "name": "Mode",
      "category": "mode",
      "type": "select",
      "currentValue": "code",
      "options": [
        { "value": "code", "name": "Code" },
        { "value": "architect", "name": "Architect" }
      ]
    },
    {
      "id": "thought_level",
      "name": "Thinking",
      "category": "thought_level",
      "type": "select",
      "currentValue": "high",
      "options": [
        { "value": "low", "name": "Low" },
        { "value": "high", "name": "High" }
      ]
    }
  ]
}
JSON

mkdir -p t3-home/userdata
ACP_STUB="$here/stub-acp.mjs" node --input-type=module <<'JS' > t3-home/userdata/settings.json
const drivers = ['codex', 'claudeAgent', 'cursor', 'opencode', 'grok', 'fx', 'kiro', 'muse', 'pi', 'antigravity', 'acpRegistry'];
const providerInstances = Object.fromEntries(drivers.map((driver) => [driver, { driver, enabled: false }]));
providerInstances.codex = {
  driver: 'codex',
  enabled: true,
  config: { binaryPath: `${process.env.FIXTURE}/missing-codex`, homePath: `${process.env.FIXTURE}/codex-home` },
};
providerInstances.acpStub = {
  driver: 'acpRegistry',
  enabled: true,
  displayName: 'Stub ACP',
  config: {
    source: 'local',
    commandPath: process.execPath,
    commandArgs: [process.env.ACP_STUB, `${process.env.FIXTURE}/acp-state.json`],
  },
};
console.log(JSON.stringify({
  defaultRuntimeMode: 'approval-required',
  defaultThreadEnvMode: 'worktree',
  newWorktreesStartFromOrigin: false,
  ...(process.env.T3_TEST_HTTP_USAGE_SOURCE === '1' && { usageLimitSources: {
    fixture: { kind: 'http', label: 'Fixture', url: 'http://127.0.0.1:9/usage', enabled: false },
  } }),
  providerInstances,
}));
JS
