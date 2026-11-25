# T3 Shell checkpoint patch and plan export on stock T3 with the scripted Claude provider: a Bash
# turn writes three files (stock records a checkpoint patch), and a Plan-mode turn proposes a plan
# through ExitPlanMode. Ports checkpoint-patch and paged-plan-exports.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
node -e '
  const plan = "# Preserve the fixture plan!\n\n1. Keep **Markdown** and café.  \n2. Finish without starting a run.\n";
  process.stdout.write(JSON.stringify({ default: "EXPORTS-REPLY from the scripted model.", rules: [
    { match: "checkpoint-patch: write the files",
      toolUse: { name: "Bash", input: { description: "Write the checkpoint fixture files",
        command: "printf '"'"'recorded-by-t3\\n'"'"' > t3-checkpoint-patch-fixture.txt && printf '"'"'first\\n'"'"' > a-first-checkpoint-file.txt && printf '"'"'second\\n'"'"' > '"'"'sécond checkpoint file.txt'"'"'" } },
      afterTool: "CHECKPOINT-FILES-WRITTEN" },
    // claude CLI 2.1.330 drops `plan` from ExitPlanMode and reads its plan-mode file instead, so
    // write that file first; its path comes from the request'"'"'s plan_mode reminder.
    { match: "paged-plan-exports: propose the plan",
      capture: { planFile: "(/[^\"\\\\]*/plans/[^\"\\\\]+?\\.md)" },
      toolUse: { name: "Write", input: { file_path: "{{planFile}}", content: plan } },
      then: [{ toolUse: { name: "ExitPlanMode", input: { plan } } }],
      afterTool: "PLAN-PROPOSED" }] }, null, 2));' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
T3_SCOPES="orchestration:read orchestration:operate source-control:write filesystem:read filesystem:write"
export T3_TEST_EXPORTS_ROOT=$FIXTURE/project
