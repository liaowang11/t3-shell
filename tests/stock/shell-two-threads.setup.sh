# T3 Shell vertical slice: one Git project and a scripted Claude provider. Thread A asks for a
# shell command (approval-required mode, so T3 asks permission); thread B gets a rich Markdown
# reply; a follow-up in A checks that both subscriptions stay live at once.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main shell-app
mkdir -p shell-app/src
printf 'export function add(a: number, b: number) {\n  return a + b;\n}\n' > shell-app/src/math.ts
(cd shell-app && echo '# Shell app' > README.md && git add . && git commit -qm init)
node -e '
  const reply = [
    "## Summary",
    "",
    "The **add** function in `src/math.ts:1` sums two numbers. See [the README](README.md).",
    "",
    "| Name | File | Lines |",
    "| --- | --- | ---: |",
    "| add | src/math.ts | 1-3 |",
    "",
    "```ts",
    "add(2, 3); // 5",
    "```",
    "",
    "- first point",
    "- second point with *emphasis*",
    "",
    "BETA-DONE"].join("\n");
  process.stdout.write(JSON.stringify({ default: "Noted.", rules: [
    { match: "BETA explain", text: reply },
    { match: "ALPHA again", text: "ALPHA-AGAIN-DONE" },
    { match: "ALPHA write",
      toolUse: { name: "Bash", input: { command: "printf shell > alpha-written", description: "Write the alpha file" } },
      afterTool: "ALPHA-DONE: wrote `alpha-written`." }] }, null, 2));' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/shell-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read"
export T3_TEST_SHELL_APP=$FIXTURE/shell-app
