# Design comparison: T3 Shell, agent-shell and T3 Code

Compared in December 2026: T3 Shell 0.3.2 at `b52a4ed`, agent-shell with its companions
agent-shell-vertico and agent-shell-side at their checkouts of that date, and T3 Code v0.1.17.
For each difference the table names the design that serves an Emacs user best and what T3 Shell
does now. "Kept" means T3 Shell already had the better design. The test for each change is in the
unit file or stock scenario of its module.

The rule for a judgement: prefer what fits a keyboard user who edits text in the same editor
(plain buffers, standard keys, completion, no timers or pop-ups), then what prevents a mistake or a
lost draft, then what takes fewer steps.

## Starting and choosing a thread

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| One command for every kind of start | T3 Shell | Kept: `M-x t3-shell` covers server, project, worktree, scratch and existing threads |
| No server connected: a message with two command names, against T3 Code's offer to connect | T3 Code | Offers to pair, connect or use saved servers, then goes on to open the shell |
| Show or hide the last shell from a code buffer | agent-shell | `t3-shell-toggle` |
| Move an unsent draft to another server, project or checkout | T3 Shell | Kept |
| Reopen shells after Emacs restarts | agent-shell | `desktop-save-mode` and bookmarks restore threads by server and thread id |
| Global keys: none in all three | none of them | `t3-shell-command-map`, bound to nothing; you choose the prefix |

## Composing

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| Steer or queue while the agent works | T3 Shell: the hint says what `RET` does now | Kept |
| `M-p` replaced the draft and knew only prompts typed in this Emacs | agent-shell and T3 Code | The thread's own prompts, earlier pages included; the draft comes back with `M-n` |
| `M-r` across threads | T3 Shell | Kept; it now inserts at point and leaves the draft |
| Draft lost when its buffer died | T3 Code | Saved to the stash on kill and on exit, offered when the thread opens |
| Suggested next prompt | agent-shell: gray text taken with `M-n`, so `TAB` still completes | Same |
| `C-y` with an image on the clipboard | agent-shell | Attaches it |
| `@`, `/` and `$` completion | T3 Shell: standard `completion-at-point` | Kept |
| Dictation | T3 Shell: any local program | Kept |
| Continuing lists in the prompt | agent-shell | A newline (`C-j`) starts the next item; a second one ends the list. No extra keys |

## Editor context

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| Region only, against Dired marks, errors at point, region or line | agent-shell | `t3-shell-insert-context` with the list in `t3-shell-context-sources` |
| No open shell was an error | agent-shell | Starts a draft in the project that holds the directory |
| Several open shells | T3 Shell: it asks and never guesses | Kept; the last one used in this checkout comes first |
| Sends at once or leaves in the draft | T3 Shell: leaves it in the draft | Kept |
| Shell and compilation output | agent-shell | A region there is quoted and named as command output |
| Screenshot command | agent-shell | `C-c M-p`, and Emacs stays usable while you select; `t3-shell-screenshot-command` names the program |

## Transcript

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| Folding of tool calls | T3 Shell | Kept |
| Output of a finished command, diff of an edit | T3 Code: loaded when you open the row | The same, in the row itself. T3 streams neither; before, an opened row showed only the command |
| Pictures in a tool's output | T3 Code | Drawn in graphical Emacs, named `[image 1]` in a terminal |
| Paths of files | both: relative to the project | Relative to the checkout; the link still opens the exact file |
| An answered permission | T3 Shell | The row says "Allowed" or "Not allowed" and names the file or command. T3 does not keep the decision of Pi, OpenCode and Muse, so there it says "Answered" |
| A permission sent as JSON | agent-shell: shows the command, file or URL in it. T3 Code shows the JSON | The command or file first, then the other arguments without escapes; the request view also has it as sent |
| What a permission tells | T3 Code | The tool, the app, the hooks of a push, why a thread with full access still asks, warnings, and the names of characters that do not draw |
| Single keys above the prompt | agent-shell | `n`, `p`, `TAB`, `S-TAB` move and `r` replies or quotes; in the prompt they type |
| File names in the changed-files card and Edit rows | T3 Code and agent-shell | Links to the file's diff and to the change |
| Long errors and requests were cut without a word | T3 Code | A line says how many more lines there are and what shows them |
| A prompt that another agent, a schedule or a guest sent | T3 Code | A line under it says who; without it such a prompt passed for yours |
| Files a rewind could not restore | T3 Code | The message names their repositories |
| Time of a message | T3 Code has the fact, but on every row | In the tooltip and with `C-h .` |
| Tables | T3 Shell, with faults | Columns stay aligned with proportional fallback fonts; copying gives Markdown or CSV |
| Long lines | T3 Code | Wrapped at words, and between CJK characters |

## Side chats

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| What a side chat gives back: its whole latest run at once, or a summary that you read first | agent-shell-side: the summary | `C-c C-x M` puts the summary in the parent's draft, unsent; T3's merge back stays on `C-c C-x m` |
| After that | T3 Code: the side chat stays | Kept |

