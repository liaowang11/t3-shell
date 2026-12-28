# Reviewing a pull request on the fake GitHub of shell-github: #7 has a talk, checks and changed files.
source "$(dirname "${BASH_SOURCE[0]}")/shell-github.setup.sh"
(cd fork-seed && printf 'one\ntwo\nthree\nfour\n' > notes.txt && git add . && git commit -qm "Add notes" && git push -q origin pr-head)
head_oid=$(git -C fork.git rev-parse pr-head)
git -C fork.git diff main...pr-head > pull.diff
HEAD_OID=$head_oid node -e '
  const fs = require("fs"), config = JSON.parse(fs.readFileSync("github.json", "utf8"));
  const [pull] = config.pulls["example/fixture"];
  Object.assign(pull, { headRefOid: process.env.HEAD_OID, body: "Adds `PR.md` and notes.", additions: 5, changedFiles: 2, behindBy: 2,
    diff: fs.readFileSync("pull.diff", "utf8"),
    checks: [{ name: "unit tests", conclusion: "FAILURE", url: "https://ci.invalid/1", required: true }, { name: "lint", conclusion: "SUCCESS" }],
    comments: [{ id: "IC_1", author: "fixture-bot", body: "I will look at this today." }],
    threads: [{ id: "T_1", path: "notes.txt", line: 2, comments: [{ id: "RC_1", author: "maintainer", body: "Why two?" }] },
      { id: "T_2", path: "PR.md", line: 1, isResolved: true, isOutdated: true, comments: [{ id: "RC_2", author: "maintainer", body: "Settled already." }] }] });
  config.pulls["example/fixture"].push({ number: 8, title: "A second change", url: "https://github.com/example/fixture/pull/8", author: "maintainer",
    baseRefName: "main", headRefName: "other", headRefOid: "8".repeat(40), labels: ["docs"] });
  config.labels = ["bug", "docs"];
  fs.writeFileSync("github.json", JSON.stringify(config));'
export T3_TEST_GITHUB_CONFIG=$FIXTURE/github.json T3_TEST_PR_HEAD_OID=$head_oid
