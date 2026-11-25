# T3 Shell rewind on stock T3 with the scripted Claude provider: a worktree thread whose prompt
# carries an attachment and a pasted thread reference, rewound with and without restoring files,
# then a prompt outside the first history window. Ports rewind and paged-rewind.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && echo readme > README.md && printf 'recorded\n' > rewind.txt && git add . && git commit -qm init)
printf 'rewind attachment bytes\n' > rewind-attachment.txt
printf '{"default": "REWIND-REPLY from the scripted model.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
T3_SCOPES="orchestration:read orchestration:operate source-control:write filesystem:read"
export T3_TEST_REWIND_ROOT=$FIXTURE/project T3_TEST_REWIND_ATTACHMENT=$FIXTURE/rewind-attachment.txt
