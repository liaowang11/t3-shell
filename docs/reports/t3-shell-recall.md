# t3-shell-recall, t3-shell-queue, t3-shell-program-status: M7

This report covers M7 ("Resume, recall/search, queue picker, program status"). It adds three modules, one per DESIGN row. Resume is not built; see "DESIGN mismatches and what is left". All three modules read only the session layer, plus the names listed in shared change 4. None of them requires Vertico, Consult, Marginalia or Embark. Like the switcher, the modules bind no keys; the bindings I propose are below.

## What it adds

### `t3-shell-recall.el`

- **`t3-shell-recall`** asks for a query. It then sends the helper's `search` request to every connected server at once, as parallel `t3-shell-request` calls with one shared wait, not one blocking call per server.
  - **Order.** Servers are sorted by label. Within a server come the title hits (`titleIds`) first, then the message hits in T3's rank, then any other listed thread.
  - **Candidates.** A message hit shows its snippet. A title hit shows the bold title. Each candidate ends in an invisible private-use key, so equal snippets stay separate.
  - **Annotation.** It reads `you`/`agent`/`title · thread · project · server · age`. The server appears only when more than one is connected.
  - **Metadata.** Category `t3-shell-recall`, with identity sort functions.
  - **Project scope.** With `C-u` in a shell, the search covers only that shell's project (`projectId`).
- **Opening a hit.** `t3-shell-recall-open` opens the thread with `t3-shell-open-thread`, which reuses a live shell. When the session is open (now, or on its `session-restored` event), it looks for the item whose `messageId` is the hit's.
  - If the item is not loaded, it sends `history` with `throughEntryId`; the helper pages back until the message is in the projection.
  - It then moves point to the whole query inside that block (or, when the block lacks the phrase, its first word), highlights it with face `t3-shell-recall-match`, and recenters every window showing the shell.
  - `t3-shell-recall-goto MESSAGE-ID QUERY` is the in-buffer part.
- **`t3-shell-recall-input`** is composer prompt history (`M-r`-style). Candidates come in this order:
  1. this shell's input ring
  2. this shell's loaded `user_message` items, newest first
  3. other open shells' loaded user messages, annotated with their thread title

  Repeated prompts appear once. The choice replaces the prompt. This works in a reopened shell, whose input ring is empty.

### `t3-shell-queue.el`

- **`t3-shell-queue`** offers the queued prompts of the current shell. Outside a shell, it offers those of the one shell that has a queue, or asks which shell when several do.
  - **Order.** Prompts come in T3's queue order: `queuePosition`, then `ordinal`, the same sort the helper uses.
  - **Marks.** Each prompt is annotated `held · fresh session · steers when ready · N files`.
  - **Extra entries.** `[Resume queue]` appears only while T3 holds the queue. `[Remove all]` appears whenever the queue is not empty.
  - **Actions.** After a prompt is chosen, the action is one of edit, steer, start, view or remove.
- **How actions run.** Each action re-reads the queue and refuses a run that has already left it, without sending a request. It then calls the existing shell functions inside the shell buffer:
  - edit: `t3-shell-queue-edit`, the same path as the fragment's Edit button
  - steer, start, remove and resume: `t3-shell-queue-action` with `promote`, `start`, `cancel` and `resume`
  - view: shows the full text and attachment names in `*T3 Queued Prompt*`
  - `[Remove all]`: cancels each run
- **Embark.** Category `t3-shell-queued-prompt`. `t3-shell-queue-embark-map` binds `e` edit, `s` steer, `x` start, `v` view and `d` remove. It is registered in `with-eval-after-load 'embark`. A candidate that has lost its properties still resolves by its `N.` position.

### `t3-shell-program-status.el`

`t3-shell-program-status-mode` is a global minor mode that writes OSC 7501 reports to Rex terminals. It is a port of agent-shell-vertico-program-status.

