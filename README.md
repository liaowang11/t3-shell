<h1 align="center">T3 Shell</h1>

<p align="center"><b>T3 Code's coding-agent threads, in Emacs buffers.</b></p>

<p align="center">
  An unofficial Emacs frontend for the stock <a href="https://github.com/pingdotgg/t3code">T3 Code</a> server.<br>
  No Electron, no browser: every thread is a buffer, and every server is just a URL and a token.
</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a> ·
  <a href="#use">Use</a> ·
  <a href="#keys">Keys</a> ·
  <a href="docs/T3-SHELL-PARITY.md">Parity ledger</a> ·
  <a href="docs/DESIGN.md">Design</a>
</p>

<p align="center">
  <img alt="Emacs 30.1+" src="https://img.shields.io/badge/Emacs-30.1%2B-7F5AB6?logo=gnuemacs&logoColor=white">
  <img alt="Node 24.10+" src="https://img.shields.io/badge/Node-24.10%2B-339933?logo=nodedotjs&logoColor=white">
  <img alt="T3 Code source pin v0.1.18" src="https://img.shields.io/badge/T3%20Code%20source%20pin-v0.1.18-111111">
  <img alt="Status: pre-release" src="https://img.shields.io/badge/status-pre--release-orange">
</p>

<p align="center">
  <img src="docs/screenshots/parity/shell-sidebar/01-sidebar.png" width="100%" alt="T3 Shell in Emacs: the thread sidebar on the left groups threads under Needs input and Completed; the shell on the right shows a Claude thread waiting on a tool-permission card with View, Allow, Always Allow and Reject buttons">
</p>

