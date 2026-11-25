# T3 Shell sidebar: parity report (agent "sidebar")

Scope: the Sidebar (M6) rows of `docs/T3-SHELL-PARITY.md`. Files changed: `t3-shell-sidebar.el`,
`tests/t3-shell-sidebar-unit.el`, `tests/stock/shell-sidebar.el`; new: `tests/stock/shell-sidebar-lib.el`,
`tests/stock/shell-sidebar-{shelf,attention,rows}.el` and their `.setup.sh`, shots under
`docs/screenshots/parity/shell-sidebar{,-shelf,-attention,-rows}/`. No shared file was edited; the
patches they need are below.

## Open decision: section names and order

DESIGN names the sections Pinned / Needs input / Working / Completed / Snoozed / Settled. Stock has no
"Needs input" or "Completed" heading: it shows Pinned, one active list (attention and finished threads
mixed, ordered by when each came back), the Working shelf below it, then Snoozed and Settled. I kept
DESIGN's names and split, but moved **Working below Completed** to follow stock's order. Everything
else uses stock strings: row labels (Working, Waiting, Approval, Input, Limited, Failed, Woke, Done),
the thread menu (Find in thread, Filter by …/Show all projects, Pin/Unpin thread, Settle/Un-settle
thread, Snooze/Wake thread, Rename thread, Regenerate title, Mark unread, Auto-settle behavior with
Follow settings/Never, Archive thread, Delete), the delete and worktree confirmations, "No threads yet".
If you prefer stock's single active list, it is a change to `t3-shell-sidebar--sections` and
`t3-shell-sidebar-section` only.

## Rows closed

### Sections, attention, open/peek, marks, pin, settle, snooze, unread, rename, archive, delete, undo

- Scenario `shell-sidebar` (existing, extended): Gamma's row reads `Gamma … Approval`; Alpha and Beta
  `Done`; settle/undo, snooze presets, wake, bulk settle + one undo, rename, mark unread, archive, delete.
