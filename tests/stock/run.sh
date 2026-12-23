#!/usr/bin/env bash
# Run one scenario against a disposable stock T3 server.
#   tests/stock/run.sh SCENARIO [PORT]
# SCENARIO.setup.sh (optional) runs in a fresh fixture directory $FIXTURE with git
# isolated from the user's config. It may set T3_BOOTSTRAP_DIR (project registered
# at startup), T3_SCOPES (token scopes), T3_PROVIDER_PATH, and export T3_TEST_* vars.
# The server, token and data live under $FIXTURE; the server is stopped on exit.
# A setup that starts helper processes (a second server, a fake provider) appends
# their pids to $FIXTURE/pids; run.sh stops them on exit too. A setup may also write
# $FIXTURE/server-env, which run.sh sources only for the main server (see below).
# Set T3_KEEP_FIXTURE=1 to keep the directory; it is kept on failure.
# T3_BIN overrides the stock CLI (default: npx --yes t3 of the version in t3code.lock.json).
# T3_SCREENS_DIR runs the scenario in a terminal Emacs and saves its snapshots there as PNGs
# (tests/stock/tty-screens.py, run with uv), and the stock web client's shots beside them as
# NAME.t3.png (tests/stock/web-screens.mjs; T3_WEB_SCREENS=0 skips them).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P); repo=$(cd "$here/../.." && pwd -P)
# Keep the caller's agent session and credentials away from the server and any provider it spawns.
for var in $(compgen -e | grep -E '^(CLAUDE|ANTHROPIC)'); do unset "$var"; done
scenario=${1:?scenario name}; port=${2:-$((39000 + RANDOM % 900))}
read -r -a t3 <<<"${T3_BIN:-npx --yes t3@$(node -p 'require(process.argv[1]).tag.replace(/^v/, "")' "$repo/t3code.lock.json")}"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/t3-stock-$scenario.XXXXXX"); FIXTURE=$(cd "$FIXTURE" && pwd -P)
# Hide the caller's source-control logins (gh, glab and the other host CLIs, tokens) from every
# server a scenario starts; a setup that needs a host fakes it (shell-github's server-env).
mkdir -p "$FIXTURE/no-host-cli" "$FIXTURE/no-gh-config"
for cli in gh glab bb az tea fj cafe; do
  printf '#!/bin/sh\necho "%s: hidden by tests/stock/run.sh" >&2\nexit 127\n' "$cli" > "$FIXTURE/no-host-cli/$cli"
  chmod +x "$FIXTURE/no-host-cli/$cli"
done
export PATH="$FIXTURE/no-host-cli:$PATH" GH_CONFIG_DIR="$FIXTURE/no-gh-config"
# Stock runs `$SHELL -ilc` at startup and puts that login PATH ahead of the inherited one, so the
# caller's profile would shadow the hidden and faked CLIs above. Give it a shell without a profile.
printf '#!/bin/sh\nexec /bin/bash --noprofile --norc "$@"\n' > "$FIXTURE/plain-shell"
chmod +x "$FIXTURE/plain-shell"
export SHELL="$FIXTURE/plain-shell" T3CODE_TERMINAL_SHELL="$FIXTURE/plain-shell"
unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST GITLAB_TOKEN
export FIXTURE GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=t3-fixture GIT_AUTHOR_EMAIL=fixture@example.invalid \
  GIT_COMMITTER_NAME=t3-fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
T3_SCOPES="orchestration:read orchestration:operate"; T3_BOOTSTRAP_DIR=""
pid=""; status=1
cleanup() {
  [[ -n $pid ]] && kill "$pid" 2>/dev/null && wait "$pid" 2>/dev/null || true
  [[ -f $FIXTURE/pids ]] && while read -r extra; do kill "$extra" 2>/dev/null || true; done < "$FIXTURE/pids"
  # Extra servers are not this shell's children: wait until they are gone, so none still
  # writes its logs while the fixture is removed.
  if [[ -f $FIXTURE/pids ]]; then
    for _ in $(seq 1 50); do
      local alive=0
      while read -r extra; do kill -0 "$extra" 2>/dev/null && alive=1; done < "$FIXTURE/pids"
      (( alive )) || break; sleep 0.2
    done
  fi
  if [[ $status -eq 0 && -z ${T3_KEEP_FIXTURE:-} ]]; then
    rm -rf "$FIXTURE" 2>/dev/null || { sleep 1; rm -rf "$FIXTURE"; } || echo "fixture not removed: $FIXTURE" >&2
  else echo "fixture kept: $FIXTURE" >&2; fi
}
trap cleanup EXIT
if [[ -f $here/$scenario.setup.sh ]]; then
  # A failing setup command (or fake_provider_start) aborts the run.
  (cd "$FIXTURE"; set -e; source "$here/$scenario.setup.sh"
   declare -p T3_SCOPES T3_BOOTSTRAP_DIR; env | grep '^T3_TEST_' | sed 's/^/export /;s/=/="/;s/$/"/') > "$FIXTURE/env.sh"
  source "$FIXTURE/env.sh"
