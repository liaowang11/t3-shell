# t3-shell-switch: thread switcher and jump history

This module ports agent-shell-vertico's session switcher and jump history to T3 Shell. It uses only the session layer. It neither requires nor loads agent-shell-vertico, Vertico, Consult or Embark.

## What it does

The module adds these commands. It binds no keys, matching the reference package, so users bind them in their own setup.

- **`t3-shell-switch`, `t3-shell-switch-other-window`, `t3-shell-switch-project`**: `completing-read` over T3 threads.
  - **Candidates.** Open T3 Shell buffers come first, most recently used first. The buffer the command ran from goes last; it is captured before the minibuffer opens. Unsent drafts count as open buffers. Threads T3 lists with no buffer follow, in T3's order. Archived threads are left out.
  - **Opening.** Choosing a thread with no buffer opens it with `t3-shell-open-thread`.
  - **Project scope.** `-project` keeps the current project's threads. That is the project of the shell you are in. Outside a shell it is the connected project whose `workspaceRoot` holds `default-directory`.
- **Candidate text and annotation.**
  - The candidate is the title, cut to 50 columns. An invisible private-use key follows it, as in the reference, so threads with the same title stay separate and the choice survives `completing-read` and Embark dropping text properties.
  - The key maps to `(URL . THREAD-ID)`, or to the buffer for a draft. Buffer names are never used, because shells rename their buffers when the title changes.
  - The annotation reads `glyph status · model · project · server · age`. The model appears only for an open shell, because rows carry no model. The server appears only when more than one server is connected. Glyphs and faces are the sidebar's. The module registers no Marginalia annotator.
- **Metadata.** Category `t3-shell-thread`, an `annotation-function`, and `display-sort-function`/`cycle-sort-function` set to `identity`. A `group-function` is added when `t3-shell-switch-group-by` is `status` or `project`. It defaults to nil, as in the reference, because grouping overrides the order.
- **Narrowing.** This works only when Consult is loaded, the same as the reference. The reader then goes through `consult--read` with `:narrow (:predicate … :keys …)`. The keys are:
  - `!` needs you
  - `w` working
  - `r` ready
  - `f` failed or limited
  - `n` new
  - `u` unread
  - `o` open shell
  - `b` no buffer
  - `p` this project

  Without Consult there are no narrowing keys; the table still passes its predicate on to `complete-with-action`. Consult is detected with `featurep`/`fboundp` and never required.
- **`t3-shell-jump-back`, `t3-shell-jump-forward`, `t3-shell-jump-history`.** These follow vim's jump list, ported almost line for line from the reference:
  - The history is one global list, most recently left first, with each shell held once. `t3-shell-jump-history-size` caps it at 30.
  - Back records the shell you leave and moves the position onto it, so forward can return. A shell you move to yourself ends a retrace.
  - From a buffer that is not a shell, back goes to the shell you left last.
  - `jump-history` offers every shell except the current one, most recently left first.
  - Killed shells drop out.
  - Tracking runs from `window-selection-change-functions` and `window-buffer-change-functions`, added when the file loads as in the reference. `t3-shell-switch-unload-function` removes them.
- **Embark (the optional part).** The commands `t3-shell-switch-archive-thread`, `-settle-thread` (unsettles a thread that is already settled) and `-rename-thread` call `t3-shell-thread-call`. `t3-shell-switch-embark-map` binds RET to open, `o` to other window, `a` to archive, `e` to settle and `C` to rename. It is registered for `t3-shell-thread` in `with-eval-after-load 'embark`.

## Test evidence

- **Byte-compile.** `emacs -Q --batch -L . --eval '(setq byte-compile-warnings (quote (not docstrings)))' -f batch-byte-compile t3-shell-switch.el` gave no warnings. The `.elc` was deleted.
- **Unit tests.** `emacs -Q --batch -L . -l tests/t3-shell-switch-unit.el -f ert-run-tests-batch-and-exit` printed `Ran 10 tests, 10 results as expected, 0 unexpected`. The tests cover:
  - candidate order, the archived filter, and equal titles
  - the origin shell sorting last while the minibuffer is selected
  - drafts
  - metadata, annotations (status, model, project, server label) and grouping
  - opening a thread with no buffer, including the `open` request and the jump record
  - project scope, from a shell and from a directory inside a project's `workspaceRoot`
  - every narrowing key, and the predicate passing through the table
  - jump back and forward in vim order, ending a retrace, and killed shells
  - the `jump-history` reader and back from a buffer that is not a shell
  - the Embark action calls