T3 Code runs the coding agents on your machine (Claude Code, Codex, ACP agents and more) and serves their threads to any client. T3 Shell is one of those clients. Each thread gets a shell-like buffer in the style of [agent-shell](https://github.com/xenodium/agent-shell): the transcript scrolls above a persistent `T3>` prompt, tool calls fold into fragments, and approvals, questions and queued prompts appear inline. A sidebar sorts every thread by what it needs from you.

The desktop app, the web app and T3 Shell read the same server, so a thread started in one is live in the others.

## What you get

- **A shell per thread.** Send, steer a busy run, queue behind it, stop it. Pick the model, effort, permissions and interaction mode from the header. Complete `@files`, `/commands` and skills. Attach files and pasted images.
- **Requests inline.** Approve, decline or always allow a tool call with one key, or type feedback to decline. Answer agent questions with digits, several on one card too. A subagent's approval surfaces in its parent's shell. Requests for a secret, a link or a move to another machine, a report to the T3 team, or a sign-in to an MCP server get their own cards.
- **A shared inbox.** Named groups, pinned threads, optional Working, Snoozed and Settled across all connected servers. Switch to separate Needs input and Completed sections with `V`. Expand children with `TAB`. Mark rows for bulk pin, settle, snooze, archive or delete. Undo settling, snoozing, unpinning or archiving within 5 seconds; deleting is permanent.
- **Thread details.** Follow tasks, context use and subagents in a side window. Open a shell, run project scripts or preview a development server from the thread’s checkout.
- **Server dashboards.** Review Git changes, comment on a diff for the agent, and review pull requests and issues. Inspect usage, manage scheduled tasks and edit provider and project defaults.
- **Thread lifecycle.** Fork at any message, open side chats and merge back, rewind (with or without file restore), switch branches and worktrees, export a checkpoint patch or plan.
- **Projects and history.** Every project and checkout on every connected server. Add, clone (by URL or from GitHub), import Claude, Codex and ACP sessions. Search message history across threads and servers; read a thread without opening it.
- **Emacs-native.** Org links and bookmarks to threads and messages, a page-per-interaction viewport, a jump history, Consult and Embark integration, and OSC program status for terminal hosts.
- **Several servers at once.** A laptop, a dev box and a cloud machine in one sidebar. Each operation goes to the server that owns the thread.

## How it works

```text
Emacs (t3-shell*.el) ⇄ JSON lines on stdin/stdout ⇄ helper (Node, dist/helper.mjs)
                                                       ⇄ Effect RPC over WebSocket + HTTP ⇄ stock T3 server
```

T3 stays authoritative for identity, permissions, Git, provider execution and file access. The helper speaks T3's own protocol, using its pinned RPC contracts and thread projection reducer, so T3 Shell shows what the server shows. Tokens go to the helper on private stdin, never on a command line or in a URL. More in [docs/DESIGN.md](docs/DESIGN.md).

## Status

This checkout builds against **T3 Code v0.1.18** (`54edf6a`), as recorded in [`t3code.lock.json`](t3code.lock.json). It works with servers from v0.1.11 on; an action that needs a newer server says which version. A daily job also builds the helper against the newest stable release and nightly. The [parity ledger](docs/T3-SHELL-PARITY.md) distinguishes stock-server scenarios from unit tests and lists the desktop features that use Emacs equivalents. Older screenshots show the split sidebar layout.

Use the helper from the same checkout as the Emacs package. Available operations depend on server capabilities, account permissions and tracker access. [T3 Connect](#t3-connect) lists your machines, but each needs one pairing code.

T3 Shell is released on GitHub (`liaowang11/t3-shell`) with prebuilt helper binaries for each release tag.

## Install

Requirements: Emacs 30.1+, Node 24.10+ on the Emacs machine, and a T3 Code server you can reach. For source builds, start with the T3 release in `t3code.lock.json`; the dependency script selects pnpm from that upstream checkout. Linux and macOS are tested; Windows is untested.

### 1 · Install T3 Shell in Emacs

#### Doom Emacs

In `packages.el`:

```elisp
(package! t3-shell
  :recipe (:host github :repo "liaowang11/t3-shell"))
```

In `config.el`:

```elisp
(use-package! t3-shell
  :config
  (t3-shell-setup)
  (setq t3-shell-servers
        '((:url "http://127.0.0.1:3773" :name "local"
           :token-file "~/.config/t3/local.token"))))
```

#### `straight.el` / `use-package`

```elisp
(use-package t3-shell
  :straight (:host github :repo "liaowang11/t3-shell")
  :config
  (t3-shell-setup)
  (setq t3-shell-servers
        '((:url "http://127.0.0.1:3773" :name "local"
           :token-file "~/.config/t3/local.token"))))
```

#### From a local checkout

```elisp
(add-to-list 'load-path "/path/to/t3-shell")
(require 't3-shell)
(t3-shell-setup)
(setq t3-shell-servers
      '((:url "http://127.0.0.1:3773" :name "local"
         :token-file "~/.config/t3/local.token")))
```

`:token` may be a function that returns a token instead of `:token-file`. T3 Shell refreshes the token from its configured source when reconnecting.

Alternatively, use renewable pairing with a server that advertises access-token renewal. Bearer-token authentication remains available.

Use a one-time pairing link to establish the renewable credential:

```elisp
(:url "http://my-box.tailnet.ts.net:3773" :name "box"
 :auth pairing
 :allow-http t
 ;; Optional label shown in `t3 auth session list' and Desktop Sharing & access:
 ;; :client-label "Emacs"
 )
```

Then run `M-x t3-shell-pair` once and paste a pairing link (direct, hosted, or `t3code://pair?...`) or enter the server and one-time code. T3 Shell stores a persisted per-environment P-256 proof key and renewable credential under `t3-shell-auth-directory` (default `auth/` inside `t3-shell-helper-directory`), renews short-lived 1-hour access tokens automatically across the server's 30-day sliding window without dropping the connection, and prompts you to re-pair if the session is revoked or expires after 30 days offline. Use `M-x t3-shell-unpair` to disconnect and delete the stored key and session for a server.

Run `M-x t3-shell-connect` and choose a configured server or accept **All configured servers**. Configured servers use their saved authentication settings. Choose **Other server…** to enter details for an unlisted server. `M-x t3-shell-connect-configured` starts the batch directly. Connections run independently in the background, and the sidebar and project index update as each server comes online.

Remote servers require HTTPS by default. For a direct Tailscale IP or MagicDNS connection (`:auth bearer` or `:auth pairing`), add `:allow-http t` to the individual entry for the verified Tailnet address:

```elisp
(:url "http://100.64.0.10:3773" :name "tailnet-server"
 :token-file "~/.config/t3/tailnet-server.token" :allow-http t)
```

Plain HTTP carries credentials or WebSocket tickets without TLS server identity checks. Use `:allow-http t` only over a trusted encrypted route (such as Tailscale WireGuard). T3 Shell checks `:allow-http t` against the configured origin (scheme, host and port) before every pairing or connection attempt, and pins the server's `environmentId` when paired.

#### A host that you reach over SSH

`M-x t3-shell-connect-ssh` takes a host as you would give it to `ssh`: an alias of `~/.ssh/config`, a host name or `USER@HOST:PORT`. T3 Shell finds the T3 server there or starts the T3 Code that is installed, forwards a local port to it and pairs by itself. If T3 Code is missing, it asks before it downloads it to `~/.t3/runtime` on that host. The connection returns by itself when the network does.

It runs the system's `ssh`, so keys, agents and jump hosts work as in a terminal. It never asks for an SSH password: load your key with `ssh-add`, and accept a new host's key once in a terminal. For a host with a second factor, turn on `ControlMaster` for it in `~/.ssh/config` and sign in once in a terminal.

To have the host in every session, add its address:

```elisp
(:url "ssh://build-box" :name "build box")
```

Pages of a development server on that host open through a forwarded port. The server goes on when you disconnect. `M-x t3-shell-ssh-stop-server` stops one that T3 Shell started.

### 2 · Get the Node helper

By default, T3 Shell looks for the helper in this order:

1. `t3-shell-helper-command` (when customized)
2. `t3-shell-helper` on `PATH`
3. A locally built `dist/helper.mjs` beside `t3-shell-client.el`
4. A cached helper provisioned in `t3-shell-helper-directory` by `M-x t3-shell-install-helper`, `M-x t3-shell-build-helper`, or automatic installation

Each built helper writes `helper.meta.json` alongside `helper.mjs`, recording its protocol version, upstream `t3CodeRev`, and SHA-256 `helperSourceHash` across all helper build inputs. When connecting, T3 Shell compares managed helpers against this metadata and checks for staleness or checkout hash drift.

Control automatic installation and updates with `t3-shell-auto-install-helper`:

- `'ask` (default) — prompt whether to download, build from source, or keep/skip when the managed helper is missing or stale
- `'download` (or `t`) — automatically download a SHA-256-verified prebuilt helper
- `'build` — automatically build locally from source via `scripts/build-helper`
- `'auto` — download a compatible prebuilt helper first, falling back to building from source
- `nil` — never auto-install; run `M-x t3-shell-install-helper` or `M-x t3-shell-build-helper` manually

`t3-shell-install-helper` downloads `helper.mjs`, `helper.meta.json`, `T3-LICENSE`, and `SHA256SUMS` from the matching release tag (`v<t3-shell-version>`) and falls back to the rolling `helper-latest` prerelease when no matching version tag exists or that release is too old for this checkout. After building or installing a new helper while connected, run `M-x t3-shell-restart-helpers` (or reconnect) to switch live helper processes.

To build manually into `t3-shell-helper-directory`, run `M-x t3-shell-build-helper` or invoke the self-contained build script (`scripts/build-helper`), which caches the pinned `t3code` checkout and `esbuild` under `$XDG_CACHE_HOME/t3-shell` (`~/.cache/t3-shell`) without touching package-manager files:

```sh
cd /path/to/t3-shell
./scripts/build-helper          # writes dist/helper.mjs and dist/helper.meta.json
```

Or build `dist/helper.mjs` directly against any checked-out upstream directory:

```sh
cd /path/to/t3-shell
git clone --depth 1 --branch v0.1.18 https://github.com/pingdotgg/t3code.git /path/to/t3code
scripts/install-t3-runtime /path/to/t3code
npm ci
npm run typecheck -- /path/to/t3code
npm run build -- /path/to/t3code      # writes dist/helper.mjs
```

If a different `t3-shell-helper` on `PATH` would take precedence, select your just-built helper explicitly and reconnect:

```elisp
(setq t3-shell-helper-command '("node" "/absolute/path/to/t3-shell/dist/helper.mjs"))
```

After connecting, `M-x t3-shell-helper-info` shows the running helper’s version and upstream revision. When the checkout lock is available, T3 Shell reports a mismatch, even if the package version is the same. Explicit overrides remain possible.

The build refuses any other T3 Code revision (pass `--allow-mismatch` only in a disposable checkout when testing another revision). The helper runs under plain Node; it does not load Electron, React or a DOM.

### 3 · Start a server and pair or issue a token

If you already have a running T3 server, use that environment rather than starting another one. To start a fresh local server against the current source pin, with a provider already signed in on that machine:

```sh
npx --yes t3@0.1.18 --no-browser --host 127.0.0.1 --port 3773 \
  --auto-bootstrap-project-from-cwd /path/to/project
```

For renewable pairing (`:auth pairing`), create a one-time pairing link (`t3 pair`, `t3 auth pairing create --base-dir ... --base-url ...`, or Desktop **Settings → Sharing & access** — startup administrative links do not renew past 1 hour), then run `M-x t3-shell-pair` in Emacs.

Or for bearer auth, issue a short-lived client token in another terminal on the same host (pass `--base-dir` too if the server uses one):

```sh
(umask 077 && mkdir -p ~/.config/t3 &&
 npx --yes t3@0.1.18 auth session issue --scope orchestration:read \
   --scope orchestration:operate --ttl 1h --token-only > ~/.config/t3/local.token)
```

> [!WARNING]
> Treat the token like a password. It can operate every thread on that server, not only one project. Keep HTTPS for remote servers unless you have explicitly opted in over a trusted encrypted route.

Optional integrations (opt-in):

- `(t3-shell-program-status-mode 1)` — emit OSC 7501 status reports for Rex terminals.
- `(t3-shell-sidebar-mode-line-mode 1)` — show pending attention count in `global-mode-string`.
- `(setopt t3-shell-notify-function #'t3-shell-notify-desktop)` — T3 Shell tells you in the echo area when a thread you are not looking at needs you or finishes. This sends a desktop notification instead; `nil` turns it off, and your own function gets the text.
- `(desktop-save-mode 1)` — thread shells open when Emacs exits come back in their windows. Each loads its thread when its server connects. Shells can be bookmarked too.
- `(add-to-list 'consult-buffer-sources 't3-shell-consult-buffer-source 'append)` — narrow T3 Shell buffers under `consult-buffer` with `3`.
- [`pele-native`](https://github.com/LuciusChen/pele.el) on `load-path` — draw Mermaid diagrams as SVG; `omp` on `PATH` draws them as text otherwise.

#### T3 Connect

If your machines are linked to a T3 Connect account, T3 Shell can list them, so you do not type their addresses:

```elisp
(setopt t3-shell-t3-connect-client-id "YOUR-CLIENT-ID")
```

There is no default client id: T3 has not said yet whether other clients may use its own. [This discussion](https://github.com/pingdotgg/t3code/discussions/67603) asks for that. `t3-shell-t3-connect-issuer` and `t3-shell-t3-connect-relay-url` name the sign-in server and the relay.

In **T3 Connections**, press `s` (`M-x t3-shell-t3-connect-sign-in`) to see a code. `RET` on its line opens the page to enter it on; another device works too. Your machines are listed below the servers. `RET` connects to one that is paired; for any other it first asks for one pairing code, which you make on that machine with `t3 pair` or in T3 Code under **Settings → Sharing & access**. `M-x t3-shell-t3-connect-sign-out` forgets the sign-in; paired machines stay paired.

The code is needed because T3 Connect opens a machine only for T3's own apps: its relay refuses the kind of sign-in that a program such as Emacs gets. You need it once for each machine. To connect to a machine when Emacs starts, add its address to `t3-shell-servers`.

The sign-in is kept in a private file in `t3-shell-auth-directory`, beside the pairing credentials.

## Use

1. **Connect.** Open the sidebar or Projects and press `@` for **T3 Connections**. Choose a server with `RET` for the available actions, or choose **Connect or pair…** for a new address. Opening either view does not connect automatically. `M-x t3-shell` without a connected server offers the same choices and then opens the shell.
2. **Choose where work runs.** In a project, run `M-x t3-shell` to resume or start; use `C-u M-x t3-shell` for a new draft. Check the server, project and checkout in the header before sending. For parallel edits, choose a new worktree with `C-c C-x b`.
3. **Find the next action.** Press `C-c .` in the shell, either viewport, sidebar or Projects to open **T3 Actions**. It also works in the Git, diff, details, pull request, usage, settings and task views; those of a thread offer that thread’s actions. The menu names what each choice does, including steering a running turn, queuing a new prompt, opening a waiting thread and reading a transcript without editing. Existing shortcuts still work.
4. **Review and finish.** In the thread shell, `C-c C-x v` opens **Review work** for the current server and checkout. Inspect working-tree changes, a recorded checkpoint or a linked PR. The worktree cleanup check is read-only. Then settle the thread with `C-c C-x e`, snooze it with `C-c C-x z` or archive it with `C-c C-x a`; the next thread in the sidebar's order takes its place. Review branch/PR merge state and ignored files on the owning server before removing a checkout. Sending fork context back to a conversation does not merge Git changes.

| Command | Action |
| --- | --- |
| `M-x t3-shell` | Open a shell for the current directory's project. `C-u` starts a new thread and asks for the project when none holds the directory; `C-u C-u` picks one. `t3-shell-session-strategy` sets the default. The picker's prompt names the server and project. When no project holds the directory, the prompt and the new draft say so; `C-c C-x t` changes the destination. |
| `M-x t3-shell-toggle` | Hide the shell on this frame, or show this project's most recent one. |
| `M-x t3-shell-sidebar` | Your threads in T3's order: pinned (`⚲`), active, Working, Snoozed and Settled. `V` splits the active threads into Needs input and Completed. `W` toggles Working. `=` switches to projects. A server that is not ready while another is connected is listed at the top with its state (`RET` retries, connects or pairs), and the header counts it as offline; the mode-line count adds it unless you left that server disconnected. |
| `M-x t3-shell-pull-requests`, `M-x t3-shell-issues` | Browse one server’s projects, search with `/`, filter with `f` (issues also by label, assignee and sort order, pull requests by author, label, draft, review and checks; the header line names those) and page with `]` or `RET` on the last line. `S` shows another server’s list. Open details with `RET` and the web page with `b`. In details, `c` writes a comment in a buffer (`C-c C-c` posts after a confirmation, `C-c C-k` cancels) that stays until the server accepts it, and `s` changes the state after a confirmation. Merging requires the reviewed head commit. |
| The page of a pull request | `d` shows the files changed; `RET` on a review thread goes to its line there. `r` replies to the thread at point, `x` resolves or reopens it, `e` edits your comment at point or the title and description. In the files changed, `c` comments on the line or region, `x` takes a comment away and `RET` visits the line in a checkout on this machine. Those comments stay on this machine, also when you quit Emacs, until `C-c C-c` submits them as one review: comment, approve or request changes. `C-c .` has the rest: ask an agent about it, let one fix failing checks and review comments or resolve conflicts, check it out, change reviewers and labels, and, with `s`, auto-merge, update, revert and more. Work for an agent is written in a draft, and nothing is sent until you send it. |
| `M-x t3-shell-thread-pull-requests` | List the pull requests this thread is linked to and read, watch or unlink one, or link another by its URL or number. While one is watched, T3 tells the agent when its checks finish, someone comments or it conflicts. |
| The page of an issue | It lists the pull requests that close it and the threads that work on it; `RET` opens one. `e` edits the title and text. `C-c .` changes labels and assignees, links the issue to a thread, and starts work on it: a new draft in the issue's project with a prompt you can change, linked to the issue once you send it. |
| `M-x t3-shell-thread-issues` | List the issues this thread is linked to and read or unlink one, or link another by its URL or number. |
| `M-x t3-shell-subagents` | Inspect child threads and provider-native tasks. `RET` opens the selected child on its own server, `s` asks before stopping a running agent. |
| `M-x t3-shell-scheduled-tasks` | List tasks, with times in the server’s time zone. `c` creates a disabled draft, `RET` edits JSON, `C-c C-c` confirms a save. Toggle with `e`, run now with `r`, delete with `D` or open the task’s thread with `o`. For a webhook task, `w` copies its URL. The URL is a password, so T3 Shell does not show it. The buttons on the row renew the URL and list recent requests. |
| `M-x t3-shell-workflows` | Follow T3’s workflow runs (T3 Settings, Labs, Workflows), those that wait for you first. `RET` shows a run’s steps and opens an agent’s thread or a definition, `a` answers a question, `r` resumes a paused run, `x` cancels one after asking, `^` goes back. |
| `M-x t3-shell-project-scripts` | Add or edit scripts for the selected project. Confirm the displayed command and checkout to run a script in an Emacs compilation buffer. |
| `M-x t3-shell-browser` | Open a script preview or discovered development server in the system browser. For a remote loopback address, supply a reachable or forwarded URL; a host connected over SSH needs none. `C-u` skips discovery. |
| `M-x t3-shell-stop-dev-server` | Stop a development server that this thread started, after asking. |
| `M-x t3-shell-browser-watch` | Watch the browser tab that the thread's agent has open, as a live picture in a buffer. The header names the page, its address, the connection and who has control. It only watches: nothing you do there reaches the page. `t` switches tabs, `g` reconnects, `o` opens the page in the system browser, `w` copies its address, `q` closes. It follows a popup and returns when that closes. Pictures stop while no window shows the buffer. `t3-shell-browser-watch-frame-rate` (10 a second) and `t3-shell-browser-watch-max-size` (2560 pixels) limit them. In a terminal frame it opens the page in the system browser. Works with T3 Code 0.1.11 and later; versions up to 0.1.14 do not say what opened a popup, so choose it with `t`. |
| `M-x t3-shell-terminal` | Open or reuse a Ghostel buffer bridged to T3 Code's server PTY for the current thread (`C-u` opens another terminal; `t3-shell-terminal-clear`, `-restart`, and `-close` via `M-x` or `C-c .`), falling back to an Emacs `shell` when Ghostel or bridge support is unavailable (`t3-shell-terminal-backend`). When an installed Ghostel is too old or lacks its module, the echo area says so. Fallback shells use `t3-shell-remote-file-name-function` with path `.`. |
| `M-x t3-shell-find-file`, `t3-shell-search-files` | Find a file of the thread's or project's checkout, or search the text of its files (`C-u` for a regexp). A checkout that Emacs can reach uses Emacs's own project commands. On another server T3 completes and searches there; `next-error` visits the matches, and the file opens as [below](#files-on-another-server). |
| `M-x t3-shell-settings` | Choose a server. `RET` confirms a change to one provider or preference, including default models, worktrees and automatic settling. An MCP server that did not start, or needs a sign-in, is listed under its provider; `RET` there signs in. `r` refreshes a provider, `C` opens Emacs customization. A provider that is not signed in says so and has a button: it opens the page, and the row under the provider shows what to do next, such as a code to enter or to paste. `s` signs in, `S` signs out for every client of that server. A shell whose provider cannot start links here. A provider that has an update, or that T3 can install, says so: `u` updates or installs it with progress and cancels it; `M-x t3-shell-settings-remove-provider` removes what T3 installed. |
| `M-x t3-shell-usage` | Usage and account limits for a selected server. `d` switches between day and model (the costliest first), `r` changes the date range. Point at a token count for the exact number. A plus sign marks partial pricing. The limits include the accounts of the server's pooled usage sources. An account with banked reset credits has a button that spends one, and a provider T3 may not read yet has **Allow**; both ask first. |
| `M-x t3-shell-projects-index` | Projects and checkouts on every connected server. `a` adds a folder, `C` clones by URL, `H` clones from a signed-in host such as GitHub, `I` imports Claude and Codex sessions, `i` lists and imports an ACP agent's sessions (`C-u i` deletes one), `S` edits project settings. `c` starts a thread in the project at point, `f` or `/` filters, `n`/`p` move. |
| `M-x t3-shell-switch`, `t3-shell-jump-back`/`-forward` | Switch threads with completion; move through jump history. |
| `M-x t3-shell-sidebar-jump-to-attention` | Open the thread that most needs you: waiting on an answer first, then a server’s waiting workflow runs, then an unread finished turn. Skips the thread you are in, so repeating it moves on; `C-u` shows it in another window. |
| `M-x t3-shell-recall`, `t3-shell-recall-read` | Search message history across threads and servers; read a thread without opening its shell. |
| `M-x t3-shell-pair`, `t3-shell-unpair` | Pair (or re-pair) a server using a one-time pairing link or code; remove stored pairing credentials after a confirmation (only paired servers are offered). |
| `M-x t3-shell-connect-ssh` | Connect to the T3 server on an SSH host, starting it if need be. |
| `M-x t3-shell-mcp-servers` | The MCP servers that every agent on a T3 server gets, and those your agents have in their own configs. `c` adds one by command or address; `RET` signs in or out, turns one on or off, changes its address, command, variables or headers, removes it, or imports one from an agent. Secret values are read without showing them. |
| `M-x t3-shell-access` | Who can connect to a T3 server. `c` creates a pairing link with the permissions you choose and puts it in the kill ring; the server decides how long it lasts. `RET` revokes a client or a link. Also lists the machines the server is linked to: link another by address and pairing code, unlink one, or connect Emacs to it without a code. |
| `M-x t3-shell-connections` | Check each server, connect, retry, pair, disconnect, unpair or inspect diagnostics. `s` signs in to [T3 Connect](#t3-connect), whose machines are then listed too. A connected server shows its T3 version and a newer release; `RET` lists the row's actions, among them `Update`, which asks first because the server restarts. `n`/`p` move, `g` refreshes. `M-x t3-shell-update-server` updates the current buffer's server. |
| `M-x t3-shell-actions` | Discover the available actions for this view (`C-c .`), grouped as This turn, This thread, This page, This pull request, This issue, Project and model, Workspace, Copy and link, and Go elsewhere. The sidebar lists bulk actions separately under Marked threads. Entries show their keys when bound here. |
| `M-x t3-shell-git` | Review Git status on the thread’s server. `d` or `RET` shows the diff from the file at point on, `m`, `u`, `U` and `t` mark, unmark, unmark all and toggle marks as in Dired, `b` opens the pull request in the browser, `a` chooses an action. A commit message is written in a buffer: `C-c C-c` commits, `C-c C-k` cancels. Confirm the selected action, including any combined commit, push and PR steps. Push alone publishes existing commits and keeps uncommitted changes in the checkout. In a folder without a repository `a` initializes Git; for a repository without a remote it can publish it: it asks for the host if there are several, the owner and name and who can see it, and confirms before it creates anything. |
| `M-x t3-shell-review-work` | Review uncommitted changes, changes since the base branch or another branch, one commit of the branch, and the thread's pull request (`C-c C-x v`). In a diff, `n`/`p` move by hunk, `N`/`P` by file and `M-g f` to a named file, `RET` opens the changed line and `g` reads the diff again. `i` hides or shows changes of whitespace alone, `t` test files, and `B` chooses the base branch; the header says what is hidden. `c` puts a comment on the line or region, with its file, lines and diff, in the thread's draft; several comments add up, and nothing is sent until you send the draft. In Evil use `TAB`/`S-TAB` for hunks and `]]`/`[[` for files. |
| `M-x t3-shell-reconnect-now` | Retry a disconnected server now instead of waiting for backoff. With several down, **All servers in use** retries each of them, except those you disconnected. |

Prefix arguments mean the same thing across commands that act on a server: with several connected, a command uses the server of the current buffer (thread, sidebar row, project or dashboard) and `C-u` asks which one. Commands that open a thread (`t3-shell-switch`, the jump commands) show it in another window with `C-u`.

<table>
<tr>
<td width="50%"><img src="docs/screenshots/parity/shell-two-threads/04-fragment.png" alt="A finished turn: folded command fragment, Worked for 3.3s, and a changed-files summary"></td>
<td width="50%"><img src="docs/screenshots/parity/shell-conversation/01-question.png" alt="An agent question inline in the shell: numbered options with Answer and Dismiss buttons"></td>
</tr>
<tr>
<td align="center"><sub>A finished turn: folded tool call, changed files</sub></td>
<td align="center"><sub>An agent question, answered with a digit</sub></td>
</tr>
</table>

In the shell or viewport, press `RET` on **Worked for…** to see a completed
turn's tool calls, plan updates and progress messages. Use `RET` again on a
group or command for more detail. T3 sends a command's output or an edit's
diff only when you open it, so a line says so until it arrives; searches in the
buffer cover what has arrived. A `◐` marks mixed outcomes. For example,
a failed command and a successful retry show both exit codes when expanded.
Markdown `<details>` sections use the same controls. Completed activity rows
use the dim `t3-shell-activity-settled` face; failures keep their emphasis.
Viewport pages indent the prompt and response two columns with display
properties, so copied text has no added spaces. The sent prompt uses the
`t3-shell-viewport-prompt` face. The viewport's header line shows the page
kind, where the thread runs (as `To:` on the compose page), its title, the
model and permissions, the status, and the page position (such as `27/27`).
The status and position stay visible when the window is narrow: the title is
cut first, and a view page hides the project before its settings. Set
`t3-shell-viewport-key-hints` to t to add key hints that follow the page
(reading, composing, a pending request, a running turn) and show the keys as
your bindings and Evil leave them; they are off by default. The compose page
names its submit key while there is room.

Tables fit the narrowest window showing the buffer. Very narrow windows show
each row as labeled values. Use `M-x t3-shell-copy-block` inside a table to
copy its unwrapped contents as Markdown, or add `C-u` for CSV.

Images and closed ```` ```mermaid ```` fences show inline in graphic frames;
the `🖼 label` link or the source stays underneath, and a tty shows that text.
Images come from workspace files (local, mapped, or through T3's asset URLs on
a remote server) and sent image attachments. Web images are fetched only with
`t3-shell-figures-web-images`. Mermaid uses `pele-native` for SVG when it
loads, else `t3-shell-figures-mermaid-program` (`omp figure mermaid`) for text
art, else the source. `C-c M-f` (`t3-shell-figures-toggle`) switches a figure
to its source and back in the current buffer. `t3-shell-copy-block` still
copies Mermaid source. `C-c C-l` (`g` on a viewport page) reads the images again.
`M-x t3-shell-figures-clear-cache` forgets drawn figures and failures. See
`M-x customize-group RET t3-shell-figures` for sizes, timeouts and programs.

`M-x t3-shell-insert-context`, from any other buffer, puts what you are
looking at in a thread's draft: the marked files in Dired, the active region,
the Flymake or Flycheck errors at point, or else the current line. A file is
named by its path in the checkout; a region of a compilation or shell buffer is
quoted. Nothing is sent: go on typing and press `RET`. Change what it looks at,
or add a function of your own, with `t3-shell-context-sources`.

The only open shell of this checkout takes the text. When there are several, or
the thread's checkout is on another machine, you choose the thread; the last one
you used in this checkout comes first. When no shell is open, a new draft starts
in the T3 project that holds the directory. `M-x t3-shell-stage-region` does the
same for just a region, and `M-x t3-shell-send-region` sends one at once to an
empty draft. T3 Shell binds no global keys; see
[the command map](#keys-from-any-buffer) for one prefix that holds them all.

`RET` or a click on a file link opens that file; a file name in an Edit row
opens it at the change, and one on the changed-files card opens its part of
the turn's diff, where `RET` goes on to the source line.
On a remote server, strict in-workspace absolute links (including `file:///`
URLs) are relativized against the thread's workspace before checking your
local mapping. Set `t3-shell-remote-file-name-function` to a function of
`(env workspace path)` that returns the corresponding absolute local or TRAMP
file name, or nil for an unmapped checkout. The mapper receives only a decoded
workspace-relative path, with no `..` components in either slash style; UNC
paths, non-empty-host `file://` URLs, editor URLs and other custom schemes are
blocked. Choose the trusted checkout in the mapper; do not URL-decode the
path again.

When the connected helper supports remote file access (`remoteFileAccess`),
`RET` opens previewable extensions (`t3-shell-remote-browser-preview-extensions`,
such as HTML, PDF, images, audio and video) in your system browser via a
short-lived same-origin `/api/assets/...` URL (falling back to any mapped
file on failure), opens mapped workspace files in Emacs, and opens unmapped
workspace files or safe remote host paths (`/tmp/...`, `~/...`) through T3
Code. Press `C-u RET` to choose explicitly (or copy location), and legacy
helpers continue offering **Copy location** / **Cancel** for unmapped workspace
links. Web links need no mapping.

#### Files on another server

A file that Emacs cannot reach by a path opens for reading. `e` or `C-x C-q`
edits it, `C-x C-s` saves it on the server and `C-x C-q` returns to reading.
When the file changed there after you opened it, T3 Shell asks: show the
difference, save your text over it, or take the server's text. A save that
fails, for example while the server is away, leaves your text in the buffer.
Files outside the checkout, longer than 1 MB or under `.git` stay read-only,
with the reason.

`c` puts a comment on the line or region in the thread's draft, as in a diff.
`d` downloads the file, `g` reads it again, `b` previews it in the browser,
`w` copies its location and `q` closes it.

### Events

React to what your open threads do with `t3-shell-subscribe-to`; its docstring lists every event and its data. For all threads, open or not, use `t3-shell-thread-status-functions`.

```elisp
(t3-shell-subscribe-to
 :event "turn-complete"
 :on-event (lambda (event)
             (message "%s: %s" (t3-shell-session-title (plist-get event :session))
                      (plist-get (plist-get event :data) :status))))
```

## Keys

### Keys from any buffer

T3 Shell binds no global keys. `t3-shell-command-map` holds the commands you
want outside its buffers, to put on a prefix of your own:

```elisp
(keymap-global-set "C-c t" 't3-shell-command-map)
```

Then `C-c t t` opens a shell, `o` shows or hides it, `n` starts a draft, `s`
switches threads, `a` goes to the thread that needs you, `b` opens the sidebar,
`p` the projects, `f` searches messages, `i` puts what you are looking at in a
draft, `d` sends a prompt without opening a shell, `c` lists the servers and `.`
opens Actions.

With `menu-bar-mode`, T3 Shell's buffers have a **T3** menu with the same
actions, and with `context-menu-mode` the right mouse button offers those for
the text under it.

### In a shell

`C-c .` opens Actions, which shows the key of each; `C-h m` lists every key.

| Key | Action |
| --- | --- |
| `RET` | Send the prompt. While a run is busy, steer it. On a fold, approval or button, act on it. |
| `M-RET` | Queue the prompt behind the current run. `C-c C-q` lists the queue. On a queued prompt, `s` starts it if idle or steers the running turn, `e` edits, `M-<up>` and `M-<down>` move it, and `d` asks before removing it. `r` resumes a held queue in order. |
| `C-c C-c` | Reject the permission at point. Elsewhere, stop the run. |
| `C-c C-v`, `C-c C-t`, `C-c C-s`, `C-c C-r`, `C-c C-m` | Model, effort, provider option, permissions, interaction mode. The model list follows T3: favorites first, hidden models on request; `M-x t3-shell-toggle-favorite-model` adds or removes a favorite. `C-<tab>` cycles interaction mode. The same keys work on the viewport's view and compose pages. |
| `C-c C-f`, `C-c C-y`, `C-c M-p`, `C-c C-d` | Attach a file, paste an image, take and attach a screenshot, remove an attachment. `C-y` also pastes an image when the clipboard holds no text, and turns a pasted T3 thread link or reference into one that brings its context along. On macOS a screenshot needs the Screen Recording permission for Emacs (System Settings, Privacy & Security). `@` completes workspace files, threads (here and on linked machines), machines, models and projects; `#` completes the project's pull requests by number or words, the thread's own first; `/` completes commands and skills; `TAB` completes there. `/secret` (or `M-x t3-shell-add-secret`) reads a key or password without showing it: T3 stores it on its server and the prompt only names the file. Paste something that looks like a key and T3 Shell offers the same for it; no command sends the prompt until the key is stored or you choose to send it as it is. Use `/fork` alone to fork the latest completed response, or `/usage-limits` to open Usage when the selected provider reports limits. Neither runs while editing a queued prompt. |
| `C-c C-x V` | Dictate into a shell or viewport draft. Repeat to finish or use `C-u C-c C-x V` to cancel. Emacs records with `rec` (sox), `arecord` or `ffmpeg`, whichever it finds, and the thread's T3 server transcribes the recording; the server needs a speech model, which you download in T3 Code under Settings, Voice. On macOS, Emacs needs the Microphone permission. To record another way, set `t3-shell-voice-recorder`. To transcribe on this computer, set `t3-shell-voice-command` to a list of a local program and its arguments that records until EOF and prints the transcript. A recording that the server could not transcribe is kept until you retry or cancel. Dictation never submits. If the draft changes, use `M-x t3-shell-insert-transcript`. |
| `M-p`, `M-n`, `M-r` | Previous or next prompt of this thread; `M-n` past the newest brings back your unsent draft. `M-r` searches the prompts of all open shells and inserts one at point. When the agent suggests a next prompt, it shows as gray text at the empty prompt and `M-n` takes it. |
| `C-c M-s` | Stash the prompt and attachments locally, or restore a stash into an empty prompt. An unsent prompt also goes to the stash when its shell or viewport is killed or Emacs exits; the thread says so when you open it again. |
| `C-c C-e` | Load earlier history. |
| `C-c C-p`, `C-c C-n`, `C-c C-a` | Previous or next item (prompt, start of a response, fold or expanded output, link, button, code block, figure, request); jump to a pending request. Above the prompt, `p`/`S-TAB` and `n`/`TAB` move too. |
| `v` on a permission | Read the whole request, including the diff if the agent sent one. ACP agents can send it with the request, as can Codex since T3 0.1.18. `y`, `!` and `n` answer it there. |
| `C-c M-v` | Tool visibility: Show all, Hide successful, Hide all, Zen. To fold a short background update once a newer reply replaces it, set `t3-shell-ui-fold-background-updates`. |
| `C-c C-u` | Follow a command's live output in its own buffer. |
| `C-c M-c` | Copy the code block or table at point (`C-u` copies a table as CSV). |
| `C-c C-w`, `C-c M-w`, `C-c M-y` | Link menu (thread, message, prompt links, quote, reply, transcript); copy the message; paste a reference with its context and wait for T3's answer (`C-y` does this too). Above the prompt, `r` replies to the response at point or quotes the region. |
| `C-c C-i` | Toggle the live details panel in the shell or viewport. It follows the selected thread and shows its server, checkout, model, tasks and context usage when reported. On a subagent, `RET` opens it, `s` stops it (a workflow with all its agents) and `w` reads the steps of an Antigravity subagent. |
| `C-c C-o` | Toggle the viewport: one page per interaction, with a compose page. |
| `C-c C-x` | Thread commands: fork (`f`, `F` at point), side chat (`s`, quoting the selected text; `S` list, `p` parent, `m` merge back, `M` put a summary in the parent's draft), rename (`r`, `R` regenerate), settle (`e`), snooze (`z`), pin (`P`), archive (`a`), undo or unarchive (`u`), delete (`d`), rewind (`w`), project (`t`), checkout or branch (`b`), new branch (`B`), new thread on this branch (`n`), next and previous open thread in the sidebar's order, past folded groups (`]`, `[`), checkpoint patch (`c`), dictation (`V`). `C-c .` also marks the thread unread, groups it, sets its auto-settle and exports a plan at point. Choose **Copy…** there for the thread link, ID, branch or checkout path. `C-c C-x l` still copies the link directly (`C-u` copies the ID). In the viewport the commands run in the thread's shell, on the message at point of a view page. |

Settling, snoozing or archiving a thread shows the next one that is neither
settled nor snoozed, in the sidebar's order and in the same kind of view;
archiving and deleting stay in the thread's project. When none is left, a new
draft in that project opens. For five seconds, `C-c C-x u` undoes the last
settle, snooze, unpin or archive, including consecutive actions of the same
kind. In an archived thread, `C-c C-x u` unarchives that thread instead;
use the named Undo entry in `C-c .` to undo the last action.
A settled, snoozed or archived thread says so at its end, with a button that
brings it back. `e`, `z` and `P` reverse what is already set.

`M-x t3-shell-new-thread` opens a draft at once, in the project you are in:
this thread's, the sidebar or project row's, or the one that holds the
current directory. It asks only when there is none, or with `C-u`: one list
of every connected server's projects, last used first, that ends with "No
project" for a scratch workspace.

Until you send it, the draft can still change where it goes. `C-c C-x t`
(`t3-shell-set-destination`), a click on the header's `To:` segment, or the
entry in `C-c .` shows the same list. `C-c C-x b` (`t3-shell-set-checkout`)
offers the project checkout, a new worktree or an existing branch. Choose
**Project checkout** to stay in the project directory even when the default
is a worktree. You can also create a branch unless T3 will name it for a
new worktree. A new worktree uses the base you pick and the project's
setting for starting from origin. While T3 prepares it, a notice shows the
step and the setup script's last lines, with a button to cancel.

To compare models, write the prompt in a draft and choose **Send this prompt
to several models** in `C-c .` (`t3-shell-send-to-models`). Each model starts
its own thread in a new worktree from the last commit of the draft's branch,
and the draft stays open. If a thread does not start, a message names its model
and the prompt comes back.

`C-c C-x b` also works in a started thread. It lists the branches of the
thread's checkout and a new branch. A branch that a worktree already holds
takes the thread there; the thread changes worktrees only between turns.
T3 Shell asks first when a thread is working in the checkout.

The prompt, its `@` mentions and staged attachments stay in place. Moving
to another project loads its checkout default and models. The draft keeps
your model if the project offers it, otherwise it uses the project's default.
A side chat and a draft being sent cannot move.

`C-c C-x t` moves a started thread to another project of its server, or to
no project. The conversation goes along and files stay where they are. A
thread without a project can also become one, with "Turn this thread into a
project" in `C-c .`. Both are in the sidebar's thread menu too, and need T3
Code 0.1.14 or later for the move.

When a turn fails because the thread's folder is gone, a notice names the
folder. Prompts wait, with their text, until you choose another folder,
continue without the project, or put the folder back and check again.

The shell and both viewport pages share one header line, fitted to the
window. The status always shows. Short of room, these give way in turn: the
task and context counts, the title, the provider, a Default interaction mode,
the checkout, a linked pull request, then permissions and the model; a
very long project name or waiting-child notice is cut to make room for them.
A draft keeps its checkout longer than its permissions, since you can still
change it.
If the project checkout changes branch, the header shows the change, for
example `main (was topic)`. That warning takes priority over the settings
and pull request, but not over a pending permission decision.
A notice above the prompt offers to restore the thread's branch; the next
prompt otherwise runs on the new one.
`t3-shell-header-segments` lists the optional parts (`provider`, `model`,
`interaction`, `access`, `progress`) and their order. A draft waits for the
new project's models before sending. If loading fails, the next send asks
for them again.

The shell prompt and the viewport compose page use the same attachment controls:
`C-c C-f` attaches a local file, `C-c C-y` pastes a clipboard image, `C-c M-p`
attaches a picture of the part of the screen that you select, and `C-c C-d`
removes a staged attachment. A newline (`C-j`) after a list item starts the
next one; after an empty item it ends the list. You can also drop local files onto
either composer. Attachments are staged, not sent.

Approvals, questions and queued prompts show their keys inline (approvals: `y`, `!` to always allow, `+` to allow for good when a request offers that beside this session, `n`, `v` to view; questions: digits choose, `y` submits a card with several questions or answers and asks for what you left open, `d` dismisses one the agent does not wait for). `C-h .` on the first line of a prompt or an answer tells when it was sent or finished.
At a usage limit the thread shows a card with the reset time: **Resume at reset**, **Snooze until reset**, and **Resume now** once it has passed.

After you stop a turn, **Resume turn** below the transcript lets the agent go on where it stopped, and the queued prompts behind it follow. At an empty prompt `RET` (`C-c C-c` on the compose page) does the same while that notice shows. **Actions** has it too, also during a usage limit.

After you install a skill, plugin or MCP server, `M-x t3-shell-restart-agent` makes the thread's agent read it with your next prompt. The conversation stays.

When you share a thread with a guest from T3 Code, what the guest writes waits for you below the transcript, with their name and files. **Send to agent** (`M-x t3-shell-guest-send`) lets the agent read it as your next prompt; **Dismiss** (`M-x t3-shell-guest-dismiss`) drops it. Both are in **Actions**. Until you answer, the sidebar lists the thread under those that need you, as **Request**. Guest links are made and ended in T3 Code.

A goal set with `/goal` shows its state, objective, tokens and time below the transcript. **Resume goal** and **Clear goal** appear where the provider takes them.
A delegated approval names the child thread and server that will receive your decision. For a child question, use `C-c .` → **Open waiting child (inspect only)** from the parent shell, viewport, or sidebar row, then answer in the child. Opening it does not answer anything or send the parent’s staged draft.

While a turn is running, a hint below the shell prompt shows what each submit
key will do. To queue by default and steer with `M-RET`, set
`(setq t3-shell-busy-key-profile 'agent-shell)`. The viewport composer uses
the same profile with `C-c C-c` and `M-RET`; plain `RET` still inserts a
newline there. Idle primary submission, queued edits and request responses
are unchanged. For explicit queuing regardless of the profile, use
`M-x t3-shell-queue-input` (in the viewport: `C-c C-q`).

With T3's setting to compact an idle Claude thread "When you return", a prompt
to a thread left long enough with a large context compacts it first, and a
message says so. Queue the prompt explicitly to send it into the full history.

T3 takes at most 120,000 characters in one prompt. For a longer one, T3 Shell
offers to attach the text as a file, and you say in the prompt what to do
with it.

If a send fails, T3 Shell restores the unsent text and files to an empty
draft. If you have started another draft, recalled a prompt or opened a queue
edit, it saves the failed message separately. Press `C-c M-s` in an empty
prompt or compose page to restore it. T3 Shell never retries a send for you.

### Viewport

`C-c C-o` switches between a shell and its viewport. Each prompt starts a page.
A thread has one draft: it moves, with its attachments, to the prompt or the
compose page when you go there to write. The newest reading page shows the
same provider notices, errors, usage limits and working time as the shell.
A steer stays on the page of the turn it joined, and the page moves to it when
you send one. On a view page:

| Key | Action |
| --- | --- |
| `n`, `p`, `TAB`, `S-TAB` | Next or previous item, as `C-c C-n`/`C-c C-p` in the shell. Past the page's last item, the next page's first; before its first, the previous page's last (on the first loaded page, earlier history). |
| `f`, `b`, `<`, `>` | Next, previous, first and newest page. |
| `RET` | Act on the button, fold or link at point. |
| `r`, `R` | Compose a reply; `r` with an active region, and `R`, quote the region (`R` without one quotes the response). |
| `a` | Add a reply to the thread's draft from the minibuffer, so you can answer a response point by point without leaving it. An active region is quoted above the reply; `C-u a` quotes the response. `RET` only adds. `C-c C-c` and `M-RET` also submit the whole draft, attachments included, as on the compose page. If the send is refused or the pending request changes while you type, the draft keeps the reply. |
| `F` | Follow up from the minibuffer while the page stays in view. It submits like the compose page's `C-c C-c`: steer or queue while the agent works, or answer a pending question or approval (the prompt says which). The thread's draft stays as it is. If the action or request changes while you type, the follow-up returns to an empty draft or goes to the stash. |
| `C-c C-a`, `C-c C-c` | Go to the latest pending request, even on another page. `C-c C-c` rejects the permission at point or, elsewhere, stops the running turn. |
| `C-c /` | Search this thread and show the matching page. |
| `C-c C-w`, `C-c M-w`, `C-c M-c` | Link actions, copy the message, or copy the code block or table at point. |
| `C-c .`, `C-c C-x` | Actions, including review work and queued prompts, or thread commands with their keys. |
| `?` | Describe the page's mode and its keys, as `C-h m` does. |
| `g`, `q` | Redraw the page; quit the window. |

`t3-shell-links-map` holds the link commands on one key each. It is not bound:
give it a prefix of your own if you use them often.

Link commands work from a view page too: `t3-shell-links-quote`, `-reply` and
`-yank` put their text on the compose page, after the draft.

On the compose page, `C-c C-c` and `M-RET` submit, `C-c C-q` queues, `C-c C-k`
discards and `C-c C-p` goes back to reading with the draft kept. `M-p` and
`M-n` cycle this thread's earlier prompts; the unsent draft is kept, and `M-n`
past the newest prompt brings it back. `M-r` searches the prompts of all open
shells and inserts one at point. `C-c M-s`
stashes or restores the draft. `C-c C-a` keeps it and shows the latest pending
request on its page. When a request is waiting, the
header says whether `C-c C-c` answers a question, declines a permission with
feedback, or declines and sends a new message. Files you attach go with your
answer; with several questions on the card, with the one at point. A question that
takes only its options takes no files. A file is not feedback.

The compose page draws your Markdown as you type it, quoted replies included:
bold, italics, code, links, headings, lists and quotes look as they do in the
transcript, and their markup shows only around point (with Evil, only outside
normal state). The text that is sent does not change. Tables, images and code
fences stay as typed. Set `t3-shell-viewport-markdown-preview` to nil to turn
it off, or use `t3-shell-markdown-preview-mode` for one buffer.

With Evil, a card's letters stay Evil's in normal state: `g y`, `g !`, `g n` and `g v` answer it, and `g a` goes to it. The digits still choose an option. View pages also get `g f`/`g b` (pages), `] ]`/`[ [` (items),
`g r`/`g R` (reply), `g m` (follow up), `g a` (pending request) and `g y`,
`g !`, `g n`, `g v` (request responses). `TAB` and `RET` keep their meaning.

### Sidebar

The sidebar opens on the thread you came from and marks its row. Child rows start collapsed. Press `TAB` on a parent to show or hide its children, one level at a time. Each level adds two spaces. Pinned threads come first and show `⚲`; they and the active threads have no heading. Snoozed and Settled start folded (`t3-shell-sidebar-folded-sections`), and a filter shows its matches in them too. On a heading, `TAB` toggles that section, project or named group. `Shift-TAB` folds all sections or projects and expands them on the next press. It preserves which families and named groups you expanded. The sidebar keeps its width (`t3-shell-sidebar-width`) when other windows open, close or are balanced; set `t3-shell-sidebar-lock-width` to `nil` to drag its edge instead.

**Settled** combines all connected servers, most recently settled first. The displayed age measures time since the last user message or thread update. Both Settled and the project index include older threads outside the loaded page and count each family once. Settled starts with ten parents. Press `]` or `RET` on **Show 25 more** to see the next page. Expanding children keeps every parent on the page.

Press `G` on a thread to group it or the marked threads. On a named group heading with nothing marked, the same key opens group actions. Changes to the whole group include members outside the current filter or page on connected servers. Only Ungroup asks first; the prompt gives the count. Membership syncs with T3 when the server enables named groups.

| Sidebar key | Action |
| --- | --- |
| `V` | Switch between one list of active threads and separate Needs input and Completed sections. Set `t3-shell-sidebar-layout` to `sections` to start split. |
| `W` | Toggle Working for this session. Grouped threads stay with their group. |
| `/` or `f` | Filter loaded rows by plain words. `status:`, `name:`, `project:`, `agent:` and `output:` limit a word to one field. The project index takes the same words. Empty the prompt to clear the filter. |
| `C-c /`, `s` | Search the current thread, or search titles and messages across the scope. |

In Evil normal state the lists (sidebar, peek, project index, clones and transcript reader) keep their own action keys, such as `RET`, `TAB`, `m`, `P` and `f`; in the peek `y`, `n`, `!` and the digits answer. Evil keeps the keys that move, search and select: `j`/`k`/`h`/`l`, `/`, `gg`, `G`, `v`, `V`, `w`, `C-o`, and `y` outside the peek. The sidebar has these commands under `g` instead: `g j` for the next request, `g p` to peek, `g f` to filter, `g s` to search, `g G` to group, `g V` for the layout, `g w` to copy a path and `g U` to undo. `g r` refreshes a list in Evil and `g` does in standard Emacs.

In the standard Emacs keymap, `RET` opens a thread, `C-o` previews it, and `.` (or `C-c .`) opens Actions: first what you can do with that thread, then with the marked ones, then pull requests, issues, usage and the rest. `n`/`p` move between rows. Marks work as in Dired: `m` marks, `u` unmarks, `U` unmarks all, `t` toggles. `P`/`e`/`z`/`*`/`A`/`D` pin, settle, snooze, mark unread, archive and delete the marked rows or the row at point, and `r` renames the row at point; `undo` (`C-/`) takes back the last settle, snooze, unpin or archive within 5 seconds. Deleting is permanent. `P` pins, and unpins only when every target is pinned. After a bulk action, the rows it failed on stay marked. `s` searches and `c` starts a new thread in the project of the row at point (`C-u c` asks for the project). `?` (`describe-mode`) lists the rest.

With Consult installed, `(require 't3-shell-consult)` and `t3-shell-consult-setup` remap `consult-line` and `consult-imenu` in shell buffers.

## Development

The shipped helper uses the upstream checkout pinned in `t3code.lock.json`. The checks below do not launch T3 or contact a model provider.

| CI target | What it checks |
|---|---|
| Emacs 30.1 and 31.1 on Linux, 30.1 on macOS | Byte-compilation with warnings as errors, autoloads, ERT, and a non-UTC time-parsing regression. |
| Node 24 + pinned v0.1.18 source | Typecheck, bundle, helper build metadata, protocol unit tests, and loopback configuration and DPoP fixtures. |

After building `dist/helper.mjs` as above, run the helper checks with:

```sh
npm run test:helper
```

Run each Elisp suite in a clean Emacs:

```sh
for f in tests/t3-shell*-unit.el; do
  emacs -Q --batch -L . -l "$f" -f ert-run-tests-batch-and-exit || exit 1
done
```

Scenarios under `tests/stock/` drive a real, disposable stock server. The runner uses the T3 version pinned in `t3code.lock.json`. Each scenario builds its own Git fixture, starts T3 on a loopback port with its own data directory, issues a scoped one-hour token to a private file, runs `NAME.el` in `emacs -Q --batch`, and stops the server. The fixture is deleted on success and kept on failure (or with `T3_KEEP_FIXTURE=1`). Build `dist/helper.mjs` first; set `T3_BIN` to a local `t3` to skip `npx`, or to test another version with its helper.

```sh
tests/stock/run.sh shell-two-threads   # one scenario
tests/stock/run-all.sh [LOG_DIR]       # every scenario, one PASS/FAIL line each
```

`npm run test:helper` checks the HTTP opt-in (`tests/connect-and-copy.mjs`) and reconnect replay (`tests/helper-streams.mjs`) against a fixture server.

No provider account is needed. Scenarios that need agent turns run stock's Claude driver with the real `claude` CLI pointed at `tests/stock/fake-anthropic.mjs`, a scripted Messages API on loopback; GitHub, Codex and ACP have local fakes too (`fake-gh`, `fake-codex.mjs`, `stub-acp.mjs`). `run.sh` unsets inherited `CLAUDE*` and `ANTHROPIC*` variables and hides real Git-host CLIs. `T3_TEST_BACKTRACE=1` prints a backtrace before a FAIL line.

Set `T3_SCREENS_DIR` to an absolute directory to record screenshots: each snapshot saves `NAME.png` (Emacs in a terminal frame) and `NAME.t3.png` (the stock web client on the same server, at the same moment). `T3_WEB_SCREENS=0` skips the web shots. The recorded pairs live in [docs/screenshots/parity/](docs/screenshots/parity/).

## Unofficial

T3 Shell is an independent project. It is not affiliated with or endorsed by T3 Tools, Inc. "T3 Code" is their trademark; T3 Shell uses their open-source server and client libraries under the MIT License (`dist/T3-LICENSE` ships with the built helper).

## License

[MIT](LICENSE).