fi
# Fail closed: unless the setup configured providers itself, back the stock Claude driver with
# the scripted fake (fake-provider.sh). Stock needs a provider model even for empty launches, and
# this keeps any prompt a scenario sends away from a real provider login on this machine.
if [[ ! -f $FIXTURE/t3-home/userdata/settings.json ]]; then
  printf '{"default": "Scripted fixture reply.", "rules": []}\n' > "$FIXTURE/default-script.json"
  source "$here/fake-provider.sh"
  (cd "$FIXTURE" && fake_provider_start "$FIXTURE/default-script.json" && env | grep '^T3_TEST_FAKE' |
     sed 's/^/export /;s/=/="/;s/$/"/') > "$FIXTURE/fake-env.sh"
  source "$FIXTURE/fake-env.sh"
fi
scope_args=(); for s in $T3_SCOPES; do scope_args+=(--scope "$s"); done
mkdir -p "$FIXTURE/t3-home"
"${t3[@]}" auth session issue --base-dir "$FIXTURE/t3-home" "${scope_args[@]}" --ttl 1h --token-only > "$FIXTURE/token"
chmod 600 "$FIXTURE/token"
serve=("${t3[@]}" --no-browser --host 127.0.0.1 --port "$port" --base-dir "$FIXTURE/t3-home")
[[ -n $T3_BOOTSTRAP_DIR ]] && serve+=(--auto-bootstrap-project-from-cwd)
# Stock web mode registers its working directory as a project unless told not to.
auto_bootstrap=false; [[ -n $T3_BOOTSTRAP_DIR ]] && auto_bootstrap=true
# A setup may write $FIXTURE/server-env (shell lines) to change only the server's environment,
# for example PATH for a fake CLI; it is sourced in the server's subshell, nowhere else.
(cd "${T3_BOOTSTRAP_DIR:-$FIXTURE}" && { [[ ! -f $FIXTURE/server-env ]] || source "$FIXTURE/server-env"; } &&
   T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=$auto_bootstrap exec "${serve[@]}") \
  > "$FIXTURE/server.log" 2>&1 &
pid=$!
for _ in $(seq 1 120); do curl -sf -o /dev/null "http://127.0.0.1:$port/" && break; kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
curl -sf -o /dev/null "http://127.0.0.1:$port/" || { echo "stock server did not start; see $FIXTURE/server.log" >&2; exit 1; }
export T3_TEST_URL="http://127.0.0.1:$port" T3_TEST_TOKEN_FILE="$FIXTURE/token"
echo "stock t3 $("${t3[@]}" --version 2>/dev/null) on $T3_TEST_URL; scenario $scenario" >&2
if [[ -n ${T3_SCREENS_DIR:-} && ${T3_WEB_SCREENS:-1} != 0 ]]; then
  # Stock web client on the same server, shot at the same moments (`t3-stock-web-snap').
  [[ -d $here/web/node_modules ]] || npm ci --silent --prefix "$here/web"
  "${t3[@]}" auth pairing create --base-dir "$FIXTURE/t3-home" --ttl 1h --json > "$FIXTURE/pairing.json"
  chmod 600 "$FIXTURE/pairing.json"
  export T3_WEB_SCREEN_REQUEST="$FIXTURE/web-request.json"
  node "$here/web-screens.mjs" "$T3_TEST_URL" "$FIXTURE/pairing.json" "$T3_SCREENS_DIR" "$T3_WEB_SCREEN_REQUEST" \
    > "$FIXTURE/web-screens.log" 2>&1 &
  echo $! >> "$FIXTURE/pids"
  for _ in $(seq 1 120); do [[ -f $T3_WEB_SCREEN_REQUEST.ready ]] && break; sleep 0.5; done
  [[ -f $T3_WEB_SCREEN_REQUEST.ready ]] || { echo "web client did not pair; see $FIXTURE/web-screens.log" >&2; exit 1; }
fi
# Kept drafts and other state stay in the fixture, not in the developer's Emacs directory.
mkdir -p "$FIXTURE/emacs"
set +e
if [[ -n ${T3_SCREENS_DIR:-} ]]; then
  # Terminal Emacs in a pty; the scenario's `t3-stock-snap' calls save PNGs into T3_SCREENS_DIR.
  timeout "${T3_SCENARIO_TIMEOUT:-300}" uv run --quiet "$here/tty-screens.py" "$T3_SCREENS_DIR" -- \
    emacs -Q --init-directory "$FIXTURE/emacs" -nw -L "$repo" --eval "(setq frame-background-mode 'light)" -l "$here/$scenario.el"
else
  timeout "${T3_SCENARIO_TIMEOUT:-300}" emacs -Q --init-directory "$FIXTURE/emacs" --batch -L "$repo" -l "$here/$scenario.el" </dev/null
fi
status=$?
set -e
exit $status
