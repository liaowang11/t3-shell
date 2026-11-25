# t3-shell cleanup: docstring width and switcher follow-ups

## Task A: docstring width

- **Baseline.** 194 "docstring wider than 80 characters" warnings, not 161. About 170 came from first lines.
- **Fix.** Long first lines became one sentence; the rest moved to line 2. Body lines were rewrapped.
- **Code unchanged.** A reader check found no code difference from `HEAD` once docstrings were removed, and the same argument names and quoted symbols in every rewritten docstring.
- **Escape bug fixed.** In `t3-shell-recall-reader-mode`'s docstring the key table used `\[` where it needed `\\[`; `C-h m` showed command names, not keys.
- **Result.** `emacs -Q --batch -L . -f batch-byte-compile FILE` prints nothing for every `t3-shell*.el`. All 14 unit suites pass.

## Task B: switcher follow-ups

1. **Shared glyph and age helpers.** `t3-shell-status-glyph`, `t3-shell-age` and `t3-shell-time` now live in `t3-shell-ui.el`. The sidebar, switcher, shell header, recall and resume call them. Characterization ERTs (`t3-shell-switch-glyphs-match-across-modules`, `-ages-match-across-modules`) passed before and after.
   - The switcher, recall and resume now keep milliseconds when they read a time, as the sidebar already did. Ages can differ only within a second of a boundary.
2. **`t3-shell-project-for-directory DIRECTORY &optional ENV`** returns `(ENV . PROJECT)`. The deepest root wins; a tie goes to the first server in connected order.
   - It replaces `t3-shell--project-for-directory` and the switcher's copy.
   - Callers updated: `t3-shell--environment-for-directory`, `t3-shell`, the switcher, and `tests/stock/shell-lib.el` and `shell-two-threads.el`. Those two are outside `tests/*.el`, but the scenarios break without the change.
   - Tested by ERT `t3-shell-project-for-directory-across-servers`.
3. **Live Vertico, Marginalia, Consult and Embark in `shell-switch`.** This step needs a tty run and `T3_TEST_EMBARK_PATH`; otherwise the scenario says it skipped. embark-consult is optional; both runs pass.
   - `o SPC` narrowed to the two open shells; Vertico showed both annotated with `marginalia-mode` on.
   - Embark `e` on the second candidate, not the default one, settled only that thread.
   - Screenshot: `docs/screenshots/parity/shell-switch/01-live-narrow-marginalia.png` (no stock pair; stock has no switcher).
   - **Bug found and fixed.** A launch-options reply that arrives after its shell closed raised "Selecting deleted buffer" (`t3-shell--options`). Fixed in `t3-shell.el`; ERT `t3-shell-launch-options-reply-after-the-shell-closed` failed first.

## Runs (all PASS)

```
B=~/.config/emacs/.local/straight/build-31.1.50
T3_TEST_EMBARK_PATH=$B/compat:$B/consult:$B/vertico:$B/marginalia:$B/embark[:$B/embark-consult] \
T3_SCREENS_DIR=$PWD/docs/screenshots/parity/shell-switch T3_BIN=… tests/stock/run.sh shell-switch 39701
T3_BIN=… tests/stock/run.sh {shell-switch,shell-switch-resume,shell-sidebar,shell-two-threads} 39710-39713
```

## Not verified

- **Marginalia registers no annotator for `t3-shell-thread`.** The annotations shown are the table's own `annotation-function`, displayed with Marginalia active.
- **No GUI frame.** Only a tty run was tried.
- `.claude/worktrees/agent-a5b9e896c01cf907a` holds stale module copies; not mine, untouched.
