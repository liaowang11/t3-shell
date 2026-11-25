# T3 Shell sidebar row actions against stock T3 and the scripted Claude provider: two checkouts
# of one GitHub repository (one a worktree) and an unrelated checkout, a Bash turn that needs
# approval, and an AskUserQuestion turn. Ports thread-project-filter, thread-auto-settle,
# find-from-navigator, fork-rows and read-marker, plus the sidebar's peek, jumps, dispatch,
# filter DSL, mode-line count and worktree removal.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
mkdir -p rows
git init -q -b main rows/first
(cd rows/first && echo first > README.md && git add . && git commit -qm init &&
 git remote add origin https://github.com/octocat/Spoon-Knife.git &&
 git worktree add -q -b related-branch ../related)
git init -q -b main rows/unrelated
(cd rows/unrelated && echo other > README.md && git add . && git commit -qm init &&
 git remote add origin https://github.com/octocat/Hello-World.git)
cat > fake-script.json <<'JSON'
{ "default": "ROWS-DONE from the scripted model.",
  "rules": [
    { "match": "ROWS approve",
      "toolUse": { "name": "Bash", "input": { "command": "printf a > rows-approved-file", "description": "Write the rows file" } },
      "afterTool": "ALLOWED-RUN-FINISHED after the command." },
    { "match": "ROWS ask",
      "toolUse": { "name": "AskUserQuestion", "input": { "questions": [
        { "question": "Which fixture option?", "header": "Fixture", "multiSelect": false,
          "options": [ { "label": "Fixture Alpha", "description": "First" },
                       { "label": "Fixture Beta", "description": "Second" } ] } ] } },
      "afterTool": "ROWS-ANSWERED." },
    { "match": "ROWS reject",
      "toolUse": { "name": "Bash", "input": { "command": "printf r > rows-rejected-file", "description": "Write the rejected file" } },
      "afterTool": "REJECT-TURN-ENDED." },
    { "match": "ROWS reply ping", "text": "PEEK-REPLY-RECEIVED." } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/rows/first
T3_SCOPES="orchestration:read orchestration:operate filesystem:read source-control:write"
export T3_TEST_ROWS=$FIXTURE/rows
