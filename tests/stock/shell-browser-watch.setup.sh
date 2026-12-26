# An agent's browser tab on stock T3: a local page, and a scripted Claude that opens it, clicks in it
# and closes it with T3's own browser tools.  T3 draws the tab with its headless browser.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main browser-app
(cd browser-app && echo '# Browser app' > README.md && git add . && git commit -qm init)
echo white > page-state
node "$(dirname "${BASH_SOURCE[0]}")/browser-page.mjs" "$FIXTURE/page-port" "$FIXTURE/page-state" </dev/null >page.log 2>&1 &
echo $! >> "$FIXTURE/pids"
for _ in $(seq 1 50); do [[ -s page-port ]] && break; sleep 0.1; done
export T3_TEST_PAGE="http://127.0.0.1:$(cat page-port)/" T3_TEST_PAGE_STATE=$FIXTURE/page-state
echo '{ "default": "Scripted fixture reply.", "rules": [] }' > fake-script.json
fake_provider_start fake-script.json
# T3 downloads the browser (over 100 MB) on first use; take the one this machine has already.
if [[ -d ${HOME:-}/.t3/tools/chrome-headless-shell ]]; then
  mkdir -p t3-home/tools
  cp -cR "$HOME/.t3/tools/chrome-headless-shell" t3-home/tools/ 2>/dev/null ||
    cp -R "$HOME/.t3/tools/chrome-headless-shell" t3-home/tools/
fi
T3_BOOTSTRAP_DIR=$FIXTURE/browser-app
T3_SCOPES="orchestration:read orchestration:operate"
export T3_TEST_BROWSER_APP=$FIXTURE/browser-app
