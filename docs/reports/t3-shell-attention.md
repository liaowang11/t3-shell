# T3 Shell: nested subagent and delegated attention

**Both new scenarios fail in the repo until you apply the diff at the end of this report** (`t3-shell.el`, `t3-shell-lifecycle.el`, `tests/stock/shell-sidebar-attention.el`). With it applied, in a scratch copy of the repo, they PASS.

## Built (my files)
- `t3-shell-session.el`
  - `t3-shell-row-parent`, `t3-shell-row-delegator` and `t3-shell-child-request` port stock subagentRequest and sideChatRequest. Native Claude children are skipped, a child counts only while its run is live, and the delegator's live title is used when its server is connected.
  - `t3-shell-child-inputs` ports childThreadInputsAtom: descendants across servers. `t3-shell-child-inputs-title` is an exact port of childThreadInputsTitle.
  - `t3-shell--roll-up-delegated` ports delegatedSubagentRequestsAtom. It runs on every `--apply-rows` and on a disconnect. A row whose `delegatedFrom` names another connected server flags its delegator's `attention` and climbs that thread's subagent and side-chat chain, settling multi-hop chains in passes. Only approvals and user-only questions count. The helper's own value is kept in `t3-helper-attention`, so each pass starts from it.
- `t3-shell-sidebar.el`
  - Subagents and delegated tasks nest under their parent, as side chats already did, at any depth and in the top ancestor's section.
  - A child under a listed parent no longer counts in "N need you" or "N working". Stock lists only the parent.
  - The detail line uses stock's wording: "Subagent needs approval", "Side chat needs input", "2 subagents need you". It replaces the hard-coded "A side chat …". A thread's own asynchronous question keeps its last-message detail.
  - `^` and the menu's "Open source thread" also open a delegator on another server.
- ERT: 10 new tests in `tests/t3-shell-sidebar-unit.el`. All 10 fail against HEAD's session and sidebar files, and all 35 tests pass now. They cover a two-hop main→peer→main delegation chain. All `tests/*-unit.el` pass, and byte-compile is clean.

## Scenarios
Ports 39700–39759; delegated uses port+50 for the peer.
- **shell-subagent-attention**: `T3_BIN=$S/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-subagent-attention 39716`. It runs three generations of `delegate_task` (parent → Child A → Child B, supervised). The proposed recipe worked unchanged, with no wake loops.
  - Child B's approval flags Child A and the parent.
  - The sidebar shows one family with 1 need you.
  - The parent's header reads "⚠ Subagent needs approval: Child B".
  - Approving in Child B's shell clears both flags.
  - A grandchild's question flags and counts no one. The coordinator gets stock's "Delegated task … asked a question" wake, and the header says "Subagent needs input: Child QB".
- **shell-delegated-attention**: `... run.sh shell-delegated-attention 39707`. A link card links the peer, then delegate_task runs with `target.environmentId`/`projectId`. The `.el` rewrites the fake script once it knows the ids.
  - The peer row carries `delegatedFrom`, so the helper keeps the field and no helper change is needed.
  - The delegator is flagged, and the task is listed under it.
  - The task's header reads "⇠ Delegated from Delegator @ stock", and `C-c C-x p` opens the delegator.
  - Approving on the peer clears the flag.
- **Regression runs** from the repo: shell-sidebar, shell-sidebar-rows, shell-sidebar-shelf, shell-reconnect, shell-environments, shell-rows, shell-requests and shell-lifecycle all PASS.
  - shell-sidebar-attention FAILS as expected: it asserted the old "A side chat asks a question". With the one-line change below it PASSES.

## Screenshots
- `docs/screenshots/parity/shell-subagent-attention/01`: pair checked. Stock lists only the parent ("Approval") and says "Subagent needs approval · Child B". Emacs shows the same label and wording, with the children nested (by design).
  - Difference: stock also puts an "Approval needed from Child B" card with Decline/Approve in the parent's composer. T3 Shell only names the child in the header; you approve in the child's shell.
