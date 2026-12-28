# The server terminal of a thread against stock T3: one Git project and a scripted Claude reply.
source "$(dirname "${BASH_SOURCE[0]}")/fake-provider.sh"
git init -q -b main terminal-app
cat > terminal-app/serve.mjs <<'EOS'
import { createServer } from "node:http";
const server = createServer((_, reply) => reply.setHeader("content-type", "text/html").end("<h1>App</h1>"));
server.listen(0, "127.0.0.1", () => console.log("serving", "port", server.address().port));
process.on("SIGTERM", () => { console.log("serve", "ended"); process.exit(); });
EOS
(cd terminal-app && echo '# Terminal app' > README.md && git add . && git commit -qm init)
echo '{ "default": "READY-DONE", "rules": [] }' > fake-script.json
fake_provider_start fake-script.json
T3_BOOTSTRAP_DIR=$FIXTURE/terminal-app
T3_SCOPES="orchestration:read orchestration:operate filesystem:read terminal:operate"
export T3_TEST_TERMINAL_APP=$FIXTURE/terminal-app
