# Two workflow definitions with workflows turned on: one with an agent and a question,
# one whose step fails until a file is there.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main flow-app
(cd flow-app && echo readme > README.md && git add . && git commit -qm init)
echo '{ "default": "REVIEW-DONE", "rules": [] }' > flow-script.json
fake_provider_start flow-script.json
node -e '
  const fs = require("node:fs"), file = "t3-home/userdata/settings.json";
  fs.writeFileSync(file, JSON.stringify({ ...JSON.parse(fs.readFileSync(file, "utf8")), workflowsEnabled: true }));'
mkdir -p t3-home/workflows
cat > t3-home/workflows/release.ts <<TS
const { workflow, step, agent, ask, stop, title } = T3;
workflow("release", { version: 1, payload: Schema.Struct({ name: Schema.String }) }, Effect.fn(function* (payload) {
  yield* title(\`Release \${payload.name}\`);
  yield* step("notes", { returns: Schema.String }, Effect.succeed("3 fixes"));
  yield* agent("review", { project: "$FIXTURE/flow-app", brief: "Review the release.",
    model: { instanceId: "claudeAgent", model: "claude-sonnet-5" } });
  const answer = yield* ask("ship", { title: \`Ship \${payload.name}?\`, choices: ["Ship", { value: "Hold", description: "Keeps it back", requireReason: true }] });
  if (Option.isNone(answer) || answer.value.choice !== "Ship") return yield* stop("held back");
  return { shipped: payload.name };
}));
TS
cat > t3-home/workflows/fragile.ts <<TS
import { existsSync } from "node:fs";
const { workflow, step } = T3;
workflow("fragile", { version: 1, payload: Schema.Struct({}) }, Effect.fn(function* () {
  yield* step("look", { returns: Schema.Boolean }, Effect.suspend(() => existsSync("$FIXTURE/ready") ? Effect.succeed(true) : Effect.fail(new Error("the file is missing"))));
}));
TS
{
  echo '#!/usr/bin/env bash'
  printf 'exec'; printf ' %q' "${t3[@]}"; printf ' workflow start --base-dir %q "$@"\n' "$FIXTURE/t3-home"
} > "$FIXTURE/start-flow"
chmod +x "$FIXTURE/start-flow"
T3_BOOTSTRAP_DIR=$FIXTURE/flow-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_START_FLOW=$FIXTURE/start-flow