## Approvals and questions

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| Reading the whole request | agent-shell: a buffer that also answers | `v` shows the request first, with the diff if the agent sent one, else a line that says it did not; `y`, `!` and `n` answer there |
| `a` allowed always, next to typing | agent-shell | Removed; only `!` allows always |
| Several questions on one card | T3 Code: each answer is chosen separately | Digits choose for the question at point, then the next opens; `y` submits and asks only for what is open |
| Answering for a child thread | T3 Shell | Kept |
| A question's own rules (options only, optional, a minimum) | T3 Code | Kept to, on the card, at the prompt and in the minibuffer; choosing none of several is a choice, never a stray RET |
| A report to the T3 team, a move to another machine, an MCP server's sign-in | T3 Code | Cards with the same keys as the other requests. They used to show nothing, or a notice with nothing to press |
| A request that arrives while you type | none of them | Point moves to it only after two idle seconds |

## Diffs and review

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| Keys in a diff: `n` and `p` did nothing | agent-shell | One `diff-mode` child for all diffs |
| From a changed line to the file | agent-shell | `RET`, also through a remote mapping |
| Comment on a diff line for the agent | T3 Code | `c` adds file, lines, diff and comment to the draft; you send them together |
| A new buffer each time | agent-shell | One buffer per diff |
| Comments on pull requests and commit messages in the minibuffer | Magit's habit | A buffer with `C-c C-c` and `C-c C-k`; it stays until the server accepts the text |
| Git status | Magit for a local checkout; T3 Shell for a remote one | Kept, with Dired's marking keys |

## Attention

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| A hidden thread that finishes or waits said nothing | agent-shell-vertico: one function that you choose | `t3-shell-notify-function`: the echo area, a desktop notification, your function or nothing |
| Events for threads with no buffer | T3 Code | `t3-shell-thread-status-functions` |
| A provider that is not signed in: T3 Shell named a page it did not have, T3 Code signs in from its settings | T3 Code | `s` or a button in the settings, and `[ Settings ]` in a thread that cannot start. The steps stay in one row of the buffer; no dialog |
| A provider that retries | T3 Code | A line while it retries and when it recovers; the red box only when it gives up |
| An agent that ignores a stop | T3 Code | A line that says so, with Force stop |
| What still runs in the background | T3 Code | Named above the prompt, with what waits for you first |
| Usage limit | T3 Code | A card with the reset time: resume at reset, snooze until reset, resume now |
| Context almost full | agent-shell: color | Warning above 80 %, error above 95 % |
| Busy animation | T3 Shell: a still glyph | Kept |

## Finding things

| Difference | Best for Emacs users | T3 Shell now |
| --- | --- | --- |
| Switcher with groups, notes, preview and Embark | T3 Shell and agent-shell-vertico | Kept |
| Search in every thread, open or not | T3 Shell | Kept |
| Inbox across servers, snooze, settle, undo, peek and answer | T3 Shell | Kept; it opens on, and marks, the thread you came from |
| Mark for a thread that may be stuck | agent-shell-vertico | "Working 16m" in the warning color after 15 minutes in one step. It does not claim silence: T3 does not date a row while a command prints |
| Actions with their keys | T3 Shell | Kept |
| Menu bar and right-click menu | T3 Code | Both come from the Actions table |
| Documented events | agent-shell | Every event is in the docstring of `t3-shell-subscribe-to`, with an example in the README |

## Not taken from either

These would cost more than they give in Emacs: goals, artist mode and the traffic viewer
(agent-shell); the minimap, themes, pop-out windows, favorite models, guest links and read-aloud
(T3 Code). Preventing sleep is left out because the server may be another machine.

## Not checked

- The automated runs use local fakes that speak the real protocols. A short run with a signed-in
  Claude covered approvals, a declined command, a question, output, an edit, stopping, a side chat
  with its summary, and a picture in a prompt. A run with Pi covered the same but the question, and
  steering. The real OpenCode 2, omp and Codex programs did the same steps as Pi, with a scripted model
  in place of a real one: that checks the agent, T3 and T3 Shell together, not a model's own behavior.
- Antigravity's real program did the same steps with a scripted model and a made-up API key. No provider
  was signed in with a real account: Claude, Codex and Antigravity each got as far as their own page, and
  the rest ran with a stand-in for `claude auth` (`shell-provider-sign-in`).
- The mouse selection of `C-c M-p` was not tried; a stand-in picture took the rest of that way.
- Provider retries, a failed compaction, a frozen agent and an MCP sign-in from the settings page ran with
  the real `claude` and a scripted API (`shell-provider-errors`). T3 kills a frozen `claude` itself, so the
  Force stop button was tried with a frozen Codex. The sign-in button inside a thread ran with a server
  of T3's own whose sign-in was revoked in a turn (`shell-mcp-sign-in`).
- Remote files, shells and scripts run through TRAMP with a local shell (`shell-tramp`). The same scenario
  passed over a real SSH login to a Linux container, also with 400 ms delay and 5 % loss, and with a host that
  froze, died and came back. T3 Shell stayed responsive; opening a file on a dead host takes TRAMP's own
  30 to 60 seconds, and `C-g` ends it.
- On macOS T3 0.1.17 can end a new terminal before its first prompt. After you type in a terminal, T3 runs
  `stty` on its device; if you type `exit` and open another at once, the new shell may have that device by
  then, and it loses its terminal when `stty` ends. T3 Shell starts such a shell again: 22 of 1500 under
  load, all of which then showed a prompt. The fault itself is T3's.
- In T3 0.1.17 Codex and Claude send a diff only after the answer, so no client can show it earlier. ACP
  agents send it first, and `shell-file-approval` reads it in the request view.

The [audit](t3-shell-audit.md) lists every problem found, with the test that shows it.
