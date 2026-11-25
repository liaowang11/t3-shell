# T3 Shell viewport and Consult (agent `viewport`)

New files: `t3-shell-viewport.el`, `t3-shell-consult.el`, `tests/t3-shell-viewport-unit.el`,
`tests/t3-shell-consult-unit.el`, `tests/stock/shell-viewport.el`, `tests/stock/shell-viewport.setup.sh`,
`docs/screenshots/parity/shell-viewport/*.png`. No shared file was edited.

## Rows closed

| Ledger row | Proposed status | Evidence |
| --- | --- | --- |
| Viewport (M4): View/compose pages, one per interaction | **done** | `shell-viewport` (stock), `tests/t3-shell-viewport-unit.el` (8 tests), shots 01–05 |
| M5: Consult previews and line search (`t3-shell-consult`) | **partial** | `tests/t3-shell-consult-unit.el` (6 tests with Consult 3.10, 5 + 1 skipped without); viewport-wide search in `shell-viewport` (shot 05). Typing into a live Consult minibuffer was not driven (see open items) |

What `shell-viewport` asserts against stock T3 v0.1.11 (scripted Claude provider):

1. Two turns: a two-line Bash command (its second line appears only in the open fragment) and a Markdown reply.
2. `C-c C-o` from the first reply opens `<shell name> [viewport]` on page 1/2, with point at the same place. The page holds turn 1's prompt, fragment and reply and none of turn 2. No `history` request is sent.
3. `RET` on the fragment header (the key as the text keymap resolves it, remaps included) opens the fragment in the viewport only. The shell's fold stays closed.
4. `f` shows turn 2's Markdown page.
5. `r` opens the compose page; `C-c C-c` sends through the shell. The provider log contains the prompt, the viewport follows to page 3/3 with the reply, and the shell's prompt is empty.
6. `C-c C-o` from that page returns to the shell at the same prompt text.
7. After 9 filler turns (12 user turns), the thread is reopened in a fresh shell. Its window holds the newest 10 turns. The viewport opens at `10/10+`, and `<` reaches the first loaded page with no `history` request. `b` sends exactly one `history` request and lands on turn 2 (`2/12`).
8. `t3-shell-consult-line` with `C-u` in the viewport (the `completing-read` fallback, since Consult is not loaded in the scenario) finds the folded second command line on page 1. It turns to that page and opens the fragment around the hit.

