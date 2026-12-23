# Audit since 0.3.2: every finding and its proof

This lists each change to the code since v0.3.2: bugs, slow paths, inconsistent behavior, and the
design changes from the [comparison](t3-shell-design.md). Read a row as "this was wrong or missing".

**How it was checked.** For each commit, its unit tests ran against the code from just before it. The
last column names tests that failed there, so they show the problem and not only the fix. Of 125
code commits, 106 have such a test and 4 more have a helper test that fails the same way. For 2, the
test file does not even load without the change, which shows less. Five fixes came without a test; all
have one now, and each fails when its fix is undone. The other 8 say why in the list.

**What it does not show.** A list of found problems is no proof that none are left. The last round is a
good example: the package already passed every scenario when real agents and a second reader found
twelve more, listed at the end.

## Shell and commands

| Commit | Finding | Fails without the fix |
| --- | --- | --- |
| 17468a3 | Add shared helpers: redraw in place, required choices, Evil panel keys | New module with its own tests |
| 1f3c32b | Restore open threads with desktop-save-mode | New module with its own tests |
| 8a4e397 | Add a command keymap, a T3 menu and a context menu | New module with its own tests |
| 0cef12f | Load thread notifications from t3-shell-setup | `dist-setup-loads-modules` (added later) |
| 7a02644 | Dashboards: give editor windows back, name JSON errors, add a text composer | `dashboard-commands-refuse-other-buffers-before-asking`, `dashboard-compose-keeps-the-text-until-it-is-accepted` and 4 more |
| 8bee3f6 | Pull requests and issues: keep comments, pages and place | Its tests do not load without it |
| 4b87c96 | Settings: keep each window's place on refresh, refuse an empty choice | `settings-refresh-keeps-the-row-and-an-empty-choice-changes-nothing` |
| 8af2144 | Scheduled tasks: times in the server's zone, D deletes | `scheduled-new-checks-the-server-before-asking-for-text`, `scheduled-shows-times-in-the-servers-zone` |
| 9cd11cc | Usage: abbreviate token counts, list the costliest model first | `usage-abbreviates-counts-and-lists-the-costliest-first` |
| 2d0618f | Project scripts and previews: an empty choice opens nothing | `tools-an-empty-choice-opens-nothing` |
| 630f104 | Details: keep each window's place, open the subagent list on an agent | `subagents-starts-on-the-first-agent-and-stays-there` |
| aa0d416 | Git: write commit messages in a buffer, keep marks and outcomes | Its tests do not load without it |
| e7a1009 | Shell: add text to a draft without showing the shell | New function; no test of its own |
| fe3ff52 | Remote file: move a window already showing the file to the linked line | `file-second-link-moves-a-displayed-remote-file` |
| b762c7e | Shell: copy plain transcript text; input keeps its references | `copies-plain-transcript-text-and-whole-input` |
| ca1b4e6 | Keep point and the cursor at the prompt | `prompt-busy-hint-keeps-the-cursor-at-the-input`, `prompt-line-start-is-the-input-start` and 2 more |
| 49160c1 | Context: type on after the fence, whole lines, no text left by a failed send | `context-point-line-range-and-lost-server`, `context-send-refuses-pending-approval-and-stale-environment` and 3 more |
| c04ed7b | Do not mark a thread read while Emacs is in the background | `prompt-visits-only-in-a-focused-frame` (added later) |
| 4262bf0 | Say which key goes to the next request after an answer | `items-answer-names-the-next-request` (added later) |
| 1a9b656 | A model list that comes late does not interrupt another buffer | `items-late-model-list-asks-nothing-elsewhere` (added later) |
| b15a480 | Open the thread picker at once instead of waiting for first prompts | `resume-opens-without-waiting-for-first-prompts` |
| aa5af98 | M-x t3-shell without a server offers to pair or connect; add t3-shell-toggle | `startup-without-a-server-offers-ways-to-reach-one` |
| e14abc9 | Keep a nearly full context in sight, name the actions key in a new shell, complete C-c ? | `ergo-help-menu-keys-are-the-live-keys`, `prompt-context-near-its-limit-stays-in-a-narrow-header` and 1 more |
| ca9ea83 | Stash: saved drafts and stashed prompts have their own limits | `stash-saved-drafts-and-stashed-prompts-have-their-own-limit` |
| bf2e196 | Help menu fits 80 columns; details name the provider and model as the header does; dictation last among the turn's actions | `ergo-details-name-things-as-the-header-does`, `ergo-help-menu-fits-80-columns` |
| 61f3519 | A shortened notice in the header stays apart from the destination | `header-keeps-a-shortened-notice-apart` |

