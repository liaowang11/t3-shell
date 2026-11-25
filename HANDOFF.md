# T3 Shell — agent handoff

## Mission and checkpoint

T3 Shell is an Emacs frontend for stock [T3 Code v0.1.11](https://github.com/pingdotgg/t3code/releases/tag/v0.1.11) (commit `59651c1761f6c63e9b6056839067066968e6a406`), shaped like `agent-shell` plus `agent-shell-vertico`. The scope is the shell buffer plus three workflow families: project-aware navigation, thread creation, and paginated history. Terminal, voice, settings pages, browser, guest links, notifications, issues/PR triage, scheduled tasks and updates are out of scope. Match observable workflows, not Electron layout or shortcuts.

**Checkpoint 2026-11-25 (M8).** The old `emacs-t3code` UI and its scenarios are deleted; T3 Shell is the only frontend. The work is committed on `main`; Committing there is authorized. [docs/T3-SHELL-PARITY.md](docs/T3-SHELL-PARITY.md) is the parity ledger: one row per feature, with the scenario or ERT that asserts it, the paired screenshots (Emacs and the stock web client served by the same server), and a status. Rows marked **external** need an account, network or fixture that cannot be built here, and name what is missing. [docs/T3-SHELL-STATUS.md](docs/T3-SHELL-STATUS.md) maps every old scenario to its replacement and lists open items. [docs/DESIGN.md](docs/DESIGN.md) holds the architecture and milestones.

The code lives at `~/Repositories/personal/emacs-t3code`. Never modify the upstream t3code checkout used for builds; build against a scratch copy pinned at `59651c1`.

## Components

| Component | Responsibility |
| --- | --- |
| [helper.ts](helper.ts), [build.mjs](build.mjs) | Line-delimited JSON over private stdin/stdout between Emacs and a Node helper, which talks to stock T3 through its pinned Effect RPC/WebSocket and HTTP contracts. |
| `t3-shell-client.el`, `t3-shell-session.el` | Helper process per environment, requests, reconnect; one session per open thread or draft, with status and events derived from T3 projections. |
| `t3-shell.el`, `t3-shell-ui.el`, `t3-shell-markdown.el`, `t3-shell-compose.el`, `t3-shell-requests.el`, `t3-shell-output.el` | The shell buffer: rendering, fragments, input, completion, attachments, request cards, live command output. |
| `t3-shell-lifecycle.el`, `t3-shell-viewport.el`, `t3-shell-links.el`, `t3-shell-switch.el`, `t3-shell-consult.el` | Fork, side chats, rewind, branches; viewport pages; links, Org links, bookmarks; switcher and Consult. |
| `t3-shell-sidebar.el`, `t3-shell-projects.el` | Thread sidebar (shelves, attention, marks, bulk, undo); project index and project management. |
| `t3-shell-recall.el`, `t3-shell-resume.el`, `t3-shell-queue.el`, `t3-shell-stash.el`, `t3-shell-program-status.el` | Recall and reader, resume picker, queue picker, prompt stash, OSC program status. |
| `t3-shell-acp.el` | ACP registry sessions: list, import, delete (`i` in the project index). |

Keep T3 authoritative for identity, permissions, Git, provider execution, projections, and file access. Route operations to the authenticated environment that owns the project or thread; a URL alone is not identity. Never put credentials on the command line, in diagnostic output, or in browser handoff URLs. Non-loopback endpoints require HTTPS. Do not automatically retry a mutation whose acknowledgement was lost.

## Remaining work

1. T3 Connect discovery, the one external ledger row: it needs a relay account (the relay URL is fixed in stock's web build and the protocol needs Clerk, DPoP and trusted TLS). T3 Shell has no relay client yet. Everything else that once needed an account runs on local fakes: `fake-gh` + `fake-github.mjs` (GitHub over gh's unix socket), `fake-codex.mjs` (Codex app-server probe), `stub-acp.mjs` (ACP agent), two linked stock servers (delegation).
2. [docs/T3-SHELL-STATUS.md](docs/T3-SHELL-STATUS.md) has no open items left besides T3 Connect; agents' unverified notes are in `docs/reports/`.
3. After any code change, run `tests/stock/run-all.sh` on the final HEAD and update the ledger.

## Verification setup

Follow [README.md](README.md): build `dist/helper.mjs` with `npm run build -- /path/to/t3code` (pinned upstream), then `T3_BIN=/path/to/t3 tests/stock/run.sh NAME PORT` or `tests/stock/run-all.sh`. Each scenario creates its own Git fixture, a stock server with its own base directory, a loopback port, and a scoped token file; the fixture is deleted on success and kept on failure. `tests/stock/shell-lib.el` is the shared harness. Unit tests are `tests/t3-shell-*unit.el`. Run Emacs checks in `emacs -Q --batch`; never use a developer's live Emacs or everyday T3 server. Do not rebuild `dist` while a stock run uses it.
