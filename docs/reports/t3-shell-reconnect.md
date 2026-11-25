# T3 Shell: reconnect and several servers

Closes two rows of the "Lifecycle (M3)" table in `docs/T3-SHELL-PARITY.md`: **Reconnect** (gap)
and **Several servers** (partial, pair not taken).

**The tree is red until patch A lands.** The new files and patch A must be committed together:

- `tests/t3-shell-reconnect-unit.el` has 3 failing tests on the current tree.
- `tests/stock/shell-reconnect` fails on the current tree.

Both pass with patch A. The patches apply cleanly to `56f1a69` plus the working-tree change to
`t3-shell-client.el` (checked with `git apply --check`, last step).

## Results

- **Reconnect.** The new stock scenario `shell-reconnect` passes with patch A applied, and fails
  on the current tree at the first real gap.
- **Several servers.** `shell-environments` passes and now takes a pair (patch B). The pair shows
  the first server only (see "Shots checked").
- **Changes I made in the tree:**
  - `t3-shell-client.el`: new command `t3-shell-reconnect-now`, stock's "Retry now".
    *Optional*: it was not asked for and is bound to no key; drop it together with its one test
    if unwanted.
  - New files: `tests/stock/shell-reconnect.el`, `tests/stock/shell-reconnect.setup.sh`,
    `tests/t3-shell-reconnect-unit.el`, `docs/screenshots/parity/shell-reconnect/*` (3 pairs),
    `docs/screenshots/parity/shell-environments/*` (1 pair).
- **Changes left as patches** (files I was not allowed to edit):
  - Patch A: `t3-shell.el`, `t3-shell-session.el`, two unit-test fixtures.
  - Patch B: `tests/stock/shell-environments.el` and its `.setup.sh`.
- **Not committed, nothing staged.** `dist/helper.mjs` was not rebuilt, and no helper change is
  needed.

## What stock and the old UI do (checked, not guessed)

- **Stock** (`apps/web/src/components/chat/useComposerSend.ts:509`): a send while the environment
  is not connected shows the toast "Not connected: message not sent" with "Reconnecting to the
  environment. Try again once it is connected." It then returns *before*
  `clearComposerDraftContent` (line 633), so the draft is kept.
- **Stock banner** (`useSystemComposerBanners.tsx`): "ENV is reconnecting" (after a 2 s grace)
  or "ENV is offline", with a **Retry now** / **Reconnect** action. Stock retries by itself.
- **Old UI** (`emacs-t3code.el`): no automatic reconnect; `C-c C-r` reconnects by hand. A send
  while disconnected is refused with "Not connected to T3 Code" (line 521). The old
  `tests/stock/reconnect.el` checks the helper's own replay through a TCP proxy and never drives
  a UI.

## Gaps found and fixed

Each gap was seen in a stock run, then pinned down by an ERT test that fails on the tree and
passes with patch A.

1. **A prompt typed while disconnected was lost.**
   - Cause: `t3-shell-send-input` calls `t3-shell-compose-take`, which empties the input, before
     `t3-shell-session-call` raises "not connected". The text was gone, and
     `t3-shell-compose--sending` stayed incremented.
   - Fix: refuse before taking anything, with stock's wording.
   - In-tree stock run: `FAIL: The refused prompt was not kept: input is ""`.
   - Test: `t3-shell-reconnect-send-while-disconnected-keeps-prompt`.
2. **After the helper process died, the open shell went stale.**
   - Cause: Emacs restarts the helper and reconnects, but the new helper has no thread
     subscriptions; `savedThreads` lived only in the old process. `t3-shell--on-state` only
     refreshed rows. The transcript never updated again, and a send answered "This T3 thread is
     not open."
   - Fix: when an environment becomes `connected`, reopen every open shell's thread
     (`open … keep`). This is harmless when the helper has already replayed the thread: it only
     publishes again.
   - Stock run with only fix 1 applied: `FAIL: Timed out waiting for the away turn in the
     transcript`.
   - Tests: `t3-shell-reconnect-reopens-open-threads` and
     `t3-shell-reconnect-skips-drafts-and-disconnects`.