## Sidebar

| Commit | Finding | Fails without the fix |
| --- | --- | --- |
| 23905e8 | Sidebar: redraw keeps scroll, column and windows on other frames | `sidebar-redraw-keeps-every-window-in-place` |
| fa46cfc | Projects, clones, peek and reader: redraw in place | `projects-redraw-keeps-an-unselected-window-in-place`, `recall-reader-refresh-keeps-the-place` and 1 more |
| c19b207 | Peek keeps shells the user saw or typed in; rename and find keep their row | `projects-rename-keeps-its-row`, `sidebar-peek-lets-go-of-a-shell-the-user-saw` and 1 more |
| fd7ba44 | Lists: an empty completion answer does nothing | `projects-empty-choice-does-nothing`, `sidebar-empty-choice-does-nothing` and 1 more |
| a38cd1e | Lists: / and f filter by plain words; the prompt edits the current filter | `projects-filter-by-member-checkout`, `projects-filter-takes-the-sidebar-words` and 4 more |
| a5aa531 | Sidebar: bulk actions keep failed marks, ask before deleting, pin all or unpin all | `sidebar-actions-unmark-only-what-succeeded`, `sidebar-bulk-delete-asks-everything-first` and 2 more |
| 75c87da | Attention: jump cycles through every waiting thread, j unfolds the next one | `sidebar-jump-to-attention-cycles-through-every-thread`, `sidebar-next-attention-unfolds-the-waiting-thread` |
| a65bcc1 | Lists: draw only what is shown, at most five times a second | `projects-hidden-index-is-drawn-when-shown`, `sidebar-ages-move-while-shown` and 5 more |
| b474c26 | Sidebar: header shows marks and filter before counts and the Actions hint | `sidebar-header-shows-marks-and-filter-in-a-narrow-window` |
| 1a07350 | Sidebar: failed prompts go to the kill ring; open in the window used last; search needs two characters | `sidebar-failed-prompts-go-to-the-kill-ring`, `sidebar-opens-in-the-window-used-last` and 1 more |
| 07517ef | Evil: the lists' own keys work in normal state | `sidebar-evil-panels-keep-their-keys` |
| a605f92 | A deleted thread asks and waits for nothing; the peek shows a whole request in a narrow sidebar | `prompt-deleted-thread-asks-and-waits-for-nothing` |
| ab8f106 | Markdown: code keeps its background, a diff's last line its colour, table borders their columns; wrapped text shows no fringe arrows | `markdown-code-has-one-look`, `markdown-diff-colours-its-last-line` and 2 more |
| ee22b29 | Sidebar: open on the thread you came from and mark its row; provider names, not ids; Actions prompt fits one line | `actions-opening-cancelling-does-not-fetch-or-send`, `resume-annotates-live-and-resumable-threads` and 2 more |
| 8af7bb6 | Cards name their owner without a thread id; long notices wrap under themselves; a rewound reference shows as @title | `child-attention-names-owners-and-keeps-parent-draft`, `protocol-rewind-shows-a-recalled-reference-as-a-chip` and 1 more |
| ccc0443 | Every command runs in every buffer: choosing a branch from the viewport, C-y in the transcript, hiding a lone sidebar, and a refusal as a user error | `yank-in-the-transcript-goes-to-the-prompt`, `choose-branch-from-the-viewport-counts-every-draft` and 4 more |
| 58b4f2b | Lists continue in the prompt; C-c M-p attaches a screenshot; C-c C-x M puts a side chat's summary in its parent's draft; a long step shows its time | `newline-continues-a-list`, `screenshot-is-attached-when-taken` and 2 more |
| ad9b4b8 | Approvals show JSON arguments as text, name the tool, claim no unknown decision, and explain themselves as T3 does | `approval-explains-itself-as-t3-does`, `approval-keys-are-each-one-answer` and 5 more |

## Transcript and cards