- **Carried over unchanged:**
  - the report format and limits (`t3-shell-program-status-format`, with `--text` and `--segment`)
  - Rex terminal detection (`xterm-rex*` tty type, or `REX_BLOCK` in a frame's environment)
  - the 0.5 s merge of working detail
  - unique 32-character slugs
  - replay to a new terminal (`tty-setup-hook`)
  - retraction on terminal delete and Emacs exit
- **Subscription.** One global `t3-shell-subscribe-to` call with no event or session filter. The handler takes the session from the event.
- **Record id.** A slug of the thread id.
- **States.** These come from the session status:

  | Session status | Report |
  | --- | --- |
  | working, background | `working` |
  | blocked | `blocked`, with kind `permission`/`question` |
  | failed, limited | `error`, with the row's `lastError` as the message |
  | done after working or blocked | `done`, with the last agent message |
  | stopped | `idle` |

- **Working detail.** While working, the message is the running tool's title, or its input when it has no title (for Bash, the command). The helper emits `projection` right after each `tool-call-update`; while a merge timer is pending, those events do not send, so the 0.5 s merge holds.
- **Resends.** A finished state's report is sent again when its text changes. The last agent message can arrive after the row says done.
- **Acknowledging.** Selecting a shell's window turns its `done`/`error` into `idle`; the hooks are `window-selection-change-functions` and `window-buffer-change-functions`. New work acknowledges every other shell's `error`.
- **Clearing.** The `clean-up` event (shell killed) sends `clear`. Events for a session whose buffer is gone are ignored, so a late event cannot bring a cleared record back.
- **Launch.** Every event reconciles the record with `t3-shell-session-status`. `t3-shell--launch` sets `working` without a `state-changed` event, so a fresh thread's first turn would otherwise go unreported. Shared change 1 below would fix this at the source.

## Old scenarios this touches

| Old scenario | Coverage now |
| --- | --- |
| find-from-navigator | **Partial.** `shell-recall` pushes the hit out of the first window with 11 more turns (the old scenario's count), reopens the thread and asserts the hit is absent, then recalls it: recall reuses that live shell, sends `history` with `throughEntryId` (checked) and lands on the highlighted word. Not covered: the old scenario starts from a navigator row's "Find in thread" (an in-thread `find`, phrase highlight); here the search is across threads, and `t3-shell-sidebar-search` still opens without jumping. |
| projects-history-main, e2e-workflows | Still a gap. Recall covers neither scenario as a whole. |
| (no old scenario) queue picker, program status | New: `shell-recall`, plus unit tests. |

## Tests run

- **Byte-compile.** For each of `t3-shell-program-status.el`, `t3-shell-queue.el` and `t3-shell-recall.el` I ran `emacs -Q --batch -L . --eval '(setq byte-compile-warnings (quote (not docstrings)))' -f batch-byte-compile FILE`. None gave warnings. The `.elc` files were deleted.
- **Unit tests.** `emacs -Q --batch -L . -l tests/t3-shell-recall-unit.el -f ert-run-tests-batch-and-exit` printed `Ran 13 tests, 13 results as expected, 0 unexpected`. Only `t3-shell-request` (the transport), `completing-read` and, for program status, the terminal write (`t3-shell-program-status--send`) are stubbed; `t3-shell-recall-open` runs for real and the tests assert its `open`/`history` requests. The tests cover:
  - the merge across two servers: order, annotations, one unscoped search per server, then `open` and `history` on the hit's own server
  - whole-phrase highlight with a first-word fallback
  - the project scope
  - opening at a message that needs paging: an `open` answered later, the `history` request with `throughEntryId`, point and overlay on the query
  - the order of prompt candidates and their annotations
  - the queue: order, marks, resolving a candidate that lost its properties, remove/remove-all/resume/edit requests, refusing a stale run
  - the report format, the state map, and a whole turn: launch without `state-changed`, tool detail, blocked question, done with message, acknowledge only when the shell is shown, clear on kill
  - acknowledging errors
  - the 0.5 s merge across interleaved `tool-call-update`/`projection` events (one report, with the later detail)
  - resending `done` when the last message arrives later, and staying `idle` after the acknowledgement
  - unique slugs
- **Fail check.** I replaced each of these functions with `(lambda (&rest _) nil)` in turn. Every replacement made 1 to 4 tests fail. I also loaded copies of the module without the merge guard and without the resend branch; each made exactly its new test fail.
  - recall: `--search`, `--hits-of`, `--annotate`, `-goto`, `--page-to`, `--prompts`
  - queue: `--runs`, `--annotate`, `--live-run`
  - program status: `--sync`, `--tool-detail`, `--seen`, `--forget`, `-format`, `--clear-errors`, `-state`
- **Stock scenario.** I ran `T3_BIN=…/scratchpad/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-recall PORT`, the final scenario on ports 39761 and 39762 (the version before the reopened-window assertion also passed on 39758–39760). All printed `PASS shell-recall`:
  ```
  Program status in the pty: (("working" "Working") ("working" "Preparing workspace") ("done" "The alpha answer names the zebracorn ledger. RECALL-DONE"))
  Queue picker offered ("1. QUEUE one" "2. QUEUE two" "[Remove all]") while working, then ("edit" "steer" "start" "view" "remove"); removing 2. left QUEUE one queued.
  Showing beta reported idle; killing alpha's shell reported clear.
  Reopened alpha shows its newest window without the hit.
  Recall offered ("…alpha answer names the zebracorn ledger. RECALL-DONE"), paged history through the hit outside the first window, and opened Alpha recall at the highlighted hit.
  Prompt recall offered 14 prompts, alpha's newest first and beta's last ("RECALL alpha please" "QUEUE one" "Run the slow step"), and put the choice in the prompt.
  PASS shell-recall
  ```
  Earlier runs failed for reasons I then fixed:
  - **No `done` message.** The done report had no message while the code read only the row's `latestVisibleMessage` (I did not inspect the row itself). Program status now prefers the open transcript's last agent message, and resends when the text changes.
  - **Test bugs.** One run expected the tool title instead of the Bash input. Another read the wrong stubbed prompt.
- **How the pty capture works.** The OSC output is captured in a pty without `tty-screens.py`. The batch scenario starts `sh -c 'stty raw -echo; exec sleep 600'` on a pty. It opens a terminal frame on that tty with `make-terminal-frame`, passing `(environment "REX_BLOCK=1")`. Everything Emacs writes to that terminal arrives on the pty master as process output. The scenario decodes the OSC 7501 reports from those bytes, including the base64 `title`/`msg`. The frame is never selected, and the frame and process are deleted at the end.
- **Ports.** The T3 server used ports 39750–39762, one per run; the first was a probe of the real `search` response. The fake provider picks its own port in 39900–39999 (shared `fake-provider.sh`), as in the switch report. No second T3 server was started.

## Not verified

- **Search across two live servers.** Only the unit test, with stubbed transport, covers this. The stock run has one server.
- **Live keys.** Completion in a real minibuffer was not run: Embark actions for queued prompts, Marginalia, narrowing. The window hooks firing on their own were not run either; the scenario runs `window-buffer-change-functions` by hand.
- **The view action.** Only by reading: it shows the text and each stored attachment's `name` (the field `t3-shell-compose` shows).
- **The steer and start queue actions against stock.** They call the existing `t3-shell-queue-action`, which `shell-compose`/the queue fragment already exercise. `[Remove all]` and `[Resume queue]` ran only in the unit test. A held queue needs a stopped turn with queued prompts, which I did not script.
- **A real Rex terminal.** I did not check `xterm-rex` detection, `tty-setup-hook` replay or retraction on `delete-terminal`. The pty frame stands in for Rex through `REX_BLOCK`.
- **Blocked, error and limited reports against stock.** Only the unit test covers them.

## Shared-file changes requested

1. **Emit `state-changed` on launch.** In `t3-shell.el`, `t3-shell--launch` sets the status with `setf`, so subscribers never see the first turn start. This affects program status and any other `state-changed` consumer.
   ```diff
   -         (setf (t3-shell-session-thread-id session) (alist-get 'threadId result)
   -               (t3-shell-session-status session) 'working)
   +         (setf (t3-shell-session-thread-id session) (alist-get 'threadId result))
   +         (t3-shell--set-status session 'working nil)
   ```
   With this change, program status's reconcile-on-every-event remains only as a safety net.
2. **A helper method to reorder queued prompts.** Stock has `queued-run.reorder {runId, beforeRunId: RunId | null}` (see `dist/helper.mjs`), but `helper.ts` does not expose it. Proposed diff for `helper.ts`, followed by a `dist` rebuild (not compiled or run; neither is diff 1):
   ```diff
        case "queued-prompts":
        case "start-queued-prompt":
        case "resume-queue":
        case "promote-queued-prompt":
   -    case "cancel-queued-prompt": {
   +    case "cancel-queued-prompt":
   +    case "reorder-queued-prompt": {
   ...
          const queued = getUserQueuedThreadRuns(projection);
   +      if (method === "reorder-queued-prompt") {
   +        const runId = RunId.make(stringParam(params, "runId"));
   +        const before = params.beforeRunId == null ? null : RunId.make(stringParam(params, "beforeRunId"));
   +        if (!queued.some((run) => run.id === runId) || (before !== null && !queued.some((run) => run.id === before))) {
   +          throw new HelperError("That T3 prompt is no longer queued.");
   +        }
   +        return dispatch(session, { type: "queued-run.reorder", commandId: CommandId.make(randomUUID()),
   +          threadId: id, runId, beforeRunId: before });
   +      }
          if (method !== "queued-prompts") {
   ```
   `t3-shell-queue` would then add `move up`/`move down` actions. Moving up one place sends `beforeRunId` = the run directly above; moving down sends the run two places below, or null to move to the end; both computed from `t3-shell-queue--runs`. I left reorder out until the method exists.
3. **Keys in `t3-shell-mode-map`** (`t3-shell.el`):
   ```diff
   -    (define-key map (kbd "C-c C-q") #'t3-shell-queue-menu)
   +    (define-key map (kbd "C-c C-q") #'t3-shell-queue)
   +    (define-key map (kbd "M-r") #'t3-shell-recall-input)
   ```
   This needs `(autoload 't3-shell-queue "t3-shell-queue")` and `(autoload 't3-shell-recall-input "t3-shell-recall")`, or requires. `t3-shell-queue` does everything `t3-shell-queue-menu` does (edit/promote/cancel/start), plus view, resume, remove-all, annotations and Embark. After the switch, `t3-shell-queue-menu` can go.
4. **Names outside the frozen table.** I use these public names that the table does not list:
   - `t3-shell-session-projection` and `t3-shell-session-opened` (struct accessors)
   - `t3-shell-session-call`, `t3-shell-session-row` and `t3-shell-session-buffer`
   - `t3-shell-rerender`
   - `t3-shell-queue-action` and `t3-shell-queue-edit`
   - the `t3-shell-row` text property the renderer puts on each transcript block (recall finds a message's block by it)
   - the `t3-shell-dim` face

   **Private names used:**
   - In the modules: `t3-shell--set-input` (to put a recalled prompt in the composer) and `t3-shell--input-ring` (to read the shell's sent prompts). A public `t3-shell-set-input` and `t3-shell-input-history` would replace them.
   - In tests only: `t3-shell--emit`, `t3-shell--set-status`, `t3-shell--apply-rows`, `t3-shell--session-buffer`, `t3-shell--input`.

## DESIGN mismatches and what is left

- **Resume (`t3-shell-resume`): left, not built.** `t3-shell` with `t3-shell-session-strategy` `prompt` (`t3-shell--pick`), `C-u C-u t3-shell` and `t3-shell-switch-project` already reopen a project's threads. DESIGN asks for three more things:
  - **Live/Resumable annotations.** These need the picker in `t3-shell.el`.
  - **Provider/model and first message.** T3 rows carry no model and no first message; only an open shell's projection has them.
  - **Archived threads.** "Show archived" is an open STATUS item. This also belongs in `t3-shell--pick`.

  The smallest next step is a `t3-shell-picker-annotation-function` hook in `t3-shell--pick`, or a `t3-shell-resume` command listing `threads` with `olderPages` plus the archive. I did not add either, because both duplicate the picker unless `t3-shell.el` changes.
- **Recall.** These DESIGN items are not done:
  - the reader view with clean mode (hide tools/thoughts)
  - the `n/p N/P ] [` keys
  - browsing all threads without a query
  - optional Markdown export (the helper's `thread-transcript` could back it)

  Recall moves to the first occurrence of the query (or its first word) in the hit's block. It does not step through further occurrences. DESIGN names T3's `searchThreads` directly; the code goes through the helper's `search`, which wraps it and adds title ranking and archived/older-settled rows. That matches the settled decision.
- **Prompt recall.** This is not in DESIGN's M7 row; the brief asked for it. It uses only loaded history, with no server search, because T3's search snippets are cut to 240 characters.
- **Queue.** DESIGN's "[Edit (e)] [Steer (s)] [Resume (r)] [Remove (d)]" are all available; the code's fragment already has these buttons. Reorder is missing (shared change 2).
- **Program status.** There are no subagent records. T3 reports subagents as `subagent` items inside a thread, not as child sessions with their own state. Records could be built from `tool-call-update` items of type `subagent`, but I had no way to script one with the fake provider, so I left them out. Threads with no open shell are not reported; the reference also reports open shells only.
- **Verification note.** DESIGN says "OSC output captured in a pty". The capture is done from batch Emacs through a terminal frame on a pty, not through `tty-screens.py`, which renders the screen and keeps no raw bytes (and is an existing file I may not change).

## Files

All new; nothing existing was edited:

- `t3-shell-recall.el`
- `t3-shell-queue.el`
- `t3-shell-program-status.el`
- `tests/t3-shell-recall-unit.el`
- `tests/stock/shell-recall.el`
- `tests/stock/shell-recall.setup.sh`
- `docs/reports/t3-shell-recall.md`

The working tree also has `t3-shell-links*` files, `tests/stock/shell-links*` and `docs/reports/t3-shell-links.md`. Those come from the concurrent links agent, not from this task.