3. **A server restart failed the open thread for good.**
   - Cause: when the server goes away, the helper's kept-thread stream errors *before* the
     socket-level disconnect. The helper emits `thread-failed` ("Could not synchronize the T3
     thread projection."), drops the thread from its replay list, and only then reports
     `disconnected`.
   - Fix: mark a `thread-failed` session `lost`. While the environment is down, clear that
     failure, so the connection line explains the outage as stock's banner does. Reopen the
     thread on reconnect. A `thread-deleted` thread is not reopened.
   - Stock run with fixes 1 and 2 only: `FAIL: The open thread failed when the server stopped:
     Could not synchronize the T3 thread projection.`
   - Test: `t3-shell-reconnect-reopens-a-thread-lost-with-the-socket`.
4. **No "Retry now"** (optional).
   - `M-x t3-shell-reconnect-now` cancels the pending backoff timer and connects at once. It
     refuses while the environment is connected or connecting.
   - Test: `t3-shell-reconnect-now-skips-the-wait`.

Two unit-test fixtures (`t3-shell-unit--session`, `t3-lifecycle-unit--draft`) built
disconnected environments and still sent prompts through them. Fix 1 refuses those sends, so
patch A makes the fixtures connected. Without that change, two existing tests fail:
`t3-shell-compose-clear-arms-a-fresh-session` and `t3-shell-lifecycle-side-on-draft-keeps-prompt`.

Already correct in the tree, now covered by tests:
- After a drop the client schedules its own reconnect and backs off (`t3-shell-reconnect-delays`).
- The backoff resets once connected, and an unwanted environment stays down.
- Rows refresh on reconnect.
- The helper replays kept threads after a plain socket drop.

## The scenario: `tests/stock/shell-reconnect`

The setup writes `$FIXTURE/server-ctl.sh stop|start`. It mirrors run.sh's serve line (same cwd,
`--port`, `--base-dir`, bootstrap flag). `stop` waits for the process to exit, because the base
dir's server lock outlives the port. A sidebar (`t3-shell-sidebar`) stays open beside the shell
for the whole run.

