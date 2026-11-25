# t3-shell-github: hosted clone and GitHub PR prompt links on a fake GitHub

**Proposed status:** hosted clone is **done**. GitHub PR prompt links are **partial**, not done. The flow works end to end on stock, but T3 Shell does not display the linked PR, which stock shows as a row badge and a right-panel entry. Patch A below closes that gap.

## Built

- **`tests/stock/fake-github.mjs`:** a GitHub API served on a Unix socket.
  - Answers `GET /user` and `GET /repos/O/N`, plus GraphQL `PullRequestByNumber`, `PullRequestSummary` and `PullRequestsByHead`, including stock's minified and aliased forms.
  - Anything else gets a 404 or a GraphQL error, and unanswered queries are logged.
  - A request without the token gets 401. The log records whether the token matched, never the token itself.
- **`tests/stock/fake-gh`:** answers `--version`, `config get http_unix_socket` (this routes all of stock's GitHub traffic to the fake) and `auth status --json hosts`.
- **`tests/stock/shell-github.setup.sh`:**
  - The fixture's origin is `https://github.com/example/fixture.git`.
  - PR #7 is cross-repository from `contributor/fixture`, whose `html_url` is `file://$FIXTURE/fork.git`.
  - `example/hosted` maps to `file://$FIXTURE/hosted.git`.
  - `GH_TOKEN` is a random dummy kept in a 0600 file.
  - The server also gets `GIT_ALLOW_PROTOCOL=file` and `GIT_TERMINAL_PROMPT=0`.
  - Stub CLIs hide the real `glab` login: GitLab showed as authenticated before. Bitbucket still shows as available but unauthenticated, apparently through its API rather than a CLI.
- **`tests/stock/run.sh`:** an opt-in hook. When `$FIXTURE/server-env` exists, it is sourced in the main server's subshell only. shell-projects-manage still passes.
- **`t3-shell-projects.el`:** `H` offered signed-out hosts. It now offers only hosts that stock's palette treats as ready (`buildAddProjectRemoteSourceReadiness`). ERT `t3-shell-projects-clone-hosted-offers-ready-hosts` failed first and passes now; all 13 tests pass.

## Scenario: PASS (batch and tty)

`T3_BIN=$S/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-github 39834`

**(a) PR link (`/new?prompt=…&pr=https://github.com/example/fixture/pull/7`):**

- It asks once.
- Stock creates worktree `t3code/pr-7/pr-head` at the fork's head commit, with PR.md present.
- The first send creates the thread there, linked to `example/fixture#7` with source `manual`. The snapshot title "Fixture pull request" then arrives.
- Opening the link again opens that thread without asking.

**(b) `H`:**

- It offers only `GitHub (github, authenticated)`.
- The lookup reaches `/repos/example/hosted`, and the clone reaches `done`.
- The index lists "Hosted project" with the hosted content.

**Network check:** one run with `GIT_TRACE` showed git fetching only from the `file://` fork remote, with no `refs/pull` and no https transport. The scenario does not assert this.

## Shots (`docs/screenshots/parity/shell-github/`), all eight checked

- **01-pr-confirm:** the Emacs half is the stub echoing the question; it is not the real minibuffer. Emacs asks "Check out https://…/pull/7 in a new T3 worktree?" where stock asks "Check out example/fixture#7?".
- **02-pr-draft:** both show a draft on `t3code/pr-7/pr-head` with "Review this pull request." in the input. The web shot clicks Check out, so stock reuses the worktree, and its web-only draft row appears in 03's web sidebar.
- **03-pr-thread:** both show the prompt, the reply and the branch. Stock also shows the `⇅7` row badge and "#7: Fixture pull request". Emacs shows neither.
- **04-hosted-clone:** Emacs shows the index and the clone list at `done`. Stock shows "GitHub … Authenticated as (blurred) · Using GH_TOKEN…" and the "Cloned hosted-clone" toast.

## Shared-file diffs needed

**A. `t3-shell-sidebar.el`:** append ` · #N` to the row's project line.
- In a scratch copy it byte-compiles clean, all 25 sidebar ERT pass, and an eval gives `fixture · t3code/pr-7/pr-head · #7`.
- No ERT covers it yet, and it is not shown in any shot (03's Emacs shot is the shell buffer).
- It is simplified: it picks the newest visible link, while stock prefers open links and stack tops.

```diff
+(defun t3-shell-sidebar--pull-request (row)
+  "The pull request ROW is linked to, newest first, as stock's row badge shows it; or nil."
+  (car (sort (seq-remove (lambda (link) (equal "stack-dismissed" (alist-get 'source link)))
+                         (append (alist-get 'pullRequests row) nil))
+             (lambda (a b) (string> (or (alist-get 'updatedAt (alist-get 'snapshot a)) (alist-get 'linkedAt a) "")
+                                    (or (alist-get 'updatedAt (alist-get 'snapshot b)) (alist-get 'linkedAt b) ""))))))
+
 (defun t3-shell-sidebar--project-line (env row)
-  "ROW's project and branch, as stock's row shows them."
-  (let ((branch (t3-shell-string (alist-get 'branch row))))
-    (concat (t3-shell-sidebar--project-label env row) (if branch (concat " · " branch) ""))))
+  "ROW's project, branch and linked pull request, as stock's row shows them."
+  (let ((branch (t3-shell-string (alist-get 'branch row)))
+        (pr (t3-shell-sidebar--pull-request row)))
+    (concat (t3-shell-sidebar--project-label env row) (if branch (concat " · " branch) "")
+            (if pr (format " · #%s" (alist-get 'number pr)) ""))))
```

**B. Ledger (`docs/T3-SHELL-PARITY.md`, `HANDOFF.md`):**

- Remove the external rows "Hosted clone" and "GitHub PR prompt links", and drop both from HANDOFF remaining work.
- Add an M5 row: `GitHub PR prompt links | shell-github | 01–03 | partial | linked PR not shown until patch A`.
- Prompt links note: change it to "repository resolution external (Codex model)".
- Clone row note: change it to "hosted clone: shell-github 04".

## Unverified

- Same-repo PRs, which fetch `refs/pull/N/head` from origin.
- Other scenarios still see the real `gh` and `glab` logins.
- The full run-all.sh suite was not run.
- The `aref` warning at `tests/t3-shell-projects-unit.el:146` predates this change.