| Commit | Finding | Fails without the fix |
| --- | --- | --- |
| c11d253 | Markdown: do not hang on a composed glyph in a wrapped table cell | `markdown-wraps-composed-glyphs-in-a-short-displayed-buffer` |
| f76de64 | Markdown: render code and tables that belong to a list item | `markdown-code-and-tables-inside-list-items`, `markdown-fence-on-the-item-line` and 1 more |
| 1b4cb5e | Markdown: close emphasis at the nearest opener | `markdown-emphasis-closes-the-nearest-opener` |
| 14ce112 | Markdown: scan unclosed brackets and backticks once | `markdown-unclosed-markup-scans-once` |
| 677b52d | Markdown: show inline HTML, entities, hard breaks, === headings and wrapped items as stock does | `markdown-bullets-follow-nesting-not-spaces`, `markdown-inline-html-entities-and-hard-breaks` and 2 more |
| e371b6a | Markdown: copy tables as written, fontify silently, refuse links to other hosts | `markdown-file-links-stay-on-this-host`, `markdown-fontify-says-nothing` and 1 more |
| 163d379 | Redraw only changed text, keeping point, region, windows and undo | `redraw-between-two-undos`, `redraw-follows-from-the-end-of-a-page` and 2 more |
| 780694c | Render only what changed: prompts once, growing answers from where they grew, widths where used | `markdown-growing-text-renders-as-from-nothing`, `markdown-growing-text-renders-only-its-tail` and 2 more |
| 747c6fe | Cards: answer only to the keys shown, and never cut text silently | `ui-cut-text-says-how-much-is-hidden`, `ui-permission-box-keys` |
| f3aa671 | Figures: read an image again for a later message or a redraw | `figures-same-path-in-a-later-message-is-read-again` |
| b378e9b | Tool output: colors as faces, rewritten lines in their last state | `command-output-reads-as-in-a-terminal` |
| 5e05b56 | Viewport: copy plain text, without faces, links or indentation | `viewport-reading-column` |
| dd8d5a7 | Open the files named in Edit rows and on the changed-files card | `changed-files-and-edits-open-the-file`, `viewport-next-item-visits-content-and-crosses-pages` |
| ea83cc9 | Messages: tell the time in the help text of their first line | `messages-tell-their-time-as-help` |
| 152aefa | Changed-files card: a file name opens its part of the diff | `edits-open-the-file-and-changed-files-their-patch` |
| 19978bd | Child approval cards take the same care with n | `prompt-n-n-does-not-reject-a-request` |
| edbb873 | Insert context: Dired files, errors at point, quoted buffers; start a draft when no shell is open | `context-explicit-send-dispatches-only-selected-text`, `context-names-marked-dired-files` and 5 more |
| 4672528 | Transcript: show a question's answer once; name a card's owner only for child threads; space settled approvals | `prompt-own-request-card-names-no-owner`, `prompt-settled-approval-stands-clear-of-the-next-prompt` |
| b74c98f | Question cards: numbers and option clicks answer cards with several questions; diff's last line and quote bars drawn whole | `markdown-diff-colours-its-last-line`, `prompt-answer-asks-only-what-the-card-leaves-open` and 2 more |
| 59d7751 | Evil: digits answer a question card in normal state; panels name their real keys; shorter review prompt | `actions-viewport-review-work-targets-its-thread`, `evil-shield-leaves-a-question-its-digits` |
| 8ecc459 | Evil: a question card gets its digits through the shield; a question without a header shows its card | `items-evil-shield-passes-digits-to-a-question`, `items-question-without-a-header-shows` (added later) |
| 80416e7 | Images without a line through them; side-chat drafts name their thread; suggestion leaves when another buffer writes; request view named after its thread; stock runs keep their state in the fixture | `figures-image-file-is-drawn-over-label`, `lifecycle-side-chat-draft-names-its-parent` and 2 more |
| 573ba66 | Answering from the full request view goes on at the prompt; no underline across images when Font Lock drops faces | `figures-image-file-is-drawn-over-label`, `request-details-show-the-change-and-answer-it` |
| 513329e | Load a tool's output or an edit's diff when it is opened; request view shows an ACP agent's diff; answered permissions say what was decided; paths relative to the checkout | `request-details-show-the-change-and-answer-it`, Its tests do not load without it and 3 more |
| 3509c60 | Pictures in a tool's output; tool rows name files within the thread's checkout; diffs are coloured without running diff for each hunk; background outcomes open | `markdown-diff-starts-no-process`, `ui-answered-approval-says-what-was-decided` and 3 more |
| a0f6611 | Diff headers name files within the checkout; no empty line for a tool without input | `ui-names-files-from-the-checkout`, `ui-shows-images-of-a-tool-output` |
| bb05a35 | A window whose first line went away shows the end of the transcript, not only the prompt | `redraw-does-not-leave-a-window-below-the-transcript` |
| 5008094 | A shell shown again fills its window; the approval scenario waits for the card | `redraw-does-not-leave-a-window-below-the-transcript` |
| 10ff06c | Request cards keep their borders and buttons whole; no Loading row for a known project list; a deleted thread runs nothing | `projects-first-ready-slow-host-and-late-reply`, `prompt-deleted-thread-asks-and-waits-for-nothing` and 2 more |
| 6070294 | A side chat's summary covers only the side chat; a last notice keeps a blank line below it | `lifecycle-summary-heading-skips-the-default-title`, `lifecycle-summary-request-marks-where-the-side-chat-starts` and 1 more |
| 5e609cd | A group of steps says how many were stopped | `ui-command-outcomes` |
| c61e21a | Show what T3 sends beside the usual rows: retries, reports, moves, sign-ins, ignored stops, question rules | `items-answers-follow-the-question`, `items-background-work-is-named` and 16 more |
| b348e08 | Say who sent a prompt you did not, and what a rewind could not restore | `items-message-names-its-sender`, `items-rewind-names-what-it-could-not-restore` |
| 86fd5db | One-line rows mark the lines they leave out; an OpenCode 2 approval says it was allowed | `approval-row-claims-no-unknown-decision`, `one-line-row-marks-the-lines-it-leaves-out` |
| 72d84e6 | Show commands without the shell Codex wraps them in, except before the answer | `command-shows-without-its-shell`, `items-background-work-is-named` and 1 more |
| 71b2d9a | Independent review: no move without a choice, n sends no report, notices and senders follow their thread | `command-shows-without-its-shell`, `items-feedback-n-sends-nothing` and 5 more |

