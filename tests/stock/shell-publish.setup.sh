# A folder without a repository, and the fake GitHub of shell-github, which makes new repositories
# as bare ones beside it.
source "$(dirname "${BASH_SOURCE[0]}")/shell-github.setup.sh"
mkdir -p new-app published
echo "new" > new-app/README.md
node -e '
  const fs = require("fs"), config = JSON.parse(fs.readFileSync("github.json", "utf8"));
  config.newRepositories = process.cwd() + "/published";
  fs.writeFileSync("github.json", JSON.stringify(config));'
export T3_TEST_NEW_APP=$FIXTURE/new-app T3_TEST_PUBLISHED=$FIXTURE/published
