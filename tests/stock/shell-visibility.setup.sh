# T3 Shell tool visibility modes: successful and failing Bash calls, commentary before a call,
# and filler turns that push the first turn out of the first history window.
cat > fake-script.json <<'JSON'
{ "default": "Filler reply.",
  "rules": [
    { "match": "visibility: older ok",
      "toolUse": { "name": "Bash", "input": { "command": "printf older-ok", "description": "Succeed" } },
      "afterTool": "OLDER-OK-DONE" },
    { "match": "visibility: older failed",
      "toolUse": { "name": "Bash", "input": { "command": "echo older-failed >&2; exit 3", "description": "Fail" } },
      "afterTool": "OLDER-FAILED-DONE" },
    { "match": "visibility: recent ok", "text": "COMMENTARY: checking the recent command first.",
      "toolUse": { "name": "Bash", "input": { "command": "printf recent-ok", "description": "Succeed" } },
      "afterTool": "RECENT-OK-DONE" },
    { "match": "visibility: recent failed",
      "toolUse": { "name": "Bash", "input": { "command": "echo recent-failed >&2; exit 4", "description": "Fail" } },
      "afterTool": "RECENT-FAILED-DONE" } ] }
JSON
source "$(dirname "${BASH_SOURCE[0]}")/long-history.sh"
long_history_project
