# T3 Shell parity ledger

One row per feature: every row of the old PARITY.md matrix (deleted at M8), every old-UI scenario,
every DESIGN feature.
The original screenshot pairs use stock T3 Code v0.1.11 (`59651c1`). The [Nightly workflows](#nightly-workflows) table covers the newer commands and their verification separately. The **desktop reference** is the stock web client
served by the same disposable server a scenario drives. The desktop app renders this same client:
it serves `apps/server/dist/client` (stock `apps/desktop/src/app/DesktopEnvironment.ts:211`,
`DesktopApp.ts:189`) through its app protocol and loads it in the main window
(`apps/desktop/src/window/DesktopWindow.ts:450`, `:882`), the bundle the server serves on `/`;
`tests/stock/web-screens.mjs` shoots it at the same moments as the Emacs snapshots, so a pair
shows one server state in both clients. Run a scenario with `T3_SCREENS_DIR=DIR` to get
`NAME.png` (Emacs, terminal frame) and `NAME.t3.png` (stock web client).

Status: **done** = implemented, asserted by a T3 Shell scenario or ERT, paired shot checked;
**done-unpaired** = asserted, no meaningful web shot (Emacs-only surface);
**partial** / **gap** = see the note; **external** = needs an account, network or fixture we
cannot build (named); **out** = outside T3 Shell's scope (reason given).

Shots live in `docs/screenshots/parity/SCENARIO/`. "Checked" notes say what the pair agrees on
and what differs by design.

## Nightly workflows

The default sidebar is now Inbox. Older screenshots show the optional split view. The table lists the checks available for each workflow. A fixture exercises the client protocol locally. It does not exercise a hosted tracker or a real account.

| Workflow | Checks | Behavior and limits |
| --- | --- | --- |
| Inbox, named groups and Working | Sidebar ERT, helper fixture | Pinned threads come first. Snoozed and Settled start folded. Jump by key restores a side window it borrowed. Groups sync when enabled on T3. Group actions can span hosts. Ungroup asks first. Switch to separate Needs input and Completed sections with `V`. |
| Settled and project counts | Sidebar and projects ERT, `shell-projects` | Counts include unloaded history. Settled combines hosts by settlement time and pages by parent, first ten and then 25 at a time. |
| Put a thread away while reading it | Organize ERT, `shell-sidebar` | Settle, snooze, pin, mark unread, group and auto-settle work in the shell and viewport. As on the web, the next thread that is not put away takes its place, or a draft in the project; archive and delete stay in the project. Undo is offered while T3 can do it. |
| Child rows and subagents | Sidebar and child attention ERT, `shell-subagent-attention`, `shell-delegated-attention` | Children start hidden. `TAB` toggles one family. The details panel can inspect children on their own hosts and stop an individual running agent. Stopping a delegated one also stops its own thread, as stock does (`shell-thread-actions`). |
| Thread details and usage | Shell and usage ERT, helper fixtures (`server-admin` for limits) | `C-c C-i` follows the selected thread’s tasks and context. The usage dashboard separates historical costs from account limits and flags missing prices. Limits include the accounts of pooled usage sources; a banked reset credit is spent, and usage access allowed, after a question. Adding a usage source and price overrides stay in T3 Code. |
| Pull requests and issues | Forge ERT, helper fixture, `shell-issues` | Browse, filter, comment and change state. Merges require the reviewed head. Available actions depend on the tracker and server permissions. |
| Pull request review | `t3-shell-pull-request-unit.el`, `pull-requests.mjs`, `shell-pull-review` | Review threads with replies and resolving, the files changed, comments on lines kept until submitted, and one review pinned to the head that was read. Viewed files, reactions, commits and the review guide stay in T3 Code. |
| Work on a pull request | `t3-shell-pull-request-unit.el`, `pull-requests.mjs`, `shell-pull-work` | Check out, ask, fix and resolve conflicts, each in an unsent draft with the web client's prompt; what the web attaches is quoted in the text. Auto-merge, update, revert, branch deletion, workflow approval, reviewers, labels and texts, as T3 allows for that pull request. |
| Pull requests of a thread | `t3-shell-pull-request-unit.el`, `pull-requests.mjs`, `shell-pull-work` | List, link by URL or number, unlink, and watch where the server can. The header says when the shown one is watched. |
| Work on an issue | `t3-shell-issue-unit.el`, `issues.mjs`, `shell-issue-work` | Edit title, text, labels and assignees as T3 allows, see the pull requests that close it and the threads on it, link and unlink it, and start a thread from it. T3's web page has no such start; the draft's prompt is T3 Shell's own. |
| Scheduled tasks | Scheduled tasks ERT, helper fixture | Review the schedule in server time. New drafts start disabled. Save, enable, run and delete require confirmation. `shell-thread-actions` creates and edits one on a stock server. |
| Workflow runs | Workflows ERT, `workflow-runs.mjs`, `shell-workflows` | Runs that wait come first and count with the threads that need you: in the mode line, the jump and notices. One run shows its steps, agent threads, open questions and what it touched. Answer, resume and cancel. Definitions are listed and open as files. Filters by kind and tag, the counts on issues and pull requests, and starting a run stay in T3 Code or its command line. |
| A thread's development servers | Tools ERT, `previews.mjs`, `shell-terminal` | `t3-shell-browser` lists and opens them; `t3-shell-stop-dev-server` stops one that the thread's agent or terminal started, after asking. |
| Webhook tasks | Scheduled tasks ERT, helper fixture `server-admin`, `shell-webhook` | Copy the URL (kill ring only, never shown), renew it, and read recent requests with the prompt each became. |
| Scripts, terminals and previews | Tools, terminal & file ERT, helper fixtures, `shell-terminal`, `shell-tramp`, `shell-browser-watch` | Bridge Ghostel to T3 server PTYs when available, or fall back to an Emacs `shell`. Run scripts in the mapped checkout, open browser-previewable files via signed `/api/assets/...` URLs (or remote URLs in the system browser), open unmapped remote text files via `projects.readFile` (`C-u RET` to choose), and block unsafe paths. |
| Files of a checkout on a server | Files ERT, `workspace-files.mjs`, `shell-files` | Find a file with completion on the server, search the contents with `next-error`, open, edit, save with a check that the file did not change there, comment on lines in the draft, and download. A checkout that Emacs can reach uses `project-find-file` and `project-find-regexp`. T3 has no way to make, rename or delete a file; those stay with the agent and the terminal. |
| T3 on an SSH host | SSH ERT, `ssh-host.mjs`, `shell-ssh` | As the desktop app's SSH environments: find or start the server, forward a port, pair, reconnect, stop on request. Both tests use a stand-in for `ssh` that runs the commands on the same machine. Installing T3 Code on a host asks first and was not run in a test. Passwords and second factors stay in the terminal. |
| Dictation | Attachment controls ERT, helper fixture `server-admin` | A local program records and the server transcribes with its own model, using the project's dictionary; or a user-supplied program does both. The text is put in the original draft for review. No automatic submission. Cloud transcription, live text, transcript cleanup and downloading a model stay in T3 Code. |
| Provider and server preferences | Settings ERT, helper fixture `server-admin`, `shell-git`, `shell-provider-errors`, `shell-provider-sign-in` | Inspect and refresh providers, enable or disable them and change server defaults: toggles, choices, models, ages in days and texts under the web's headings, with only what the server supports. Snooze options stay in T3 Code. Lists MCP servers that did not start and signs in to them. Signs in to and out of a provider: a page that comes back by itself, a pasted code or address, a device code, or fields such as an API key. A sign-in that needs a terminal stays in T3 Code. |
| MCP servers | `t3-shell-mcp-unit.el`, helper fixture `server-admin`, `shell-mcp-servers` | List by sign-in as the web does, add, change, turn on or off, sign in and out, remove, and import from the agents' own configs. Saved secrets never leave the server. What T3 refuses stays on the page to send again. A project's own servers and per-thread switches stay in T3 Code. |
| Sharing and access | `t3-shell-access-unit.el`, helper fixture `server-admin`, `shell-access` | Pairing links with chosen permissions (kill ring only), clients with this Emacs marked, revoking either, signing out all others. The server refuses to end the session that asks, so revoking this Emacs unpairs it, after two questions. T3 sets a link's expiry. QR codes, T3 Connect devices and app sign-ins stay in T3 Code. |
| T3 Connect | `t3-shell-t3-connect-unit.el`, helper fixture `t3-connect`, `shell-t3-connect` | Sign in with a code, list the account's machines in T3 Connections and sign out, against a local fake of the sign-in server and the relay. A machine still needs one pairing code: opening one without it needs a Clerk session token, and the relay refuses an OAuth token at `/v1/client/dpop-token`. That needs T3's agreement or a relay change. There is no default client id for the same reason. Never run against the real relay. |
| Linked machines | `t3-shell-access-unit.el`, helper fixture `server-admin`, `shell-access` | List, link by address and pairing code or by pairing link, unlink, and connect Emacs to a linked machine with a code the server gets from it. |
| Provider and server updates | Settings and connections ERT, helper fixture `server-admin` | Update, install, cancel and remove a provider with progress. Each server's T3 version, the newest release of its own track, and an update with progress where the server can do it; else the command to run there. Switching between Stable and Nightly stays in T3 Code. |
| Git changes and publication | Review work ERT, helper fixture, `shell-git` | Mark files to commit. Push existing commits separately or choose a combined action. The stock scenario uses a local remote. |
| Diffs of a branch | `t3-shell-diff-unit.el`, Review work ERT, `review-checkout-fixture.mjs`, `shell-git` | Uncommitted changes, the branch against T3's or a chosen base, and one of its newest 100 commits. Whitespace changes and test files can be hidden, the latter by the web's rule. T3 cannot leave whitespace changes out of a pull request's diff. |
| New repositories | Review work ERT, `publish.mjs`, `shell-publish` | Initialize Git in a folder and publish a repository without a remote, as the web's Git menu. The remote is named `origin`, and T3 chooses between SSH and HTTPS. |
| Usage limit | Limit and viewport parity ERT, `shell-limit` | The shell and latest reading page show the reset time and offer to resume or snooze the thread. |
| A guest's message on a shared thread | Guest, sidebar and notify ERT, helper fixture `thread-state`, `shell-guest` | A notice with the guest's name, text and files, and Send to agent and Dismiss, in the shell and the latest reading page. The sidebar and the switcher say Request, after what the agent itself asks. `shell-guest` writes the share into the fixture's database, since T3 makes a link only over a T3 Connect tunnel; stock handles the answers. The web hides the buttons without permission; T3 Shell reports the refusal. |
| The agent's goal (`/goal`) | Agent ERT, helper fixture `thread-state` | The shell and latest reading page show the goal's state, objective, tokens and time, with Resume goal and Clear goal where the provider takes them, as the web banner. |
| Resume a stopped turn | Agent ERT, shell-thread-state, helper fixture `thread-state` | A notice with Resume turn, as the web composer's Resume. `RET` at an empty prompt does the same while the notice shows, and the key hint says so. The held queue follows the turn. A usage limit that resets keeps its own card. |
| Favorite and hidden models | Models ERT, shell-thread-state, helper fixture `thread-state` | Every model picker (thread, draft, default model) lists T3's favorites first, marked with a star, then each provider in its saved order. Hidden models and the old ones that the web picker folds away wait behind "Show hidden models…". **Actions** adds or removes a favorite. Hiding and ordering models stay in T3 Code. |
| Restart the agent session | Agent ERT, shell-thread-state, helper fixture `thread-state` | In **Actions**, as the web command palette: the next prompt starts a new agent process for the same conversation, which reads new skills, plugins and MCP servers. T3 Shell asks first while the agent is at work. |
| Prompt on its way | Sending ERT, shell-thread-state, helper fixture `thread-state` | A prompt that takes over half a second to arrive shows in the transcript with "Sending…", as the web's optimistic message. Emacs chooses the message id, so the row that arrives takes its place; if the send fails, the text returns to the prompt. |
| Suggested next prompt | Suggestion ERT, `shell-suggest` | Gray text at the empty prompt; `M-n` takes it. Needs the server switch. |
| Launch defaults and project list | Destination ERT, `shell-server-config`, `shell-lifecycle-branches` | A draft follows T3's model, access, checkout and origin defaults. An explicit project checkout overrides a worktree default. A branch change finishes before the first send. |
| Restore the branch | Workspace ERT, `thread-workspace.mjs`, `shell-thread-workspace` | When the project checkout left the thread's branch, a notice names both branches with Restore branch and Dismiss. It asks when there are uncommitted changes and refuses during a run in that checkout. A prompt sent instead makes the new branch the thread's, as on the web. |
| Change the branch or checkout of a started thread | Workspace ERT, `thread-workspace.mjs`, `shell-thread-workspace` | `C-c C-x b` lists the branches of its checkout and a new branch. A branch in a worktree moves the thread there; the default branch brings it back. As on the web, a move waits for the turn to end and a started thread gets no new worktree. Emacs also asks before it switches a checkout where a thread is working. |
| Move a thread to another project, turn it into a project | Workspace ERT, `thread-workspace.mjs`, `shell-thread-workspace` | `C-c C-x t` and the sidebar's thread menu offer the projects of the thread's server and No project. A No project thread can become a project. Side chats, subagents and threads that moved to another machine cannot change projects. T3's own reason for a refusal is shown. |
| A missing workspace folder | Workspace ERT, `thread-workspace.mjs`, `shell-thread-workspace` | A notice names the folder after a turn failed for want of it, with Check again, Choose folder (Change project folder in a project's own) and Continue without project. Sending is refused with the text kept; saving a queued prompt is not. If T3 cannot look at the folder, prompts are not held. Emacs still lets a held queue be started. |
| Setting up a new worktree | Workspace ERT, `thread-workspace.mjs`, `shell-worktree-setup` | A notice shows the current step, the last lines of the setup script and Cancel setup, which is offered until the agent starts. A failure stays, with its step and output, until the next prompt. The helper listens only while a run prepares its workspace or a script it started still runs. Emacs shows one step at a time, not the web's list, and does not yet retry a failed preparation or offer Work locally. |
| Pairing and renewal | Pairing ERT, `shell-pairing` | One-time link, renewal, revocation, and a change between pairing and bearer. |
| Reading in the viewport | Viewport and kept-draft ERT, `shell-viewport-reading` | Item motion across pages, figures, follow-up and compose history by key. Steers stay with their turn. Switching editors keeps the whole prompt, attachments and hidden draft. A failed send or follow-up restores into an empty draft. With other input in either editor, including a parked draft, history or queue edit, `C-c M-s` recovers the failed message separately. |
| Notices, editor context, desktop restore, menus, diff comments | ERT of each module | Staging editor context brings the whole draft to the shell. Diff comments join an open compose page. Desktop notifications were not sent in a test. |

## Shell buffer (M2)

| Feature | Scenario / test | Shots | Status | Note |
| --- | --- | --- | --- | --- |
| New shell is an unsent draft; first send launches | shell-two-threads, shell-launch | 01 | done | header shows stock names (`Opus 5.5 Medium`, `Default`, `Full access`); a draft has no stock page to pair |
| Permission box: allow, decline, always allow, view; typed decline/redirect | shell-two-threads, shell-approvals | 02; approvals 01–03 | done | typed text declines with feedback when supported, else declines all and redirects, as stock |
| Markdown: headings, tables, code, lists | shell-two-threads | 03 | done | pair checked: same heading, table, code, list and file label `math.ts · L1`; stock adds a file chip after a titled file link (`the README` + `README.md`), Emacs shows only the title |
| Tool fragments fold; activity groups | shell-two-threads | 04 | done | pair checked: "Worked for Ns", changed-files card; Emacs lists tool rows individually where stock folds them under "Worked for" (accepted) |
| Question form (digits, submit, decline) | shell-conversation | 01–02 | done | pair checked: header, question, numbered options; settled rows read `QUESTION ANSWER` as stock ("Input requested" without an answer); the form is inline, not in the composer |
| Queue (M-RET), steer (RET while busy), stop | shell-conversation | 02 | done | pair checked: queued row with Steer/Edit/Remove as stock's Send now/edit/remove; "Steer · waiting to be read" until the agent reads it, then "Steer" (02-steer-waiting) |
| Paged history, Earlier messages | shell-conversation | 03 | done | pair checked: same thread; the Emacs shot shows the paged-in head, the web shot the tail |
| Live command output (`C-c C-u`, stock's item-inspector output panel) | shell-output | 01–02 | done-unpaired | a buffer follows the server stream while the command runs ("Command running" → "Command finished"); killing it unsubscribes; stock shows it inside the inspector pane Links that a command writes with OSC 8 open. |
| Results of finished tools, loaded when opened; pictures in them | shell-output, shell-file-approval | output 03–06; file-approval 02 | done-unpaired | T3 streams tools without output or diff (`outputOmitted`); opening the row in the shell or the viewport asks for the item, as stock's inspector does |
| Reviewing a change before and after it is made | shell-file-approval, shell-git | 01–03 | done-unpaired | approval shows an ACP agent's diff and, from T3 0.1.18, Codex's diff. Allow or decline. In the turn's diff, `RET` opens the local, mapped or T3-served file, also when the project is a subfolder of its repository and `c` adds a comment to the draft. |
| Copy code, Copy table (Markdown or CSV; `C-c M-c`) | shell-two-threads, ERT | — | done-unpaired | stock's buttons on code blocks and tables; the web shot shows the same blocks (03-markdown) |
| Open a sent attachment | shell-compose | — | done-unpaired | RET or a click on the sent file opens T3's minted download link (served file checked); stock also previews inline |
| Copy path on a thread row (sidebar `w`) | ERT | — | done-unpaired | worktree path, else the project root, as stock's thread menu |
| Tool visibility modes (Show all, Hide successful, Hide all, Zen; `C-c M-v`) | shell-visibility, ERT | 01–03 | done | approvals, questions and errors always show, as stock; a quote or recall jump reveals its hidden target in Zen (stock's revealedMessageId) |
| `html_render`, `send_to_user`, subagent rows | shell-rows, ERT | 01–03 | done | page: stock frames it inline; T3 Shell shows a page row whose button opens a downloaded local copy in a browser (Emacs cannot run the page). Subagent: stock title and one-line detail; `Open agent thread` opens the child thread. No "Worked for" on page/send-only turns, as stock |
| Secret and link request cards; T3 tool rows | shell-requests, ERT | 01–04 | done | save (read-passwd, value never reaches the agent or the log), decline, Open host; link: decline, link a second server by address and pairing code, use an existing link, or a server connected in Emacs (mint path untested: loopback). Outcome rows and stock notification summaries; T3 tool rows use stock sentences ("Asking for a secret"). A session without access:write gets the helper's refusal, not stock's "Only a session that manages access" line |
| Report to the T3 team; move a thread to a linked machine | shell-requests, ERT | 02b, 05–07 | done-unpaired | the report is read in full before it is sent, and the scenario only declines it; the thread is really moved to a second server, and the copy left behind says where it went and takes no prompt |
| Provider retries, compaction, an unanswered stop (Force stop), MCP sign-in, model changes, background work | shell-provider-errors, shell-mcp-sign-in, ERT, helper fixture | — | done-unpaired | the real `claude` with a scripted API retries, fails, compacts, freezes and signs in to an MCP server; Force stop was tried by hand with a frozen Codex; model changes and background work are rendered from the fields T3 sends |
| Compact before sending ("When you return") | ERT, helper fixture | — | done-unpaired | as the web: `/compact` marked `onReturn`, then the prompt queued behind it; decided when the prompt is sent, at most one compaction per thread at a time. The web says so beforehand and has a per-thread switch to keep the full history; here an explicit queue does that |
| Long prompts, proposed plans and replaced background updates fold | Folds ERT, `shell-composer` | — | done-unpaired | a prompt that fills 16 lines shows its first 8, a plan over 900 characters or 20 lines its first 10; `RET` on the row below opens it. Line search, message links and jumps open what they land in. `t3-shell-ui-fold-background-updates` (off, as stock's Labs setting) folds a short update once a newer reply replaced it, on its own row where stock puts it in the turn's fold |
| One prompt to several models | Send-to-models ERT, `shell-composer` | — | done-unpaired | from a draft, as the web: a background thread in a new worktree per model, from the last commit of the draft's branch; without a branch it refuses. Models whose thread did not start are the default of the next try; one whose start T3 did not confirm is named but not picked again, as its thread may exist; hidden models are not offered |
| Stop a whole agent workflow; read a provider's own subagent | Ergonomics ERT, helper fixture `helper-streams` | — | done-unpaired | `s` and `w` in the details panel; stopping asks first. T3 keeps such steps apart only for Antigravity; other providers' subagents have a thread of their own, which `RET` opens. A workflow's phases are not listed |
| A prompt over 120,000 characters | Long-prompt ERT | — | done-unpaired | said before sending, with an offer to attach the text as a file, as the web does for a long paste. T3 alone counts quoted replies in full and refuses those itself; the prompt stays |
| Files with a question's answer | ERT, helper fixture, `shell-composer` | — | done-unpaired | staged attachments go with a typed answer or a chosen option; with several questions, with the one at point; the card names them. A question that takes only its options takes no files. The files stay in the draft until T3 has the answer. A thread named with `@` in an answer becomes its link, as stock |
| Question rules: options only, optional, a minimum, a suggested answer, previews | ERT, helper fixture | — | done-unpaired | none of several is a choice of its own, so a stray RET does not send it |
| Option pickers hide Ultrathink and the Plan agent (`C-c C-t`, `C-c C-s`) | ERT | — | done-unpaired | stock selectableProviderOptionChoices and withoutPlanAgentOption; Ultrathink is typed in the prompt |
| A draft never launches on a replaced environment | ERT | — | done-unpaired | recheck the server after choosing a project or checkout and after typing a dispatch. Refuse a replacement at the same URL and keep the prompt. |
| Elapsed-time line, model/mode display names | shell-conversation, shell-approvals, ERT | — | done | "Worked for" (tool turns only), "You stopped after", live "Working for Ns" also while blocked; `Opus 5.5 Medium`, Supervised/Auto-accept edits/Auto/Full access |

## Composition (M2)

| Feature | Scenario / test | Shots | Status | Note |
| --- | --- | --- | --- | --- |
| `@` mentions, `/` commands, `$` skills, attachments | shell-compose | 01–03 | done | pair checked: mention and attachment on the sent prompt; chip shows `@path` (accepted); a worktree thread's mentions search its worktree (shell-lifecycle-branches) |
| `@` threads, machines, models and projects; `#` pull requests | ERT, helper, `shell-composer` (a thread) | — | done | T3's own matching and order; files come first in a word with `/` or `.`; a linked machine's threads show when T3 Shell is connected to it; a thread T3 no longer lists (settled long ago) is not offered |
| `/secret`, and a pasted key kept out of the chat | ERT, helper, `shell-composer` | — | done | T3 0.1.17 or later, on a connection that may store secrets; a pasted key holds back every way of sending until it is stored or you choose to send it as it is, also after a failed store. A key brought in with `yank-pop` or the mouse is not noticed. The value is typed or pasted, not read from a password manager; storing a pasted key also clears the prompt's undo history |
| `/clear` fresh context | shell-compose | 02 | done-unpaired | |
| Queued-prompt edit | shell-compose | 03 | done | pair checked: queued row and edit state; stock edits in place in the queue row, Emacs in the prompt with an "Editing a queued prompt" line. If T3 starts the prompt first, the edit ends: an unchanged one restores the draft, a changed one becomes the draft and the draft before it is stashed (stock drops the edit when there is a draft) |
| Attachment-only launch | shell-launch, ERT | 01 | done | stock bootstrap prompt to the provider, title "File: notes.txt", one file record; the bootstrap text is hidden in the transcript and recall, as stock |
| Launch defaults and payload (fast mode, title seed) | shell-launch | — | done-unpaired | beside a Plan thread a draft launches in Default; stock title seed; fastMode false. A draft has no web route |
| Files on steer (and follow-ups) | shell-launch | 01 | done | the steer joins the running turn with its attachment and file record |

## Lifecycle (M3)

| Feature | Scenario / test | Shots | Status | Note |
| --- | --- | --- | --- | --- |
| Fork (latest, at point), merge back, fork row | shell-lifecycle | 01 | done | fork row shows the item title ("Forked from conversation"), as stock; stock's source thread has no row for the fork; Lineage panel ≈ `C-c C-x p` |
| Side chat (`/side`, draft, mentions, references, attachment, refusals) | shell-lifecycle | 02, 04 | done | 04 Emacs-only (stock shows a toast); with text selected, `C-c C-x s` quotes it in the draft (stock cites it); `C-c C-x M` puts a summary in the parent's draft (no stock equivalent) |
| Worktree and scratch drafts, branch picker (existing, remote, linked worktree, create, remote base) | shell-lifecycle, shell-lifecycle-branches | 03, 07; branches 01–04 | done | draft shots Emacs-only (stock drafts have no route to shoot) |
| Rename, archive/restore, delete (+ shared and last worktree, declined) | shell-lifecycle, shell-lifecycle-branches | 06 | done | an archived thread ends with a notice and Unarchive; 06 pair is weak (the Emacs archived list is a minibuffer prompt, asserted not shot; web side is Settings › Archive) |
| Regenerate title | shell-lifecycle | 05 | done | |
| Rewind (cancel, keep, restore files, attachments, references, paged) | shell-lifecycle-rewind | 01, 02 | done | recalled prompt lives in the Emacs input, by design |
| Checkpoint patch, plan export (incl. paged plan) | shell-lifecycle-exports | 01, 02, 03 | done | 03 Emacs-only; plan export from a fork untested |
| Several servers | shell-environments | 01 | done | each checkout's M-x t3-shell picks its own server; header names the server ("@ second") when several are connected; replies and renames stay on their server. Pair shows the first server only: the harness web client is paired with one server, and web-screens cannot submit stock's Add environment dialog (its text click hits the trigger behind the modal) |
| Reconnect | shell-reconnect, ERT | 00–02 | done | helper killed and server restarted: the env retries by itself (`t3-shell-reconnect-delays`; `t3-shell-reconnect-now` ≈ Retry now), the open shell's thread reopens and resyncs (a turn and a rename made elsewhere while cut off appear), row data and the sidebar refresh; a prompt typed while disconnected is refused and kept. The refusal names the server and `M-x t3-shell-connections`. The shell says `⚡ ENV is reconnecting: REASON (M-x t3-shell-reconnect-now retries now)` and its header `⟳ reconnecting`, as stock's "ENV is reconnecting" banner with Retry now. Helper-kill phase Emacs-only Reconnecting all runs the servers together and leaves out those you disconnected. A prompt sent while its thread reopens waits for it, up to 15 s. |
| Stashed prompts (stock composer stash, Mod+S) | shell-stash, ERT | 01, 02 | done | `C-c M-s` stashes the prompt with its mentions, references and attachment copies (20 entries, kept on disk); on an empty prompt it restores into any shell and takes the entry out, as stock. A T3 Shell draft itself is its buffer |
| Picker: Show archived | shell-lifecycle, shell-switch-resume | 06 | done | `t3-shell-show-archived`; the `t3-shell` picker lists archived threads through "Show archived threads…" |

## Viewport (M4)

| Feature | Scenario / test | Shots | Status | Note |
| --- | --- | --- | --- | --- |
| View/compose pages, one per interaction | shell-viewport, shell-viewport-reading, ERT | 01–05 | done | `F` follows up from the minibuffer. The latest page shows thread notices and elapsed time. The composer names the action on a waiting request. |
| Shared keys and Actions | Viewport parity, child attention, links and actions ERT | — | done-unpaired | Search and copy use the visible message or thread. `C-c C-c` on a permission uses the card's own choices and server. `C-c C-a` from compose keeps the draft. `C-c M-s` restores the thread's saved entry by default. `C-c .` also opens Actions in the Git, diff, details and server views. `M-r` searches the prompts of all shells from the shell and the compose page. |

## Switcher, links, Consult (M5)

| Feature | Scenario / test | Shots | Status | Note |
| --- | --- | --- | --- | --- |
| Switcher, narrowing, jump history, Embark, previews | shell-switch, shell-switch-resume, ERT | shell-switch-resume 02 | done | paired with the stock sidebar; Consult previews show live shells only (ERT, not tried live) |
| Copy link/message/transcript, quote, reply, paste references | shell-links, ERT | 01–03 | done | reply/quote cards and thread chips open their target (RET, mouse); M-p keeps references; C-y pastes a reference with its context too, on the compose page as well; Emacs labels the reply card "↩ Replying to:"; chip has no project badge |
| Cross-server links | shell-links | — | done-unpaired | |
| Prompt links | shell-links, shell-prompt-links | prompt-links 01–02 | done | pair checked: copy-with-context names repo, provider and model; `repo=` drafts in the project whose remote matches; Claude and Codex model hints (Codex via `tests/stock/fake-codex.mjs`, stock's app-server probe), unknown-model notice |
| GitHub PR prompt links | shell-github | 01–03 | done | pair checked: fake GitHub over gh's unix socket (`fake-gh`, `fake-github.mjs`), PR from a `file://` fork; asks once, worktree on the PR head, thread linked to `example/fixture#7`, reopen without asking; header segment `#7: Fixture pull request · Open` (stock's right panel), sidebar row ` · #7` (stock's badge); prompt wording differs (Emacs names the URL) |
| HTML clipboard paste into the stock web composer | shell-prompt-links | 03–05 | done | pair checked: T3 Shell's text/html is stock's `<pre data-t3-context-fragment>`; text only stays an unresolved chip, text+HTML resolves it; a pasted mention without a record shows stock's "Unavailable context" chip (◌) in both; synthetic paste event, not the OS pasteboard |
| File links, Markdown link forms | shell-links-markdown, ERT | 01–02 | done | stock link rules, `name · Lline` file labels, thread links read as the thread title; footnotes render in place, not at the end |
| Consult previews and line search (`t3-shell-consult`) | shell-viewport, ERT | 05 | done | a live Consult session in the tty run (`T3_TEST_CONSULT_PATH`) narrows by typed input, previews and lands on folded text on another page; without Consult the scenario stubs `completing-read` |
| Org links and bookmarks | ERT, shell-links | — | done-unpaired | `t3-shell:THREAD?env=ENV&message=MSG`; bookmark by env id, then server URL |

## Sidebar (M6)

| Feature | Scenario / test | Shots | Status | Note |
| --- | --- | --- | --- | --- |
| Sections, attention, open/peek, marks, pin, settle, snooze, unread, rename, archive, delete, undo | shell-sidebar | 01–04 | done | Checked: Approval/Done labels, compact settled/snoozed rows, `1h` to wake, "No threads yet". The screenshot uses the split layout. Inbox combines these sections. Both layouts keep the status glyph and detail line and hide empty sections. |
| Working shelf, presets, bulk wake/snooze/unpin/retitle, Woke | shell-sidebar-shelf | 01–04 | done | Checked: Working shelf and label, Snoozed order and `1h`, Woke, retitled titles. Shelf off: `t3-shell-working-shelf` (stock setting) passes `workingShelf`; the off case has no stock run |
| Early wake, child attention, child wake, Dismiss Woke | shell-sidebar-attention | 01–03 | done | Checked: Failed while unseen then none, Input on the parent only, Snoozed Unrelated. By design: side chats listed under parents; `shell-thread-actions` jumps to the thread that asks, then to the unread one |
| Nested subagent attention (T3 `delegate_task` children) | shell-subagent-attention, ERT | 01–02 | done | pair checked: a grandchild's approval flags child and parent ("Subagent needs approval"), answered from the parent's "Approval needed from Child B" card; a question flags no one, as stock; card at the end of the transcript, stock's in the composer |
| Delegated attention across linked servers (`delegatedFrom`) | shell-delegated-attention, ERT | 01–02 | done | pair checked (the web client adds the peer through stock's Add environment): delegator flagged, answer the peer task from its card, project index shows Attention; the task's header says "Delegated from" with `C-c C-x p` to the delegator; stock's sidebar lists only the delegator, Emacs nests the task |
| Auto-settle | shell-sidebar-rows | — | done-unpaired | thread menu state; no visible web change |
| Project filter from a row, find from a row | shell-sidebar-rows | 01, 02 | done | group names (octocat/Spoon-Knife) agree; filter shot Emacs-only (stock uses a context menu); project settings from a row open |
| Fork rows from the list | shell-sidebar-rows | 05 | done | fork row listed in both; RET opens, `^` opens the source |
| Peek reply/allow/answer, jump-by-key, dispatch, filter DSL, mode-line count, worktree removal | shell-sidebar-rows, ERT | 03–05 | done-unpaired | Emacs-only surfaces; pairs show the same labels; peek leaves the thread unread on the server |

## Projects (M6)

| Feature | Scenario / test | Shots | Status | Note |
| --- | --- | --- | --- | --- |
| Index, groups across servers, checkouts, activity, scoped list, paging, search, new, order, default project, member-name filter | shell-projects | 01–05 | done | checked: group names match stock (`octocat/Spoon-Knife`, `Spoon group`); the web client sees only the main server, and its project filter is a menu, so 02 pairs the scoped list with the unfiltered sidebar |
| Import native sessions (Claude, Codex) | shell-import, shell-import-codex | 01; codex 01 | done | pair checked: same history; header says `settled` as stock's "Settled just now"; Codex rollout files import with no Codex account; the header shows stock's composer model fallback (Fake Codex Main for an uncatalogued stored model) |
| ACP registry sessions: list, import, reopen, delete (`i`, `C-u i` in the project index) | shell-acp, t3-shell-acp-unit | 00–03 | done | pair checked against stock's provider settings "Native sessions": same sessions, Import/Imported state, deletion; `tests/stock/stub-acp.mjs` is a local ACP agent; Emacs also shows the session directory |
| Shared settings editor, settings header, whole-group preflight, removal | shell-projects-settings (+ read-only variant) | 01–03, ro 01–02 | done | JSON editor by design (web: settings form); read-only server refuses before any write |
| Scope of several groups, clone, create/browse, copy path | shell-projects-manage | 01–03 | done | |
| Hosted clone (`H`) | shell-github | 04 | done | pair checked: only signed-in hosts offered, lookup on the fake GitHub, `file://` clone, project listed; stock shows GitHub authenticated and its clone toast |

## Recall, queue, status (M7)

| Feature | Scenario / test | Shots | Status | Note |
| --- | --- | --- | --- | --- |
| Recall across servers, prompt recall, reader view | shell-recall, shell-recall-servers | shell-recall-servers 01, 02 | done | reader: whole server transcript, clean view, n/p N/P ] [, Markdown export on demand; `C-c /` finds a message in a shell or view page, with next and previous match commands |
| Queue picker | shell-recall, shell-queue-held, ERT | shell-queue-held 01, 02 | done | Start when idle, Steer during a turn. Removing one or all asks first. Resume queue starts a held queue in order. |
| Queue reorder | ERT, shell-thread-state, helper fixture `thread-state` | — | done-unpaired | `M-<up>` and `M-<down>` or the arrow buttons on a queued prompt, and move up / move down in the queue picker, as `QueuedRunsControl.tsx`. Point stays on the prompt. |
| Program status (OSC 7501) | shell-recall, shell-recall-status | shell-recall-status 01, 02 | done | blocked (permission) and error on stock; question-blocked untested (fake provider); Rex terminal itself not run |
| Resume annotations in the `t3-shell` picker | shell-switch-resume, ERT | shell-switch-resume 01 | done | Live/Resumable · provider · model · first message · age; archived threads inline |

## Outside T3 Shell's scope

Which files of a pull request were viewed stays in T3 Code. Workflow definitions open as files; T3's
editor for them is not here.

Emacs manages appearance and keybindings. T3 Code handles secret stores,
making and ending guest links, devices, mobile notifications and the background service.
The Emacs workflows bridge Ghostel to T3 Code's server PTY when Ghostel is installed
(falling back to an Emacs `shell`), open browser previews and signed file-asset previews in
the system browser, open and edit remote unmapped text files via T3 Code's file RPCs,
and record dictation with a local program. `t3-shell-browser-watch` shows an agent's
browser tab as a live picture, whether T3's headless browser or the desktop app draws the tab;
clicking, typing and navigating in it stay in T3 Code. T3 Shell does not embed T3's desktop
terminal UI, browser, or speech engine; the server transcribes.