1. **Helper killed** (`SIGKILL`; the server stays up). The scenario asserts:
   - the env goes `disconnected` and a reconnect is scheduled;
   - the shell shows `⚡ stock disconnected: The T3 helper stopped`;
   - a typed prompt is refused ("Not connected: message not sent…") and kept in the input.

   While the shell is cut off, a second client (the old UI's own helper) runs a turn in the
   thread and renames it. Neither the shell nor the sidebar may show those yet. Then the env's
   own reconnect timer fires (moved to "now"). The scenario asserts:
   - the state sequence disconnected → connecting → connected;
   - the away turn appears in the transcript and the ⚡ line clears;
   - the row data, the **sidebar buffer** and the buffer name take the new title;
   - the kept prompt is sent and answered, and a new prompt runs on the new helper.
2. **Server stopped and restarted** on the same port and base dir, with 1 s backoff. The
   scenario asserts:
   - disconnected, with the ⚡ line shown and no thread failure on the shell;
   - the prompt is refused and kept;
   - at least one failed retry happens while the server is down;
   - after the restart the env reconnects *by itself*, with the same environment id;
   - the ⚡ line clears, the kept prompt is sent and answered, and a new prompt runs.

   At the end the scenario stops the restarted server, because run.sh does not wait for it.

## Shots checked

All files were read as they sit on disk, from the final runs.

`docs/screenshots/parity/shell-reconnect/` (patched copy):

- **00-before-restart.** Both show the same four turns and "Renamed while away". The Emacs
  sidebar shows `✓ Renamed while away · project · main` under Completed; stock's sidebar card
  shows "Renamed while away · project · main". They agree.
- **01-server-down.**
  - Agree: both keep the transcript and show a connection notice next to the prompt. Emacs keeps
    the typed prompt in the input; stock's composer would keep the draft too.
  - Differ, wording: Emacs shows `⚡ stock disconnected: Could not read the T3 environment
    descriptor…`; stock shows "<host> is reconnecting · T3 Code on <host> did not answer ·
    Retry now". There is no Retry-now button in Emacs; the command is `t3-shell-reconnect-now`.
  - Differ, header: the Emacs header still reads "✓ ready". It shows thread status, not
    connection.
- **02-after-restart.** Same transcript, with both kept prompts and the post-restart turn. The
  notice is gone and the sidebars agree.
- **Helper-kill phase: no pair.** It is Emacs-only; stock has no helper process.

`docs/screenshots/parity/shell-environments/01-two-servers` (patched copy, patch B):

- **Agree:** the Emacs shell on the first server ("hello first" → FIRST-SERVER-REPLY) and stock's
  route to that thread show the same turn, project "first" and title.
- **Differ:** the Emacs header names the server ("first @ stock") because two are connected. The
  harness web client is paired with the first server only.
- **Second server in the web client: tried once, failed.** I added a pairing for the second
  server and two web requests: Settings › Connections › Add environment, then fill Host with the
  pairing URL and click "Add environment".
  - The click failed: `getByText('Add environment', { exact: true }).first()` resolved to the
    trigger behind the open dialog ("dialog-viewport … intercepts pointer events", 10 s
    timeout).
  - So `web-screens.mjs`'s text clicks cannot submit that dialog. A fix would need a role- or
    `.last()`-based click there.
  - I reverted the attempt. The two-server half of the row is asserted, not paired: replies stay
    apart, and a rename goes to its own server.

## Proposed ledger rows (after patches A and B land)

```
| Several servers | shell-environments | 01 | done | each checkout's M-x t3-shell picks its own server; header names the server ("@ second") when several are connected; replies and renames stay on their server. Pair shows the first server only: the harness web client is paired with one server, and web-screens cannot submit stock's Add environment dialog (its text click hits the trigger behind the modal) |
| Reconnect | shell-reconnect, ERT | 00–02 | done | helper killed and server restarted: the env retries by itself (`t3-shell-reconnect-delays`; `t3-shell-reconnect-now` ≈ Retry now), the open shell's thread reopens and resyncs (a turn and a rename made elsewhere while cut off appear), row data and the sidebar refresh; a prompt typed while disconnected is refused and kept, as stock ("Not connected: message not sent"). Differs: Emacs shows `⚡ ENV disconnected: REASON`, stock "ENV is reconnecting" with Retry now. Helper-kill phase Emacs-only |
```

For `docs/T3-SHELL-STATUS.md`, change the row

```
| reconnect | gap: shells across a helper reconnect | M3 follow-up |
```

to

```
| reconnect | covered: `shell-reconnect` (helper killed, server restarted) | — |
```

## Still open

- **Status-line wording.** A follow-up could change the `⚡` line in `t3-shell--status-blocks`
  (`t3-shell.el`) to "ENV is reconnecting" while `t3-shell-env-wanted` is set, and "ENV is
  offline" otherwise, and add a Retry-now button that runs `t3-shell-reconnect-now`. The scenario
  asserts only the `⚡ stock` prefix.
- **Sending during the reopen.** For a moment just after the reconnect, the reopen is in flight,
  and a send then gets the helper's "Wait for the T3 thread to finish opening." The prompt is
  restored (`t3-shell-compose-settle`). The scenario waits for the reopen before sending.
- **Optional helper change.** The helper could skip `thread-failed` when the socket is also going
  down (`subscribeThread`'s catch in `helper.ts`). The Emacs fix makes this unnecessary.
- **shell-environments port.** `shell-environments.setup.sh` starts its second server at
  `port + 100`, outside the 38700–38799 band. Patch B moves it to `+ 50`, as
  `shell-recall-servers` does. I did not run it in-tree with +100.
- **Second-server fixture leak (harness, not this change).** Scenarios that start a second server
  (`shell-environments`, `shell-projects-settings`) leave a `$FIXTURE/second-home` behind after a
  passing run. run.sh kills extra pids without waiting, and the server writes again after
  `rm -rf`. I removed the ones my runs left. Fixtures from other agents' runs are untouched.
- **Unrelated failure.** `shell-conversation` fails with "Timed out waiting for the waiting steer
  label". It fails the same way **in-tree** (38748), so patch A does not cause it. Its assertion
  arrived in `7118d30`.

## Commands run

`S` is the scratchpad. `rc-repo` is a scratch copy of the tree at `56f1a69`, plus the
working-tree `t3-shell-client.el` and the new files, plus patches A and B (`git apply`). `dist`
and `node_modules` are symlinked read-only. `T3_BIN=$S/t3srv/node_modules/.bin/t3` throughout.

| Command | Result |
| --- | --- |
| `emacs -Q --batch -L . -l tests/t3-shell-reconnect-unit.el -f ert-run-tests-batch-and-exit` (tree) | 7 tests: 4 pass, 3 fail (the 3 that need patch A) |
| same, with `t3-shell-client.el` at HEAD | 4 fail (`reconnect-now` too) |
| every `tests/t3-shell*-unit.el` in `rc-repo` | all pass: unit 33, consult 14, lifecycle 12, links 31, markdown 7, projects 12, recall 17, reconnect 7, resume 5, sidebar 24, stash 2, switch 13, viewport 8 |
| byte-compile `t3-shell-client.el` (tree); `t3-shell.el`, `t3-shell-session.el` (`rc-repo`) | no warnings |
| `git apply --check` patches A and B on the tree (last step) | both apply |
| `tests/stock/run.sh shell-reconnect 38746` (tree) | FAIL: refused prompt not kept (gap 1) |
| copy with only the `t3-shell.el` part of patch A, port 38730 | FAIL: away turn never appears (gap 2) |
| copy with fixes 1–2 only, port 38712 | FAIL: thread failed when the server stopped (gap 3) |
| `rc-repo`: `run.sh shell-reconnect 38737` | PASS (1 failed retry while down) |
| `rc-repo`: `T3_SCREENS_DIR=…/parity/shell-reconnect run.sh shell-reconnect 38736` | PASS, 3 pairs (5 failed retries while down) |
| `rc-repo`: `T3_SCREENS_DIR=…/parity/shell-environments run.sh shell-environments 38738` | PASS, 1 pair |
| `rc-repo`: same plus the Add-environment web requests, 38734 | FAIL in the web shot (click intercepted); reverted |
| `rc-repo`: `run.sh shell-projects 38724` | PASS |
| `rc-repo`: `T3_TEST_GROUP_UPDATES_VARIANT=read-only run.sh shell-projects-settings 38740` (reconnects with a read-only token) | PASS |
| `rc-repo`: `run.sh shell-compose 38744` (send-heavy) | PASS |
| `rc-repo`: `run.sh shell-conversation 38742`; tree: same on 38748 | FAIL in both (steer label; unrelated) |

Not run with patch A: the other stock scenarios (two-threads, approvals, lifecycle*, sidebar*,
switch, recall*, links*, viewport, …).

## Patch A: reconnect (`t3-shell.el`, `t3-shell-session.el`, unit fixtures)

```diff
diff --git i/t3-shell-session.el w/t3-shell-session.el
index f537973..4e37079 100644
--- i/t3-shell-session.el
+++ w/t3-shell-session.el
@@ -31,6 +31,9 @@
   ;; :interaction-mode :workspace-strategy.
   draft
   opening opened failure
+  ;; Non-nil when the helper reported the thread's stream failed (`thread-failed'); the thread
+  ;; is reopened when its environment reconnects.
+  lost
   ;; Item id -> status string, to report tool and message progress once.
   (seen (make-hash-table :test #'equal))
   created-at)
@@ -257,6 +260,7 @@ background; BLOCKED-KIND is permission or question when STATUS is blocked."
      (lambda (_result failure)
        (setf (t3-shell-session-opening session) nil
              (t3-shell-session-opened session) (not failure)
+             (t3-shell-session-lost session) (and failure (t3-shell-session-lost session))
              (t3-shell-session-failure session) failure)
        (unless failure (t3-shell--emit "session-restored" session))
        (when callback (funcall callback session failure))))))
