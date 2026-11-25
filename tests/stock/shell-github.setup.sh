# T3 Shell's GitHub paths against a local fake GitHub (no network, no account).
# The server gets a fake `gh` first on its PATH (tests/stock/fake-gh) that names the Unix socket of
# tests/stock/fake-github.mjs, so stock routes all GitHub REST/GraphQL there, and a dummy GH_TOKEN
# read from a file in $FIXTURE/server-env (never in argv or logs). The fake answers:
#   example/hosted            html_url file://$FIXTURE/hosted.git      (hosted clone with H)
#   example/fixture           the bootstrapped project's origin; PR #7 from contributor/fixture
#   contributor/fixture       html_url file://$FIXTURE/fork.git        (the PR head is fetched from here)
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
stock=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)

# The project: origin names github.com, so its repository identity is example/fixture.
git init -q -b main fixture
(cd fixture && echo fixture > README.md && git add . && git commit -qm init &&
   git remote add origin https://github.com/example/fixture.git)
# The fork with the PR head branch, one commit past main.
git clone -q --bare fixture fork.git
git clone -q fork.git fork-seed 2>/dev/null
(cd fork-seed && git checkout -qb pr-head && echo "from the pull request" > PR.md && git add . &&
   git commit -qm "Add PR.md" && git push -q origin pr-head)
head_oid=$(git -C fork.git rev-parse pr-head)
# The hosted repository to clone.
git init -q --bare -b main hosted.git
git clone -q hosted.git hosted-seed 2>/dev/null
(cd hosted-seed && echo hosted > README.md && git add . && git commit -qm init && git push -q origin main)

# Fake GitHub on a Unix socket, the fake gh beside its socket path, and a dummy token file.
mkdir -p fake-gh-bin
ln -s "$stock/fake-gh" fake-gh-bin/gh
# Hide the other hosts' real CLIs (and any account they are signed in to) from this server.
for cli in glab bb az tea fj cafe; do
  printf '#!/bin/sh\necho "%s: hidden by the shell-github fixture" >&2\nexit 127\n' "$cli" > "fake-gh-bin/$cli"
  chmod +x "fake-gh-bin/$cli"
done
socket=$FIXTURE/gh.sock
(( ${#socket} < 100 )) || { socket=$(mktemp -d /tmp/t3gh.XXXXXX)/gh.sock; }
printf '%s\n' "$socket" > fake-gh-bin/http_unix_socket
printf 'fixture-bot\n' > fake-gh-bin/login
( umask 077; head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' | sed 's/^/ghp_fixture/' > gh-token )
FIXTURE_DIR=$FIXTURE HEAD_OID=$head_oid node -e '
  const f = process.env.FIXTURE_DIR;
  const repo = (full, url) => ({ full_name: full, html_url: url, ssh_url: url, default_branch: "main" });
  process.stdout.write(JSON.stringify({
    login: "fixture-bot",
    repos: {
      "example/hosted": repo("example/hosted", `file://${f}/hosted.git`),
      "example/fixture": repo("example/fixture", "https://github.com/example/fixture"),
      "contributor/fixture": repo("contributor/fixture", `file://${f}/fork.git`),
    },
    pulls: { "example/fixture": [{
      number: 7, title: "Fixture pull request", url: "https://github.com/example/fixture/pull/7",
      baseRefName: "main", headRefName: "pr-head", headRefOid: process.env.HEAD_OID, state: "OPEN",
      isCrossRepository: true, headRepository: { name: "fixture", nameWithOwner: "contributor/fixture" },
      headRepositoryOwner: { login: "contributor" } }] },
  }, null, 2));' > github.json
: > github-requests.jsonl
node "$stock/fake-github.mjs" --socket "$socket" --config github.json --log github-requests.jsonl \
  --token-file gh-token </dev/null > fake-github.log 2>&1 &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 50); do [[ -S $socket ]] && break; sleep 0.1; done
[[ -S $socket ]] || { echo "fake-github did not start; see $FIXTURE/fake-github.log" >&2; exit 1; }

cat > server-env <<ENV
export PATH="$FIXTURE/fake-gh-bin:\$PATH" GH_CONFIG_DIR="$FIXTURE/gh-config" GH_PROMPT_DISABLED=1
# Git may only use file:// remotes here, so nothing reaches the real github.com origin.
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
unset GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST
GH_TOKEN=\$(cat "$FIXTURE/gh-token"); export GH_TOKEN
ENV

printf '{"default": "GITHUB-ACK reply.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
T3_SCOPES="orchestration:read orchestration:operate source-control:write filesystem:read filesystem:write settings:write"
T3_BOOTSTRAP_DIR=$FIXTURE/fixture
export T3_TEST_FIXTURE=$FIXTURE/fixture T3_TEST_CLONE_DESTINATION=$FIXTURE/hosted-clone \
  T3_TEST_GITHUB_LOG=$FIXTURE/github-requests.jsonl T3_TEST_GH_CALLS=$FIXTURE/fake-gh-bin/calls.log \
  T3_TEST_PR_HEAD_OID=$head_oid
