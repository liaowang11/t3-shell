// The page that shell-browser-watch.el watches: node browser-page.mjs PORT-FILE STATE-FILE
// It shows the word in STATE-FILE in the colour of that name, and spins while the word is "spin".
// A click opens a popup, which closes when the word is "back".
import http from "node:http";
import { readFileSync, writeFileSync } from "node:fs";

const [portFile, stateFile] = process.argv.slice(2);
const page = (title, body, script) => `<!doctype html><meta charset="utf-8"><title>${title}</title>
<style>body { font: 18px system-ui, sans-serif; margin: 40px; } h1 { font-size: 64px; margin: 0 0 20px }
#box { width: 320px; height: 320px; margin: 40px 0; background: steelblue } .spin { animation: turn 2s linear infinite }
@keyframes turn { to { transform: rotate(1turn) } }</style>${body}
<script>const poll = async () => { const word = await (await fetch("/state")).text(); ${script} setTimeout(poll, 100) }; poll()</script>`;
const pages = {
  "/": page("Fixture page", `<h1 id="word">…</h1><p>The quick brown fox jumps over the lazy dog. 0123456789</p><div id="box"></div>`,
    `if (word !== window.last) { window.last = word; document.getElementById("word").textContent = word;
      document.body.style.background = CSS.supports("color", word) ? word : "white";
      document.getElementById("box").className = word === "spin" ? "spin" : ""; }`)
    + `<script>addEventListener("click", () => open("/popup", "_blank", "width=400,height=300"))</script>`,
  "/popup": page("Fixture popup", "<h1>Popup</h1>", `if (word === "back") close();`),
};
const server = http.createServer((request, response) => {
  const path = new URL(request.url, "http://localhost").pathname;
  const body = path === "/state" ? readFileSync(stateFile, "utf8").trim() : pages[path];
  response.writeHead(body === undefined ? 404 : 200, { "content-type": path === "/state" ? "text/plain" : "text/html" });
  response.end(body ?? "");
});
server.listen(0, "127.0.0.1", () => writeFileSync(portFile, String(server.address().port)));
