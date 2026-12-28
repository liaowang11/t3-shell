# A "host" that only SSH reaches: fake-ssh.mjs runs the remote commands on this machine with the
# home directory $FIXTURE/fake-ssh/home, and the stock t3 is the program installed there.
stock=$(dirname "${BASH_SOURCE[0]}"); stock=$(cd "$stock" && pwd -P)
source "$stock/fake-provider.sh"
host=$FIXTURE/fake-ssh
mkdir -p "$host/home/bin" "$host/home/app" "$FIXTURE/ssh-bin" "$FIXTURE/ssh-auth"
chmod 700 "$FIXTURE/ssh-auth"
ln -s "$stock/fake-ssh.mjs" "$FIXTURE/ssh-bin/ssh"
(cd "$host/home/app" && git init -q -b main && printf 'On the host\n' > README.md && git add . && git commit -qm init)
echo '{ "default": "HOST-REPLY", "rules": [] }' > host-script.json
fake_provider_start host-script.json "$host/home/.t3"
# The scenario puts it in place once it has seen a host without T3.
{
  printf '#!/usr/bin/env bash\n'
  printf '[[ $1 == serve ]] && echo $$ >> %q\n' "$FIXTURE/pids"
  printf 'export PATH=%q\nexec' "$PATH"; printf ' %q' "${t3[@]}"; printf ' "$@"\n'
} > "$FIXTURE/host-t3"
chmod +x "$FIXTURE/host-t3"
# The port of an earlier start, which T3's launch script takes again: next to this run's own.
key=$(node -e 'process.stdout.write(require("node:crypto").createHash("sha256").update(["build-box", "build-box", "tester", "22"].join("\0")).digest("hex").slice(0, 16))')
mkdir -p "$FIXTURE/launch-record/$key"
echo $((port + 1)) > "$FIXTURE/launch-record/$key/port"
export T3_TEST_SSH_DIR=$host T3_TEST_SSH_BIN=$FIXTURE/ssh-bin T3_TEST_SSH_PORT=$((port + 1))
