# T3 Shell Markdown link forms on stock T3: a Git project with file fixtures and scripted Claude
# replies holding every link form the old markdown-link-forms and file-links scenarios checked.
# The scenario rewrites the script later for the paged titled-links reply (it needs thread ids).
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main project
(cd project && mkdir src && printf 'x1\nx2-target\nx3\n' > src/x.txt &&
   printf 'n1\nn2\nn3-target\n' > notes.md && git add . && git commit -qm init)
cat > fake-script.json <<JSON
{ "default": "MD-ACK reply.",
  "rules": [
    { "match": "link-forms: reply",
      "text": "## Setup\n\nLINK-FORMS see [the docs][ref], www.example.com/start, mail me@example.com, a note[^1], [jump](#setup), :codex-file-citation[x]{path=\"src/x.txt\" line_range_start=\"2\"}, [vs](vscode://file$FIXTURE/project/notes.md:3), <a href=\"https://example.org/raw\">raw anchor</a>, 打开 http://localhost:18780，然后刷新, [zed](zed://file$FIXTURE/project/notes.md).\n\n[ref]: https://example.com/docs\n\n[^1]: The note.\n\nEND-LINKS" },
    { "match": "file-links: reply",
      "text": "FILE-LINKS edit \`src/x.txt:2\` and read $FIXTURE/project/notes.md:3. Not \`origin/main\`, GET /api/users.json, or\n\n\`\`\`\n$FIXTURE/project/notes.md\n\`\`\`\nEND-FILES" } ] }
JSON
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/project
export T3_TEST_LINKS_ROOT=$FIXTURE/project
