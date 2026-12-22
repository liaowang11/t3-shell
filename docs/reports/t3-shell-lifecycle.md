# t3-shell-lifecycle: lifecycle parity (agent report)

Scope: the Lifecycle rows of `docs/T3-SHELL-PARITY.md`, ported from the old `rewind`,
`paged-rewind`, `checkpoint-patch`, `paged-plan-exports`, `delete-thread`,
`delete-orphaned-worktree`, `new-on-branch`, `branch-picker`, `merge-back` and `fork-rows`
scenarios. Files touched: `t3-shell-lifecycle.el`, `tests/stock/shell-lifecycle.{el,setup.sh}`;
new: `tests/stock/shell-lifecycle-{rewind,exports,branches}.{el,setup.sh}`,
`tests/stock/shell-lifecycle-lib.el`, `tests/t3-shell-lifecycle-unit.el`, this report, and the
shots under `docs/screenshots/parity/shell-lifecycle*/`. Nothing committed; no shared file edited.

## What changed in `t3-shell-lifecycle.el`

| Command / function | Key (`C-c C-x …`) | What it does |
| --- | --- | --- |
| `t3-shell-checkpoint-patch` | `c` | T3's recorded patch for the run of the response at point (`checkpoint-diff`, with `openThreadId` so fork rows from the parent work), in a read-only `t3-shell-checkpoint-mode` (derived from `diff-mode`); header names the turn and file count; `M-g f` jumps to a file (Git-quoted non-ASCII names decoded). Prefix: ignore whitespace. |
| `t3-shell-export-plan` | `e` | On a proposed plan: stock's three actions, "Copy to clipboard", "Download as markdown" (local file, never overwrites), "Save to workspace" (`save-plan-workspace`, the thread's worktree). Works on plans paged in from older history. |
| `t3-shell-open-row-thread` | `o` | On a fork / thread_created row: opens the other thread (in a fork, its source). Reads the full item from the projection. |
| `t3-shell-choose-branch` | `b` | Draft only. Lists `draft-list-refs` like stock (a remote ref only when no local branch has its name). Local branch: checked out in the project root. Remote-only: T3 creates and checks out the tracking branch. Branch checked out in a linked worktree: the draft becomes `existing_worktree` there. New-worktree draft: the ref (local or remote) becomes the base, the checkout is untouched. Staged `@` mentions block a checkout change (`keepCheckout`). Nothing is sent. |
| `t3-shell-new-on-branch` | `n` | In a launched thread: a new draft on this thread's branch (root + branch, or `existing_worktree` when the thread lives in a linked worktree). Stock's "New thread on branch" from a navigator row is a sidebar action (M6). |
| `t3-shell-create-branch` | `B` | Draft only: `draft-create-ref` in the draft's checkout, switch to it. |
| `t3-shell-show-archived` | — | Reads the archive (`threads` without `archived:false`; shell rows leave it out) and opens the chosen archived thread. Meant for the `t3-shell` picker (patch 3). |
| Rewind | `w` (existing) | Keeps the rewind result's `records` on the recalled text (`t3-shell-links-records`), so a resend carries its `threadReferences` again; loads `t3-shell-links` when records come back. |
| `/side` refusal | — | `t3-shell-lifecycle-side-refusal` / `-check-side-command`: stock's `sideChatDisabledReason`. On an unlaunched draft: "Side chat not started: Side chats start after the first message."; in a side chat: "Side chats cannot start side chats." The prompt stays, nothing launches. `C-c C-x s` (`t3-shell-side-chat`) refuses the same way. |
| Draft header label | — | `t3-shell-lifecycle-draft-workspace-label`: a draft shows its chosen branch (`remote-only`), linked worktree (`⑂ wt-branch`) or new worktree base. |

Two temporary advices stand in for shared-file patches 1 and 2 below (both marked in the
code): `:before` on `t3-shell-send-input` (the `/side` refusal) and `:around` on
`t3-shell--workspace-label` (draft label). Remove them when the patches land.

Bug found and fixed in my code: a draft plist can share its tail with a caller's quoted list
(`(t3-shell-new env project '(:runtime-mode "full-access"))`), so `plist-put` of a new key edited
the caller's constant, and the next draft made from that literal inherited the first draft's
branch. `t3-shell-lifecycle--set-strategy` now copies first (unit test
`t3-shell-lifecycle-set-strategy-copies-draft`). `t3-shell-new` has the same pattern (patch 4).

Side chats carrying pasted thread references needed no Elisp change: the links compose-params
hook already passes them to `side-chat-create`. Only the stock assertion is new.

## Rows closed

