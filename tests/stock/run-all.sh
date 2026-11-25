#!/usr/bin/env bash
# Run every tests/stock scenario one at a time and print one PASS/FAIL line each.
#   tests/stock/run-all.sh [LOG_DIR]     (full output per scenario goes to LOG_DIR)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
logs=${1:-$(mktemp -d "${TMPDIR:-/tmp}/t3-stock-logs.XXXXXX")}; mkdir -p "$logs"
port=39400; failed=0
run() {  # NAME [VAR=VALUE...]
  local name=$1; shift; local label=$name${1:+ ($*)}
  env "$@" "$here/run.sh" "$name" "$port" > "$logs/${label//[ =()]/_}.log" 2>&1
  local status=$?; port=$((port + 1))
  if [[ $status -eq 0 ]]; then echo "PASS $label"; else failed=1; echo "FAIL $label: $(grep -m1 '^FAIL' "$logs/${label//[ =()]/_}.log")"; fi
}
for el in "$here"/*.el; do [[ $el == *-lib.el ]] || run "$(basename "$el" .el)"; done
run shell-projects-settings T3_TEST_GROUP_UPDATES_VARIANT=read-only
echo "logs: $logs"
exit $failed
