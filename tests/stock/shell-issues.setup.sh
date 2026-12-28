# T3 Shell's issue tracker view on the fake GitHub of shell-github: two issues, one with seven
# comments and a pull request that closes it.
source "$(dirname "${BASH_SOURCE[0]}")/shell-github.setup.sh"
node -e '
  const fs = require("fs"), config = JSON.parse(fs.readFileSync("github.json", "utf8"));
  config.issues = { "example/fixture": [
    { number: 3, title: "The parser drops 中文 names", labels: ["bug"], closedBy: [7], body: "Steps:\n\n1. Name a file `报告.md`\n2. Open it",
      comments: [1, 2, 3, 4, 5, 6, 7].map((n) => `Comment number ${n}`) },
    { number: 4, title: "Add a dark theme", body: "Please.", comments: [] }] };
  fs.writeFileSync("github.json", JSON.stringify(config));'