## Composing

| Commit | Finding | Fails without the fix |
| --- | --- | --- |
| b079033 | Viewport: quote a response as written, not as drawn | `viewport-quotes-a-response-as-written` |
| b96de03 | Share the viewport's prompt history with the shell | `prompt-history-draft-outlives-a-send-of-an-older-prompt`, `prompt-history-keeps-the-draft-and-stops-at-both-ends` |
| 7dc766b | Save unsent drafts to the stash when their buffer dies | `kept-draft-covers-parked-hidden-and-exiting`, `kept-draft-of-a-killed-shell-is-offered-when-its-thread-reopens` and 4 more |
| 9c0ab23 | Pickers refuse an empty choice, answers stay whole | `prompt-answer-keeps-labels-whole-and-refuses-nothing`, `prompt-choosing-the-current-model-keeps-its-options` and 1 more |
| 043d852 | Mentions survive text typed after them; file search forgets after 15 seconds | `prompt-file-search-forgets-old-answers`, `prompt-late-picker-reports-and-does-not-interrupt` and 3 more |
| 4b9b1ca | Shell keys: n, p, r and TAB above the prompt, C-y takes images, y and n on secret and link cards | `prompt-n-n-does-not-reject-a-request`, `prompt-secret-and-link-cards-take-y-and-n` and 3 more |
| a61f2ff | Show the agent's suggested next prompt at an empty prompt; M-n takes it | `suggest-never-stands-beside-a-draft-or-a-running-turn`, `suggest-serves-the-compose-page-and-leaves-with-it` and 1 more |
| 02b1cb9 | Editing a queued prompt ends when T3 starts it, with both drafts kept | `compose-review-edited-prompt-starts` |
| dd08029 | A command refused after waiting for the server says so plainly, not as a timer error | `prompt-pickers-refuse-an-empty-choice`, `switch-project-refuses-plainly-once-connected` |
| 13000e6 | A newline right after a list marker keeps the item's marker | `newline-continues-a-list` |

## Diffs, rewind and source control

| Commit | Finding | Fails without the fix |
| --- | --- | --- |
| ada33ac | Add a read-only diff buffer that takes comments for the agent | New buffer; used by later tests |
| fd2c607 | Checkpoint patches: use the shared diff buffer | Moved onto the new diff buffer; used by later tests |
| c0333fb | Checkout diffs: use the shared diff buffer | `diff-comments-gather-in-the-threads-draft`, `diff-has-diff-modes-reading-keys-and-no-patching` and 4 more |
| b6a89d4 | Git: list the marked files in the order shown; name Evil's refresh in diffs | `git-confirmation-ends-with-the-branch-and-host` |
| 87fa639 | A side chat runs with the settings its draft shows | `prompt-side-chat-runs-with-the-settings-it-shows` |
| e0b6a9b | The echo area says when a side chat's summary has arrived | `lifecycle-summary-goes-to-the-parents-draft` |
| 5c96e62 | Loading earlier history while a side chat summarizes no longer hands over an old answer | `lifecycle-summary-goes-to-the-parents-draft` |
| b753542 | A side chat's summary shows its parent's draft from the viewport too, and says where it stays when that draft cannot take it | `lifecycle-summary-goes-to-the-parents-draft` |

## Finding things

