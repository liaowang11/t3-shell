# T3 Shell: status, coverage and open items

Working record for the T3 Shell rewrite (see `DESIGN.md`). Update it with every milestone.
"Covered" means a T3 Shell stock scenario or ERT test asserts the same behavior against the
pinned stock server; anything less is listed as partial or a gap.

## Done

| Milestone | Commits | Evidence |
| --- | --- | --- |
| M1 transport, session layer, multi-thread helper | c3dda70, bc51cf5 | `shell-two-threads` |
| M2 shell buffer: send, stream, fragments, Markdown, permissions, questions, queue, steer, stop, modes, paged history | bc51cf5, 52e3eb3 | `shell-two-threads`, `shell-conversation`, `tests/t3-shell-unit.el` |
| M2 composition: `@` mentions (inline), `/` commands, `$` skills, attachments (file, clipboard, drop), queued-prompt edit | a9b186d | `shell-compose`, unit tests |
| M3 lifecycle: fork (latest / at point), merge back, side chat (`/side`, draft), parent, rename, archive/restore, delete (+ worktree), rewind (keep files), copy link, worktree and scratch drafts | 46d6351 | `shell-lifecycle` |
| M3 environments: several servers, directory picks the server | 0d3d4c0 | `shell-environments` |
| Gate fixes: fake side requests take scripted StructuredOutput rules; capf token start survives a re-render | 21e67b7 | `bulk-actions`, `shell-compose`, unit test |
| `/clear` arms a fresh provider session in the same thread (stock `freshContext`), banner, `C-c C-k` disarms, "New session" divider; while working the fresh prompt queues instead of steering; side chats carry `@` mentions | 3d6f09a, see git log | `shell-compose` (provider message counts: fresh turn = first turn, next turn larger; queued fresh run), `shell-lifecycle` (`/side … @file`, side draft mention), unit tests |
| M6 sidebar, phase 1 (`t3-shell-sidebar`): agent-view sections or projects, side chats under parents, detail lines, header counts, attention jump, open/peek, marks, pin, settle, snooze presets/wake, unread, rename, retitle, archive, delete, move, grouped undo, filter, wake timer | see git log | `shell-sidebar`, `tests/t3-shell-sidebar-unit.el` |
| M5 switcher (`t3-shell-switch`, pilot agent): switch to any open shell, draft or listed thread (open shells by recent use, then T3's order), annotations, grouping, Consult narrowing keys, vim-style jump history, Embark actions | see git log | `shell-switch` (live Vertico/Marginalia/Embark step with `T3_TEST_EMBARK_PATH` in a tty run), `tests/t3-shell-switch-unit.el`, `docs/reports/t3-shell-switch.md`, `docs/reports/t3-shell-cleanup.md` |
| M5 links (`t3-shell-links`, agent): copy thread link (with T3's HTML reference), message, transcript, prompt link; quote and reply; paste with references (`t3-shell-compose-params-functions`); open thread, prompt and quote links; menu | see git log | `shell-links`, `tests/t3-shell-links-unit.el`, `docs/reports/t3-shell-links.md` (HTML clipboard never tried in a GUI frame) |
| M7 recall, queue picker, program status (agent): `t3-shell-recall` (server search on every server, lands on the match in paged history), `t3-shell-recall-input` (`M-r`), `t3-shell-queue` (`C-c C-q`: edit, steer, start, view, remove, resume, remove all), `t3-shell-program-status-mode` (OSC 7501 to Rex terminals); launch now emits `state-changed` for the first turn | see git log | `shell-recall` (OSC captured from a pty frame), `tests/t3-shell-recall-unit.el`, `docs/reports/t3-shell-recall.md` |
| M6 projects, phase 1 (`t3-shell-projects-index`): repository groups across servers (T3 group keys from saved grouping preferences), checkouts view, activity, scoped thread list with older settled paging (`]`), group search, new thread in a chosen checkout, manual order (Customize), default project for `t3-shell`, rename/pin/archive on every checkout, remove, add, import native sessions | see git log | `shell-projects`, `shell-import`, `tests/t3-shell-projects-unit.el` |
| Design comparison with agent-shell and T3 Code, and an audit of every module (December 2026) | see git log | `docs/reports/t3-shell-design.md`; unit tests, `shell-limit`, `shell-suggest`, `shell-launch`; every scenario in batch, and those with snapshots in a graphic Emacs |

## Coverage of the old scenarios

Old-UI scenarios stay in the gate until M8. Each needs a T3 Shell equivalent, or an explicit
decision that the behavior is out of scope, before the old UI goes.

| Old scenario | T3 Shell coverage | Owner |
| --- | --- | --- |
| conversation-answer | covered: `shell-conversation` (question form, digit answer) | — |
| conversation-approvals | covered: `shell-approvals` (allow, decline, always allow, view, typed decline/redirect) | — |
| steer-waiting | covered: `shell-conversation` (label while pending, plain "Steer" once read; paired) | — |
| launch-defaults, launch-payload | covered: `shell-launch` (Plan → Default, title seed, fastMode, files on follow-up and steer) | — |
| attachment-only-launch | covered: `shell-launch` | — |
| followup-mention | covered: `shell-compose` (root), `shell-lifecycle-branches` (a worktree-only file completes in a linked-worktree thread and is stored as a mention) | — |
| followup-attachment | covered: `shell-compose` (file, drop), ERT (clipboard image), `shell-lifecycle` (side-chat draft attachment) | — |
| fork-rows | done: `shell-lifecycle` plus `shell-sidebar-rows` (RET on a fork row, `^` to the source) | M6 |
| merge-back | covered: `shell-lifecycle` (refusal for a non-fork, merge_back transfer, source shown) | — |
| delete-thread, delete-orphaned-worktree | covered: `shell-lifecycle`, `shell-lifecycle-branches` (declined, shared worktree kept, last worktree removed) | — |
| rewind | covered: `shell-lifecycle-rewind` (cancel, keep, restore files, attachments, references) | — |
| paged-rewind | covered: `shell-lifecycle-rewind` | — |
| new-on-branch, branch-picker | covered: `shell-lifecycle-branches` (existing, remote, linked worktree, create, remote base; `C-c C-x n`); "New thread on branch" from a navigator row is M6 | M6 |
| stash-launch | covered: `shell-stash` (stash with mention and attachment, source file deleted, restore in a new shell, launch) | — |
| concurrent-environments | covered: `shell-environments` | — |
| cross-environment-links, paste-thread-reference | covered: `shell-links` (open a link naming the second server, paste a copied link as a reference the send carries) | — |
| prompt-links | covered for what runs locally: `shell-links` (a new-thread link opens an unsent draft, copy prompt link with context); decision: pull-request links, repository resolution and clone onboarding need GitHub or Codex, so they stay external (ledger "External" rows); the launch passes `pullRequestUrl` (ERT) | — |
| copy-thread-outputs | covered: `shell-links` (full transcript as JSON Lines) | — |
| assistant-citation, reply-response, copy-context | covered: `shell-links` (quote a response span and open it, paging history in; reply with a reference; chips and quote cards in sent prompts open their target; M-p keeps references); by design the reply card reads "↩ Replying to:" | — |
| file-links, markdown-link-forms, paged-titled-links | covered: `shell-links-markdown` (stock link rules, file labels, titled thread links on a paged prompt) | — |
| tool-visibility | covered: `shell-visibility` (four modes, older page, Zen reveal of a recall target) | — |
| html-render, send-to-user, subagent-rows | covered: `shell-rows` | — |
| checkpoint-patch, paged-plan-exports | covered: `shell-lifecycle-exports` | — |
| read-marker | done: `shell-sidebar` reads by showing; `shell-sidebar-rows` peeks without a visit (server still unread after a refresh) | M6 |
| navigator-rename, navigator-unread, bulk-actions, thread-undo, snooze-presets | done: `shell-sidebar` and `shell-sidebar-shelf` (bulk retitle, bulk custom snooze, full preset list); worktree removal in `shell-sidebar-rows` | M6 |
| navigator-run-status, working-shelf, early-snooze-wake, child-snooze-wake, project-activity-precedence | done except the Working-shelf-off case (needs a `workingShelf` session param): `shell-sidebar-shelf`, `shell-sidebar-attention`; project-activity precedence is the projects index's | M6 |
| thread-project-filter | done for the sidebar (`shell-sidebar-rows`: filter by a row's group, wake order across checkouts); project settings from a thread row open | M6 |
| thread-auto-settle | done: `shell-sidebar-rows` | M6 |
| find-from-navigator | done: `shell-sidebar-rows` (`C-c /` on a row) and `shell-recall` | M6 |
| projects-history-main, e2e-workflows | covered branch by branch: MANAGED_PROJECT, CLONE, PROJECT_SETTINGS (`shell-projects-manage`, `shell-projects-settings`); CONTEXTUAL_NEW, OLDER_SETTLED, ORDER (`shell-projects`, `shell-sidebar`); COPY_CHECKOUT (sidebar `w`, ERT); MARKDOWN_FILE (`shell-links-markdown`); FORK, SIDE_CHAT, SIDE_REFERENCE (`shell-lifecycle`); PROMOTE (`shell-conversation`, Steer on a queued prompt); LIVE_COMMAND (`shell-output`); COPY_LINK, COPY_MESSAGE, COPY_TRANSCRIPT (`shell-links`); the paged old prompt (`shell-conversation`, `shell-visibility`). e2e-workflows' six steps: project index (`shell-projects`), draft then launch (`shell-launch`), Markdown reply (`shell-two-threads`), Working shelf (`shell-sidebar-shelf`), paged reopen (`shell-conversation`), bulk settle and undo (`shell-sidebar`) | — |
| manual-project-order | covered: `shell-projects` (move, saved order read back by a fresh Emacs, `t3-shell` outside any project uses the first saved project) | — |
| project-group | covered: `shell-projects` covers the cross-server group, scoped list, `]` paging, group search and `n` routed to a chosen checkout from the index; RET on a second-server thread and `c` in the scoped list open on the chosen server | — |
| group-preferences | covered: `shell-projects` (grouping preferences saved and read back, settings header "2 linked checkouts" under repository_path), `shell-projects-manage` (C-u RET scope of two groups) | — |
| project-index-activity | covered: `shell-projects` (Working → Unread → cleared, checkout isolation, the filter matching a member checkout's name keeps the group's count and activity) | — |
| import-claude | covered: `shell-import` (scan, import, history shown, second import adds nothing) | — |
| project-group-updates | covered: `shell-projects` (rename, pin, archive on both servers), `shell-projects-settings` (shared settings editor, stale-editor rejection, declining removal, one checkout from the checkouts view, the rest of the group) and its read-only variant (whole-group preflight for pin and settings) | — |
| reconnect | covered: `shell-reconnect` (helper killed, server restarted); `shell-helper-reconnect` keeps the old helper-level check (`tests/reconnect.mjs`: replay and snapshot replacement after cut TCP) | — |
| fake-provider-smoke | decision: dropped at M8; every shell scenario runs the fake provider, and `shell-conversation` checks what it received | — |
| old unit files (deleted at M8) | `model-options`: Ultrathink and the Plan agent hidden from pickers → ported after M8 (`t3-shell-option-choices-follow-stock-picker`); parsed-options serialization → `shell-launch` (fastMode false in the launch payload). `draft-environment`: draft bound to its environment → ported after M8 (`t3-shell-reconnect-draft-refuses-a-replaced-environment`); stash bytes → `t3-shell-stash-round-trip-keeps-mentions-and-file-bytes`. `file-links`, `markdown-links` → `t3-shell-markdown-*` ERT and `shell-links-markdown` (www, email, reference, footnote, fragment, Codex citation, raw anchors). `history-actions` → `t3-shell-links-*`, `t3-shell-ui-context-references-become-chips`, `t3-shell-ui-steer-marker`, `t3-shell-consult-imenu-*`, `shell-compose` (attachment link). `history-rows` → `t3-shell-ui-page-and-subagent-rows`, `shell-lifecycle` (fork opens target). `navigator-actions` → `t3-shell-sidebar-copy-path`, `t3-shell-projects-copy-path`, `shell-sidebar` (bulk menu). `conversation` was a scenario library (see conversation-* rows). | — |

Decision: project management (add, clone, import a Claude session, settings, groups, manual
order) moves into a `t3-shell-projects` module owned by M6, so M8 can delete the old
projects UI (deleted at M8).

## Open items

- [ ] T3 Connect without a pairing code. Sign-in and the list of machines are built and tested with local fakes (`shell-t3-connect`), never against the real relay. Connecting without a code needs a Clerk session token; the relay refuses the CLI's OAuth token at `/v1/client/dpop-token`. It needs T3's agreement or a relay change. Until then: one pairing code per machine.
- [x] Full `run-all.sh` at 3d6f09a: 64/64 PASS (the earlier 62/2 run's `bulk-actions` and `shell-compose` failures were fixed in 21e67b7). `projects-history-main` passed; one run is no flake rate.
- [x] Full `run-all.sh` at 99ce6ef (projects index, switcher): 68/68 PASS (67 scenarios + the read-only variant), logs not kept. `shell-projects` then passed twice more with the scoped-list and checkout-activity steps.
- [x] Full `run-all.sh` at f5c1037 (links, recall, queue, program status): 70/70 PASS (69 scenarios + the read-only variant).
- [x] Every scenario in screens mode at 981bc1c (tty Emacs + stock web pairs, `T3_TEST_CONSULT_PATH` and `T3_TEST_EMBARK_PATH` set): 41/41 PASS; the live Consult, Vertico/Marginalia and Embark steps ran; shots committed in c9b5687.
- [x] Full `run-all.sh` at 6918016 (after the external rows moved onto local fakes): 41/41 PASS (40 scenarios + the read-only variant), logs in the session scratchpad. The run before it, at 60fc509, failed only `shell-projects`' fixture removal (a second server still writing logs), fixed in 6918016.
- [x] Full `run-all.sh` for M8 (62a4368, run on the tree before the commit; only `run-all.sh` and docs changed after): 35/35 PASS (34 scenarios + the read-only variant), logs in the session scratchpad; the old `project-group-updates` variant line was removed from `run-all.sh`.
- [x] Full `run-all.sh` at 5e767d5 (last run with the old UI): 91/93 PASS. `shell-conversation` typed its steer before the second run started (the wait counted the earlier turn's `sleep 8`), and `shell-reconnect` read the header with `format-mode-line`, which has no window in batch; both checks fixed, both PASS in batch.
- [x] `projects-history-main` flake rate: moot; the scenario was deleted with the old UI at M8 (its branches are covered above).
- [x] Sidebar phase 2 (`shell-sidebar-shelf`, `-attention`, `-rows`; side chats are listed under their parent, where stock hides them, and a side chat's request shows on the parent as Input/Approval). Was: old-scenario gaps first: per-thread auto-settle, unscoped search from the sidebar, a Working-shelf run (older settled threads page in only in a project view). Then peek with reply/allow/answer, jump-by-key, dispatch, filter DSL, mode-line count.
- [x] Projects phase 2: shared settings editor (`S`), whole-group preflight, removal steps, several groups (`C-u RET`), clone (`C`, `L`, hosted `H` unrun), create (`+`), browse (`B`), copy path (`w`), member-name filter; `shell-projects-settings` (+ read-only variant), `shell-projects-manage`; report `docs/reports/t3-shell-projects.md`.
- [x] `shell-import.setup.sh` is self-contained.
- [x] A cross-server group's name follows stock's `deriveProjectGroupLabel` (shared custom title, else the repository display name).
- [x] Imported (settled, never-run) threads show `settled` in the shell header, as stock's "Settled just now".
- [x] `t3-shell-environments` returned servers newest-connected first (`hash-table-values`); it now keeps first-connected (configured) order (`t3-shell-environments-keep-connection-order`).
- [x] Switcher follow-ups (agent report, done per `docs/reports/t3-shell-cleanup.md`): one `t3-shell-status-glyph` and one `t3-shell-age` in `t3-shell-ui.el`, called by the sidebar, switcher, shell header, recall and resume (characterization ERT `t3-shell-switch-glyphs-match-across-modules`, `-ages-match-across-modules` passed before and after); public `t3-shell-project-for-directory DIRECTORY &optional ENV` used by `t3-shell` and the switcher (ERT `t3-shell-project-for-directory-across-servers`); a live Vertico + Marginalia + Consult + Embark session in the `shell-switch` tty run (`T3_TEST_EMBARK_PATH`): `o SPC` narrowed to the two open shells, both still annotated (the table's own annotations) with `marginalia-mode` on, Embark `e` on the second candidate settled only that thread (screenshot `docs/screenshots/parity/shell-switch/01-live-narrow-marginalia.png`). The run found and fixed a "Selecting deleted buffer" callback error when a shell closes while its launch options are in flight.
- [x] M7 left (done per ledger rows 108–112, except: queue reorder is not built, a gap since stock 0.1.18 sends it; subagent status records are not built, because T3 reports subagents as items inside a thread, not child sessions, see `t3-shell-program-status.el`): resume annotations in the `t3-shell` picker (Live/Resumable, archived), recall reader view (clean mode, n/p N/P ] [, Markdown export), queue reorder (needs helper `reorder-queued-prompt` → stock `queued-run.reorder`, then a dist rebuild), subagent status records; blocked/error status reports, `[Remove all]`/`[Resume queue]` and two-server recall unrun on stock.
- [x] M5 left (done per ledger rows 76, 81; the row property still holds no `messageId`, since links find a message's position from the projection instead): clickable reference chips and quotes in sent prompts (store the record on the chip in `t3-shell-ui`, dispatch RET), `messageId` in the row property, references dropped by M-p recall; Org links and bookmarks from DESIGN.
- [x] Secret and link request cards are answerable (`t3-shell-requests.el`, `shell-requests`).
- [x] Rewind drops the result's `records`; the old UI kept them and sent `threadReferences`. Rewind a prompt that carries a reference and resend it.
- [x] Files on steer: `shell-launch`.
- [x] Regenerate title: `shell-lifecycle`.
- [x] Picker: "Show archived…" entry and `t3-shell-show-archived`.
- [x] Keys: `C-c C-k` stays cancel-edit / keep-session; the copy menu is `C-c C-w` (plus `C-c M-w` copy message, `C-c M-y` paste with references, `C-c C-x l` link with T3's HTML reference); `C-c C-q` queue picker; `M-r` prompt recall. DESIGN updated.
- [x] Slash menu clash: stock hides the provider's `/clear` only while T3's is available (same here) and lists both `/model` entries; T3 Shell keeps one entry per name (built-in wins) because completion candidates are names.
- [x] Bare `/side` on an unlaunched draft clears the prompt and does nothing; `/side question` on a draft goes to the provider as text.
- [x] Side chats carry `@` mentions; a side-chat draft searches its parent's workspace.
- [x] Docstrings wider than 80 columns: all 194 warnings fixed (first lines shortened to one sentence, the rest rewrapped); every `t3-shell*.el` byte-compiles with default warnings and prints nothing.
- [x] `t3-shell-row` text property stores the whole row; store ids, type, status and runId only.
- [x] Glyphs: the request cards use no emoji.

## Module-facing API (frozen for M4–M7 modules)

Modules build on these and do not reach into helper requests directly, except through
`t3-shell-request` for methods with no wrapper.

| Need | API |
| --- | --- |
| Environments | `t3-shell-env-url`, `t3-shell-environments`, `t3-shell-connected-environments`, `t3-shell-env-by-url`, `t3-shell-env-label`, `t3-shell-env-state`, `t3-shell-read-environment` |
| Rows (every thread on every server, no detail stream) | `t3-shell-row-list ENV` (T3's navigator order), `t3-shell-row ENV ID`, `t3-shell-all-rows` → `((ENV . ROW) ...)` in that order, `t3-shell-rows ENV` (hash id → row, unordered), `t3-shell-refresh-rows ENV &optional CALLBACK`; tested in `t3-shell-apply-rows-keeps-order-and-notifies` |
| Row meaning | `t3-shell-row-status ROW` → `(STATUS . KIND)`, `t3-shell-row-guest-p ROW` (a guest's message waits); row fields: `title shelf unread attention canSnooze projectActivity location status pendingRuntimeRequest latestVisibleMessage lastError usageLimitResetAt updatedAt projectId lineage` |
| Projects | `t3-shell-projects ENV`, `t3-shell-project ENV ID`, `t3-shell-project-name ENV ID`, `t3-shell-project-for-directory DIRECTORY &optional ENV` → `(ENV . PROJECT)` (deepest root, first server on a tie) |
| Row display | `t3-shell-status-glyph STATUS &optional KIND UNREAD`, `t3-shell-age TIMESTAMP &optional NOW`, `t3-shell-time VALUE` |
| Row changes | `t3-shell-rows-changed-hook` (runs after any server's rows refresh) |
| Thread action without a buffer | `t3-shell-thread-call ENV THREAD-ID METHOD PARAMS CALLBACK` |
| Server request with no wrapper | `t3-shell-request ENV METHOD PARAMS CALLBACK`, `t3-shell-request-sync ENV METHOD PARAMS TIMEOUT` (short reads only, such as snooze presets) |
| Open shells | `t3-shell-buffers`, `t3-shell-buffer-session BUFFER`, `t3-shell-display-action`, `t3-shell-find-session ENV ID`, `t3-shell-open-thread ENV ID DISPLAY`, `t3-shell-new ENV PROJECT DRAFT DISPLAY` |
| Session fields | `t3-shell-session-env`, `-thread-id`, `-project-id`, `-title`, `-status`, `-blocked-kind`, `-thread` (projection, e.g. `modelSelection`), `-draft`, `-live-p` |
| Compose hook | `t3-shell-compose-params-functions` (COMPOSITION → extra send params) |
| Session events | `t3-shell-subscribe-to :event :session :on-event`, `t3-shell-unsubscribe`; events listed in `t3-shell-session.el` |

## Delegation rules (M5, M7)

Before any agent starts, the session layer exposes a frozen API (thread action by env and thread
id without an open buffer, row accessors, a rows-changed subscription) with tests. Agents write
new files only (their module, `tests/stock/shell-<x>.*`, their own unit file), never edit
`helper.ts`, existing `t3-shell*.el` or `shell-lib.el`, never rebuild `dist` or commit, use an
assigned port range, follow the fixture and token rules, and put any shared-file changes they need
in a report saved in the repo.
