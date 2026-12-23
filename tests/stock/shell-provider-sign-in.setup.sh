# The real `claude` CLI, except that signing in needs no account: `claude auth` is answered here, with
# the page and the code of the real one, and the CLI has its (fake) key only while it is signed in.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main sign-in-app
(cd sign-in-app && echo '# Sign-in app' > README.md && git add . && git commit -qm init)
echo '{ "default": "READY-DONE", "rules": [] }' > fake-script.json
fake_provider_start fake-script.json
mkdir -p sign-in-bin
real_claude=$(command -v claude) || { echo "claude is not installed" >&2; exit 1; }
cat > sign-in-bin/claude <<EOF
#!/bin/sh
state='$FIXTURE/sign-in-bin'
page='https://claude.ai/oauth/authorize?code=true'
case "\$1 \$2" in
"auth status")
  if [ -e "\$state/signed-in" ]; then echo '{"loggedIn": true}'; else echo '{"loggedIn": false}'; exit 1; fi ;;
"auth logout") rm -f "\$state/signed-in" ;;
"auth login")
  echo "\$3" >> "\$state/methods"
  # The page that comes back by itself is only for a browser on this machine; the printed one shows a code.
  "\$BROWSER" "\$page&redirect_uri=http%3A%2F%2Flocalhost%3A9%2Fcallback"
  echo "If the browser did not open, visit: \$page"
  exec 3<&0
  (while [ ! -e "\$state/approved" ]; do sleep 0.2; done; echo APPROVED > "\$state/answer") &
  waiter=\$!
  (read -r code <&3 && echo "\$code" > "\$state/answer") &
  reader=\$!
  trap 'kill \$waiter \$reader 2>/dev/null; rm -f "\$state/answer" "\$state/approved"' EXIT
  trap 'exit 1' TERM INT
  while [ ! -s "\$state/answer" ]; do sleep 0.2; done
  case "\$(cat "\$state/answer")" in GOOD-CODE|APPROVED) touch "\$state/signed-in" ;; *) exit 1 ;; esac ;;
*)
  if [ -e "\$state/signed-in" ]; then
    export ANTHROPIC_BASE_URL='$T3_TEST_FAKE_ANTHROPIC_URL' ANTHROPIC_API_KEY='$T3_TEST_FAKE_ANTHROPIC_KEY'
  fi
  exec '$real_claude' "\$@" ;;
esac
EOF
chmod 755 sign-in-bin/claude
node -e '
const fs = require("fs"), file = process.argv[1], settings = JSON.parse(fs.readFileSync(file, "utf8"));
const claude = settings.providerInstances.claudeAgent;
claude.environment = claude.environment.filter(({ name }) => !["ANTHROPIC_BASE_URL", "ANTHROPIC_API_KEY"].includes(name));
claude.config.binaryPath = process.argv[2];
fs.writeFileSync(file, JSON.stringify(settings))' "$FIXTURE/t3-home/userdata/settings.json" "$FIXTURE/sign-in-bin/claude"
T3_BOOTSTRAP_DIR=$FIXTURE/sign-in-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read providers:manage"
export T3_TEST_SIGN_IN_APP=$FIXTURE/sign-in-app T3_TEST_SIGN_IN_STATE=$FIXTURE/sign-in-bin
