# Reading a rich reply in the T3 Shell viewport against stock T3 and the scripted Claude provider:
# one project with an image file; a reply with a heading, a long paragraph, a list, a table, a link,
# a code block, a Mermaid diagram and an image; then short follow-up turns.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main reading-app
(cd reading-app && mkdir docs \
  && printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==' | base64 -d > docs/shot.png \
  && echo '# Reading app' > README.md && git add . && git commit -qm init)
cat > fake-script.json <<'JSON'
{ "default": "READ-FILLER-DONE.",
  "rules": [
    { "match": "READ the rich reply",
      "toolUse": { "name": "Bash", "input": { "command": "echo read-tool-out", "description": "Look around" } },
      "afterTool": "## Findings\n\nThe viewport keeps one reading column for prompts and replies, and a long paragraph like this one has to wrap inside that column instead of returning to the left edge of the window when it runs past the right margin.\n\n1. First numbered point with enough words that it wraps onto a second line in a narrow window and must hang under its own text.\n2. Second point with a [project page](https://example.org/project).\n\n| Area | State |\n| --- | --- |\n| Column | aligned |\n\n```ts\nexport const answer = 42;\n```\n\n```mermaid\ngraph TD\n  Ask --> Answer\n```\n\n![shot](docs/shot.png)\n\nREAD-RICH-DONE" },
    { "match": "READ a short one", "text": "Short reply. READ-SHORT-DONE" },
    { "match": "READ follow up", "text": "Followed up. READ-FOLLOW-DONE" },
    { "match": "READ composed again", "text": "Composed again. READ-AGAIN-DONE" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/reading-app
export T3_TEST_READING=$FIXTURE/reading-app
