# T3 Shell recall, resume, queue, status and switcher: closing the M7 rows

This report follows `t3-shell-recall.md` and `t3-shell-switch.md`. It adds the recall reader view, resume annotations for the `t3-shell` picker, stock coverage for the queue picker and program status, two-server recall, and switcher previews. It also adds paired shots for each of these.

## Ledger rows

| Row (docs/T3-SHELL-PARITY.md) | Status now | Scenario / test | Shots |
| --- | --- | --- | --- |
| Recall across servers, prompt recall | done | `shell-recall`, `shell-recall-servers`; ERT `t3-shell-recall-reader-*`, `t3-shell-recall-read-opens-the-hit-in-the-reader` | `shell-recall-servers/01-search`, `02-reader` (paired), `03-second-server-shell` (Emacs only) |
| Queue picker | done | `shell-recall`, `shell-queue-held` | `shell-queue-held/01-held-queue`, `02-queue-removed` (paired) |
| Queue reorder | out (unchanged) | — | — |
| Program status (OSC 7501) | done | `shell-recall`, `shell-recall-status` | `shell-recall-status/01-blocked`, `02-error` (paired: same moment, the web client's view of it) |
| Resume annotations in the `t3-shell` picker | done once the `t3-shell.el` patch below lands | `shell-switch-resume` (runs the patched picker); ERT `tests/t3-shell-resume-unit.el` | `shell-switch-resume/01-resume-picker` (paired) |
| Switcher, narrowing, jump history, Embark (M5) | done; now paired | `shell-switch`, `shell-switch-resume`; ERT previews | `shell-switch-resume/02-switcher` (paired with the sidebar) |
| Consult previews (switcher part) | done | ERT `t3-shell-switch-previews-live-shells-only`, plus a one-off check against real Consult | — |

Suggested ledger edits (docs/ is not mine):

```
| Recall across servers, prompt recall, reader view | shell-recall, shell-recall-servers | shell-recall-servers | done | reader: whole server transcript, clean view, n/p N/P ] [, Markdown export on demand |
| Queue picker | shell-recall, shell-queue-held | shell-queue-held | done | held queue, [Resume queue], [Remove all] on stock |
| Program status (OSC 7501) | shell-recall, shell-recall-status | shell-recall-status | done | blocked (permission) and error on stock; Rex terminal itself not run |
| Resume annotations in the `t3-shell` picker | shell-switch-resume | shell-switch-resume | done | needs the t3-shell.el patch in docs/reports/t3-shell-recall-m7.md |
| Switcher, narrowing, jump history, Embark | shell-switch, shell-switch-resume | shell-switch-resume | done | previews under Consult (live shells only) |
```

## What changed

### `t3-shell-recall.el`: the reader view

- `t3-shell-recall-read QUERY` searches like `t3-shell-recall`, which keeps opening hits in a shell. It opens the chosen hit in the reader instead. The shared search and read now live in `t3-shell-recall--choose`.
- `t3-shell-recall-read-thread ENV THREAD-ID [MESSAGE-ID QUERY]` opens a read-only buffer, `*T3 Reader: TITLE*` in `t3-shell-recall-reader-mode`. It shows T3's whole transcript of the thread, taken from the helper's `thread-transcript` with older pages included.
  - It opens no shell and adds no subscription. With a hit, point goes to the message and the query is highlighted, as in the shell.
  - `t3-shell-recall-reader` opens the reader from a shell, at the message at point.
- **Clean view.** The reader starts clean (`t3-shell-recall-reader-clean`): it shows only prompts (`You`) and answers (`Agent`, rendered with `t3-shell-markdown-render`).
  - Tools, thoughts and other activity stay in the buffer as dim one-line entries under the invisibility spec `t3-shell-recall-activity`.
  - `c` toggles the full view without a re-render, so no state is lost.
- **Keys.**
  - `n`/`p`: next/previous prompt
  - `N`/`P`: next/previous answer
  - `]`/`[`: next/previous message
  - `c`: clean/full view
  - `m`: Markdown export
  - `RET`/`o`: open in a shell at this message (`t3-shell-recall-open`)
  - `g`: re-read
  - `?`: help
  - `q`: quit
- **Markdown export** (`m`, `t3-shell-recall-reader-export`) runs only on demand. It writes `# TITLE`, then `## You` and `## Agent` sections into a new buffer (in `markdown-mode` when present), using the raw Markdown of each answer. The full view also adds each activity as a `> ` line.

### `t3-shell-resume.el` (new): the picker reader

- `t3-shell-resume-read ENV PROJECT-ID HEAD` reads the `t3-shell` picker. It offers the HEAD actions first, then the project's threads newest first, then `Show archived threads…`. It returns the chosen action's value or the thread's T3 row.
- **Annotation:** `Live|Resumable · provider · model · first message · archived · age`.
  - **Live** means a shell already holds the thread.
  - **Provider and model** come from the row. Stock rows carry `providerInstanceId` and `modelSelection`; the earlier reports said they did not, and that was wrong (checked with a stock probe).
  - **First message** comes from the open shell when its history starts at the beginning. Otherwise it comes from `thread-transcript`, fetched for at most `t3-shell-resume-first-message-fetches` (20) threads per read. The read waits at most `t3-shell-resume-fetch-wait` (1.5 s); answers that arrive later are cached per thread for the next read.
- **Show archived** reads `threads` with `olderPages 0` and no `archived` parameter, for the project only. The archived rows join the list. They never enter the shared row cache.
- **Keys and narrowing.** Candidates carry invisible keys, so equal titles stay apart; the old picker's `assoc` on display strings let them collide. Under Consult, `l`/`r`/`a` narrow to live, resumable and archived threads.

### `t3-shell-switch.el`

- **Previews.** Under Consult the reader passes `:state` (`t3-shell-switch--preview-state`), which wraps `consult--buffer-preview`.
  - A preview shows a candidate's live shell, or that shell's existing viewport through `t3-shell-consult--shown-buffer`.
  - A thread with no buffer previews nothing: it opens no thread, creates no buffer and no viewport, and leaves the jump history alone.
  - `exit` and `return` are passed to Consult so it can restore windows and buffer lists. The state never displays the choice, so the command displays once.
  - `t3-shell-switch-other-window` binds `consult--buffer-display`, so the preview also shows in the other window.
- **Model.** The model now falls back to the row's `modelSelection`, so threads with no buffer show their model too.
- **`▫ not listed`.** An open shell whose thread T3 lists no row for, such as an archived thread, now shows `▫ not listed` instead of `○ new`. The paired switcher shot exposed this.

### Unchanged

`t3-shell-queue.el` and `t3-shell-program-status.el` are unchanged. The new stock scenarios passed against them as they are.

## Paired shots: what agrees, what differs

All of these are in `docs/screenshots/parity/SCENARIO/`. I looked at both images of every pair.

- **`shell-queue-held/01-held-queue`.**
  - *Agrees:* both show the stopped run ("Stopped by user" / "Run interrupted · Stopped by user") and three queued prompts in the same order. The Emacs picker marks each one `held` and adds `[Resume queue]` and `[Remove all]`.
  - *Differs:* the web client shows per-prompt "Send now", edit and remove, and has no resume-queue control. "Send now" is the picker's `start` action. Resume is still a stock command (`resume-queue`), and the shell's queue fragment has `Resume queue (r)` too. I keep it.
- **`shell-queue-held/02-queue-removed`.**
  - *Agrees:* QUEUE one ran ("Worked for 11s", ONE-DONE, 1 changed file `one-finished`), and QUEUE two and three are gone in both clients.
- **`shell-recall-status/01-blocked`.**
  - *Agrees:* both show the same moment: a pending permission on `printf a > asked-file`, the Emacs header reads `needs you`, and the web row is badged `Approval`. The OSC report itself (`blocked`, kind `permission`) has no web counterpart.
- **`shell-recall-status/02-error`.**
  - *Agrees:* both show the same `API Error: 400 Scripted fixture failure.` text, which is also the report's `msg`, and the Emacs header reads `failed`.
- **`shell-recall-servers/01-search`.**
  - *Agrees:* the web sidebar search for "zebracorn" shows `Main recall` with "Agent: …answer names the zebr…". Emacs shows the same snippet with `agent · Main recall · recall-main · stock · now`.
  - *Differs:* Emacs also lists the second server's hit; the web client is paired with one server only. Emacs leads with the snippet, the web client with the title. That ordering is Emacs-native: the candidate is the hit itself.
- **`shell-recall-servers/02-reader`.**
  - *Agrees:* the web pair opens the same hit from the sidebar's search results. Both show the thread's first turn with "zebracorn" highlighted in "The main answer names the zebracorn ledger", above the filler turns.
  - *Differs:* the web client also opens an in-thread find bar (`zebracorn 1/1` with up/down). The reader and the shell move to the first occurrence only and have no step to the next match. This is a real but small gap; see "Still open".
- **`shell-recall-servers/03-second-server-shell`** is an Emacs-only shot: the web client cannot see the second server. The header reads `recall-second @ second`, and point is on the highlighted hit.
- **`shell-switch-resume/01-resume-picker`.**
  - *Agrees:* the picker lists Beta then Alpha, the same order as the stock sidebar. Alpha shows `Live` and Beta `Resumable`, each with `claudeAgent · claude-opus-5-5 · <first prompt> · now`; the last entry is `Show archived threads…`.
  - *Differs:* the sidebar shows no archived threads (stock keeps them in settings). The picker reads them on request, which DESIGN asks for. The web shot needed `:settle 3000`; the first run caught a sidebar animation.
- **`shell-switch-resume/02-switcher`.**
  - *Agrees:* the switcher shows Alpha and Beta `✓ ready · claude-opus-5-5 · resume-app · now`, the same threads the sidebar lists.
  - *Differs:* Gamma (archived, but open in a shell) comes first as `▫ not listed`. The switcher lists open shells first, most recently used. The sidebar never shows archived threads.

## Still open, and why

- **Next and previous match.** The web client steps through further occurrences after a search hit (find bar); the reader and the shell land on the first one only.
- **Browsing threads without a query** (DESIGN's "browse all threads"). Not built: the switcher and the resume picker already list every thread.
- **Program status:**
  - question-kind blocked reports: the fake provider cannot script `AskUserQuestion`
  - subagent records: T3 has no child sessions
  - a real Rex terminal: the pty stands in for it
- **Resume picker:**
  - The first message shows only after the transcript fetch answers within 1.5 s; a slow server shows it on the next read.
  - There is no Consult preview of a resumable thread, because a preview would have to open it.
- **Switcher previews with live keys.** Only the ERT test and a one-off batch check ran them. In that check, the state in this branch drove the real `consult--buffer-preview` from Consult's straight build: Alpha previewed `T3 @ alpha: Alpha`, Beta (no buffer) previewed the origin buffer, `exit` restored it, and no session or request was made. I did not drive a live minibuffer.

## Patches needed in shared files

### 1. `t3-shell.el`: call the resume reader

This was checked with `git apply --check` against the working tree on 2026-11-24, and it compiles. `shell-switch-resume` defines exactly this `t3-shell--pick`, so the patched picker is what ran on stock.

It drops the `Show archived…` head entry that the lifecycle agent added. `t3-shell-resume-read` offers archived threads inline, annotated, and `t3-shell-show-archived` stays available as its own command.

```diff
--- a/t3-shell.el
+++ b/t3-shell.el
@@ -30,6 +30,7 @@
 
 (autoload 't3-shell-queue "t3-shell-queue" nil t)
 (autoload 't3-shell-recall-input "t3-shell-recall" nil t)
+(autoload 't3-shell-resume-read "t3-shell-resume")
 (autoload 't3-shell-links-menu "t3-shell-links" nil t)
 (autoload 't3-shell-links-copy-message "t3-shell-links" nil t)
 (autoload 't3-shell-links-copy-thread-link "t3-shell-links" nil t)
@@ -948,32 +949,20 @@
     ""))
 
 (defun t3-shell--pick (env project-id)
-  (let* ((rows (t3-shell--recent-rows env project-id))
-         (choices
-          (append
-           (list (cons (propertize "New thread" 'face 'bold) :new)
-                 (cons (propertize "New thread in a new worktree…" 'face 'bold) :new-worktree)
-                 (cons (propertize "New thread in another project…" 'face 'bold) :new-other)
-                 (cons (propertize "New scratch thread (no project)" 'face 'bold) :new-scratch)
-                 (cons (propertize "Switch to a shell buffer…" 'face 'bold) :switch)
-                 (cons (propertize "Show archived…" 'face 'bold) :archived))
-           (mapcar (lambda (row)
-                     (let ((status (car (t3-shell-row-status row))))
-                       (cons (format "%-50s %-12s %-10s %s"
-                                     (truncate-string-to-width (or (alist-get 'title row) "Untitled") 50 nil nil "…")
-                                     (substring-no-properties (t3-shell--status-icon status))
-                                     (or (alist-get 'shelf row) "")
-                                     (t3-shell--age (alist-get 'updatedAt row)))
-                             row)))
-                   rows)))
-         (choice (cdr (assoc (completing-read "T3 Shell: " choices nil t) choices))))
+  "Pick a thread of ENV's PROJECT-ID, or an action, and act on it."
+  (let ((choice (t3-shell-resume-read
+                 env project-id
+                 (list (cons "New thread" :new)
+                       (cons "New thread in a new worktree…" :new-worktree)
+                       (cons "New thread in another project…" :new-other)
+                       (cons "New scratch thread (no project)" :new-scratch)
+                       (cons "Switch to a shell buffer…" :switch)))))
     (pcase choice
       (:new (t3-shell-new env project-id nil t))
       (:new-other (t3-shell-new env (alist-get 'id (t3-shell-read-project env)) nil t))
       (:new-worktree (t3-shell-new-worktree env project-id))
       (:new-scratch (t3-shell-new-scratch env))
       (:switch (t3-shell-other-buffer))
-      (:archived (t3-shell-show-archived env project-id))
       (row (t3-shell-open-thread env (alist-get 'id row) t)))))
 
 (defun t3-shell-read-project (env)
```

After this lands, `t3-shell--age` is unused and can go. Remove the copy of `t3-shell--pick` from `tests/stock/shell-switch-resume.el` at the same time.

Optional autoloads for the reader, next to the others:

```elisp
(autoload 't3-shell-recall-read "t3-shell-recall" nil t)
(autoload 't3-shell-recall-reader "t3-shell-recall" nil t)
```

### 2. `tests/stock/web-screens.mjs`: type into a field before a shot

Stock search is a sidebar input; its text is a placeholder, so `:clickText '("Search")` matches nothing. That failed on a probe: `waiting for getByText('Search', { exact: true })`.

`shell-recall-servers` sends `:fill ["Search threads" "zebracorn"]`. Without this patch, its screen-mode run fails on the `waitText`; batch runs are unaffected. I took its shots from a scratch copy of the repository with this patch applied.

```diff
@@ -5,7 +5,7 @@
-// {"name": ..., "path": "/ENV/THREAD", "clickText": [...], "waitText": ...} to REQUEST_FILE
+// {"name": ..., "path": "/ENV/THREAD", "fill": [LABEL, TEXT], "clickText": [...], "waitText": ...} to REQUEST_FILE
@@ -34,6 +34,11 @@
   }
   await page.waitForLoadState("networkidle").catch(() => {});
   await page.waitForTimeout(request.settle ?? 1500);
+  if (request.fill) {
+    // [LABEL, TEXT]: type TEXT into the field labelled LABEL, such as the sidebar's "Search threads".
+    await page.getByLabel(request.fill[0], { exact: true }).first().fill(request.fill[1]);
+    await page.waitForTimeout(800);
+  }
   for (const text of request.clickText ?? []) {
```

### 3. `docs/T3-SHELL-PARITY.md`

Apply the rows under "Ledger rows" above. In `docs/T3-SHELL-STATUS.md`, add `t3-shell-resume` (`t3-shell-resume-read`) and the reader commands to the module table.

## Tests and commands run (all from the repository root)

- **Byte-compile.** I ran `emacs -Q --batch -L . --eval '(setq byte-compile-warnings (quote (not docstrings)))' -f batch-byte-compile FILE; rm -f *.elc` on each of `t3-shell-recall.el`, `t3-shell-resume.el`, `t3-shell-switch.el`, `t3-shell-queue.el` and `t3-shell-program-status.el`. None gave warnings.
- **Unit tests.** Each `emacs -Q --batch -L . -l tests/X.el -f ert-run-tests-batch-and-exit`:

  | Test file | Result | New tests |
  | --- | --- | --- |
  | `t3-shell-recall-unit.el` | 17/17 pass | 4: reader rendering and clean toggle, n/p/N/P/]/[ moves, Markdown export clean and full, recall-read opens the reader at the hit without opening a shell |
  | `t3-shell-switch-unit.el` | 13/13 pass | 3: model from the row, preview state, `not listed` |
  | `t3-shell-resume-unit.el` (new) | 5/5 pass | all 5: Live/Resumable annotations and transcript caching, archive on request and kept out of the row cache, equal titles, first message from a fully loaded shell, narrowing |
- **Fail checks.**
  - **Before implementing.** The new reader and resume tests failed with void functions. The switch tests failed against the committed `t3-shell-switch.el` (`git show HEAD:t3-shell-switch.el` loaded first on `-L`): exactly the three new tests failed.
- **Stock scenarios.** Each as `T3_BIN=$SCRATCH/t3srv/node_modules/.bin/t3 tests/stock/run.sh NAME PORT`:
  - **`shell-queue-held` on 38603: PASS.** Held queue offered `("1. QUEUE one" "2. QUEUE two" "3. QUEUE three" "[Resume queue]" "[Remove all]")`, with 1. annotated `held`. `[Resume queue]` started QUEUE one, and the two behind it were no longer held. `[Remove all]` cancelled both before they started.
  - **`shell-recall-status` on 38604: PASS.** The permission request reported `("blocked" "permission")`, then working, then done `ASKED-DONE`. The provider failure reported `error` with T3's `lastError` (`API Error: 400 Scripted fixture failure.`). Showing the failed shell reported `idle`.
  - **`shell-recall-servers`.**
    - 38606: FAIL. The stub matched candidates by prefix, but T3's snippets start with `…`; the stub now also matches a substring.
    - 38607: FAIL, and 38608: FAIL. Both were the same unbalanced form in the scenario, a test bug, found with `T3_TEST_BACKTRACE=1` on 38608.
    - 38609: PASS. It confirmed that both servers were searched, and that servers come in label order (second, then stock) with each one named in its annotation. The reader holds the whole transcript (12 prompts) in the clean view, and p/n move by prompt. The export held the hit and the newest prompt. The second server's hit opened there, and the main server got no open or history request.
  - **`shell-switch-resume`.**
    - 38610: FAIL, and 38611: FAIL. An unbalanced form in the scenario.
    - 38612: PASS. 38613: PASS (after the `not listed` change and the exact order assertions).
  - **Regression runs.** `shell-switch` on 38614: PASS (it now shows the model for the bufferless Gamma). `shell-recall` on 38615: PASS.
  - **Probe runs.** `shell-recall-probe` on 38600–38602 was a throwaway scenario, since deleted. It dumped a real row (model selection present), checked `thread-transcript` and the held queue after a stop, and showed that `:clickText "Search"` fails.
- **Shots.**
  - **Command.** `T3_SCREENS_DIR=… run.sh` from the scratch copy with the web-screens patch. All passed: `shell-queue-held` on 38620, `shell-recall-status` on 38621, `shell-switch-resume` on 38623 and again on 38625 (with `:settle`), and `shell-recall-servers` on 38624 and 38626.
  - **Failure.** The first `shell-recall-servers` run on 38622 failed only at pairing the web client (Playwright timeout). Four screen runs were running at once; it passed when run alone.
- **Ports.** All T3 servers used ports in 38600–38626, and the second servers used +50. The fake providers pick their own ports in 39900–39999, through the shared `fake-provider.sh`.

## Files

- **Edited (mine):**
  - `t3-shell-recall.el`
  - `t3-shell-switch.el`
  - `tests/t3-shell-recall-unit.el`
  - `tests/t3-shell-switch-unit.el`
- **New:**
  - `t3-shell-resume.el`
  - `tests/t3-shell-resume-unit.el`
  - `tests/stock/shell-recall-lib.el`
  - `tests/stock/shell-queue-held.el` and `.setup.sh`
  - `tests/stock/shell-recall-status.el` and `.setup.sh`
  - `tests/stock/shell-recall-servers.el` and `.setup.sh`
  - `tests/stock/shell-switch-resume.el` and `.setup.sh`
  - `docs/screenshots/parity/shell-{queue-held,recall-status,recall-servers,switch-resume}/`
  - this report
- **Not touched:** `t3-shell-queue.el`, `t3-shell-program-status.el`, `tests/stock/shell-recall.el` and `tests/stock/shell-switch.el` were not edited.