| Commit | Finding | Fails without the fix |
| --- | --- | --- |
| ac87ed8 | Embark: r renames a thread, as in the sidebar | `switch-embark-renames-with-the-sidebar-key` |
| 54412ac | Switch and jump history: a viewport counts as its shell | `switch-viewport-counts-as-its-shell` |
| 6d4a35a | Recall and consult jumps leave the mark; the match highlight goes with the next command | `consult-line-fallback-jumps`, `recall-opens-at-the-message-after-paging` |
| 3164009 | Project index keeps its rows while it reloads; stock scenarios follow the new keys | Its tests do not load without it |
| bc7ee0c | M-r adds an earlier prompt to the draft instead of replacing it | `recall-input-offers-this-shell-first` |
| 4daff8e | Project index shows Activity in narrow windows, folder last; Git shows no +0 -0 for untracked files | Its tests do not load without it, `projects-group-checkouts-across-servers` and 2 more |
| 194fdb0 | Project index: a gap between Threads and Activity | Column spacing; seen in a picture only |
| e74fb0e | Project groups can be changed while their lists reload | Its tests do not load without it |

## Requests, notifications and status

| Commit | Finding | Fails without the fix |
| --- | --- | --- |
| 81db5b6 | Tell the user when a thread out of sight needs them or finishes | `notify-echo-waits-for-the-prompt-to-end`, `notify-reports-a-directly-following-request-or-turn` and 4 more |
| ee64f9a | Read a permission in full with its diff, and answer it there | `request-details-show-the-change-and-answer-it` |
| ff507a0 | A rewind just after a turn is no longer refused by the read marker; an error already seen does not come back | `program-status-a-seen-error-stays-seen` |
| e2af52c | Ask before a report goes to the T3 team; build the helper from v0.1.11 again | `items-feedback-request-is-read-then-answered` |
| dc0a4e8 | A closed link request says what it was | `items-ended-link-request-says-what-it-was` |

## Connection and helper

| Commit | Finding | Fails without the fix |
| --- | --- | --- |
| 8d2e835 | Offer resume and snooze when a usage limit stops a thread | `limit-notice-is-in-the-shell` |
| a2f963c | Replay open threads after a dropped connection | `helper-streams.mjs` fails without it |
| a98cfc1 | Send a streaming transcript once per reader drain | `helper-streams.mjs` fails without it |
| 4abe4bc | Reload rows less while a thread only progresses | `helper-streams.mjs` fails without it |
| fd2e15a | Keep every window's row when T3 Connections refreshes | `connections-refresh-leaves-other-windows-on-their-row` |
| 8fd3a25 | Ignore the reply of a superseded connection attempt | `reconnect-client-ignores-a-superseded-attempt` |
| fcfe5e1 | Go offline when asked or when the helper cannot start | `reconnect-client-asks-once-for-a-batch`, `reconnect-client-names-a-missing-node` and 2 more |
| bc6754a | Connections: Evil keys | `connections-actions-have-evil-keys` |
| e7a93f5 | Helper: offer T3's suggested next prompt | `helper-streams.mjs` fails without it |
| 293870c | Connections: check servers without the proxy; click a row to act on it | `probe-ignores-the-proxy`, `connections-click-acts-on-the-clicked-row` |
| e4ba1d8 | Helper: side-chat-create takes the side chat's model, access and mode | New option; its test also passes without it |
| d162027 | A reopened thread ignores the last frames of the subscription it replaced | `a-reopened-thread-ignores-its-closed-subscription` |
| f19f16c | Require helper protocol 4: an older helper ignores a side chat's access mode | `dist-helper-of-0.3.2-is-too-old` |
| da75469 | Installing the helper passes over a release too old for this checkout | `dist-install-passes-over-an-incompatible-release` |

## The last round

Found with the real OpenCode, omp and Codex programs on a scripted model:

1. A finished request showed the first line of a command and hid the rest without a mark.
2. An allowed OpenCode 2 request said only "Answered", though T3 records a refusal there.
3. Codex runs every command as `/path/to/zsh -lc '…'`, which hid the command. It is now removed as T3
   does, but never on a request that waits: `/tmp/other/bash -lc 'ls'` must not look like `ls`.
4. The same shell pushed the exit code out of "Command … finished".

Found by a second reader of the newest code, each reproduced first:

5. RET on an empty prompt offered to move the thread to "nil".
6. Two machines of one name could not be told apart when moving a thread.
7. "n" at the only question about a report still sent it, without the conversation.
8. "Force stop" stayed after its run had ended.
9. The notice of a move, or of background work, waited for another event before it changed.
10. A prompt from another thread kept that thread's old title.
11. A command of 270,000 characters without a space stopped the transcript from rendering.
12. In a fork, "Sign in" on an inherited notice named the wrong thread. From T3's source; not reproduced live.
