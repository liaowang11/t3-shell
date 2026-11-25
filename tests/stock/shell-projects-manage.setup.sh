# T3 Shell project management on one stock server: a bootstrapped home project, a folder to find
# by browsing the server and add, and a local bare repository with one commit to clone.
git init -q -b main home
(cd home && echo home > README.md && git add . && git commit -qm init)
mkdir -p extra/extra-project && echo extra > extra/extra-project/README.md
git init -q --bare -b main clone-source.git
git clone -q clone-source.git clone-seed 2>/dev/null
(cd clone-seed && echo cloned > README.md && git add . && git commit -qm init && git push -q origin main)
T3_SCOPES="orchestration:read orchestration:operate source-control:write filesystem:read filesystem:write settings:write"
T3_BOOTSTRAP_DIR=$FIXTURE/home
export T3_TEST_HOME=$FIXTURE/home T3_TEST_EXTRA_PROJECT=$FIXTURE/extra/extra-project \
  T3_TEST_CLONE_SOURCE=file://$FIXTURE/clone-source.git T3_TEST_CLONE_DESTINATION=$FIXTURE/server-clone