All assertions run against stock v0.1.11 with the scripted Claude provider; only minibuffer
answers (`completing-read`, `read-string`, `read-file-name`, `yes-or-no-p`) are stubbed.

| Ledger row | Scenario | Assertions | Shots (checked) |
| --- | --- | --- | --- |
| Fork (latest, at point), merge back | `shell-lifecycle` | fork at point opens a `fork` lineage shell; fork rows: `C-c C-x o` on the fork's "Forked" row shows the source (stock's source thread has no row for the fork, so only this direction exists); merge back refused for a non-fork, `merge_back` transfer recorded, source shown | `01-fork` pair: same turns, fork divider, title "lifecycle: answer fork", branch main. Differs: Emacs says "⑂ Forked", stock "Forked from conversation" (item `title`; patch 5); stock shows a Lineage panel, Emacs has `C-c C-x p` (Emacs-native). |
| Side chat (`/side`, draft, mentions) | `shell-lifecycle` | `/side` with an `@` mention **and a pasted thread reference** stores both records (mention + `thread` record of the fork) on the side chat's first message; a side-chat draft with an `@` mention **and an attachment** stores both; `/side …` inside a side chat refused, prompt kept; `C-c C-x s` in a side chat refused; bare `/side` and `/side QUESTION` on an unlaunched draft refused with stock's reason, prompt kept, no launch | `02-side-chat` pair: same prompt, README.md mention and the thread chip "lifecycle: answer fork", title "Side chat". Differs: stock's "Context from · lifecycle: answer" divider (UI, not lifecycle). `04-side-on-draft` Emacs-only (stock shows a toast on a draft with no route to shoot): echo area shows the refusal, prompt intact. |
| Worktree and scratch drafts (branch picker) | `shell-lifecycle`, `shell-lifecycle-branches` | remote-only branch → tracking branch created and checked out, picker labels match stock (local `shadow`, no `origin/shadow`), prompt unchanged, no thread until send, launch runs on `remote-only` in the root; existing local branch checked out; `C-c C-x B` creates and switches; linked-worktree branch refused while a mention is staged (draft, mention, both checkouts unchanged), then `existing_worktree` and the thread runs there; remote ref as the base of a new worktree leaves the project HEAD alone and the worktree starts at `origin/base-src`; header names branch / worktree; `C-c C-x n` from the root thread opens a draft that launches on its branch, from the worktree thread a draft with `existing_worktree` at that path | `03-worktree-draft`, branches `01-branch-draft`, `02-linked-worktree-draft` Emacs-only (stock drafts have no shootable route); `07-worktree-thread`, branches `03-linked-worktree`, `04-base-worktree` pairs: same title, branch (`wt-branch`, `t3/…`), worktree glyph in both; stock's "Changes vs origin/base-src" confirms the base. Differs: stock shows the branch-rename warning in orange, Emacs dim (UI). `03-worktree-draft`'s echo area still shows an earlier "Rewound…" message (leftover, harmless). |
| Rename, archive/restore, delete (+ worktree) | `shell-lifecycle`, `shell-lifecycle-branches` | declined delete keeps the thread and its shell; deleting one of two threads sharing a linked worktree asks once (no worktree question) and keeps the worktree; deleting the last asks separately and removes it | `06-archived` pair (Emacs: the archived thread's shell with "Archived" in the echo area; web: Settings › Archive listing the thread and its two side chats, since stock cascades archive to side chats). Weak pair: the Emacs list of the same three threads (`t3-shell-show-archived`) is asserted but not shot, as it is a minibuffer prompt. Differs: the Emacs shell has no "archived" mark (patch 6); a web thread route to an archived thread redirects to New thread, so the web side uses the archive page. |
| Regenerate title | `shell-lifecycle` | `C-c C-x R` → scripted StructuredOutput title "Lifecycle Retitled" lands on the thread and the buffer name | `05-retitled` pair: same title in buffer name / header and breadcrumb / sidebar (Emacs shows the source shell, "T3 is retitling the thread" in the echo area). |
| Rewind | `shell-lifecycle-rewind` | worktree thread; prompt with attachment + pasted reference; Cancel changes nothing (history, worktree edit, prompt); keep files: turn gone, worktree edit kept, prompt recalled after "Unsent text" with identical attachment bytes and its reference records; resend stores the `thread` record and the attachment again; restore files: worktree back to `recorded`; paged: prompt outside the first window paged in with Earlier messages, rewind removes the whole 13-turn suffix and recalls it unsent | `01-rewound`, `02-paged-rewind` pairs: both clients show only the first turn after the rewind; stock's "Changes +1 −1" shows the kept edit. Differs: the recalled prompt lives in Emacs's input (by design); the reference shows as its Markdown source in the input, as any pasted reference does in T3 Shell. |
| Checkpoint patch, plan export | `shell-lifecycle-exports` | patch is T3's recorded one (not the later live edit), read-only diff, header "turn 1 · 3 changed files", `M-g f` lands on "sécond checkpoint file.txt" with the others present; in a fork, `C-c C-x c` on a row inherited from the parent shows the parent's patch; plan paged in from older history: copy equals the source Markdown, local and workspace files identical, nothing in the project root, no run started; refusal off a plan | `01-checkpoint-patch` pair (web after "Open diff"): same three files, +1 each. Differs: diff-mode prints Git's quoted `s\303\251cond` header (M-g f uses the decoded name). `02-plan` pair: same plan Markdown, Plan mode, branch. Differs: Emacs marks the Write/ExitPlanMode tool group with a red ✗ where stock shows "Worked for …" (UI, cause not investigated). `03-plan-paged` Emacs-only (the web opens at the latest messages). |
| Picker: Show archived | unit + `shell-lifecycle` | `t3-shell-show-archived` lists exactly the archived thread and its two side chats and opens the chosen one | — (entry in the picker needs patch 3) |

Still open in my rows:
- **Picker entry** for Show archived (patch 3); the command works.
- **Archived mark** in an archived thread's header (patch 6).
- `/side` refusal and the draft branch label run through advices until patches 1–2 land.
- Plan export from a fork (a plan row inherited from the parent) is not exercised; the code passes `openThreadId` the same way as the checkpoint patch, which is verified.
- "Several servers", "Reconnect", "Stashed drafts" were not in this assignment.

## Patches needed in shared files

1. `t3-shell.el`, `t3-shell-send-input` (then delete `t3-shell-lifecycle--guard-side-command` and its `advice-add` in `t3-shell-lifecycle.el`):
   ```elisp
   -         (builtin (t3-shell-compose-builtin-at-submit raw session)))
   -    (cond
   +         (builtin (t3-shell-compose-builtin-at-submit raw session)))
   +    ;; Stock: /side where side chats are unavailable is refused, not sent as text.
   +    (unless t3-shell-compose--editing (t3-shell-lifecycle-check-side-command session raw))
   +    (cond
   ```
2. `t3-shell.el`, `t3-shell--workspace-label` (then delete `t3-shell-lifecycle--draft-label-advice` and its `advice-add`):
   ```elisp
        (cond
   +     ((t3-shell-lifecycle-draft-workspace-label session))
         ((and (not thread) (plist-get draft :side-parent)) "side chat")
   -     ((and (not thread) (equal (alist-get 'type strategy) "worktree"))
   -      (format "⑂ new worktree from %s" (alist-get 'baseRef strategy)))
   ```
   (`strategy` is then unused in that function; drop its binding.)
3. `t3-shell.el`, `t3-shell--pick`:
   ```elisp
                     (cons (propertize "Switch to a shell buffer…" 'face 'bold) :switch))
   +                 (cons (propertize "Show archived…" 'face 'bold) :archived))
   ...
          (:switch (t3-shell-other-buffer))
   +      (:archived (t3-shell-show-archived env project-id))
   ```
   (move the closing paren of the `list` from the `:switch` line to the new line.)
4. `t3-shell.el`, `t3-shell-new`: `(current (t3-shell-session-draft session))` →
   `(current (copy-sequence (t3-shell-session-draft session)))`. Without it, `plist-put` of
   `:model-selection`/`:interaction-mode` appends to the caller's quoted DRAFT list.
5. `t3-shell-ui.el`, fork row: `("fork" (t3-shell-ui--notice "⑂ Forked"))` →
   `("fork" (t3-shell-ui--notice (concat "⑂ " (or (t3-shell-string (alist-get 'title item)) "Forked"))))`
   (stock prints the item title, "Forked from conversation"; `shell-lifecycle` still matches).
6. `t3-shell.el`, `t3-shell--header-line`: before the status icon add
   `(if (t3-shell-string (alist-get 'archivedAt (t3-shell-session-thread session))) (propertize "  archived" 'face 't3-shell-dim) "")`.
7. `docs/T3-SHELL-PARITY.md`, Lifecycle table rows (replace the seven rows named above):
   ```
   | Fork (latest, at point), merge back, fork row | shell-lifecycle | 01 | done | fork row label differs ("⑂ Forked" vs "Forked from conversation"; ui patch); source shows no fork row in stock; opening fork rows from lists is M6 |
   | Side chat (`/side`, draft, mentions, references, attachment, refusals) | shell-lifecycle | 02, 04 | done | 04 Emacs-only (stock toast); refusal via advice until the t3-shell.el patch |
   | Worktree and scratch drafts, branch picker (existing, remote, linked worktree, create, remote base) | shell-lifecycle, shell-lifecycle-branches | 03, 07; branches 01–04 | done | draft shots Emacs-only; header label via advice until the t3-shell.el patch |
   | Rename, archive/restore, delete (+ shared and last worktree, declined) | shell-lifecycle, shell-lifecycle-branches | 06 | partial | no "archived" mark in the shell header (t3-shell.el patch) |
   | Regenerate title | shell-lifecycle | 05 | done | |
   | Rewind (cancel, keep, restore files, attachments, references, paged) | shell-lifecycle-rewind | 01, 02 | done | |
   | Checkpoint patch, plan export (incl. paged plan) | shell-lifecycle-exports | 01, 02, 03 | done | 03 Emacs-only; red ✗ on the plan's tool group (ui) |
   | Picker: Show archived | shell-lifecycle | 06 | partial | `t3-shell-show-archived` done; picker entry needs the t3-shell.el patch |
   ```
8. `docs/T3-SHELL-STATUS.md`: coverage rows `merge-back`, `fork-rows`, `delete-thread, delete-orphaned-worktree`, `rewind`, `paged-rewind`, `new-on-branch, branch-picker`, `checkpoint-patch, paged-plan-exports` → covered by the scenarios above (fork rows from lists stays M6; new-on-branch's "New thread on branch from a navigator row" is a sidebar action, M6). Tick the open items "Rewind drops the result's records", "Regenerate title: untested", "Bare /side on an unlaunched draft", and the M5 note "references dropped by side chats" (side chats carry them; verified end to end). Keep "Picker: Show archived" open until patch 3.
9. None for `tests/stock/run-all.sh`: it runs every `*.el` that is not `*-lib.el`, so the three new scenarios join the gate and `shell-lifecycle-lib.el` is skipped.

## Other findings (not fixed)

- "T3 Shell callback error: Selecting deleted buffer" is printed when the scenario kills a side-chat shell; it is in the baseline run before my changes too. Not investigated.
- Rewinding right after a turn finished could fail with "The T3 thread changed. Select the prompt to rewind again." Fixed later: the helper refused when any event arrived during its check, including T3 Shell's own read marker. It now compares the rewind target (checkpoint, last run, provider).
- `tests/t3-shell-consult-unit.el` (another agent's) failed once in batch (`end-of-file "Error reading from stdin"`) and passed on the final rerun; unrelated to this work.

## Commands run (final state)

| Command | Result |
| --- | --- |
| `emacs -Q --batch -L . --eval '(setq byte-compile-warnings (quote (not docstrings)))' -f batch-byte-compile t3-shell-lifecycle.el` | clean, no warnings |
| `emacs -Q --batch -L . -l tests/t3-shell-lifecycle-unit.el -f ert-run-tests-batch-and-exit` | 12/12 PASS |
| same, with the side advice removed, selector `side-on-draft` / with the label advice removed, selector `draft-header` | FAIL as expected (the tests catch the old behaviour) |
| every `tests/t3-shell-*-unit.el` (incl. consult, resume) | all PASS |
| `T3_BIN=$SCRATCH/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-lifecycle 38400` (baseline, before changes) | PASS |
| `… run.sh shell-lifecycle 38401` (final, twice) | PASS, PASS |
| `… run.sh shell-lifecycle-rewind 38410` and `38471` (twice) | PASS ×3 |
| `… run.sh shell-lifecycle-exports 38420` and `38472` (twice) | PASS ×3 |
| `… run.sh shell-lifecycle-branches 38430` and `38473` (twice) | PASS ×3 |
| `… run.sh shell-lifecycle 38481`, `-exports 38482`, `-branches 38483` (after adding the `C-c C-x s`, new-on-branch and fork-parent checkpoint assertions); rewind/exports/branches twice more in a loop | PASS |
| `… run.sh shell-sidebar-attention 38484` (another agent's scenario that uses `/side`, to check the `/side` guard) | PASS |
| `T3_SCREENS_DIR=… run.sh shell-lifecycle 38451`, `-rewind 38452`, `-exports 38460`, `-branches 38454` | PASS; shots copied to `docs/screenshots/parity/` |

TDD order: the side-on-draft and draft-header tests were confirmed failing before their code
(row above). The other unit tests and most stock assertions were written alongside or after the
code; they fail on a stubbed-out implementation but their red state was not recorded first.
The `shell-lifecycle` shots predate the last assertions added to that scenario; those additions
run after the snaps and do not change them.
