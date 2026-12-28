# T3 Shell: design

## Goal

A standalone Emacs frontend for T3 Code that looks and works like `agent-shell` plus
`agent-shell-vertico`. It talks to the T3 server in T3's own protocol through the existing Node
helper (`helper.ts`: pinned Effect RPC/WebSocket and HTTP contracts). It does not use ACP and
does not depend on `agent-shell`, `agent-shell-vertico`, or `shell-maker`; those are the reference
design only. It replaced the earlier `emacs-t3code` transcript, draft, and navigator UI, which
was deleted at M8.

Package prefix: `t3-shell` (mirrors `agent-shell`).

## Layers

| Layer | Files | Responsibility |
| --- | --- | --- |
| Transport | `helper.ts`, `t3-shell-client.el` | Helper process per T3 environment, request/notify, auth token files, reconnect with replay or replacement snapshot. Extracted from the old UI's transport; no UI. |
| Session | `t3-shell-session.el` | One session record per open T3 thread (and per unsent draft). Derives status and emits events (below) from T3 projection changes. Every UI module reads only this layer. |
| Shell | `t3-shell.el`, `t3-shell-ui.el`, `t3-shell-markdown.el`, `t3-shell-figures.el` | The session buffer, fragments, rendering, inline images and Mermaid diagrams, input, pickers, completion, attachments. |
| Projects | `t3-shell-projects.el`, `t3-shell-acp.el` | Project index and management (add, clone, hosted clone, settings, groups, order), Claude/Codex session import, ACP registry sessions. |
| Command output | `t3-shell-output.el` | Live output of a command (stock's output panel). |
| Pull requests | `t3-shell-pull-request.el`, `pull-requests.ts` | Review, change and work on a pull request, from the page `t3-shell-forge.el` shows. |
| Browser tab | `t3-shell-browser-watch.el`, `browser-watch.ts` | A live, read-only picture of an agent's browser tab. |
| Viewport | `t3-shell-viewport.el`, `t3-shell-markdown-preview.el` | View/compose pages, one per interaction; the Markdown of a draft, drawn as it is typed. |
| Editor and attention | `t3-shell-context.el`, `t3-shell-suggest.el`, `t3-shell-stash.el`, `t3-shell-notify.el`, `t3-shell-limit.el`, `t3-shell-agent.el`, `t3-shell-guest.el`, `t3-shell-sending.el`, `t3-shell-diff.el`, `t3-shell-actions.el` | Context from other buffers, the suggested prompt, kept drafts, notices about hidden threads, the usage-limit card, the agent's goal and stopped turn, a guest's messages, prompts on their way, diffs with comments, and the one table behind Actions, the menu bar and the right-click menu. |
| Vertico features | `t3-shell-switch.el`, `-consult.el`, `-links.el`, `-sidebar.el`, `-resume.el`, `-recall.el`, `-queue.el`, `-program-status.el` | Native versions of the agent-shell-vertico modules, reading the session layer. Vertico, Consult, Marginalia, Embark stay optional (`declare-function`, feature checks). |

### Session record and status

Fields: environment id, thread id (nil while a draft), project and logical group, worktree/cwd,
title, provider instance, model selection and options, interaction mode, runtime mode, pending
runtime requests, queued/steered runs, unread (T3 visit watermark), shelf (pinned, active,
working, snoozed, settled, archived), wake time, parent (side chat / fork / subagent lineage),
background work, last agent message, timestamps.

Status mapping (sidebar and switcher use these names, as agent-shell-vertico does):

| T3 state | Status |
| --- | --- |
| no thread yet / launching | `new` / `starting` |
| active run streaming | `working` |
| pending approval / user-input request | `blocked` (kind `permission` / `question`) |
| last run completed | `done` |
| last run failed | `failed`; provider usage-limit error → `limited` |
| last run interrupted | `stopped` |
| child runs / async tasks still active after the turn | `background` |

Events keep the names agent-shell-vertico consumes, so its designs port directly, plus T3 extras.
Subscribe with `t3-shell-subscribe-to`; its docstring lists every event and its data. Events need an
open session. `t3-shell-thread-status-functions` reports status changes of every row, open or not;
`t3-shell-notify.el` uses it to tell the user about threads that are not on screen.

Unlike agent-shell-vertico, pin, snooze, settle, unread and auto-settle are **server state** in
T3. The sidebar reads and writes them through the helper; there is no local state file for them.

## The shell buffer (agent-shell look)

- **Buffer:** `t3-shell-mode`, derived from `comint-mode`-like text mode written here (no
  shell-maker). Name `T3 <provider> @ <project>`; unique per thread. Persistent writable prompt at
  the bottom (`T3> `); output renders above it while you type ahead.
- **Transcript fragments:** foldable blocks with left label, right label and body, updated in place
  by T3 item id. Tool calls show `✓ Command  title  +N -M`, collapsed by default; consecutive tool
  calls and thoughts fold under an activity group header (`Ran 3 commands, read a file`); thoughts
  `✶ Thinking`; plans as step rows; diffs faced unified diff. Icons: ◔ ✓ ✗ ⊘ ⏹.
- **Markdown:** streaming renderer that hides markup: bold/italic, headings, inline code, links
  (all link forms already verified against stock), `path:line` file refs, fenced code with
  highlighting, tables with Unicode borders, details blocks. Reuses the verified link scanner.
- **History:** T3 history is paged. A session opens on the server's bounded window; an
  `Earlier messages` fragment at the top loads the previous page (also with `C-c C-e`). Search and
  jump page in automatically.
- **Requests:** permission box (`╭─ ⚠ Tool Permission ⚠ … [ View (v) ] [ Allow (y) ] [ Reject
  (n) ] [ Always Allow (!) ] ╰─`) for T3 approvals (`C-c C-c` also rejects); T3 user-input questions as an inline
  form (digits pick options for the question at point and move to the next one, `y` submits, `d` declines); secret and link cards in the same box style.
- **Input:** `RET` submits; by default while busy `RET` steers and `M-RET` queues (T3
  `message.dispatch` delivery modes). The optional `agent-shell` busy-key profile swaps these
  two actions in the shell and viewport composers. A queued row offers Start (`s`) when idle
  or Steer (`s`) during a turn, Edit (`e`), arrows to move it (`M-<up>`, `M-<down>`) and Remove
  (`d`, with confirmation). Resume queue
  (`r`) starts a held queue in order. At the shell prompt `C-c C-c` stops the run (confirm),
  `M-p`/`M-n` navigate history and `@` completes workspace files
  (T3 filesystem search, sent as mention records), `/` completes provider commands/skills,
  `yank` pastes images, drag-and-drop attaches files.
- **Pickers:** `C-c C-m` interaction mode, `C-<tab>` cycle it, `C-c C-v` model, `C-c C-t`
  thought/effort, `C-c C-s` other provider options, `C-c C-r` permissions. All
  `completing-read`; also clickable in a text header line:
  `Claude ➤ Opus 5.5 · high ➤ Default ➤ full-access ➤ project ➤ title ◔`.
- **Other keys (shell map):** `TAB`/`n` and `S-TAB`/`p` next/previous item and
  `r` reply or quote region, above the prompt only (in it they type, and `TAB` completes at
  `@`, `/` and `$`),
  `C-c C-o` other buffer (shell ↔ viewport), `C-c C-w` copy, quote and link menu (`C-c C-k` cancels a queued-prompt edit or keeps the session after `/clear`), `C-c ?` help
  (also `?` on a viewport reading page).

## Sessions and threads

- **Entry:** `M-x t3-shell` is DWIM, like `agent-shell`: reuse the project's shell, `C-u` new,
  `C-u C-u` pick. `t3-shell-session-strategy`: `new` | `latest` | `prompt` (default).
- **New sessions are T3 drafts:** a new shell has no T3 thread until the first submit, which
  launches the thread with the header's launch options (project/worktree/branch, model, modes,
  attachments). This keeps T3's "drafts stay local until launch" rule with agent-shell's flow.