- `docs/screenshots/parity/shell-subagent-attention/02`: pair checked. In both clients the parent is "Waiting" on Working, not flagged, and stock says "Subagent needs input Child QB".
- `docs/screenshots/parity/shell-delegated-attention/01`: **not a real pair**. The harness web client pairs with the main server only, so stock shows no roll-up, only "Peer task on CN-…" under Lineage.
- `docs/screenshots/parity/shell-delegated-attention/02`: Emacs only.

## Ledger
- Nested subagent attention: **done**.
- Delegated attention: **done-unpaired**.

## Not verified or still open
- The helper's `shelf`, `canSnooze` and `projectActivity` do not see delegated flags. The project index shows no Attention for a flagged delegator; its sidebar section is still correct. A fix needs a helper change, which I did not write.
- User-only questions are tested only in ERT.

## Diff to apply
- `t3-shell.el`: the header leads with the child-input line and the Delegated from segment, and shell headers redraw when rows change.
- `t3-shell-lifecycle.el`: `t3-shell-parent` follows `delegatedFrom`.
- `shell-sidebar-attention.el`: expects stock's wording.

`git apply --check` passes on the current tree.

```diff
--- a/t3-shell.el
+++ b/t3-shell.el
@@ -408,6 +408,9 @@
                  (env (t3-shell-session-env session))
                  (sep (propertize " ➤ " 'face 't3-shell-dim)))
       (concat " "
+              ;; First, so a narrow window still shows that a child waits.
+              (t3-shell--header-child-inputs session)
+              (t3-shell--header-delegator session)
               (propertize (t3-shell--provider-label model) 'face 'bold)
               sep (t3-shell--header-segment (t3-shell--model-label model) #'t3-shell-set-model "Change model (C-c C-v)")
               sep (t3-shell--header-segment (if (equal interaction "plan") "Plan" "Default") #'t3-shell-cycle-interaction-mode "Interaction mode (C-c C-m)")
@@ -425,6 +428,35 @@
                 "")
               "  " (t3-shell--header-status session)))))
 
+(defun t3-shell--header-delegator (session)
+  "Stock's Delegated from row: the thread on another server that delegated SESSION's."
+  (pcase (t3-shell-row-delegator (t3-shell-session-env session) (t3-shell-session-thread session))
+    (`(,env ,_ ,title)
+     (concat (t3-shell--header-segment
+              (concat "⇠ Delegated from " (or title "a thread")
+                      (if env (concat " @ " (t3-shell-env-label env)) ""))
+              #'t3-shell-parent (if env "Open the delegating thread (C-c C-x p)" "Its server is not connected here"))
+             (propertize " ➤ " 'face 't3-shell-dim)))
+    (_ "")))
+
+(defun t3-shell--header-child-inputs (session)
+  "Stock's child-input line: subagents, side chats or delegated tasks of SESSION waiting on you."
+  (if-let* (((not (eq (t3-shell-session-status session) 'blocked)))
+            (id (t3-shell-session-thread-id session))
+            (children (t3-shell-child-inputs (t3-shell-session-env session) id)))
+      (concat (propertize (concat "⚠ " (t3-shell-child-inputs-title (mapcar #'cdr children)) ": "
+                                  (mapconcat (lambda (child) (t3-shell-string (alist-get 'title (cdr child))))
+                                             children ", "))
+                          'face 'warning)
+              (propertize " ➤ " 'face 't3-shell-dim))
+    ""))
+
+(defun t3-shell--refresh-headers ()
+  "Redraw shell header lines: a child's or a delegated task's request shows there."
+  (dolist (buffer (t3-shell-buffers)) (with-current-buffer buffer (force-mode-line-update))))
+
+(add-hook 't3-shell-rows-changed-hook #'t3-shell--refresh-headers)
+
 (defun t3-shell--header-status (session)
   "SESSION's status icon; a launched thread that never ran shows its shelf, as stock does."
   (let ((status (t3-shell-session-status session))
--- a/t3-shell-lifecycle.el
+++ b/t3-shell-lifecycle.el
@@ -148,13 +148,19 @@
                      (t3-shell-open-thread (t3-shell-session-env session) id t))))))))))
 
 (defun t3-shell-parent ()
-  "Open the thread this side chat or fork came from."
+  "Open the thread this side chat, subagent or fork came from, or the thread on another
+server that delegated it."
   (interactive)
   (let* ((session (t3-shell-lifecycle--live-session))
-         (lineage (alist-get 'lineage (t3-shell-session-thread session)))
-         (parent (alist-get 'parentThreadId lineage)))
+         (env (t3-shell-session-env session))
+         (thread (t3-shell-session-thread session))
+         (parent (t3-shell-string (alist-get 'parentThreadId (alist-get 'lineage thread)))))
+    (unless parent
+      (pcase (t3-shell-row-delegator env thread)
+        (`(nil ,_ ,title) (user-error "Delegated from %s, on a server not connected here" (or title "a thread")))
+        (`(,delegator ,id ,_) (setq env delegator parent id))))
     (unless parent (user-error "This thread has no parent"))
-    (t3-shell-open-thread (t3-shell-session-env session) parent t)))
+    (t3-shell-open-thread env parent t)))
 
 (defun t3-shell-merge-back ()
   "Merge this fork's latest completed run back into its source thread and open it."
--- a/tests/stock/shell-sidebar-attention.el
+++ b/tests/stock/shell-sidebar-attention.el
@@ -61,10 +61,10 @@
                                                               (t3-shell-row-list env))))
                              90)
          (setq child (alist-get 'id child))
-         (t3-shell-test-wait "Parent labelled Input" (lambda () (string-match-p "Parent +Input\n.*A side chat asks a question" (or (funcall line "Parent") ""))) 30)
+         (t3-shell-test-wait "Parent labelled Input" (lambda () (string-match-p "Parent +Input\n.*Side chat needs input" (or (funcall line "Parent") ""))) 30)
          (when (string-match-p "Input" (funcall line "Unrelated")) (error "Unrelated shows the side chat's question"))
          (unless (eq 'attention (t3-sidebar-test-section sidebar "Parent")) (error "Parent is not under Needs input"))
-         (princ "The side chat's question put Parent under Needs input, labelled Input with a side-chat detail; Unrelated was untouched.\n")
+         (princ "The side chat's question put Parent under Needs input, labelled Input, detail \"Side chat needs input\"; Unrelated was untouched.\n")
          (t3-stock-snap "02-child-attention" :path "/")
          ;; Stock archiving drops the question; snooze both, then a restored side chat that asks again wakes only Parent.
          (funcall organize child "archive")
```

## Follow-up (after 31ba8ed)

### 1. Answering a child's approval from the parent
Stock's `ChildThreadApprovals.tsx` comes from `createChildThreadApprovalsAtom` in `threadRequests.ts`.
- Above the parent's composer, stock shows one card per pending approval of every waiting descendant: subagents, side chats, and tasks delegated to linked environments.
- Each card shows "Approval needed from TITLE", the prompt, the app name, the reason, and the approval options.
- When the provider has exited, the options are replaced by "Provider process is gone…".
- A decision calls `respondToApproval` on the child's own environment and thread.
- Questions are not shown as cards. The parent gets only "Subagent needs input · Open question".
- To read a child's approval, stock subscribes to that child's detail.

T3 Shell now does the same:
- **Session layer (`t3-shell-session.el`)**:
  - `t3-shell--sync-child-details` opens a session with no buffer for each child that asks a shown parent for approval, and closes it when the request settles.
  - A child's projection redraws its parents through `t3-shell--notify-parents`.
  - `t3-shell-child-approvals` returns the parent's pending child approvals.
- **UI (`t3-shell-ui.el`)**: `t3-shell-ui-child-approval-block` draws the card at the end of the parent's transcript.
  - Keys match the permission card: y, !, n, C-c C-k. `o`/`v` open the child.
  - The decision goes through `t3-shell-thread-call CHILD-ENV CHILD "respond"`.
  - `t3-shell-jump-to-request` lands on the card.

### 2. Project index
The index reads the helper's `projectActivity`. The roll-up now sets it to Attention (4) on a flagged active or working listed thread, and restores the helper's value on every pass (`t3-helper-project-activity`). It is done in Elisp; the helper is unchanged.

### Tests
- ERT: 3 new tests (card and respond, detail open and close, index Attention). They fail on HEAD; all 39 pass now. All unit files pass and byte-compile is clean.
- `shell-subagent-attention`: y on the parent's card accepts Child B's request. Child B runs the command and completes, then the flags, the card and the detail subscription clear.
- `shell-delegated-attention`: the index shows Attention for the delegator's project. y on the delegator's "Approval needed from Peer task" card answers on the peer, the task prints DELEGATED-DONE, then the flag, card and Attention clear.
- Regression runs: shell-sidebar, shell-sidebar-attention, shell-sidebar-rows, shell-sidebar-shelf, shell-projects, shell-requests and shell-approvals all PASS.

### Screenshots
- `docs/screenshots/parity/shell-subagent-attention/01`: pair checked. Both show the "Approval needed from Child B" card with `touch nested-file`, and stock's Decline/Approve/More match Emacs's Reject/Allow/Always Allow.
  - Difference: stock puts the card in the composer, Emacs at the end of the transcript.
- The delegated card cannot be paired, because the harness web client connects to the main server only.

### Not verified
- The "Provider process is gone" card (non-live request) is covered by code only, not by a test.

## Delegated shots as real pairs (after e680d01)

The stock web client now shows both delegated shots once it knows the peer.

- `tests/stock/web-screens.mjs` has an opt-in request field, `addEnvironmentHost` with
  `addEnvironmentPairingFile`. Before that shot it opens Settings › Connections, clicks
  "Add environment", fills Host and Pairing code inside the dialog, clicks the dialog's own
  "Add environment" button and waits for stock's "Backend added" toast. Headless, the dialog can
  stay on "Adding…" after success, so the toast is the success signal, not the dialog closing.
  The harness keeps one browser context and page for the whole run, so the saved environment
  lasts for later shots. Requests without the field behave as before (`shell-subagent-attention`
  with screens still passes).
- The setup mints a browser pairing credential on the peer (`t3 auth pairing create`, written to
  a file under `umask 077`, never in argv) and exports `T3_TEST_PEER_PAIRING_FILE`.
- Shot 01 adds the peer and waits for "Approval needed from Peer task"; shot 02 opens the peer
  task's route and waits for "Subagent of".

Comparison:

- 01: both show the card in the delegator's composer with the command `touch delegated-file`.
  Stock adds an inline "Subagent needs approval · Open approval" row and a Lineage panel; T3 Shell
  puts "Subagent needs approval: Peer task" in the header and nests the task in the sidebar.
  Stock's sidebar lists only the delegator (it does not show the task there). Buttons differ:
  stock Decline/Approve/More, T3 Shell Allow/Always Allow/Reject/Open thread.
- 02: stock shows "Subagent of · Delegator on CN-…" and a "From T3 Code · CN-…" badge; T3 Shell's
  header says "⇠ Delegated from Delegator @ stock". Stock names environments by server label
  (both fixtures share the host name); T3 Shell uses its own environment names.

The scenario passes with and without screenshots. Shots are in
`docs/screenshots/parity/shell-delegated-attention/` (01 and 02, each with `.t3.png`).