- **Fail check.** I replaced each of `--targets`, `--annotate`, `--jump-neighbour`, `--narrow-p`, `--candidate-target` and `--open` with `(lambda (&rest _) nil)` in turn. Every replacement made 1 to 6 tests fail. I also restored the old `--read`, which did not capture the origin buffer; with it, the origin test fails.
- **Stock scenario.** I ran `T3_BIN=…/scratchpad/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-switch 39700` three times after the timing fix below, the last one after the origin fix. All three printed `PASS shell-switch`:
  ```
  Offered ("Beta" "Alpha" "Gamma"); Alpha:  ✓ ready · claude-opus-5-5 · switch-app · now; Gamma:  ✓ ready · switch-app · now
  Choosing the bufferless Gamma opened it in a shell with its transcript.
  Jump back went Beta -> Gamma -> Alpha, forward returned Gamma -> Beta; both stop at the ends.
  PASS shell-switch
  ```
  The first run failed with `Annotation lacks status or project: " ◔ working · switch-app · now"`. The annotation shows no model, so it was most likely a row with no buffer, probably Gamma's, still at `working` when the scenario read it. That was a test timing problem, not a module bug. The scenario now waits for each turn to finish and each row to reach `done` before switching.
- **Consult call shape.** I made a one-off check in a disposable batch Emacs with Consult 3.10 and compat from the straight build on `-L`, and `completing-read` stubbed. It is not part of the committed tests. Consult accepted the `:narrow` config and installed all nine keys. With `consult--narrow` set to `!`, `w` or `b`, the predicate kept exactly the expected candidates.

## Not verified

- **Narrowing keystrokes in a live minibuffer.** Batch minibuffer reads come from stdin, so I could not drive them. I did not touch the running Emacs.
- **Embark integration.** Only the action functions are tested. The keymap registration and Embark's candidate injection were not run with Embark loaded.
- **Window hooks firing on their own.** Batch never redisplays, so tests call `t3-shell-switch--jump-track` or `run-hook-with-args` by hand. The switch commands also call the tracker before and after they display, so they record jumps without the hooks.
- **Marginalia.** I never ran the module with Marginalia loaded. I expect Marginalia to use the table's `annotation-function`, but I have not checked it.
- **Fake provider port.** The scenario's fake provider uses the shared `fake-provider.sh`, which picks a port in 39900–39999. Only the T3 server used my assigned port, 39700.

## Deviations from the reference

- **No agent narrowing keys.** T3 rows carry no provider or model; only an open shell's projection has `modelSelection`. Agent keys would silently match nothing for threads with no buffer.
- **Status set.** T3's statuses replace agent-shell's Ready/Working/Starting/Waiting/Queued, and I added `u`/`o`/`b`.
- **Candidate set.** The reference lists live buffers only. Here the threads T3 lists with no buffer are candidates too, as the brief asks.
- **No `sort-by` defcustom.** The order is fixed: open shells by most recent use, then T3's own order.
- **Annotation alignment.** It uses a `(space :align-to 52)` display property rather than `marginalia--fields`, so the module does not depend on Marginalia.
- **No viewport, before-display hook, Consult preview or session resume.** T3 Shell has no viewports.

## Shared-file changes requested

1. **A public way to get a buffer's session.** I read `(buffer-local-value 't3-shell--session buffer)`, which is private. Add this to `t3-shell.el` and list it in the frozen API:
   ```elisp
   (defun t3-shell-buffer-session (buffer)
     "BUFFER's T3 Shell session, or nil."
     (and (buffer-live-p buffer) (buffer-local-value 't3-shell--session buffer)))
   ```
2. **A public project lookup by directory.** I reimplemented `t3-shell--project-for-directory` across connected servers in `t3-shell-switch--current-project`. Make the private one public, for example as `t3-shell-project-for-directory`.
3. **A shared row glyph.** `t3-shell-switch--glyph` copies `t3-shell-sidebar--glyph`. A shared `t3-shell-status-glyph STATUS KIND UNREAD` in `t3-shell-ui.el` would remove the copy. The age helper is also duplicated, from `t3-shell-sidebar--age` and `t3-shell--age`.
4. **Names I use that are not in the frozen table.** They are all public, but the table does not list them. Add them, or tell me which ones to avoid:
   - `t3-shell-session-thread` and `t3-shell-session-draft`, to read an open shell's model selection
   - `t3-shell-session-blocked-kind` and `t3-shell-session-live-p`
   - `t3-shell-env-url` and `t3-shell-env-state`
   - `t3-shell-display-action`, so a switch displays a shell the way `t3-shell-open-thread` does

## Files

All new; nothing existing was edited:

- `t3-shell-switch.el`
- `tests/t3-shell-switch-unit.el`
- `tests/stock/shell-switch.el`
- `tests/stock/shell-switch.setup.sh`
- `docs/reports/t3-shell-switch.md`

The working tree also shows changes to `t3-shell.el` and `t3-shell-sidebar.el`, plus new `t3-shell-projects*` and `tests/stock/shell-import*` files. Those came from concurrent work, not from this task.