- **Picker (`prompt`).** `New thread` and `Switch to a shell buffer…` come first, then the
  project's threads and `Show archived threads…`. In a new draft, `C-c C-x t` selects a
  project on any server or a scratch workspace. `C-c C-x b` selects a checkout, a
  branch or a new worktree.
- **Commands:** fork (`t3-shell-fork`, `-fork-at-point` at a completed response), side chat,
  merge back, rename, regenerate title, settle, snooze, pin, archive, undo, delete (with orphaned-worktree prompt),
  rewind, export plan, open checkpoint patch, copy thread link / reference.
- **Environments:** several T3 servers at once; each session belongs to one; every mutation
  routes to the owning environment.

## Vertico features, native

| Module | What it does here | T3 data |
| --- | --- | --- |
| `t3-shell-switch` | `t3-shell-switch`, `-other-window`, `-project`; candidates = titles; annotations Status · model · mode · project · environment; narrowing `! w r f n u o b p`; grouping; jump history (`t3-shell-jump-back/forward/history`, vim jumplist semantics); project-scoped send commands; Embark session actions; session imenu | session layer |
| `t3-shell-consult` | Live previews (never create a viewport), buffer and viewport-wide `consult-line`/`consult-imenu` that unfold blocks | session buffers |
| `t3-shell-links` | `t3-shell:THREAD?env=ENV` Org links and bookmarks; open reuses the live buffer or opens the thread on its environment; stock hosted links also accepted | thread/env ids |
| `t3-shell-sidebar` | Pinned and active threads without headings, then optional Working / Snoozed / Settled (the last two folded at first), with a split view for Needs input and Completed, named thread groups and a project view. Settled pages across servers by parent. Children expand with `TAB`. The sidebar offers rows with status mark, title, age, detail line (`Allow: …`, last line, error, limit); unread FIFO and jump-to-attention; jump-by-key / jump-to-N; peek window with reply/allow/reject/answer; marks, bulk actions, timed snooze, settle, pin, 5 s undo; filter DSL; dispatch prompt to a new hidden session; side chats indented under parents; mode-line "need you" count; persp follow | server shelves, runs, requests |
| `t3-shell-details` | Optional side window following a shell or viewport, with task progress, context usage and subagents | thread details and child rows |
| `t3-shell-dashboard` and server views | Usage, issues, pull requests, scheduled tasks, settings and Git actions for a selected host. Comments and commit messages are written in a buffer that stays until the server accepts them | server and checkout data |
| `t3-shell-diff` | One read-only `diff-mode` child for a run's recorded changes and a checkout's uncommitted ones. `RET` opens the changed line through the thread's file links; `c` adds path, lines, diff and a comment to the thread's draft and never sends. Commands that patch local files are refused: the paths are the server's | checkpoint and working-tree diffs |
| `t3-shell-browser-watch` | A read-only picture of the browser tab an agent has open. The helper runs stock's stream client, drops all but the newest picture and writes it to a private directory that Emacs makes and removes; Emacs gets only the path and size, and replaces one `display` property. Bytes sent as a Lisp string would cost a garbage collection every few pictures. Old pictures leave the image cache in batches, because each flush redraws the frame. The picture is scaled to the page's size, not its own: T3 halves pictures while a page moves | server browser stream, preview tabs and events |
| `t3-shell-tools` and `t3-shell-voice` | Checkout shells, project scripts, browser previews and dictation into a draft | workspace mapping, project configuration, local tools and the server's transcription |
| `t3-shell-resume` | Thread picker annotations: Live/Resumable, provider, model, first message; narrowing | `threads`, search |
| `t3-shell-recall` | Transcript recall without local Markdown files: browse/search all projects' threads through T3 `searchThreads`, open at the hit (pages in), reader view with clean mode (hide tools/thoughts) and `n/p N/P ] [` keys; optional Markdown export | T3 search, history pages |
| `t3-shell-queue` | Pick a prompt to edit, start or steer, move, view or remove. `[Resume queue]` and `[Remove all]` act on the queue. | T3 queued runs |
| `t3-shell-program-status` | Rex OSC 7501 reports (working/blocked/done/error, subagent records, 0.5 s detail merge) | session events |