- Shots `shell-sidebar/01-sidebar`, `02-settled` (web `:clickText ("Settled")`; taken from a second settle
  because the helper's 5 s undo window is shorter than a web shot), `03-snoozed` (`("Snoozed")`), `04-final`.
- Checked: labels Approval/Done agree on the same threads; settled and snoozed rows are compact in both;
  snoozed rows show the time to wake (`1h`) in both; the empty end state reads "No threads yet" in both.
  Differs by design: Emacs splits the active list into Needs input / Completed (see decision); stock rows
  also show the provider icon, Emacs a status glyph and a detail line (wake time, error, side-chat ask);
  stock always draws an empty "Settled 0" footer, Emacs leaves empty sections out.
- Gaps fixed from the pairs: stock labels instead of DESIGN status words; branch on the project line;
  compact quiet rows; time-to-wake in the right column; the detail "Needs approval" dropped (stock
  shows only the label).

### Working shelf, wake (early and child), child attention

- Scenario `shell-sidebar-shelf` (ports working-shelf, snooze-presets, bulk-actions, navigator-rename):
  Slow sits on the Working shelf labelled Working, below Quick, header "1 working"; `M-<up>` on an active
  thread is refused ("…return order…"); Slow comes back above Quick labelled Done; `z` offers every server
  preset as "label — whenLabel" plus "Custom…"; the 1-hour preset sets the deadline an hour out, a later
  preset orders Snoozed by wake time; bulk wake, bulk custom snooze (exact time checked), bulk wake;
  a read thread snoozed for 5 s comes back labelled Woke and opening it from the sidebar clears Woke;
  bulk `P` unpins only the pinned thread; bulk `R` retitles both threads.
- Scenario `shell-sidebar-attention` (ports early-snooze-wake, child-snooze-wake): a read thread snoozed
  for an hour fails in its background turn, comes back early labelled Failed with the wake set; opening it
  acknowledges the wake. A side chat's question shows on the parent only (`Parent … Input`, detail "A side
  chat asks a question", under Needs input; Unrelated untouched). With both snoozed, the restored side
  chat asking again wakes only Parent; `!` (Dismiss Woke) sets lastVisitedAt = wokeAt and opens nothing;
  archiving the side chat sends Parent back to Snoozed.
- Shots `shell-sidebar-shelf/01-working` (`("Working")`), `02-snoozed` (`("Snoozed")`), `03-woke`,
  `04-retitled`; `shell-sidebar-attention/01-early-wake`, `02-child-attention`, `03-child-woke` (`("Snoozed")`).
- Checked: Working shelf, Woke, retitled titles, Snoozed order and `1h`, Input on Parent, Failed on the
  early-woken thread, Snoozed Unrelated all agree. Differs by design: Emacs lists the side chat under its
  parent (stock hides side chats); stock's hovered row shows Settle/Snooze buttons instead of its label.
- Gap fixed from the pairs: stock drops Failed once the failure has been seen
  (`resolveSidebarRowStatus`/`hasUnseenRunFailure`); Emacs kept it. Now `t3-shell-sidebar--unseen-failure-p`
  compares the run's end (completed, else started, else requested, as stock) with lastVisitedAt (ERT `t3-shell-sidebar-status-labels-follow-stock`), and the
  final `03-child-woke` pair shows Early with no label in both.
- Found by the scenario: `date-to-time` drops milliseconds, and T3 wakes a thread a few ms after a visit,
  so Woke was missed; `t3-shell-sidebar--time` now parses with `iso8601-parse` (ERT case added).

### Auto-settle, project filter from a row, find from a row, fork rows, peek, phase 2

- Scenario `shell-sidebar-rows` (ports thread-project-filter, thread-auto-settle, find-from-navigator,
  fork-rows, read-marker; phase 2): fixture `rows/first` (Spoon-Knife remote) with worktree `rows/related`,
  and `rows/unrelated` (Hello-World remote).
  - Project filter: the menu's first two items are "Find in thread", "Filter by octocat/Spoon-Knife";
    `F` keeps Target and Sibling (both checkouts) and drops Other; the header says "in
    octocat/Spoon-Knife"; snoozed rows of both checkouts follow wake time in both orders; the filtered menu
    offers "Show all projects"; `F` again lists Other.
  - Auto-settle: `E` → Never sets autoSettleDisabledAt, → Follow settings clears it; Other unaffected.
  - Find: a phrase in the first of 12 turns (outside the open window), shell killed; `/` opens the thread
    with `t3-shell-recall--overlay` on the phrase.
  - Fork rows: after `t3-shell-fork`, the fork has its own row; `RET` opens the fork, `^` opens its source.
  - Peek does not mark read: `p` on an unread thread shows its last reply, keeps focus in the sidebar,
    and after a forced row refresh the server still says unread; `RET` in the peek opens it and reads it.
  - Peek actions on stock: `y` allows a pending command (the file it writes exists afterwards); `2` answers
    a question with its second option (the provider's tool result contains "Fixture Beta"); `n` rejects a
    pending command (its file never appears and the provider's tool result is an error); `r` on an idle
    thread sends a prompt whose scripted answer arrives.
  - Mode line: with `t3-shell-sidebar-mode-line-mode`, `global-mode-string` holds the entry and it reads
    " T3: 2 need you"; it empties once both are answered.
  - Filter DSL: `project:unrelated` lists only Other; `p:spoon n:sib` only Sibling; empty shows all.
  - Jumps: `o` then `3` opens the third row in sidebar order; `t3-shell-sidebar-jump-to-index 1` the first.
  - Dispatch: `d` launches a thread in the row's project; it runs with no session or buffer and is listed.
  - Worktree removal: `k` on a worktree thread (shell killed) asks stock's two questions ('Delete thread
    "…"? This permanently clears…', then "… is the only thread linked to this worktree: … Delete the
    worktree too?") and the thread and worktree directory are gone.
- Shots `shell-sidebar-rows/01-project-filter` (Emacs only: stock's filter is a context-menu action the
  web driver cannot open), `02-find`, `03-peek`, `04-peek-approval`, `05-final`.
- Checked: labels agree on every thread (Approval, Input, Done, none for read threads); project names
  agree after the fix below. `02-find`: both show Other, Target, Sibling as Done and "Working 1" (Findable,
  just finished, held for stock's grace period). `03-peek`: the web page still holds Findable on Working
  (fading out) while Emacs has already moved it to Completed: each client runs its own return tracker. Differs by design: no peek, filter DSL, jump keys, mode line or dispatch in stock
  (Emacs-only surfaces; the pairs show the list at those moments). Order inside the active list differs
  for a few rows: stock's return order is tracked per page (`createInboxReturnTracker`), so the helper's
  per-connection tracker and the web page each order by what they saw (helper.ts:1480 says so).
- Gaps fixed from the pairs and the run:
  - Project names: stock names a row's project by its group (`deriveProjectGroupLabel`): two checkouts of
    one repository show "octocat/Spoon-Knife", a lone checkout keeps its title. New
    `t3-shell-sidebar-group-label` is used on rows, in "Filter by …" and in the header; the filter DSL's
    `project:` matches the group or checkout name (ERT `t3-shell-sidebar-rows-name-the-project-group`).
  - The peek showed no last message: stock rows leave latestVisibleMessage null, so the peek now takes the
    last assistant message from the open transcript (ERT assertion added).
  - The peek's question options came as lists, not vectors (`cl-loop across` failed); fixed, ERT uses lists.
  - The project view (`=`) keyed groups by checkout, so two checkouts of one repository drew two headings
    with the same group name; groups now key on the project group (ERT
    `t3-shell-sidebar-project-view-has-one-heading-per-group`, failing first).
  - A side chat's question counted twice ("2 need you": parent and side chat); stock lists only the parent,
    so the header and mode line now count it once (ERT in `t3-shell-sidebar-mode-line-counts-who-needs-you`;
    final `shell-sidebar-attention/02` shows "1 need you").
  - Closing the peek from the sidebar window deleted the sidebar (`quit-window` acted on the selected side
    window); `t3-shell-sidebar-peek-quit` now quits the peek's own window (ERT
    `t3-shell-sidebar-peek-quit-keeps-the-selected-window`, which fails on the old code).

### Woke on open (workaround, needs a shared patch)

Opening a woken thread must acknowledge the wake (stock visits on open). `t3-shell--maybe-visit`
(t3-shell.el) visits only when the row is unread, so a read thread that woke stays Woke after opening.
`t3-shell-sidebar--open-entry` now sends the visit itself for a woke, not-unread row; RET/`O`, jumps,
jump-to-attention, `^` and the peek's RET all open through it. I added this before
watching a stock run fail on it, from reading `t3-shell--maybe-visit`; the shelf scenario's "Opening Quick
(read before its snooze) from the sidebar cleared Woke" assertion covers it now. Opening the same thread
from outside the sidebar (switcher, links, recall, `t3-shell` itself) still leaves Woke; patch 1 fixes that
at the source.

## Rows still open

- **Working shelf off.** The old working-shelf scenario also ran with the shelf disabled. The session's row
  refresh never sends `workingShelf`, so the helper always uses the shelf. Needs patch 2; then a sidebar
  check with `t3-shell-working-shelf` nil (no Working section, running threads stay in the active list).
- **Project settings from a thread row** (part of thread-project-filter): not ported; it belongs with the
  projects module, which owns the settings editor.
- **navigator-run-status / project-activity-precedence:** the row labels are covered by ERT against the
  stock label rules and by the scenarios above; project-activity precedence is the projects index's.
- **Older settled paging in a filtered view** (`]`) is driven only by ERT, not by a stock run.

## Patches needed in shared files

1. `t3-shell.el` — visit a woken thread when it is shown (then the sidebar workaround can go):

```diff
 (defun t3-shell--maybe-visit (&rest _)
   (when-let* ((session t3-shell--session)
               (row (t3-shell-session-row session)))
-    (when (and (t3-shell-truthy (alist-get 'unread row))
+    (when (and (or (t3-shell-truthy (alist-get 'unread row))
+                   (and (fboundp 't3-shell-sidebar-woke-p) (t3-shell-sidebar-woke-p row)))
                (eq (window-buffer (selected-window)) (current-buffer))
                (not (minibufferp (window-buffer (selected-window))))
                (eq (t3-shell-env-state (t3-shell-session-env session)) 'connected))
       (setf (alist-get 'unread row) :false)
```

   (Or move `t3-shell-sidebar-woke-p` and `t3-shell-sidebar--time` into `t3-shell-session.el` as
   `t3-shell-row-woke-p`; the sidebar would then call that. After either, drop the `when` block at the end
   of `t3-shell-sidebar--open-entry`.)

2. `t3-shell-session.el` — let the user turn stock's Working shelf off:

```diff
+(defcustom t3-shell-working-shelf t
+  "Non-nil keeps running threads on a Working shelf, as stock's sidebar setting does."
+  :type 'boolean :group 't3-shell)
+
 (defun t3-shell-refresh-rows (env &optional callback)
@@
          (t3-shell-request
-          env "threads" '((archived . :false) (olderPages . 0))
+          env "threads" `((archived . :false) (olderPages . 0)
+                          (workingShelf . ,(if t3-shell-working-shelf t :false)))
```

   The sidebar would then pass the same `workingShelf` on `move-up`/`move-down` (my file).

3. `t3-shell-projects.el` (projects agent): `t3-shell-projects--group-title` and
   `t3-shell-sidebar-group-label` implement the same stock rule; the projects module already requires the
   sidebar, so it could call `t3-shell-sidebar-group-label` (stock applies the rule to one-checkout groups
   too, which the projects version skips).

4. `docs/T3-SHELL-PARITY.md`, Sidebar (M6) table — replace the six rows with:

```markdown
| Sections, attention, open/peek, marks, pin, settle, snooze, unread, rename, archive, delete, undo | shell-sidebar | 01–04 | done | Checked: Approval/Done labels, compact settled/snoozed rows, `1h` to wake, "No threads yet". By design: Needs input/Completed split (stock: one active list), status glyph and detail line, empty sections hidden (stock: "Settled 0") |
| Working shelf, presets, bulk wake/snooze/unpin/retitle, Woke | shell-sidebar-shelf | 01–04 | done | Checked: Working shelf and label, Snoozed order and `1h`, Woke, retitled titles. Shelf-off case open (session param) |
| Early wake, child attention, child wake, Dismiss Woke | shell-sidebar-attention | 01–03 | done | Checked: Failed while unseen then none, Input on the parent only, Snoozed Unrelated. By design: side chats listed under parents |
| Auto-settle | shell-sidebar-rows | — | done-unpaired | thread menu state; no visible web change |
| Project filter from a row, find from a row | shell-sidebar-rows | 01, 02 | done | group names (octocat/Spoon-Knife) agree; filter shot Emacs-only (stock uses a context menu); project settings from a row open |
| Fork rows from the list | shell-sidebar-rows | 05 | done | fork row listed in both; RET opens, `^` opens the source |
| Peek reply/allow/answer, jump-by-key, dispatch, filter DSL, mode-line count, worktree removal | shell-sidebar-rows, ERT | 03–05 | done-unpaired | Emacs-only surfaces; pairs show the same labels; peek leaves the thread unread on the server |
```

5. `docs/T3-SHELL-STATUS.md` — old-scenario table rows:

```markdown
| read-marker | done: `shell-sidebar` reads by showing; `shell-sidebar-rows` peeks without a visit (server still unread after a refresh) | M6 |
| navigator-rename, navigator-unread, bulk-actions, thread-undo, snooze-presets | done: `shell-sidebar` and `shell-sidebar-shelf` (bulk retitle, bulk custom snooze, full preset list); worktree removal in `shell-sidebar-rows` | M6 |
| navigator-run-status, working-shelf, early-snooze-wake, child-snooze-wake, project-activity-precedence | done except the Working-shelf-off case (needs a `workingShelf` session param): `shell-sidebar-shelf`, `shell-sidebar-attention`; project-activity precedence is the projects index's | M6 |
| thread-project-filter | done for the sidebar (`shell-sidebar-rows`: filter by a row's group, wake order across checkouts); project settings from a thread row open | M6 |
| thread-auto-settle | done: `shell-sidebar-rows` | M6 |
| find-from-navigator | done: `shell-sidebar-rows` (`/` on a row) and `shell-recall` | M6 |
| fork-rows | done: `shell-lifecycle` plus `shell-sidebar-rows` (RET on a fork row, `^` to the source) | M6 |
```

   Also tick the "Sidebar phase 2" todo, and add a side-chat note: side chats are listed under their parent
   in the sidebar (stock hides them); a side chat's request shows on the parent as Input/Approval.

## Unrelated issue seen

A deleted thread's open shell keeps "needs you" in its header (seen in `shell-sidebar` before the shell
closes); the shell owns that header.

## Commands and results

Byte-compile (clean, no warnings):
`emacs -Q --batch -L . --eval '(setq byte-compile-warnings (quote (not docstrings)))' -f batch-byte-compile t3-shell-sidebar.el; rm -f *.elc`
and the same with `-L tests -L tests/stock` for the four scenario files, `shell-sidebar-lib.el` and the unit file — PASS.

Unit tests: `emacs -Q --batch -L . -l tests/t3-shell-sidebar-unit.el -f ert-run-tests-batch-and-exit` —
PASS, 24/24. Also ran (not mine, unchanged): projects-unit 12/12, lifecycle-unit 12/12, consult-unit 14/14,
viewport-unit 8/8 — PASS.

Stock runs, `T3_BIN=$SCRATCH/t3srv/node_modules/.bin/t3 tests/stock/run.sh NAME PORT` (screens runs add
`T3_SCREENS_DIR=…`):

Final runs, on the code as handed back:

| Scenario | Port | Mode | Result |
| --- | --- | --- | --- |
| shell-sidebar-rows | 38160 | batch | PASS |
| shell-sidebar | 38161 | batch | PASS |
| shell-sidebar-shelf | 38162 | batch | PASS |
| shell-sidebar-attention | 38163 | batch | PASS |
| shell-sidebar-attention | 38164 | screens | PASS (shots in docs) |
| shell-sidebar-rows | 38165 | screens | PASS (shots in docs) |
| shell-sidebar | 38150 | screens | PASS (shots in docs; before the count/project-view/peek-open changes, which do not touch its states) |
| shell-sidebar-shelf | 38151 | screens | PASS (shots in docs; same) |

Earlier runs (pre-fix code), kept for the record:

| Scenario | Port | Mode | Result |
| --- | --- | --- | --- |
| shell-sidebar | 38100–38103 | batch, screens | PASS |
| shell-sidebar-shelf | 38110–38112 | batch, screens | PASS |
| shell-sidebar-attention | 38120 | batch | FAIL (Woke missed: millisecond parse; fixed) |
| shell-sidebar-attention | 38121, 38122 | batch, screens | PASS |
| shell-sidebar-rows | 38130 | batch | FAIL (header read via format-mode-line in batch; test fixed) |
| shell-sidebar-rows | 38131, 38132 | batch | FAIL (peek showed no last message; fixed) |
| shell-sidebar-rows | 38133 | batch | FAIL (peek quit closed the sidebar window; fixed) |
| shell-sidebar-rows | 38134 | batch | FAIL (`echo` is auto-allowed, no approval; fixture changed) |
| shell-sidebar-rows | 38135 | batch | FAIL (question options are lists; fixed) |
| shell-sidebar-rows | 38136 | batch | PASS (allow check later found vacuous) |
| shell-sidebar-rows | 38137, 38138 | screens, batch | FAIL (reply marker matched the command text case-insensitively; diagnosed) |
| shell-sidebar-rows | 38139, 38140 | batch, screens | PASS |
| shell-sidebar-rows | 38141 | screens | FAIL (my `p:hello` expectation was wrong: a lone checkout keeps its title) |
| shell-sidebar-rows | 38142 | screens | PASS |
| shell-sidebar-attention | 38152 | screens | PASS |

Shots looked at: every pair of the final attention and rows runs; `shell-sidebar/01`, `02` and
`shell-sidebar-shelf/01`, `03` from the final copies; `shell-sidebar/03`, `04` and `shell-sidebar-shelf/02`,
`04` from the earlier runs of the same scenario (same states and labels).

Not verified: a run in a live (non-batch) Emacs; the mode-line text as actually drawn (batch has no
redisplay, so the test reads the entry's text); mouse-3 menu and the jump overlays as drawn.
