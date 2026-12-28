# T3 Shell — agent handoff

## Mission and checkpoint

T3 Shell is an Emacs frontend for the stock T3 Code server, shaped like `agent-shell` plus `agent-shell-vertico`. The T3 Code version it builds against is pinned in [t3code.lock.json](t3code.lock.json). Match observable workflows, not Electron layout or shortcuts. What is out of scope is listed at the end of the parity ledger.

- [docs/DESIGN.md](docs/DESIGN.md): architecture and decisions.
- [docs/reports/t3-shell-design.md](docs/reports/t3-shell-design.md): each difference from `agent-shell` and T3 Code, which is better in Emacs, and what T3 Shell does.
- [docs/T3-SHELL-PARITY.md](docs/T3-SHELL-PARITY.md): one row per feature, with the scenario or ERT that asserts it. Rows marked **external** need an account or network that cannot be built here.
- [docs/T3-SHELL-STATUS.md](docs/T3-SHELL-STATUS.md): how old scenarios map to new ones, and open items.

Commit on `main`. Never modify the upstream t3code checkout used for builds.

## Components

| Component | Responsibility |
| --- | --- |
| [helper.ts](helper.ts), [build.mjs](build.mjs) | Line-delimited JSON over private stdin/stdout between Emacs and a Node helper, which talks to stock T3 through its pinned Effect RPC/WebSocket and HTTP contracts. |
| `t3-shell-client.el`, `t3-shell-session.el` | Helper process per environment, requests, reconnect; one session per open thread or draft, with status and events derived from T3 projections. |
| `t3-shell.el`, `t3-shell-ui.el`, `t3-shell-markdown.el`, `t3-shell-compose.el`, `t3-shell-requests.el`, `t3-shell-output.el` | The shell buffer: rendering, fragments, input, completion, attachments, request cards, live command output. |
| `t3-shell-lifecycle.el`, `t3-shell-viewport.el`, `t3-shell-markdown-preview.el`, `t3-shell-links.el`, `t3-shell-switch.el`, `t3-shell-consult.el` | Fork, side chats, rewind, branches; viewport pages and the preview of a draft's Markdown; links, Org links, bookmarks; switcher and Consult. |
| `t3-shell-sidebar.el`, `t3-shell-projects.el` | Thread sidebar (shelves, attention, marks, bulk, undo); project index and project management. |
| `t3-shell-recall.el`, `t3-shell-resume.el`, `t3-shell-queue.el`, `t3-shell-stash.el`, `t3-shell-program-status.el` | Recall and reader, resume picker, queue picker, prompt stash, OSC program status. |
| `t3-shell-context.el`, `t3-shell-suggest.el`, `t3-shell-notify.el`, `t3-shell-limit.el`, `t3-shell-agent.el`, `t3-shell-sending.el`, `t3-shell-diff.el`, `t3-shell-actions.el` | Context from other buffers, suggested prompt, notices about hidden threads, usage-limit card, the agent's goal and stopped turn, prompts on their way, diffs with comments, Actions and menus. |
| `t3-shell-guest.el` | What the guest of a shared thread wrote, until you send or dismiss it. |
| `t3-shell-t3-connect.el`, [t3-connect.ts](t3-connect.ts) | Sign-in to T3 Connect and the account's machines, which `t3-shell-connections.el` lists. The helper keeps the tokens; Emacs never sees them. |
| `t3-shell-acp.el` | ACP registry sessions: list, import, delete (`i` in the project index). |

Keep T3 authoritative for identity, permissions, Git, provider execution, projections, and file access. Route operations to the authenticated environment that owns the project or thread; a URL alone is not identity. Never put credentials on the command line, in diagnostic output, or in browser handoff URLs. Non-loopback endpoints require HTTPS. Do not automatically retry a mutation whose acknowledgement was lost.

## Remaining work

1. T3 Connect without a pairing code. Sign-in and the list of machines work and are tested with local fakes (`tests/fake-t3-connect.mjs`), never against the real relay. Connecting without a code needs a Clerk session token; the relay refuses the CLI's OAuth token at `/v1/client/dpop-token`. That needs T3's agreement or a relay change, and so does a default client id ([discussion](https://github.com/pingdotgg/t3code/discussions/67603)). Until then: one pairing code per machine. Everything else that once needed an account runs on local fakes too: `fake-gh` + `fake-github.mjs` (GitHub over gh's unix socket), `fake-codex.mjs` (Codex app-server probe), `stub-acp.mjs` (ACP agent), two linked stock servers (delegation).
2. [docs/T3-SHELL-STATUS.md](docs/T3-SHELL-STATUS.md) has no open items left besides connecting through T3 Connect without a code; agents' unverified notes are in `docs/reports/`.
3. After any code change, run `tests/stock/run-all.sh` on the final HEAD and update the ledger.

## Moving to a new T3 Code release

Change `t3code.lock.json`, then run `node scripts/new-server-methods.mjs OLD NEW` on the checkouts of each two releases that follow each other and add what it prints to [server-methods.ts](server-methods.ts). The helper refuses those methods on an older server, and Emacs asks `t3-shell-env-has-p` before it offers an action that needs one.

## Verification setup

Follow [README.md](README.md): build `dist/helper.mjs` with `npm run build -- /path/to/t3code` (pinned upstream), run `scripts/check-elisp`, then `T3_BIN=/path/to/t3 tests/stock/run.sh NAME PORT` or `tests/stock/run-all.sh`. Each scenario creates its own Git fixture, a stock server with its own base directory, a loopback port, and a scoped token file; the fixture is deleted on success and kept on failure. `tests/stock/shell-lib.el` is the shared harness. Unit tests are `tests/t3-shell-*unit.el`. Run Emacs checks in `emacs -Q --batch`; never use a developer's live Emacs or everyday T3 server. Do not rebuild `dist` while a stock run uses it.