Evil bindings follow agent-shell-vertico (g-prefixed where Evil owns the key). Doom: optional
`before-display-function` for persp switching, popup-friendly focus.

The choices taken from `agent-shell` and T3 Code, and those rejected, are in
[reports/t3-shell-design.md](reports/t3-shell-design.md).

## Migration plan

Each milestone ends with stock-server scenarios (`tests/stock/`, scripted fake provider) and an
`e2e` run with screenshots (`T3_SCREENS_DIR`). Old modules keep working until M8.

| Milestone | Deliverable | Verification |
| --- | --- | --- |
| M1 | Transport and session layer extracted; status and events from T3 projections | ERT on recorded projections; stock scenarios for each status and event |
| M2 | Shell buffer: open thread, bounded history + load earlier, send, stream, fragments, markdown, stop, permissions, questions, queue/steer, pickers | stock scenarios: conversation-approvals/answer, steer, tool-visibility, paged history; screenshots |
| M3 | Lifecycle: DWIM entry, strategy picker, draft-as-new-shell launch, fork, side chat, merge back, rename, archive, delete, rewind, environments | ports of launch, fork, merge-back, delete, rewind scenarios |
| M4 | Viewport view/compose pages | stock scenario + screenshots |
| M5 | Switch, jump history, Embark, Consult previews, links | ERT + stock scenario |
| M6 | Sidebar (shelves, attention, peek, marks, bulk, undo, filter, dispatch) | ports of undo, bulk, working-shelf, snooze, unread scenarios |
| M7 | Resume, recall/search, queue picker, program status | stock scenarios; OSC output captured in a pty |
| M8 | Remove old UI; port remaining scenarios; replace the PARITY.md matrix with the T3 Shell ledger (`docs/T3-SHELL-PARITY.md`); final e2e screenshots | full `run-all.sh` |

## Decisions

Settled (delegated by the maintainer):

1. Package prefix `t3-shell`.
2. T3's paged history: a session opens on the server's bounded window; an `Earlier messages`
   fragment loads older pages. No full replay.
3. Recall uses T3 server search; Markdown export only on demand.
4. A new shell is an unsent T3 draft until the first submit launches the thread.

## Helper changes this needs

The current helper keeps one open thread (`session.detail`); opening another aborts the first.
T3 Shell keeps several buffers live, so:

- The shell stream already carries every thread row with status, pending request kind, latest
  visible message, error, usage-limit reset, shelf and visit fields. The sidebar, switcher and
  program status read rows only; the helper pushes a compact `rows` event when they change.
- Only threads with an open buffer hold a detail subscription. Details live in a map keyed by
  thread id; every thread-scoped method takes `threadId`; `close` drops a subscription; a failed
  detail stream fails that thread, not the connection; reconnect replays every open thread.
- A thread-scoped call that names no `threadId` is refused, so none acts on the wrong thread. A
  prompt sent while its thread still opens waits for it (up to 15 seconds).
- `thread.visit` is sent only when a session buffer is actually selected and displayed; previews,
  peeks and background buffers never mark a thread read.
