# A scheduled task that runs on a webhook, on stock T3 with the scripted Claude provider.
git init -q -b main project
(cd project && echo readme > README.md && git add . && git commit -qm init)
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_PROJECT_ROOT=$FIXTURE/project