@@ -334,6 +338,7 @@ CALLBACK gets (RESULT FAILURE); without one, a failure is reported as a message.
        (dolist (session t3-shell--sessions)
          (when (and (eq (t3-shell-session-env session) env) (equal (t3-shell-session-thread-id session) id))
            (setf (t3-shell-session-opened session) nil
+                 (t3-shell-session-lost session) (equal (alist-get 'event frame) "thread-failed")
                  (t3-shell-session-failure session)
                  (or (alist-get 'message frame) "This T3 thread was deleted."))
            (t3-shell--emit (if (equal (alist-get 'event frame) "thread-deleted") "thread-deleted" "error")
@@ -342,11 +347,20 @@ CALLBACK gets (RESULT FAILURE); without one, a failure is reported as a message.
     ("provider-banners" (t3-shell--emit "provider-banners" nil (list :env env :banners (alist-get 'banners frame))))))
 
 (defun t3-shell--on-state (env)
-  (when (eq (t3-shell-env-state env) 'connected)
-    (when (t3-shell-env-id env) (t3-shell-refresh-rows env)))
-  (dolist (session t3-shell--sessions)
-    (when (eq (t3-shell-session-env session) env)
-      (t3-shell--emit "connection" session (list :state (t3-shell-env-state env))))))
+  (let ((connected (eq (t3-shell-env-state env) 'connected)))
+    (when (and connected (t3-shell-env-id env)) (t3-shell-refresh-rows env))
+    (dolist (session t3-shell--sessions)
+      (when (eq (t3-shell-session-env session) env)
+        (cond
+         ;; A restarted helper holds no subscriptions (a reconnected one replays its own), and a
+         ;; stream that broke with the socket is gone: reopen so the transcript resyncs.
+         ((and connected (t3-shell-session-thread-id session) (not (t3-shell-session-opening session))
+               (or (t3-shell-session-opened session) (t3-shell-session-lost session)))
+          (t3-shell-open-session session))
+         ;; The stream broke because the connection did; the connection line says so.
+         ((and (not connected) (t3-shell-session-lost session))
+          (setf (t3-shell-session-failure session) nil)))
+        (t3-shell--emit "connection" session (list :state (t3-shell-env-state env)))))))
 
 (add-hook 't3-shell-client-event-functions #'t3-shell--on-event)
 (add-hook 't3-shell-client-state-functions #'t3-shell--on-state)
diff --git i/t3-shell.el w/t3-shell.el
index e34a077..f1aafcf 100644
--- i/t3-shell.el
+++ w/t3-shell.el
@@ -465,6 +465,10 @@ prompt, this saves the edit."
          (buffer (current-buffer))
          (raw (string-trim-right (t3-shell--input)))
          (builtin (t3-shell-compose-builtin-at-submit raw session)))
+    ;; Stock's composer keeps the draft and says "Not connected: message not sent".
+    (unless (or builtin (eq (t3-shell-env-state (t3-shell-session-env session)) 'connected))
+      (user-error "Not connected: message not sent.  Reconnecting to %s; try again once it is connected"
+                  (t3-shell-env-label (t3-shell-session-env session))))
     ;; Stock: /side where side chats are unavailable is refused, not sent as text.
     (unless t3-shell-compose--editing (t3-shell-lifecycle-check-side-command session raw))
     (cond
diff --git i/tests/t3-shell-lifecycle-unit.el w/tests/t3-shell-lifecycle-unit.el
index c4b0c81..377e638 100644
--- i/tests/t3-shell-lifecycle-unit.el
+++ w/tests/t3-shell-lifecycle-unit.el
@@ -5,7 +5,7 @@
 (require 't3-shell-links)
 
 (defun t3-lifecycle-unit--draft (&optional draft)
-  (t3-shell-make-session (t3-shell-env--make :url "unit") nil (append '(:project-id "p") draft)))
+  (t3-shell-make-session (t3-shell-env--make :url "unit" :state 'connected) nil (append '(:project-id "p") draft)))
 
 ;; Stock's sideChatDisabledReason: /side needs a launched thread that is not itself a side chat.
 (ert-deftest t3-shell-lifecycle-side-refusal ()
diff --git i/tests/t3-shell-unit.el w/tests/t3-shell-unit.el
index 9bbfbb0..0f3f46f 100644
--- i/tests/t3-shell-unit.el
+++ w/tests/t3-shell-unit.el
@@ -43,7 +43,7 @@
   (should (equal '(done) (t3-shell-row-status '((status . "completed") (latestRunId . "r"))))))
 
 (defun t3-shell-unit--session (items)
-  (let* ((env (t3-shell-env--make :url "unit"))
+  (let* ((env (t3-shell-env--make :url "unit" :state 'connected))
          (session (t3-shell-make-session env "t1")))
     (setf (t3-shell-session-projection session)
           `((thread . ((id . "t1") (title . "Unit")))
```

## Patch B: shell-environments port and pair

```diff
diff --git i/tests/stock/shell-environments.el w/tests/stock/shell-environments.el
index 9afadbc..c79c095 100644
--- i/tests/stock/shell-environments.el
+++ w/tests/stock/shell-environments.el
@@ -34,7 +34,7 @@
        (t3-shell-test-type b "hello second")
        (t3-shell-test-wait "both replies" (lambda () (and (t3-shell-test-text a "FIRST-SERVER-REPLY") (t3-shell-test-text b "SECOND-SERVER-REPLY"))) 120)
        (when (or (t3-shell-test-text a "SECOND-SERVER-REPLY") (t3-shell-test-text b "FIRST-SERVER-REPLY")) (error "Replies crossed servers"))
-       (t3-stock-snap "01-two-servers")
+       (t3-stock-snap "01-two-servers" :path (t3-shell-test-web-path a) :waitText "FIRST-SERVER-REPLY")
        ;; A mutation goes to the shell's own server only.
        (let ((id (t3-shell-session-thread-id (t3-shell-test-session b))))
          (with-current-buffer b (t3-shell-rename "Renamed on second"))
diff --git i/tests/stock/shell-environments.setup.sh w/tests/stock/shell-environments.setup.sh
index 4109e9a..92197d9 100644
--- i/tests/stock/shell-environments.setup.sh
+++ w/tests/stock/shell-environments.setup.sh
@@ -1,5 +1,5 @@
 # Two stock servers, each with its own project and scripted fake provider: the main one, and a
-# second (port + 100) that registers its own checkout at startup.
+# second (port + 50) that registers its own checkout at startup.
 source "$here/fake-provider.sh"
 git init -q -b main first
 (cd first && echo first > README.md && git add . && git commit -qm init)
@@ -8,7 +8,7 @@ fake_provider_start first-script.json
 T3_BOOTSTRAP_DIR=$FIXTURE/first
 git init -q -b main second
 (cd second && echo second > README.md && git add . && git commit -qm init)
-second_port=$((port + 100)); mkdir -p second-home
+second_port=$((port + 50)); mkdir -p second-home
 printf '{"default": "SECOND-SERVER-REPLY", "rules": []}\n' > second-script.json
 fake_provider_start second-script.json "$FIXTURE/second-home"
 "${t3[@]}" auth session issue --base-dir "$FIXTURE/second-home" --scope orchestration:read --scope orchestration:operate \
```
