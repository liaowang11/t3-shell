# T3 Shell viewport and Consult search against stock T3 and the scripted Claude provider: one
# project; a turn that runs a two-line command (its second line shows only in the open fragment), a Markdown reply,
# and short filler turns that push the first prompt out of stock's first history window.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main viewport-app
(cd viewport-app && echo '# Viewport app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "VIEWPORT-FILLER-DONE.",
  "rules": [
    { "match": "VIEWPORT run the listing",
      "toolUse": { "name": "Bash", "input": { "command": "echo viewport-tool-out\necho folded-second-line", "description": "List the app" } },
      "afterTool": "The listing printed **viewport-tool-out**. VIEWPORT-ONE-DONE" },
    { "match": "VIEWPORT explain pages",
      "text": "## Pages\n\n- one page per interaction\n- `f` and `b` turn pages\n\nVIEWPORT-TWO-DONE" },
    { "match": "VIEWPORT composed",
      "text": "Composed on the viewport page. VIEWPORT-COMPOSED-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/viewport-app
export T3_TEST_VIEWPORT=$FIXTURE/viewport-app
