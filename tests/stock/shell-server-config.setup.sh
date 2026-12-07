git init -q -b main fixture
git -C fixture commit -qm init --allow-empty
T3_BOOTSTRAP_DIR=$FIXTURE/fixture
export T3_TEST_CONFIG_PROJECT=$T3_BOOTSTRAP_DIR

mkdir -p t3-home/userdata
node --input-type=module <<'JS' > t3-home/userdata/settings.json
const drivers = ['codex', 'claudeAgent', 'cursor', 'opencode', 'grok', 'fx', 'kiro', 'muse', 'pi', 'antigravity', 'acpRegistry'];
const providerInstances = Object.fromEntries(drivers.map((driver) => [driver, { driver, enabled: false }]));
providerInstances.codex = {
  driver: 'codex',
  enabled: true,
  config: { binaryPath: `${process.env.FIXTURE}/missing-codex`, homePath: `${process.env.FIXTURE}/codex-home` },
};
console.log(JSON.stringify({
  defaultRuntimeMode: 'approval-required',
  defaultThreadEnvMode: 'worktree',
  newWorktreesStartFromOrigin: false,
  providerInstances,
}));
JS
