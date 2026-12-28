;;; t3-shell-session.el --- Session records and events for T3 Shell -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; The session layer sits between the helper transport and every UI module.
;;
;; * Rows: each connected environment keeps every live thread's T3 shell row
;;   (status, pending request, last visible message, shelf, unread).  Sidebar,
;;   switcher and program status read rows only, so they see every thread
;;   without subscribing to its transcript.
;; * Sessions: a thread with an open buffer holds a detail subscription and its
;;   full projection.  A session without a thread is an unsent draft.
;; * Events: `t3-shell-subscribe-to' delivers the same event names
;;   agent-shell-vertico consumes (state-changed, turn-complete,
;;   permission-request, ...), derived from row and projection changes.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell-client)

(cl-defstruct (t3-shell-session (:constructor t3-shell-session--make) (:copier nil))
  env thread-id buffer projection history
  ;; Derived status symbol and, when blocked, `permission' or `question'.
  (status 'new) blocked-kind
  ;; Unsent draft settings: plist with :project-id :model-selection :runtime-mode
  ;; :interaction-mode :workspace-strategy.
  draft
  opening opened failure
  ;; Non-nil when the thread's stream or its opening failed, or another environment took over
  ;; the address; the thread is reopened when its environment reconnects.
  lost
  ;; Item id -> status string, to report tool and message progress once.
  (seen (make-hash-table :test #'equal))
  created-at
  ;; The environment id the session was opened on; a draft never launches on another.
  env-id
  ;; Connect generation of the most recent automatic reopen attempt.
  reopen-generation
  ;; Pending secret and link cards have no runtime request entry.
  pending-cards
  ;; The agent's guess at the next prompt; see `t3-shell-suggest'.
  suggestion
  ;; Options chosen on question cards but not sent: request id -> question id -> labels.
  picks
  ;; What T3 sent on demand of tool items: item id -> (REVISION GENERATION STATE ITEM),
  ;; see `t3-shell-ui--detail'.
  details
  ;; What a look at the thread's folder said after a turn failed for want of it:
  ;; (FAILURE . STATE), see `t3-shell-workspace-missing'.
  folder
  ;; What T3 last said of the setup of the thread's new worktree, see `t3-shell-workspace-setup'.
  setup)

(defvar t3-shell--sessions nil "Live sessions, newest first.")

(defvar t3-shell--rows (make-hash-table :test #'equal)
  "Environment URL -> hash table of thread id -> row alist.")
(defvar t3-shell--row-order (make-hash-table :test #'equal)
  "Environment URL -> thread ids in T3's navigator order.")
(defvar t3-shell--older-settled (make-hash-table :test #'eq :weakness 'key)
  "Environment to Settled cutoff and counts missing from live rows.")
(defvar t3-shell--projects (make-hash-table :test #'equal)
  "Environment URL -> list of project alists.")
(defvar t3-shell--closes-after-reconnect (make-hash-table :test #'eq :weakness 'key)
  "Environment to thread ids closed while it was not connected.
The helper keeps their subscriptions across a reconnect; close them then.")
(defvar t3-shell--closing nil
  "One (ENV . THREAD-ID) for each \"close\" the helper has not answered yet.
Until then a frame for that thread belongs to the closed subscription, even
when the thread has been opened again.")
(defvar t3-shell--projects-loaded (make-hash-table :test #'equal)
  "Environment URL -> non-nil once a projects list has been loaded.")
(defvar t3-shell--row-refresh (make-hash-table :test #'equal)
  "Environment URL -> plist (:again :callbacks :next-callbacks) while refreshing.")
(defvar t3-shell--last-env-ids (make-hash-table :test #'equal)
  "Environment URL -> last connected environment id seen for that URL.")
(defvar t3-shell--refreshed-generation (make-hash-table :test #'equal)
  "Environment URL -> connect-generation already queued for initial refresh.")
(defvar t3-shell--rows-version 0
  "Monotonic counter incremented whenever row tables change.")
(defvar t3-shell--child-index-cache nil
  "Cached (ROW-TABLE ROWS-VERSION CHILDREN) for all connected environments.")
(defvar t3-shell--provider-banners (make-hash-table :test #'equal)
  "Environment URL -> list of active provider banners.")

(defun t3-shell-provider-banners (env)
  "List of active provider banner alists for ENV."
  (append (gethash (t3-shell-env-url env) t3-shell--provider-banners) nil))

(defvar t3-shell--workflow-needs (make-hash-table :test #'equal)
  "Environment URL -> how many workflow runs there wait for the user.")

(defun t3-shell-workflow-needs (env)
  "How many workflow runs on ENV wait for the user."
  (gethash (t3-shell-env-url env) t3-shell--workflow-needs 0))

(defvar t3-shell-workflow-needs-functions nil
  "Abnormal hook run with (ENV OLD NEW) when the runs that wait on ENV change.
Both are numbers, as `t3-shell-workflow-needs' returns.  OLD is nil for the
first number after a connection.")

(defvar t3-shell-rows-changed-hook nil
  "Hook run after any environment's rows or projects change.")

(defvar t3-shell-thread-status-functions nil
  "Abnormal hook run when a thread needs the user, resumes or ends a turn.
It covers every thread of a connected server, with or without a buffer, but
not the first sight of a thread.  Functions get (ENV ROW OLD NEW), where OLD
and NEW are statuses as `t3-shell-row-status' names them, except that a thread
is also `blocked' while one of its subagents or tasks, or a guest's message,
waits for the user.  Going back to a turn that ended before the guest's
message was answered is not reported.
OLD and NEW are the same when one request, or one turn, directly followed
another.  What happened while a server was away is reported once, on the
first refresh after it is back.")

(defvar t3-shell--thread-statuses (make-hash-table :test #'eq :weakness 'key)
  "Environment -> hash table of thread id -> `t3-shell--thread-status'.")

(defvar t3-shell--row-refresh-finished-hook nil
  "Hook run after a row refresh settles, including on failure.")

;;;; Subscriptions

(defvar t3-shell--subscriptions nil
  "List of (TOKEN EVENT SESSION FUNCTION).")
(defvar t3-shell--subscription-counter 0)

(cl-defun t3-shell-subscribe-to (&key event session on-event)
  "Call ON-EVENT for EVENT (a string, or nil for all) on SESSION (nil for all).
ON-EVENT receives a plist with :event, :session and :data, a plist.  Return a
token for `t3-shell-unsubscribe'.  Only threads with a session send events;
for all threads see `t3-shell-thread-status-functions'.

Status, as `t3-shell-row-status' names it:
  \"state-changed\"        :from, :to, :kind (`permission' or `question')
  \"permission-request\"   the thread waits for an approval
  \"question-request\"     the thread waits for an answer
  \"turn-complete\"        :status it ended with
  \"idle\"                 the turn finished or was stopped
  \"error\"                :message; a turn or the thread's stream failed
  \"rate-limit-rejected\"  :reset-at (an ISO time or nil)

Transcript; an :item is T3's turn item as an alist, :first is non-nil the
first time it is seen:
  \"input-submitted\"      :text
  \"agent-message-chunk\"  :item, :first; its text so far
  \"tool-call-update\"     :item, :first
  \"permission-response\"  :decision
  \"question-response\"    you answered
  \"projection\"           the session's projection was replaced
  \"history-paged\"        older history was loaded

Thread and connection:
  \"session-restored\"     the thread is open, also after a reconnect
  \"title-changed\"        :title
  \"shelf-changed\"        :shelf
  \"branch-changed\"       :branch in the project checkout
  \"worktree-setup\"       the setup of its new worktree went on or ended
  \"notices-changed\"      the thread moves, or its background work changed
  \"thread-deleted\"       :message
  \"clean-up\"             the session is closed
  \"connection\"           :state (`connecting', `connected', `disconnected')
  \"provider-banners\"     :env, :banners; also sent once with no session"
  (let ((token (cl-incf t3-shell--subscription-counter)))
    (push (list token event session on-event) t3-shell--subscriptions)
    token))

(defun t3-shell-unsubscribe (token)
  "Remove the subscription TOKEN."
  (setq t3-shell--subscriptions (cl-remove token t3-shell--subscriptions :key #'car)))

(defun t3-shell--emit (event session &optional data)
  (dolist (entry t3-shell--subscriptions)
    (pcase-let ((`(,_ ,wanted ,target ,fn) entry))
      (when (and (or (null wanted) (equal wanted event))
                 (or (null target) (eq target session)))
        (condition-case-unless-debug err
            (funcall fn (list :event event :session session :data data))
          (error (message "T3 Shell %s handler: %s" event (error-message-string err))))))))

;;;; Rows

(defconst t3-shell-provider-names '(("claudeAgent" . "Claude") ("codex" . "Codex") ("antigravity" . "Antigravity"))
  "T3's names for its built-in provider instances, by instance id.")

(defun t3-shell-row-provider (row)
  "The name of the provider ROW runs on, or nil.
An instance you added yourself goes by the id you gave it."
  (when-let* ((id (or (t3-shell-string (alist-get 'providerInstanceId row))
                      (t3-shell-string (alist-get 'instanceId (alist-get 'modelSelection row))))))
    (alist-get id t3-shell-provider-names id nil #'equal)))

(defun t3-shell-rows (env)
  "Hash table of ENV's thread rows keyed by thread id."
  (or (gethash (t3-shell-env-url env) t3-shell--rows)
      (puthash (t3-shell-env-url env) (make-hash-table :test #'equal) t3-shell--rows)))

(defun t3-shell-row (env thread-id)
  "ENV's row for THREAD-ID, or nil."
  (and env thread-id (gethash thread-id (t3-shell-rows env))))

(defun t3-shell-row-list (env)
  "ENV's rows in T3's navigator order.
Pinned, active, working, snoozed, settled, archived."
  (let ((table (t3-shell-rows env)))
    (delq nil (mapcar (lambda (id) (gethash id table)) (gethash (t3-shell-env-url env) t3-shell--row-order)))))

(defun t3-shell-all-rows ()
  "All rows of connected environments as a list of (ENV . ROW).
Each server's rows are in T3's order."
  (mapcan (lambda (env) (mapcar (lambda (row) (cons env row)) (t3-shell-row-list env)))
          (t3-shell-connected-environments)))

(defun t3-shell-projects (env)
  "ENV's projects."
  (gethash (t3-shell-env-url env) t3-shell--projects))

(defun t3-shell-projects-loaded-p (env)
  "Non-nil once ENV's projects have been fetched in this session."
  (and (gethash (t3-shell-env-url env) t3-shell--projects-loaded) t))

(defun t3-shell-project (env project-id)
  "ENV's project with PROJECT-ID."
  (seq-find (lambda (project) (equal (alist-get 'id project) project-id)) (t3-shell-projects env)))

(defun t3-shell-project-name (env project-id)
  "Short name of PROJECT-ID in ENV."
  (let ((project (t3-shell-project env project-id)))
    (cond ((null project) "T3")
          ((t3-shell-truthy (alist-get 'scratch project)) "No project")
          (t (or (t3-shell-string (alist-get 'title project))
                 (file-name-nondirectory (directory-file-name (or (alist-get 'workspaceRoot project) "")))
                 "project")))))

(defun t3-shell--repository-display-name (identity)
  "IDENTITY's repository display name (stock's repositoryGroupingDisplayNameOf)."
  (if-let* ((origin (alist-get 'origin identity)))
      (or (t3-shell-string (alist-get 'displayName origin)) (t3-shell-string (alist-get 'canonicalKey origin)))
    (t3-shell-string (alist-get 'displayName identity))))

(defun t3-shell--group-title (projects)
  "Stock's shared checkout title, repository label or repository name, else nil."
  (cl-flet ((unique (values)
              (delete-dups (delq nil (mapcar (lambda (v) (and (stringp v) (t3-shell-string (string-trim v))))
                                              values)))))
    (let* ((titles (unique (mapcar (lambda (p) (alist-get 'title p)) projects)))
           (identities (mapcar (lambda (p) (alist-get 'repositoryIdentity p)) projects))
           (names (unique (mapcar #'t3-shell--repository-display-name identities)))
           (repos (unique (mapcar (lambda (i) (alist-get 'name i)) identities))))
      (cond ((and (= 1 (length titles))
                  (or (seq-some (lambda (p) (t3-shell-truthy (alist-get 'hasCustomTitle p))) projects)
                      (not (or (member (car titles) names) (member (car titles) repos)))))
             (car titles))
            ((= 1 (length names)) (car names))
            ((= 1 (length repos)) (car repos))))))

(defun t3-shell--queued-entries (projection)
  "Queued (RUN . MESSAGE) pairs in delivery order, excluding delegated tasks."
  (when-let* ((runs (seq-filter (lambda (run)
                                 (and (equal (alist-get 'status run) "queued")
                                      (not (alist-get 'delegatedTaskId run))))
                               (alist-get 'runs projection))))
    (let ((messages (make-hash-table :test #'equal)))
      (seq-doseq (message (alist-get 'messages projection))
        (puthash (alist-get 'id message) message messages))
      ;; Match upstream getUserQueuedThreadRuns: automatic completions and
      ;; notifications aren't user-editable queue entries.
      (cl-loop for run in (sort runs :key (lambda (run)
                                            (let ((ordinal (or (alist-get 'ordinal run) 0)))
                                              (list (or (alist-get 'queuePosition run) ordinal) ordinal))))
               for message = (gethash (alist-get 'userMessageId run) messages)
               unless (or (alist-get 'delegatedCompletion message) (alist-get 'notification message))
               collect (cons run message)))))

(defcustom t3-shell-working-shelf t
  "Non-nil keeps running threads on a Working shelf.
Stock's sidebar setting does the same."
  :type 'boolean :group 't3-shell)

(defun t3-shell--run-refresh-callbacks (callbacks failure)
  (dolist (cb (nreverse (delq nil callbacks)))
    (condition-case err
        (funcall cb failure)
      (error (message "T3 Shell refresh callback error: %s" (error-message-string err))))))

(defun t3-shell--thread-rows (result)
  "Rows in a paged RESULT or the older unwrapped helper reply."
  (if (and (consp result) (assq 'threads result)) (alist-get 'threads result) result))

(defun t3-shell--archived-snapshot (env project-id)
  "Read ENV's thread rows including the archive, without fetching settled pages."
  (t3-shell--thread-rows
   (t3-shell-request-sync env "threads" `(,@(and project-id `((projectId . ,project-id))) (olderPages . 0)) 30)))

(defun t3-shell--start-row-refresh (env callbacks)
  (let* ((url (t3-shell-env-url env))
         (entry (list :again nil :callbacks callbacks :next-callbacks nil)))
    (puthash url entry t3-shell--row-refresh)
    (t3-shell-request
     env "projects" nil
     (lambda (projects proj-failure)
       (unless proj-failure
         (puthash url projects t3-shell--projects))
       (t3-shell-request
        env "threads" `((archived . :false) (olderPages . 0)
                        (workingShelf . ,(if t3-shell-working-shelf t :false)))
        (lambda (result failure)
          (let ((current (gethash url t3-shell--row-refresh)))
            (remhash url t3-shell--row-refresh)
            (unless proj-failure (puthash url t t3-shell--projects-loaded))
            (unless failure
              (puthash env (alist-get 'olderSettled result) t3-shell--older-settled)
              (t3-shell--apply-rows env (t3-shell--thread-rows result)))
            (let ((err (or failure proj-failure)))
              (t3-shell--run-refresh-callbacks (plist-get current :callbacks) err))
            (run-hooks 't3-shell--row-refresh-finished-hook)
            (when (plist-get current :again)
              (t3-shell--start-row-refresh env (plist-get current :next-callbacks))))))))))

(defun t3-shell-refresh-rows (env &optional callback)
  "Reload ENV's rows and projects; coalesce overlapping refreshes."
  (let* ((url (t3-shell-env-url env))
         (entry (gethash url t3-shell--row-refresh)))
    (if entry
        (progn
          (plist-put entry :again t)
          (when callback
            (plist-put entry :next-callbacks (cons callback (plist-get entry :next-callbacks)))))
      (t3-shell--start-row-refresh env (when callback (list callback))))))

(defun t3-shell--apply-rows (env rows)
  (let* ((table (t3-shell-rows env))
         (old (copy-hash-table table)))
    (clrhash table)
    (dolist (row rows) (puthash (alist-get 'id row) row table))
    (puthash (t3-shell-env-url env) (mapcar (lambda (row) (alist-get 'id row)) rows) t3-shell--row-order)
    (setq t3-shell--child-index-cache nil)
    (dolist (session t3-shell--sessions)
      (when (and (eq (t3-shell-session-env session) env) (t3-shell-session-thread-id session))
        (let* ((id (t3-shell-session-thread-id session))
               (before (gethash id old))
               (after (gethash id table)))
          (when after (t3-shell--row-changed session before after)))))
    (t3-shell--roll-up-delegated)
    (cl-incf t3-shell--rows-version)
    (t3-shell--sync-child-details)
    (run-hooks 't3-shell-rows-changed-hook)
    (t3-shell--report-thread-statuses)))

(defun t3-shell-row-guest-p (row)
  "Whether a guest's message waits for the user in shared thread ROW."
  (let ((count (alist-get 'pendingGuestMessageCount row)))
    (and (natnump count) (> count 0))))

(defun t3-shell--thread-status (row)
  "What `t3-shell-thread-status-functions' compares of ROW.
The value is (STATUS KIND REQUEST-ID COMPLETED-AT).  KIND is `guest' while
only a guest's message waits."
  (pcase-let ((`(,status . ,kind) (t3-shell-row-status row))
              (attention (t3-shell--present (alist-get 'attention row))))
    (when (and attention (not (eq status 'blocked)))
      (setq status 'blocked kind (if (equal attention "approval") 'permission 'question)))
    (when (and (t3-shell-row-guest-p row) (not (eq status 'blocked)))
      (setq status 'blocked kind 'guest))
    (list status kind (and (eq status 'blocked) (alist-get 'id (alist-get 'pendingRuntimeRequest row)))
          (t3-shell-string (alist-get 'latestRunCompletedAt row)))))

(defun t3-shell--thread-status-changed-p (old new)
  "Whether NEW, a `t3-shell--thread-status', is news after OLD."
  (pcase-let ((`(,status ,kind ,request ,completed) old))
    (or (and (not (equal (list status kind request) (take 3 new)))
             ;; Once a guest is answered, a turn that ended before that is no news.
             (not (and (eq kind 'guest) (equal completed (nth 3 new))
                       (not (memq (car new) '(blocked working))))))
        ;; Another turn ran and ended between two refreshes.
        (and (memq status '(done failed limited stopped background))
             (nth 3 new) (or (null completed) (string< completed (nth 3 new)))))))

(defun t3-shell--report-thread-statuses ()
  "Run `t3-shell-thread-status-functions' for each thread whose status changed.
A row can also change with another server's rows: a task delegated to that
server asks through its delegator here."
  (let (changes)
    (dolist (env (t3-shell-connected-environments))
      (let ((old (gethash env t3-shell--thread-statuses))
            (new (make-hash-table :test #'equal)))
        (maphash (lambda (id row)
                   (let ((before (and old (gethash id old))) (after (t3-shell--thread-status row)))
                     (puthash id after new)
                     (when (and before (t3-shell--thread-status-changed-p before after))
                       (push (list env row (car before) (car after)) changes))))
                 (t3-shell-rows env))
        (puthash env new t3-shell--thread-statuses)))
    (dolist (change (nreverse changes))
      (apply #'run-hook-with-args 't3-shell-thread-status-functions change))))

;;;; Children that need you (subagents, side chats, delegated tasks)

(defun t3-shell--present (value) (and (t3-shell-truthy value) value))

(defun t3-shell-row-delegator (env row)
  "ROW's `delegatedFrom' as (DELEGATOR-ENV THREAD-ID TITLE).
The value is non-nil only when it names another environment. DELEGATOR-ENV is
nil when that environment is not connected here (stock DelegatedFromRow)."
  (when-let* ((from (t3-shell--present (alist-get 'delegatedFrom row)))
              (id (t3-shell-string (alist-get 'environmentId from)))
              ((not (equal id (t3-shell-env-id env)))))
    (let* ((delegator (t3-shell-env-by-id id))
           (delegator (and delegator (eq (t3-shell-env-state delegator) 'connected) delegator))
           (thread (alist-get 'threadId from)))
      ;; Its title now when that server is connected here, else the one it had at delegation.
      (list delegator thread
            (or (and delegator (t3-shell-string (alist-get 'title (t3-shell-row delegator thread))))
                (t3-shell-string (alist-get 'title from)))))))

(defun t3-shell-row-parent (env row)
  "(PARENT-ENV . THREAD-ID) of the thread ROW shows under.
That is a side chat's or subagent's parent on ENV, else the delegator of a task
a connected environment delegated here (stock isShownUnderParent).  Nil for a
listed thread."
  (let ((lineage (alist-get 'lineage row)))
    (if (or (equal (alist-get 'relationshipToParent lineage) "subagent")
            (t3-shell-truthy (alist-get 'sideChat lineage)))
        (when-let* ((parent (t3-shell-string (alist-get 'parentThreadId lineage)))) (cons env parent))
      (pcase (t3-shell-row-delegator env row)
        (`(,(and delegator (pred identity)) ,id ,_) (cons delegator id))))))

(defun t3-shell--request-kind (row)
  "`approval' or `user_input' for ROW's pending request.
This follows stock's pendingSubagentRequest."
  (let ((kind (alist-get 'kind (t3-shell--present (alist-get 'pendingRuntimeRequest row)))))
    (cond ((or (null kind) (equal kind "auth_refresh")) nil)
          ((equal kind "user_input") "user_input")
          (t "approval"))))

(defun t3-shell--child-run-live-p (row)
  "Whether ROW's run is live (stock isChildRunLive)."
  (if (assq 'activityRunStatus row)
      (t3-shell--present (alist-get 'activityRunStatus row))
    (member (alist-get 'status row) '("preparing" "starting" "running" "waiting"))))

(defun t3-shell-child-request (row)
  "What ROW, a child thread, asks of its parent's user, or nil.
This is stock's subagentRequest and sideChatRequest.  A side chat asks
directly; a subagent or delegated task counts while its run is live, and
Claude's native subagents, which ask on their parent, never count."
  (let ((lineage (alist-get 'lineage row))
        (request (t3-shell--request-kind row)))
    (cond ((null request) nil)
          ((t3-shell-truthy (alist-get 'sideChat lineage)) request)
          ((and (or (equal (alist-get 'relationshipToParent lineage) "subagent")
                    (t3-shell--present (alist-get 'delegatedFrom row)))
                (not (and (equal (alist-get 'relationshipToParent lineage) "subagent")
                          (equal (alist-get 'creationSource row) "provider")))
                (t3-shell--child-run-live-p row))
           request))))

(defun t3-shell--children-by-parent ()
  "Index connected child rows by (ENVIRONMENT-URL . PARENT-ID)."
  (if (and (eq (nth 0 t3-shell--child-index-cache) t3-shell--rows)
           (eql (nth 1 t3-shell--child-index-cache) t3-shell--rows-version))
      (nth 2 t3-shell--child-index-cache)
    (let ((children (make-hash-table :test #'equal)))
      (dolist (entry (t3-shell-all-rows))
        (when-let* ((parent (t3-shell-row-parent (car entry) (cdr entry))))
          (push entry (gethash (cons (t3-shell-env-url (car parent)) (cdr parent)) children))))
      (maphash (lambda (key rows) (puthash key (nreverse rows) children)) children)
      (setq t3-shell--child-index-cache (list t3-shell--rows t3-shell--rows-version children))
      children)))

(defun t3-shell-child-inputs (env thread-id)
  "Descendants of THREAD-ID on ENV that wait for the user.
The value is a list of (ENV . ROW) entries: its subagents and side chats, and
tasks it delegated to connected environments, at any depth (stock
childThreadInputsAtom)."
  (let* ((children (t3-shell--children-by-parent))
         (root (cons (t3-shell-env-url env) thread-id))
         (seen (make-hash-table :test #'equal))
         (pending (list root)) (tail pending) out)
    (puthash root t seen)
    (while pending
      (let ((key (car pending)))
        (dolist (child (gethash key children))
          (let ((child-key (cons (t3-shell-env-url (car child)) (alist-get 'id (cdr child)))))
            (unless (gethash child-key seen)
              (puthash child-key t seen)
              (setcdr tail (list child-key))
              (setq tail (cdr tail))
              (when (t3-shell-child-request (cdr child)) (push child out))))))
      (setq pending (cdr pending)))
    (nreverse out)))

(defun t3-shell--ancestors (env thread-id)
  "Index ancestors of ENV's THREAD-ID, including linked-machine parents."
  (let ((seen (make-hash-table :test #'equal)) parent key)
    (while (and (setq parent (t3-shell-row-parent env (t3-shell-row env thread-id)))
                (setq key (cons (t3-shell-env-url (car parent)) (cdr parent)))
                (not (gethash key seen)))
      (puthash key t seen)
      (setq env (car parent) thread-id (cdr parent)))
    seen))

(defun t3-shell-child-inputs-title (children)
  "Stock's childThreadInputsTitle for CHILDREN.
CHILDREN is a list of child rows that wait for the user."
  (let* ((count (length children))
         (approvals (seq-count (lambda (row) (equal "approval" (t3-shell--request-kind row))) children))
         (need (cond ((zerop approvals) "input") ((= approvals count) "approval") (t "you")))
         (sides (seq-count (lambda (row) (t3-shell-truthy (alist-get 'sideChat (alist-get 'lineage row)))) children))
         (kind (cond ((= sides count) 'side) ((zerop sides) 'subagent) (t 'thread))))
    (if (= count 1)
        (format "%s needs %s" (if (eq kind 'side) "Side chat" "Subagent") need)
      (format "%d %s need %s" count (pcase kind ('side "side chats") ('subagent "subagents") (_ "threads")) need))))

(defun t3-shell-request-owner-label (env row &optional exact)
  "Readable owner of ROW on ENV; EXACT also includes the thread ID."
  (format "%s @ %s%s" (t3-shell--one-line (or (t3-shell-string (alist-get 'title row)) "Untitled"))
          (t3-shell--one-line (t3-shell-env-display-label env))
          (if exact (format " [%s]" (t3-shell--one-line (alist-get 'id row))) "")))

(defun t3-shell-child-attention-label (entry &optional exact)
  "Kind of attention and owner of child ENTRY; EXACT includes its thread ID."
  (format "%s: %s" (if (equal "user_input" (t3-shell--request-kind (cdr entry))) "Question" "Approval")
          (t3-shell-request-owner-label (car entry) (cdr entry) exact)))

(defun t3-shell--row-put (table id key value)
  "Set KEY to VALUE in the row ID of TABLE, in place."
  (let ((row (gethash id table)))
    (if-let* ((cell (assq key row))) (setcdr cell value) (puthash id (cons (cons key value) row) table))))

(defun t3-shell--roll-up-delegated ()
  "Flag delegators whose tasks in other connected environments wait for the user.
Stock's delegatedSubagentRequestsAtom: an approval, or a user-only question, of
a task (its own or one rolled up from its subagents) flags the delegating
thread in `attention' and climbs its subagent and side-chat chain; ordinary
questions go to the coordinator.  Rows keep the helper's own values in
`t3-helper-attention' and `t3-helper-project-activity', so every pass starts
from them; a flagged active thread's projectActivity becomes Attention."
  (let ((envs (t3-shell-connected-environments))
        (flags (make-hash-table :test #'equal)))
    (dolist (env envs)
      (let ((table (t3-shell-rows env)))
        (maphash (lambda (id row)
                   (if (assq 't3-helper-attention row)
                       (progn (t3-shell--row-put table id 'attention (alist-get 't3-helper-attention row))
                              (t3-shell--row-put table id 'projectActivity (alist-get 't3-helper-project-activity row)))
                     (t3-shell--row-put table id 't3-helper-attention (alist-get 'attention row))
                     (t3-shell--row-put table id 't3-helper-project-activity (alist-get 'projectActivity row))))
                 table)))
    (let ((flag (lambda (env id request)
                  (let ((seen nil) (changed nil))
                    (while (and id (not (member id seen)))
                      (push id seen)
                      (let ((key (cons (t3-shell-env-url env) id)))
                        (unless (equal (gethash key flags) "approval")
                          (unless (equal (gethash key flags) request) (setq changed t))
                          (puthash key request flags)))
                      (let ((lineage (alist-get 'lineage (t3-shell-row env id))))
                        (setq id (and (or (equal (alist-get 'relationshipToParent lineage) "subagent")
                                          (t3-shell-truthy (alist-get 'sideChat lineage)))
                                      (t3-shell-string (alist-get 'parentThreadId lineage))))))
                    changed)))
          (passes 0) (changed t))
      ;; Each pass settles one more hop of a delegation chain; flags only grow.
      (while (and changed (< (cl-incf passes) 10))
        (setq changed nil)
        (dolist (env envs)
          (dolist (row (hash-table-values (t3-shell-rows env)))
            (pcase (t3-shell-row-delegator env row)
              (`(,(and delegator (pred identity)) ,parent ,_)
               (let* ((own (and (t3-shell--present (alist-get 'delegatedFrom row)) (t3-shell-child-request row)))
                      (own (if (and (equal own "user_input")
                                    (not (t3-shell-truthy (alist-get 'userOnly (alist-get 'pendingRuntimeRequest row)))))
                               'question own))
                      ;; What its own subagents (the helper's value, less its own request) or its tasks ask.
                      (nested (let ((helper (alist-get 't3-helper-attention row))
                                    (rolled (gethash (cons (t3-shell-env-url env) (alist-get 'id row)) flags)))
                                (cond ((or (equal rolled "approval")
                                           (and (equal helper "approval") (not (equal (t3-shell--request-kind row) "approval"))))
                                       "approval")
                                      (rolled)
                                      ((and helper (null (t3-shell--request-kind row))) helper))))
                      (request (if (equal own "approval") own (or nested own))))
                 (when (and (stringp request) (funcall flag delegator parent request))
                   (setq changed t)))))))))
    (maphash (lambda (key request)
               (when-let* ((env (t3-shell-env-by-url (car key)))
                           (table (t3-shell-rows env))
                           ((gethash (cdr key) table)))
                 (let* ((row (gethash (cdr key) table))
                        (helper (alist-get 'attention row))
                        (lineage (alist-get 'lineage row)))
                   (t3-shell--row-put table (cdr key) 'attention
                                      (if (or (equal helper "approval") (equal request "approval")) "approval"
                                        (or helper request)))
                   ;; The helper's projectActivity (Attention = 4) for an active, listed thread, as stock's
                   ;; projectActivity reads pendingSubagentRequest; the project index shows it.
                   (when (and (member (alist-get 'shelf row) '("active" "working"))
                              (not (equal (alist-get 'relationshipToParent lineage) "subagent"))
                              (not (t3-shell-truthy (alist-get 'sideChat lineage))))
                     (t3-shell--row-put table (cdr key) 'projectActivity 4)))))
             flags)))

;;;; Child approvals answered from the parent (stock ChildThreadApprovals)

(defvar t3-shell--child-detail-sessions nil
  "Sessions opened without a buffer.
They exist only to read a waiting child's approval for its parent.")

(defvar t3-shell--child-approval-keys (make-hash-table :test #'eq :weakness 'key)
  "Parent session -> the child approvals its shell last showed.
This is used to redraw it on a change.")

(defun t3-shell-pending-approvals (projection)
  "PROJECTION's pending approvals as (REQUEST . ITEM).
This follows how stock's pendingRequests reads them."
  (let ((items (reverse (mapcar (lambda (row) (alist-get 'item row)) (alist-get 'visibleTurnItems projection)))))
    (delq nil (mapcar (lambda (request)
                        (and (equal (alist-get 'status request) "pending")
                             (not (member (alist-get 'kind request) '("user_input" "auth_refresh" "dynamic_tool_call")))
                             (cons request
                                   (seq-find (lambda (item) (and (equal (alist-get 'type item) "approval_request")
                                                                 (equal (alist-get 'requestId item) (alist-get 'id request))))
                                             items))))
                      (alist-get 'runtimeRequests projection)))))

(defun t3-shell--approval-children (env thread-id)
  "THREAD-ID's waiting descendants on ENV that ask for approval.
Descendants on connected servers count too."
  (seq-filter (lambda (entry) (equal "approval" (t3-shell--request-kind (cdr entry))))
              (t3-shell-child-inputs env thread-id)))

(defun t3-shell-child-approvals (env thread-id)
  "Approvals THREAD-ID's descendants wait on.
The value is a list of (CHILD-ENV CHILD-ROW REQUEST ITEM), one per request, for
the children whose detail is loaded.  Questions are left out, as stock does:
they are answered in the child's own thread."
  (mapcan (lambda (entry)
            (when-let* ((session (t3-shell-find-session (car entry) (alist-get 'id (cdr entry))))
                        ((or (not (t3-shell-session-env-id session))
                             (equal (t3-shell-session-env-id session) (t3-shell-env-id (car entry)))))
                        (projection (t3-shell-session-projection session)))
              (mapcar (lambda (pair) (list (car entry) (cdr entry) (car pair) (cdr pair)))
                      (t3-shell-pending-approvals projection))))
          (t3-shell--approval-children env thread-id)))

(defun t3-shell--parent-sessions ()
  "Sessions shown in a buffer, for a launched thread."
  (seq-filter (lambda (session) (and (t3-shell-session-live-p session) (t3-shell-session-thread-id session)))
              t3-shell--sessions))

(defun t3-shell--sync-child-details ()
  "Open the detail of every child that asks a shown parent for approval.
Close those no longer asked. Stock subscribes to such a child's detail to show
its card in the parent."
  (let ((wanted nil))
    (dolist (parent (t3-shell--parent-sessions))
      (when (t3-shell-env-ready-p (t3-shell-session-env parent))
        (dolist (entry (t3-shell--approval-children (t3-shell-session-env parent) (t3-shell-session-thread-id parent)))
          (push (cons (car entry) (alist-get 'id (cdr entry))) wanted))))
    (dolist (child wanted)
      (unless (or (t3-shell-find-session (car child) (cdr child))
                  (not (t3-shell-env-ready-p (car child))))
        (let ((session (t3-shell-make-session (car child) (cdr child))))
          (push session t3-shell--child-detail-sessions)
          (t3-shell-open-session session nil t))))
    (dolist (session t3-shell--child-detail-sessions)
      (cond ((t3-shell-session-live-p session)
             ;; The user opened it: its buffer owns it now.
             (setq t3-shell--child-detail-sessions (delq session t3-shell--child-detail-sessions)))
            ((not (member (cons (t3-shell-session-env session) (t3-shell-session-thread-id session)) wanted))
             (setq t3-shell--child-detail-sessions (delq session t3-shell--child-detail-sessions))
             (t3-shell-close-session session))))
    (t3-shell--notify-parents)))

(defvar t3-shell--notifying nil)

(defun t3-shell--notify-parents (&optional child-env child-id)
  "Redraw parents whose approvals changed.
A projection of CHILD-ID on CHILD-ENV affects only its ancestors."
  (unless t3-shell--notifying
    (let ((t3-shell--notifying t)
          (ancestors (and child-env child-id (t3-shell--ancestors child-env child-id))))
      (dolist (parent (if ancestors
                          (seq-filter (lambda (s) (gethash (cons (t3-shell-env-url (t3-shell-session-env s))
                                                                (t3-shell-session-thread-id s)) ancestors))
                                      (t3-shell--parent-sessions))
                        (t3-shell--parent-sessions)))
        (let* ((approvals (t3-shell-child-approvals (t3-shell-session-env parent) (t3-shell-session-thread-id parent)))
               (keys (mapcar (pcase-lambda (`(,env ,row ,request ,item))
                               (list (t3-shell-env-url env) (t3-shell-env-id env) (alist-get 'id row)
                                     (t3-shell-request-owner-label env row) (alist-get 'id request)
                                     (t3-shell-get request 'responseCapability 'type) item))
                             approvals)))
          (unless (equal keys (gethash parent t3-shell--child-approval-keys))
            (puthash parent keys t3-shell--child-approval-keys)
            (t3-shell--emit "projection" parent)))))))

;;;; Status

(defconst t3-shell--live-statuses '("queued" "preparing" "starting" "running" "waiting"))

(defun t3-shell-row-status (row)
  "Derive (STATUS . BLOCKED-KIND) from a T3 thread ROW.
STATUS is one of new, working, blocked, done, failed, limited, stopped,
background; BLOCKED-KIND is permission or question when STATUS is blocked."
  (let* ((request (alist-get 'pendingRuntimeRequest row))
         (kind (alist-get 'kind request))
         (status (alist-get 'status row))
         (activity (alist-get 'activityRunStatus row)))
    (cond
     ((and kind (not (equal kind "auth_refresh"))
           (not (eq (alist-get 'blocking request) :false)))
      (cons 'blocked (if (equal kind "user_input") 'question 'permission)))
     ((or (member activity t3-shell--live-statuses) (member status t3-shell--live-statuses))
      (cons 'working nil))
     ((null (alist-get 'latestRunId row)) (cons 'new nil))
     ((equal status "failed")
      (cons (if (equal (alist-get 'lastErrorClass row) "usage_limit") 'limited 'failed) nil))
     ((member status '("interrupted" "cancelled")) (cons 'stopped nil))
     ((alist-get 'pendingBackgroundTasks row) (cons 'background nil))
     (t (cons 'done nil)))))

(defcustom t3-shell-long-step-after 900
  "Seconds in one step after which a working thread shows how long it took so far.
It may be stuck, or in one long command.  Nil never shows it."
  :type '(choice (const :tag "Never" nil) natnum) :group 't3-shell)

(defun t3-shell-row-long-step (row)
  "How long working ROW has been in one step, such as 16m, or nil if not long.
T3 dates a row at each step; the output of a running command does not count.
A thread whose subagents or awaited threads do the work is not in a long step."
  (when-let* ((t3-shell-long-step-after)
              ((eq 'working (car (t3-shell-row-status row))))
              ((not (t3-shell-truthy (alist-get 'blockedOnThreadWait row))))
              ((zerop (or (alist-get 'runningSubagentCount row) 0)))
              (heard (t3-shell-time (alist-get 'updatedAt row)))
              ((> (float-time (time-subtract nil heard)) t3-shell-long-step-after)))
    (t3-shell-age (alist-get 'updatedAt row))))

(defun t3-shell-session-row (session)
  "SESSION's current row."
  (t3-shell-row (t3-shell-session-env session) (t3-shell-session-thread-id session)))

(defun t3-shell-session-shelf (session)
  "Where SESSION's thread is kept, such as \"settled\" or \"pinned\", or nil.
T3 lists only the newest settled threads; ask any other thread itself."
  (if-let* ((row (t3-shell-session-row session))) (alist-get 'shelf row)
    (let ((thread (t3-shell-session-thread session)))
      (cond ((t3-shell-string (alist-get 'archivedAt thread)) "archive")
            ((t3-shell-string (alist-get 'pinnedAt thread)) "pinned")
            ((t3-shell-string (alist-get 'settledAt thread)) "settled")))))

(defun t3-shell--set-status (session status kind)
  (let ((before (t3-shell-session-status session))
        (before-kind (t3-shell-session-blocked-kind session)))
    (unless (and (eq before status) (eq before-kind kind))
      (setf (t3-shell-session-status session) status
            (t3-shell-session-blocked-kind session) kind)
      (t3-shell--emit "state-changed" session (list :from before :to status :kind kind))
      (when (eq status 'blocked)
        (t3-shell--emit (if (eq kind 'question) "question-request" "permission-request") session))
      (when (and (memq before '(working blocked)) (memq status '(done failed limited stopped background)))
        (t3-shell--emit "turn-complete" session (list :status status)))
      (pcase status
        ('failed (t3-shell--emit "error" session (list :message (alist-get 'lastError (t3-shell-session-row session)))))
        ('limited (t3-shell--emit "rate-limit-rejected" session
                                  (list :reset-at (alist-get 'usageLimitResetAt (t3-shell-session-row session)))))
        ((or 'done 'stopped) (t3-shell--emit "idle" session))))))

(defun t3-shell--row-changed (session before after)
  (pcase-let ((`(,status . ,kind) (t3-shell-row-status after)))
    (t3-shell--set-status session status kind))
  (when (and before (not (equal (alist-get 'title before) (alist-get 'title after))))
    (t3-shell--emit "title-changed" session (list :title (alist-get 'title after))))
  (when (and before (not (equal (alist-get 'shelf before) (alist-get 'shelf after))))
    (t3-shell--emit "shelf-changed" session (list :shelf (alist-get 'shelf after))))
  (unless (seq-every-p (lambda (key) (equal (alist-get key before) (alist-get key after))) '(handoff linkOrigin pendingBackgroundTasks snoozedUntil))
    (t3-shell--emit "notices-changed" session)))

;;;; Sessions

(defun t3-shell-find-session (env thread-id)
  "The live session for THREAD-ID on ENV; nil when THREAD-ID is, as a draft's."
  (and thread-id
       (seq-find (lambda (session) (and (eq (t3-shell-session-env session) env)
                                        (equal (t3-shell-session-thread-id session) thread-id)))
                 t3-shell--sessions)))

(defun t3-shell-session-title (session)
  "SESSION's title."
  (or (t3-shell-string (alist-get 'title (t3-shell-session-row session)))
      (t3-shell-string (t3-shell-get (t3-shell-session-projection session) 'thread 'title))
      (if (t3-shell-session-thread-id session) "Untitled" "New thread")))

(defun t3-shell-session-thread (session)
  "SESSION's thread object: the projection's when open, else its row."
  (or (alist-get 'thread (t3-shell-session-projection session))
      (t3-shell-session-row session)))

(defun t3-shell-session-project-id (session)
  "SESSION's project id."
  (or (alist-get 'projectId (t3-shell-session-thread session))
      (plist-get (t3-shell-session-draft session) :project-id)))

(defun t3-shell-session-live-p (session)
  "Non-nil when SESSION's buffer is live."
  (buffer-live-p (t3-shell-session-buffer session)))

(defun t3-shell-make-session (env &optional thread-id draft)
  "Register a session for THREAD-ID (or a DRAFT plist) on ENV."
  (let ((session (t3-shell-session--make :env env :thread-id thread-id :draft draft
                                         :created-at (float-time) :env-id (t3-shell-env-id env))))
    (when-let* ((row (t3-shell-row env thread-id)))
      (pcase-let ((`(,status . ,kind) (t3-shell-row-status row)))
        (setf (t3-shell-session-status session) status
              (t3-shell-session-blocked-kind session) kind)))
    (push session t3-shell--sessions)
    session))

(defun t3-shell-open-session (session &optional callback no-focus)
  "Subscribe SESSION's thread; CALLBACK gets (SESSION ERROR) once synchronized.
With NO-FOCUS non-nil, do not change the helper's focused thread."
  (let ((env (t3-shell-session-env session))
        (id (t3-shell-session-thread-id session)))
    (setf (t3-shell-session-opening session) t)
    (t3-shell-request
     env "open" `((threadId . ,id) (keep . t) ,@(and no-focus '((focus . :false))))
     (lambda (_result failure)
       (setf (t3-shell-session-opening session) nil
             (t3-shell-session-opened session) (not failure)
             (t3-shell-session-lost session) (and failure t)
             (t3-shell-session-failure session) failure)
       (unless failure (t3-shell--emit "session-restored" session))
       (when callback (funcall callback session failure))))))

(defun t3-shell--replay-count (env)
  "Count distinct threads the helper may replay when reconnecting ENV.
A close queued while offline reaches the helper only after replay."
  (let ((threads (make-hash-table :test #'equal)))
    (dolist (id (gethash env t3-shell--closes-after-reconnect))
      (puthash id t threads))
    (dolist (session t3-shell--sessions)
      (when (eq env (t3-shell-session-env session))
        (when-let* ((id (t3-shell-session-thread-id session)))
          (puthash id t threads))))
    (hash-table-count threads)))

(defun t3-shell--drop-subscription (env id)
  "Close thread ID's subscription on ENV; ignore its frames until that is answered."
  (let ((closing (cons env id)))
    (push closing t3-shell--closing)
    (t3-shell-request env "close" `((threadId . ,id))
                      (lambda (_result _failure)
                        (setq t3-shell--closing (delq closing t3-shell--closing))))))

(defun t3-shell-close-session (session)
  "Forget SESSION and drop its thread subscription."
  (setq t3-shell--sessions (delq session t3-shell--sessions))
  (let ((env (t3-shell-session-env session))
        (id (t3-shell-session-thread-id session)))
    ;; Another session (a second view) may still use the subscription.
    (when (and id (not (t3-shell-find-session env id)))
      (if (eq (t3-shell-env-state env) 'connected)
          (t3-shell--drop-subscription env id)
        (cl-pushnew id (gethash env t3-shell--closes-after-reconnect) :test #'equal))))
  (t3-shell--emit "clean-up" session))

(defun t3-shell--require-thread-id (session)
  "Return SESSION's thread ID or explain how to start its unsent draft."
  (or (t3-shell-session-thread-id session)
      (user-error "This draft is not a thread yet.  Send its first prompt first")))

(defun t3-shell--not-connected (&optional server)
  "Explain how to connect SERVER, an environment, ID or URL, for callbacks."
  (let ((env (if (stringp server) (t3-shell-env-by-id server) server)))
    (concat (if server (format "%s is not connected" (if env (t3-shell-env-display-label env) server))
              "No T3 server is connected")
            (substitute-command-keys ".  \\[t3-shell-connections] shows why and reconnects"))))

(defun t3-shell-not-connected (&optional server)
  "Signal that SERVER cannot take a command now, and say what to do."
  (user-error "%s" (t3-shell--not-connected server)))

(defun t3-shell-check-server (env id remedy)
  "Signal a `user-error' unless ENV takes commands and is still the server ID.
Ask this again after a prompt or a slow answer: another server may have
taken over the address.  REMEDY says what helps then."
  (unless (t3-shell-env-ready-p env) (t3-shell-not-connected env))
  (unless (equal id (t3-shell-env-id env))
    (user-error "A different T3 server now answers at %s.  %s" (t3-shell-env-url env) remedy)))

(defun t3-shell-thread-call (env thread-id method &optional params callback)
  "Call thread METHOD on ENV for THREAD-ID with PARAMS; no open buffer is needed.
For row-level actions (thread-organize, thread-link, search) from lists and
pickers. CALLBACK gets (RESULT FAILURE); without one, a failure is reported as
a message."
  (unless (t3-shell-env-ready-p env)
    (t3-shell-not-connected env))
  (t3-shell-request env method `((threadId . ,thread-id) ,@params)
                    (or callback (lambda (_result failure) (when failure (message "T3: %s" failure))))))

(defun t3-shell-session-check-owner (session)
  "Return SESSION's server unless a different one took over its address."
  (let ((env (t3-shell-session-env session)))
    (when (and (t3-shell-session-env-id session) (t3-shell-env-id env)
               (not (equal (t3-shell-session-env-id session) (t3-shell-env-id env))))
      (user-error "A different T3 server now answers at %s.  Connect to this thread's own server" (t3-shell-env-url env)))
    env))

(defun t3-shell-session-check-server (session)
  "Return SESSION's server; signal a `user-error' unless it can take a command."
  (let ((env (t3-shell-session-check-owner session)))
    (unless (t3-shell-env-ready-p env) (t3-shell-not-connected env))
    env))

(defun t3-shell-session-call (session method &optional params callback)
  "Call thread METHOD for SESSION with PARAMS plus its threadId."
  (t3-shell--require-thread-id session)
  (let ((env (t3-shell-session-check-server session)))
    (t3-shell-request env method
                      `((threadId . ,(t3-shell-session-thread-id session)) ,@params)
                      (or callback (lambda (_result failure) (when failure (message "T3: %s" failure)))))))

;;;; Projection diffing (events for open sessions)

(defconst t3-shell--tool-types
  '("command_execution" "file_change" "file_search" "web_search" "dynamic_tool" "subagent"))

(defun t3-shell--projection-events (session projection)
  (let ((seen (t3-shell-session-seen session)) cards)
    (dolist (row (alist-get 'visibleTurnItems projection))
      (let* ((item (alist-get 'item row))
             (id (alist-get 'id item))
             (type (alist-get 'type item))
             (key (list (alist-get 'status item)
                        (length (or (alist-get 'text item) ""))
                        (length (or (alist-get 'output item) "")))))
        (when (or (and (equal type "secret_request") (equal (alist-get 'secretStatus item) "pending"))
                  (and (equal type "link_request") (equal (alist-get 'linkStatus item) "pending"))
                  (and (equal type "feedback_request") (equal (alist-get 'feedbackStatus item) "pending"))
                  (and (equal type "handoff_request") (equal (alist-get 'handoffStatus item) "pending")))
          (push (list id type (alist-get 'visibility row)) cards))
        (unless (equal (gethash id seen) key)
          (let ((first (null (gethash id seen))))
            (puthash id key seen)
            (cond
             ((equal type "assistant_message")
              (t3-shell--emit "agent-message-chunk" session (list :item item :first first)))
             ((member type t3-shell--tool-types)
              (t3-shell--emit "tool-call-update" session (list :item item :first first))))))))
    (setf (t3-shell-session-pending-cards session) cards)))

(defun t3-shell--retire-session (session)
  "Leave SESSION's transcript to read, with nothing to answer, steer or wait for.
Its thread was deleted."
  (when-let* ((projection (t3-shell-session-projection session)))
    (setf (t3-shell-session-projection session)
          `((runtimeRequests)
            (runs . ,(seq-remove (lambda (run) (equal "queued" (alist-get 'status run))) (alist-get 'runs projection)))
            (visibleTurnItems . ,(mapcar (lambda (row)
                                           (if (member (t3-shell-get row 'item 'status) '("running" "pending" "waiting"))
                                               `((item . ((status . "interrupted") ,@(alist-get 'item row))) ,@row)
                                             row))
                                         (alist-get 'visibleTurnItems projection)))
            ,@(seq-remove (lambda (cell) (memq (car cell) '(runtimeRequests runs visibleTurnItems))) projection))))
  (setf (t3-shell-session-pending-cards session) nil)
  (unless (eq 'new (t3-shell-session-status session)) (t3-shell--set-status session 'stopped nil)))

(defun t3-shell--on-event (env frame)
  (pcase (alist-get 'event frame)
    ((and (or "thread" "thread-failed")
          (guard (seq-some (lambda (closing) (and (eq env (car closing)) (equal (cdr closing) (alist-get 'threadId frame))))
                           t3-shell--closing))))
    ("thread"
     (let* ((id (alist-get 'threadId frame))
            (projection (alist-get 'projection frame)))
       (dolist (session t3-shell--sessions)
         (when (and (eq (t3-shell-session-env session) env)
                    (equal (t3-shell-session-thread-id session) id))
           (let ((paged (and (t3-shell-session-history session)
                             (not (equal (alist-get 'historyCursor (t3-shell-session-history session))
                                         (alist-get 'historyCursor (alist-get 'history frame)))))))
             (setf (t3-shell-session-projection session) projection
                   (t3-shell-session-history session) (alist-get 'history frame))
             (t3-shell--projection-events session projection)
             (t3-shell--emit "projection" session)
             (when paged (t3-shell--emit "history-paged" session)))))
       (t3-shell--notify-parents env id)))
    ((or "thread-deleted" "thread-failed")
     (let ((id (alist-get 'threadId frame)))
       (dolist (session t3-shell--sessions)
         (when (and (eq (t3-shell-session-env session) env) (equal (t3-shell-session-thread-id session) id))
           (setf (t3-shell-session-opened session) nil
                 (t3-shell-session-lost session) (equal (alist-get 'event frame) "thread-failed")
                 (t3-shell-session-failure session)
                 (or (alist-get 'message frame) "This T3 thread was deleted."))
           (when (equal (alist-get 'event frame) "thread-deleted") (t3-shell--retire-session session))
           (t3-shell--emit (if (equal (alist-get 'event frame) "thread-deleted") "thread-deleted" "error")
                           session (list :message (t3-shell-session-failure session)))))))
    ("worktree-setup"
     (dolist (session t3-shell--sessions)
       (when (and (eq (t3-shell-session-env session) env)
                  (equal (t3-shell-session-thread-id session) (alist-get 'threadId frame)))
         (setf (t3-shell-session-setup session) (alist-get 'setup frame))
         (t3-shell--emit "worktree-setup" session))))
    ((or "rows-changed" "project-navigation-changed") (t3-shell-refresh-rows env))
    ("workflow-counts"
     (let* ((url (t3-shell-env-url env)) (old (gethash url t3-shell--workflow-needs)))
       (puthash url (alist-get 'needsYou frame) t3-shell--workflow-needs)
       (cl-incf t3-shell--rows-version)
       (run-hooks 't3-shell-rows-changed-hook)
       (run-hook-with-args 't3-shell-workflow-needs-functions env old (alist-get 'needsYou frame))))
    ("providers-changed" (t3-shell--emit "providers-changed" nil (list :env env)))
    ("provider-banners"
     (let ((banners (alist-get 'banners frame)))
       (puthash (t3-shell-env-url env) banners t3-shell--provider-banners)
       (dolist (session t3-shell--sessions)
         (when (eq (t3-shell-session-env session) env)
           (t3-shell--emit "provider-banners" session (list :env env :banners banners))))
       (t3-shell--emit "provider-banners" nil (list :env env :banners banners))))))

(defun t3-shell--on-state (env)
  ;; Link resolution and connected membership may change before the row refresh.
  (setq t3-shell--child-index-cache nil)
  (let* ((connected (eq (t3-shell-env-state env) 'connected))
         (url (t3-shell-env-url env))
         (gen (t3-shell-env-connect-generation env))
         (new-id (t3-shell-env-id env))
         (prev-id (gethash url t3-shell--last-env-ids))
         (handshake-pending (and connected (t3-shell-env-handshake-in-flight env))))
    (cond
     ((not connected)
      (remhash url t3-shell--projects-loaded)
      (remhash url t3-shell--refreshed-generation)
      (remhash url t3-shell--provider-banners)
      (remhash url t3-shell--workflow-needs)
      (remhash env t3-shell--older-settled)
      ;; Its delegated tasks no longer flag threads on the servers still connected.
      (t3-shell--roll-up-delegated)
      (t3-shell--sync-child-details)
      (cl-incf t3-shell--rows-version)
      (run-hooks 't3-shell-rows-changed-hook))
     ((not handshake-pending)
      (when (and prev-id new-id (not (equal prev-id new-id)))
        (clrhash (t3-shell-rows env))
        (remhash env t3-shell--thread-statuses)
        (remhash url t3-shell--row-order)
        (remhash url t3-shell--projects)
        (remhash url t3-shell--projects-loaded)
        (t3-shell--roll-up-delegated)
        (t3-shell--sync-child-details)
        (cl-incf t3-shell--rows-version)
        (run-hooks 't3-shell-rows-changed-hook))
      (when new-id (puthash url new-id t3-shell--last-env-ids))
      (dolist (id (gethash env t3-shell--closes-after-reconnect))
        (unless (t3-shell-find-session env id)
          (t3-shell--drop-subscription env id)))
      (remhash env t3-shell--closes-after-reconnect)
      (when (and new-id (not (eql (gethash url t3-shell--refreshed-generation) gen)))
        (puthash url gen t3-shell--refreshed-generation)
        (t3-shell-refresh-rows env))))
    (dolist (session t3-shell--sessions)
      (when (eq (t3-shell-session-env session) env)
        (cond
         ((and connected (not handshake-pending)
               (t3-shell-session-env-id session) new-id
               (not (equal (t3-shell-session-env-id session) new-id)))
          ;; Its own server may be back after the next reconnect.
          (setf (t3-shell-session-lost session) (or (t3-shell-session-opened session) (t3-shell-session-lost session))
                (t3-shell-session-opened session) nil
                (t3-shell-session-failure session) "A different T3 server now answers at this URL.")
          (t3-shell--emit "error" session (list :message (t3-shell-session-failure session))))
         ;; A restarted helper holds no subscriptions (a reconnected one replays its own), and a
         ;; stream that broke with the socket is gone: reopen once per connect generation.
         ((and connected (not handshake-pending)
               (t3-shell-session-thread-id session) (not (t3-shell-session-opening session))
               (or (t3-shell-session-opened session) (t3-shell-session-lost session))
               (not (eql (t3-shell-session-reopen-generation session) gen)))
          (setf (t3-shell-session-reopen-generation session) gen)
          (t3-shell-open-session session nil (not (t3-shell-session-live-p session))))
         ;; The stream broke because the connection did; the connection line says so.
         ((not connected)
          (setf (t3-shell-session-reopen-generation session) nil)
          ;; A setup that still runs is reported again after the reconnect.
          (when (equal "running" (alist-get 'phase (t3-shell-session-setup session)))
            (setf (t3-shell-session-setup session) nil))
          (when (t3-shell-session-lost session)
            (setf (t3-shell-session-failure session) nil))))
        (t3-shell--emit "connection" session (list :state (t3-shell-env-state env)))))))

(add-hook 't3-shell-client-event-functions #'t3-shell--on-event)
(add-hook 't3-shell-client-state-functions #'t3-shell--on-state)
;; Connecting is autoloaded independently of this library.  Catch up if its
;; final handshake event has already passed.  The generation guard in
;; `t3-shell--on-state' keeps the initial refresh once per connection.
(dolist (env (t3-shell-connected-environments))
  (when (t3-shell-env-ready-p env) (t3-shell--on-state env)))

(provide 't3-shell-session)
;;; t3-shell-session.el ends here