Unit tests cover the same paths plus:
- a page that follows streaming;
- an older page that stays put while the session changes;
- a permission `y` key on a page answering through the shell's session (`respond` with `threadId`);
- compose params from `t3-shell-compose-params-functions` arriving in `send`;
- refusing to send over an unsent shell draft;
- killing the shell killing its viewport;
- nested group/fragment folds opening at a hit (`i:c2` and `g:c1`);
- imenu groups (prompts, responses, activity), with a chosen fragment opening;
- a Consult preview turning the viewport page and folding back on quit;
- buffer previews: every shell previewed (the shell's existing viewport where there is one), no viewport created, and `buffer-list` unchanged.

## Paired shots checked (`docs/screenshots/parity/shell-viewport/`)

- **01-view-page** (paired)
  - Agree: the prompt "VIEWPORT run the listing", "Worked for …", the reply with **viewport-tool-out** in bold, and the thread title.
  - Differ by design: the web client shows the whole thread, while the viewport shows one interaction per page (header `1/2`). The web folds the tool rows into "Worked for 790ms ›". The viewport shows the shell's own rendering: a "Preparing workspace" notice and a folded `Command` fragment. That comes from `t3-shell-ui-blocks`, which the viewport reuses unchanged.
  - **Real discrepancy, not mine:** Emacs shows "Worked for 736ms" and the web "790ms" for the same run. The run-timing code in `t3-shell-ui.el`, uncommitted from another agent, measures a different span than stock. The owner of that row should compare it with stock's `MessagesTimeline` start point.
- **02-compose** (Emacs only): the compose page with the send, queue and cancel keys in the header. Stock has no separate compose surface.
- **03-composed-page** (paired): the composed prompt and its reply agree with the web's last turn. Neither client shows a timing line for it. The web shows all three turns, and the viewport shows page `3/3`.
- **04-earlier-page**, **05-viewport-search** (Emacs only): the web client opens a thread at its newest turn, so `t3-stock-snap` cannot show it on turn 2 or turn 1. Shot 05 shows the search hit, `echo folded-second-line`, inside the opened fragment on page `1/12`.

## Patches needed in shared files

1. `t3-shell.el`: bind the shell side of `C-c C-o`. The scenario binds it itself until this lands.
   ```diff
   +(autoload 't3-shell-viewport-toggle "t3-shell-viewport" nil t)
   ...
   -    (define-key map (kbd "C-c C-o") #'t3-shell-other-buffer)
   +    (define-key map (kbd "C-c C-o") #'t3-shell-viewport-toggle)
   ```
   `t3-shell-other-buffer` stays, because the picker's "Switch to a shell buffer…" uses it. It just loses the key.
2. `t3-shell-ui.el` (latent bug): `t3-shell-ui-toggle` finds the header with `(text-property-any … 't3-shell-fold key)`. That compares with `eq`, and keys are strings. It only works while the same string object is reused. The viewport uses an `equal` search (`t3-shell-viewport--property-equal`); the shared toggle should too.
3. `t3-shell-switch.el` (optional): `t3-shell-switch--read-candidate` passes no `:state` to `consult--read`, so the switcher has no previews. Passing a state like `t3-shell-consult--buffer-state` would add them, mapped from switch candidates to live buffers only. Until then, use `t3-shell-consult-buffer` or add `t3-shell-consult-buffer-source` to `consult-buffer-sources`.
4. Ledger `docs/T3-SHELL-PARITY.md`, row updates:
   ```
   | View/compose pages, one per interaction | shell-viewport, t3-shell-viewport-unit | 01–05 | done | stock shows the whole thread; tool rows render as in the shell (stock folds them under "Worked for") |
   | Consult previews and line search (`t3-shell-consult`) | t3-shell-consult-unit, shell-viewport | 05 | partial | state functions and fallback tested; a live Consult minibuffer session not driven in batch |
   ```

## Private symbols these modules depend on

`t3-shell--session`, `t3-shell--input-start`, `t3-shell--input`, `t3-shell--set-input`, `t3-shell--in-input-p`,
`t3-shell--status-icon`, `t3-shell-compose--files`, `t3-shell-compose--editing`, `t3-shell-ui--blocks`,
`t3-shell-ui--end`, `t3-shell-ui--folds`, `t3-shell-ui--folded-p` (the Consult module renders with every fold
open by binding it with `cl-letf`), `t3-shell-ui--block-at`. Tests also use `t3-shell--session-buffer`,
`t3-shell--emit` and `t3-shell-env--make`.

## Design notes

- Pages are `t3-shell-ui-blocks` of the session's projection, split at `user_message` blocks.
  - The page cursor is the prompt's item id, or nil to follow the newest page, so loading earlier history does not move the page shown.
  - The "Earlier messages" block is dropped; the header shows `N/M+` while T3 has more history.
  - Rows before the first loaded prompt lead its page. The prompt queue and a working line go on the last page.
- Rendered strings assume the shell buffer, so the view mode adapts them:
  - It remaps `t3-shell-ui-toggle` and `t3-shell-ui-press`. Folds are the viewport's own; buttons run in the shell.
  - Permission and question keymaps are rewrapped to run in the shell.
  - Links open from the shell's directory.
  - The viewport never sets `t3-shell--session`, because `t3-shell-rerender` would then draw the whole transcript into it.
- Compose submit puts the text, with its properties, into the shell's input and calls `t3-shell-send-input`. That one path covers launch, steer, queue (`M-RET` or `C-c C-q`), built-ins, mentions, attachments (`C-c C-f` in compose) and `t3-shell-compose-params-functions`.
  - It refuses while the shell has its own unsent prompt or queued edit. `C-c C-o` from the shell's prompt moves that draft into compose first.
  - The compose page's `@`, `/` and `$` completion is the shell's capf, with the session let-bound.
- Consult: a closed T3 fragment leaves its body out of the buffer, so candidates come from an all-open render.
  - A hit records the fold keys around it (by header indentation) and an anchor plus occurrence to find it again after the re-render.
  - Previews open folds and turn pages temporarily and undo both on move or quit.
  - "Viewport-wide" means every loaded page; nothing fetches history.

## Still open

- A live `consult--read` session, with typed input and preview on narrowing, was not driven. Feeding the batch minibuffer with `unread-command-events` hung, so the test was removed. The state function, the fallback and the buffer preview are tested directly. Try `t3-shell-consult-line`, `-imenu` and `-buffer` once in a GUI Emacs with Consult.
- Not checked: that a buffer preview never marks a thread visited. It should hold, because `t3-shell--maybe-visit` requires the selected window to show the buffer, and the minibuffer is selected during a preview.
- Not ported from agent-shell's viewport:
  - minibuffer reply style, quick replies (`y`, digits, more/again/continue) and reply-from-history;
  - model and mode keys on pages, the transient help (`?` is `describe-keymap`);
  - traffic and log views, image scaling, recentering, and layout spacers.
- A steered prompt starts its own page. I did not check whether stock gives it its turn's `runId`; agent-shell keeps it on its turn's page.
- Stock's projection carried no command output for the scripted Bash call, only the input. The scenario folds a second command line instead of output.

## Commands run

| Command | Result |
| --- | --- |
| `emacs -Q --batch -L . -l tests/t3-shell-viewport-unit.el -f ert-run-tests-batch-and-exit` | first FAIL (module missing), then 8/8 PASS |
| `emacs -Q --batch -L . -l tests/t3-shell-consult-unit.el -f ert-run-tests-batch-and-exit` (Consult 3.10 from `~/.config/emacs/.local/straight/build-31.1.50`) | first 4 FAIL (`eq` fold lookup), then 14/14 PASS (includes the 8 viewport tests it loads) |
| `T3_TEST_NO_CONSULT=1 emacs -Q --batch -L . -l tests/t3-shell-consult-unit.el -f ert-run-tests-batch-and-exit` | 13 PASS, 1 skipped (buffer preview needs Consult) |
| byte-compile `t3-shell-viewport.el`, `t3-shell-consult.el` (brief's command) | no warnings |
| `T3_BIN=$SCRATCH/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-viewport 38301…38305` | FAIL ×4 while fixing the scenario (command title leaked the folded text; `C-c C-o` unbound in the shell; empty tool output), then PASS |
| `T3_SCREENS_DIR=… T3_BIN=… tests/stock/run.sh shell-viewport 38306` / `38307` | PASS (shots), final set from 38307 |
| `T3_BIN=… tests/stock/run.sh shell-viewport 38308` | PASS |
