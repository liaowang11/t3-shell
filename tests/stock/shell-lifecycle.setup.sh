# T3 Shell thread lifecycle against stock T3 and the scripted Claude provider: fork at point,
# merge back, fork rows, side chats (mentions, pasted references, attachment, refusals on a
# draft), rename, regenerated title, archive and the archived picker, declined delete, link,
# rewind, a worktree draft deleted with its worktree, and a scratch thread.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
printf 'side attachment bytes\n' > side-attachment.txt
cat > fake-script.json <<'JSON'
{ "default": "LIFECYCLE-ANSWER from the scripted model.",
  "rules": [ { "match": "lifecycle: fork work", "text": "FORK-RESULT the fork finished its work." },
             { "match": "Summarize this conversation for the thread it came from",
               "text": "SUMMARY-ANSWER the side chat found the cause." },
             { "match": "lifecycle: side question", "text": "SIDE-ANSWER for the side chat." },
             { "match": "Regenerate the title for an existing T3 Code thread",
               "toolUse": { "name": "StructuredOutput", "input": { "title": "Lifecycle Retitled", "needsRefinement": false } },
               "afterTool": "Done." } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
T3_SCOPES="orchestration:read orchestration:operate source-control:write filesystem:read"
export T3_TEST_LIFECYCLE=$FIXTURE/project T3_TEST_SIDE_ATTACHMENT=$FIXTURE/side-attachment.txt
