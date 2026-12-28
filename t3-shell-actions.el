;;; t3-shell-actions.el --- Contextual T3 workflow commands -*- lexical-binding: t; -*-

;;; Commentary:
;; A completion menu, not a second implementation of the commands.  Building
;; it uses only buffer state.  Recheck the target and the meaning of an action
;; when leaving the minibuffer: a projection may arrive while it is open.

;;; Code:

(require 't3-shell)
;; Loading straight from a checkout need not install generated package autoloads.
(when (locate-library "t3-shell-connections")
  (autoload 't3-shell-connections "t3-shell-connections" nil t))
(autoload 't3-shell-switch "t3-shell-switch" nil t)
(autoload 't3-shell-usage "t3-shell-usage" nil t)
(autoload 't3-shell-settings "t3-shell-settings" nil t)
(autoload 't3-shell-mcp-servers "t3-shell-mcp" nil t)
(autoload 't3-shell-access "t3-shell-access" nil t)
(autoload 't3-shell-git "t3-shell-git" nil t)
(autoload 't3-shell-pull-requests "t3-shell-forge" nil t)
(autoload 't3-shell-issues "t3-shell-forge" nil t)
(autoload 't3-shell-pull-request-choices "t3-shell-pull-request")
(autoload 't3-shell-thread-pull-requests "t3-shell-pull-request" nil t)
(autoload 't3-shell-issue-choices "t3-shell-issue")
(autoload 't3-shell-thread-issues "t3-shell-issue" nil t)
(autoload 't3-shell-scheduled-tasks "t3-shell-scheduled" nil t)
(autoload 't3-shell-workflows "t3-shell-workflows" nil t)
(autoload 't3-shell-project-scripts "t3-shell-tools" nil t)
(autoload 't3-shell-terminal "t3-shell-tools" nil t)
(autoload 't3-shell-terminal-clear "t3-shell-terminal" nil t)
(autoload 't3-shell-terminal-restart "t3-shell-terminal" nil t)
(autoload 't3-shell-terminal-close "t3-shell-terminal" nil t)
(autoload 't3-shell-browser "t3-shell-tools" nil t)
(autoload 't3-shell-stop-dev-server "t3-shell-tools" nil t)
(autoload 't3-shell-find-file "t3-shell-files" nil t)
(autoload 't3-shell-search-files "t3-shell-files" nil t)
(autoload 't3-shell-browser-watch "t3-shell-browser-watch" nil t)
(autoload 't3-shell-recall "t3-shell-recall" nil t)
(autoload 't3-shell-projects-index "t3-shell-projects" nil t)
(autoload 't3-shell-sidebar-jump-to-attention "t3-shell-sidebar" nil t)
(autoload 't3-shell-recall-reader "t3-shell-recall" nil t)
(declare-function t3-shell-sidebar--open-entry "t3-shell-sidebar")
(declare-function t3-shell-sidebar--entry-at-point "t3-shell-sidebar")
(declare-function t3-shell-sidebar--menu-items "t3-shell-sidebar")
(declare-function t3-shell-sidebar--marked-items "t3-shell-sidebar")
(declare-function t3-shell-projects--members "t3-shell-projects")
(declare-function t3-shell-viewport--in-shell "t3-shell-viewport")
(declare-function t3-shell-viewport--live-shell "t3-shell-viewport")
(declare-function t3-shell-stash-entries "t3-shell-stash")
(defvar t3-shell-viewport--shell)
(defvar t3-shell-sidebar--scope)
(defvar t3-shell-sidebar--marks)
(defvar t3-shell-sidebar--menu-entry)
(defvar t3-shell-sidebar--undoable)
(declare-function t3-shell-sidebar--undo-run "t3-shell-sidebar")
(declare-function t3-shell-sidebar--name-entries "t3-shell-sidebar")

(defvar t3-shell-dashboard--env)
(defvar t3-shell-dashboard--id)
(defvar t3-shell-workflows--run-id)
(declare-function t3-shell-workflows--row "t3-shell-workflows" (&optional type))
(declare-function t3-shell-workflows--identity "t3-shell-workflows" (row))
(defvar t3-shell-files--search)
(defvar t3-shell-git--session)
(defvar t3-shell-details--session)
(defvar t3-shell-diff--context)
(defvar t3-shell-dashboard--env)
(defvar t3-shell-dashboard--id)
(defvar t3-shell-dashboard-row-property)
(defvar t3-shell-forge--ref)
(defvar t3-shell-browser-watch--state)
(declare-function t3-shell-browser-watch--state-session "t3-shell-browser-watch" (state) t)

(defun t3-shell-actions--view-session ()
  "The session of the thread this view of one is about, or nil.
Its shell must be open: that is where the thread's commands run."
  (when-let* ((session (cond ((derived-mode-p 't3-shell-git-mode) t3-shell-git--session)
                             ((derived-mode-p 't3-shell-details-mode) t3-shell-details--session)
                             ((derived-mode-p 't3-shell-browser-watch-mode)
                              (and t3-shell-browser-watch--state
                                   (t3-shell-browser-watch--state-session t3-shell-browser-watch--state)))
                             ((derived-mode-p 't3-shell-diff-mode) (plist-get t3-shell-diff--context :session)))))
    (if (t3-shell-session-live-p session) session
      (let ((reopened (t3-shell-find-session (t3-shell-session-env session) (t3-shell-session-thread-id session))))
        (and reopened (t3-shell-session-live-p reopened) reopened)))))

(defun t3-shell-actions--session ()
  (if (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
      (and (boundp 't3-shell-viewport--shell) (t3-shell-buffer-session t3-shell-viewport--shell))
    (or t3-shell--session (t3-shell-actions--view-session))))

(defun t3-shell-actions--project-row-p ()
  (and (derived-mode-p 't3-shell-projects-mode)
       (memq (car-safe (tabulated-list-get-id)) '(group checkout))))

(defun t3-shell-actions--file-target (context)
  "The server and the file or search that CONTEXT, a plist, is about."
  (cons (t3-shell-env-id (plist-get context :env))
        (mapcar (lambda (key) (plist-get context key)) '(:owner-id :workspace :source :path :query :regexp))))

(defun t3-shell-actions--target ()
  "Identify this context without fetching anything or inspecting credentials."
  (cons major-mode
        (cond
         ((t3-shell-actions--session)
          (let* ((s (t3-shell-actions--session)) (e (t3-shell-session-env s)))
            (list (t3-shell-session-buffer s) (t3-shell-env-url e) (t3-shell-env-id e)
                  (t3-shell-session-thread-id s) (t3-shell-session-project-id s)
                  (t3-shell--workspace-label s) (t3-shell--context-workspace s))))
         ((t3-shell-actions--project-row-p)
          (cons (tabulated-list-get-id)
                (mapcar (pcase-lambda (`(,env . ,project))
                          (list (t3-shell-env-url env) (t3-shell-env-id env) (alist-get 'id project)))
                        (t3-shell-projects--members))))
         ((bound-and-true-p t3-shell-terminal--state)
          (list t3-shell-terminal--state))
         ((derived-mode-p 't3-shell-forge-mode 't3-shell-forge-detail-mode 't3-shell-pull-diff-mode)
          (pcase-let ((`(,env . ,ref) (if (derived-mode-p 't3-shell-pull-diff-mode) (plist-get t3-shell-diff--context :pull)
                                        (cons t3-shell-dashboard--env t3-shell-forge--ref))))
            (append (list (t3-shell-env-url env) (t3-shell-env-id env) ref)
                    (mapcar (lambda (property) (get-text-property (point) property)) '(t3-shell-forge-row t3-shell-forge-thread)))))
         ((derived-mode-p 't3-shell-workflows-mode 't3-shell-workflow-run-mode)
          (let ((row (t3-shell-workflows--row)))
            (list (t3-shell-env-id t3-shell-dashboard--env) t3-shell-dashboard--id t3-shell-workflows--run-id
                  (and row (list (t3-shell-workflows--identity row) (alist-get 'name (cdr row)))))))
         ((derived-mode-p 't3-shell-file-search-mode)
          (cons (get-text-property (pos-bol) 't3-shell-files-match) (t3-shell-actions--file-target t3-shell-files--search)))
         ((bound-and-true-p t3-shell-file--remote-context)
          (t3-shell-actions--file-target t3-shell-file--remote-context))
         ((bound-and-true-p t3-shell-dashboard--env)
          (list (t3-shell-env-url t3-shell-dashboard--env) (t3-shell-env-id t3-shell-dashboard--env) t3-shell-dashboard--id
                (and t3-shell-dashboard-row-property (get-text-property (point) t3-shell-dashboard-row-property))))
         ((derived-mode-p 't3-shell-sidebar-mode)
          (cons (list t3-shell-sidebar--scope t3-shell-sidebar--marks
                      (mapcar (lambda (mark) (when-let* ((env (t3-shell-env-by-url (car mark)))) (t3-shell-env-id env)))
                              t3-shell-sidebar--marks)
                      (get-text-property (point) 't3-shell-sidebar-thread-group))
                (when-let* ((entry (t3-shell-sidebar--entry-at-point)))
                  (list (t3-shell-env-url (car entry)) (t3-shell-env-id (car entry)) (alist-get 'id (cdr entry)))))))))

(defun t3-shell-actions--waiting-p (s)
  (or (eq 'blocked (t3-shell-session-status s))
      (seq-some (lambda (r) (equal "pending" (alist-get 'status r)))
                (alist-get 'runtimeRequests (t3-shell-session-projection s)))))

(defun t3-shell-actions--submission (session)
  "Choices for plain staged text/files, never request responses or slash commands."
  (let* ((viewport (derived-mode-p 't3-shell-viewport-compose-mode))
         (shell (t3-shell-session-buffer session))
         (send (if viewport 't3-shell-viewport-compose-send 't3-shell-send-input))
         (queue (if viewport 't3-shell-viewport-compose-queue 't3-shell-queue-input))
         (primary (if viewport 't3-shell-viewport-compose-submit 't3-shell-return))
         (alt (if viewport 't3-shell-viewport-compose-alternate-submit 't3-shell-alternate-return)))
    (when (and (or viewport (t3-shell--in-input-p))
               (or t3-shell-compose--files (not (string-blank-p (t3-shell--input))))
               (not (t3-shell--slash-input-p))
               (eq 'connected (t3-shell-env-state (t3-shell-session-env session)))
               (not (t3-shell-actions--waiting-p session))
               (with-current-buffer shell
                 (not (or t3-shell-compose--editing t3-shell-compose--opening-edit
                          t3-shell-lifecycle--rewind-pending t3-shell-compose--fresh
                          (and (not (t3-shell-session-thread-id session)) (> t3-shell-compose--sending 0))))))
      (if-let* ((busy (with-current-buffer shell (t3-shell--busy-key-actions))))
          (list (list "Steer running turn now" send (if (eq 'steer (car busy)) primary alt))
                (list "Queue prompt after this turn" queue (if (eq 'queue (car busy)) primary alt)))
        (list (list (if (t3-shell-session-thread-id session) "Send prompt" "Send first prompt and start thread")
                    send primary))))))

(defconst t3-shell-actions--send-commands
  '(t3-shell-send-input t3-shell-queue-input t3-shell-viewport-compose-send t3-shell-viewport-compose-queue
    t3-shell-send-to-models)
  "Commands that send the prompt, such as those of `t3-shell-actions--submission'.")

(defconst t3-shell-actions--shell-commands
  '(t3-shell-fork t3-shell-side-chat t3-shell-side-chats t3-shell-parent t3-shell-merge-back
    t3-shell-summarize-to-parent t3-shell-rename t3-shell-regenerate-title t3-shell-archive t3-shell-unarchive
    t3-shell-delete t3-shell-move-thread t3-shell-new-on-branch t3-shell-set-checkout
    t3-shell-set-tool-visibility)
  "Thread commands that read the shell's session; a viewport runs them there.")

(defun t3-shell-actions--settings-choices (s)
  "The model, effort, option, access and mode pickers for S.
Effort and options are checked only against launch options already cached."
  (let* ((shell (t3-shell-session-buffer s))
         (descriptors (and (buffer-live-p shell)
                           (with-current-buffer shell
                             (and t3-shell--launch-options
                                  (list (cdr (t3-shell--descriptors t3-shell--launch-options))))))))
    (append '(("Change model" t3-shell-set-model)
              ("Add or remove a favorite model" t3-shell-toggle-favorite-model))
            (when (or (null descriptors) (seq-find #'t3-shell--reasoning-descriptor-p (car descriptors)))
              '(("Change reasoning effort" t3-shell-set-effort)))
            (when (or (null descriptors) (car descriptors))
              '(("Set a model option" t3-shell-set-option)))
            '(("Change permissions" t3-shell-set-runtime-mode)
              ("Switch interaction mode: default or plan" t3-shell-set-interaction-mode)))))

(defun t3-shell-actions--organize-choices (session)
  "How to put away, keep or group SESSION's thread, as T3's thread menu offers."
  (let ((row (t3-shell-session-row session)) (shelf (t3-shell-session-shelf session)))
    `((,(if (equal shelf "settled") "Un-settle this thread" "Settle this thread") t3-shell-settle)
      ,@(cond ((equal shelf "snoozed") '(("Wake this thread" t3-shell-snooze)))
              ((t3-shell-truthy (alist-get 'canSnooze row)) '(("Snooze this thread" t3-shell-snooze))))
      (,(if (equal shelf "pinned") "Unpin this thread" "Pin this thread") t3-shell-pin)
      ("Mark this thread unread" t3-shell-mark-unread)
      ,@(when (t3-shell-truthy (alist-get 'canGroup row))
          `((,(if (alist-get 'group row) "Move this thread to another group" "Add this thread to a group")
             t3-shell-set-thread-group)))
      ,@(when (t3-shell-truthy (alist-get 'canSetAutoSettle row))
          '(("Choose whether this thread settles by itself" t3-shell-set-auto-settle)))
      ("Archive this thread" t3-shell-archive))))

(defun t3-shell-actions--undo-choices ()
  "The last thread action, while T3 can undo it."
  (when-let* (((featurep 't3-shell-sidebar)) (run (t3-shell-sidebar--undo-run)))
    `((,(format "Undo %s %s" (cdr (assoc (car run) t3-shell-sidebar--undoable)) (t3-shell-sidebar--name-entries (cdr run)))
       t3-shell-undo-last
       ;; In an archived thread that key unarchives it instead.
       ,(cond ((derived-mode-p 't3-shell-sidebar-mode) 't3-shell-sidebar-undo)
              ((not (t3-shell-lifecycle-archived-p (t3-shell-actions--session))) 't3-shell-undo))
       ;; A later run can have the same label.  Recheck the actual targets.
       ,(mapcar (pcase-lambda (`(,env . ,row))
                  (list (t3-shell-env-url env) (t3-shell-env-id env) (t3-shell-env-connect-generation env) (alist-get 'id row)))
                (cdr run))))))

(defun t3-shell-actions--thread-choices (s)
  "Thread commands of `t3-shell-thread-map' whose own guards S passes here.
Commands at point are offered in the shell and on a view page."
  (let* ((rows-p (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode))
         (thread (t3-shell-session-thread s))
         (lineage (alist-get 'lineage thread))
         (rows (append (alist-get 'visibleTurnItems (t3-shell-session-projection s)) nil))
         (row (and rows-p (t3-shell-row-at-point)))
         (item (alist-get 'item row))
         (draft (t3-shell-session-draft s)))
    (if (t3-shell-session-thread-id s)
        (append
         (when (seq-find #'t3-shell-lifecycle--completed-response-p rows)
           '(("Fork from the latest response" t3-shell-fork)))
         (when (and row (t3-shell-lifecycle--completed-response-p row))
           '(("Fork from the response at point" t3-shell-fork-at-point)))
         (unless (t3-shell-lifecycle-side-refusal s) '(("Ask a side question in a side chat" t3-shell-side-chat)))
         '(("Open one of this thread's side chats" t3-shell-side-chats))
         (when (or (t3-shell-string (alist-get 'parentThreadId lineage))
                   (car (t3-shell-row-delegator (t3-shell-session-env s) thread)))
           '(("Open the parent thread" t3-shell-parent)))
         (when (equal "fork" (alist-get 'relationshipToParent lineage))
           '(("Merge this fork back into its source" t3-shell-merge-back)
             ("Put a summary of this fork in its source's draft" t3-shell-summarize-to-parent)))
         '(("Rename this thread" t3-shell-rename)
           ("Regenerate this thread's title" t3-shell-regenerate-title)
           ("Restart the agent session" t3-shell-restart-agent))
         (if (t3-shell-string (alist-get 'archivedAt thread))
             '(("Unarchive this thread" t3-shell-unarchive t3-shell-undo))
           (t3-shell-actions--organize-choices s))
         (when (and (member (alist-get 'state (alist-get 'handoff (t3-shell-session-row s))) '(nil "failed"))
                    (t3-shell-env-has-p (t3-shell-session-env s) "threadHandoff.options"))
           '(("Move this thread to another machine" t3-shell-move-thread)))
         '(("Delete this thread" t3-shell-delete))
         (when (and row (equal (alist-get 'sourceThreadId row) (t3-shell-session-thread-id s))
                    (equal "user_message" (alist-get 'type item)))
           '(("Rewind to before the prompt at point" t3-shell-rewind-at-point)))
         (when (t3-shell-string (alist-get 'runId item))
           '(("Show recorded changes for the run at point" t3-shell-checkpoint-patch)))
         (when-let* ((id (alist-get 'id item))
                     (full (alist-get 'item (seq-find (lambda (r) (equal id (alist-get 'id (alist-get 'item r)))) rows)))
                     ((member (alist-get 'type full) '("fork" "thread_created")))
                     ((t3-shell-lifecycle-row-target full (t3-shell-session-thread-id s))))
           '(("Open the thread this row names" t3-shell-open-row-thread)))
         (unless (t3-shell-string (alist-get 'archivedAt thread))
           '(("Change this thread's branch or checkout" t3-shell-set-checkout)))
         (when (t3-shell-workspace-movable-p (t3-shell-session-env s) (t3-shell-workspace--row s))
           '(("Move this thread to another project" t3-shell-set-destination)))
         (when (t3-shell-workspace-promotable-p (t3-shell-session-env s) (t3-shell-workspace--row s))
           '(("Turn this thread into a project" t3-shell-turn-into-project)))
         (when (t3-shell-lifecycle-thread-strategy thread)
           '(("New draft on this thread's branch" t3-shell-new-on-branch)))
         '(("Copy…" t3-shell-links-copy)))
      (when (and (not (plist-get draft :side-parent)) (plist-get draft :project-id))
        '(("Change this draft's checkout: branch or new worktree" t3-shell-set-checkout))))))

(defun t3-shell-actions--reading-choices (session)
  "Actions on the transcript of SESSION's shell or view page."
  (let* ((row (get-text-property (point) 't3-shell-row))
         (item (alist-get 'item row))
         (plan (if (derived-mode-p 't3-shell-mode) (t3-shell-row-at-point) row)))
    (append '(("Copy, quote or open a link at point" t3-shell-links-menu))
            (when (and (t3-shell-session-thread-id session) (equal "proposed_plan" (t3-shell-get plan 'item 'type)))
              `(("Copy, download or save the plan at point" t3-shell-export-plan nil
                 (,(alist-get 'sourceThreadId plan) ,(t3-shell-get plan 'item 'id)))))
            (when (or (get-text-property (point) 't3-shell-code) (get-text-property (point) 't3-shell-table))
              '(("Copy the code block or table at point" t3-shell-copy-block)))
            (when (t3-shell-session-thread-id session)
              (append '(("Search this thread" t3-shell-find))
                      (when (or (equal (alist-get 'type item) "user_message")
                                (and (equal (alist-get 'type item) "assistant_message")
                                     (equal (alist-get 'status item) "completed")))
                        '(("Copy the message at point" t3-shell-links-copy-message))))))))

(defconst t3-shell-actions--groups
  '(("This turn" t3-shell-send-input t3-shell-queue-input t3-shell-viewport-compose-send t3-shell-viewport-compose-queue
     t3-shell-send-to-models t3-shell-jump-to-request t3-shell-guest-send t3-shell-guest-dismiss t3-shell-goto-prompt t3-shell-dictate t3-shell-add-secret t3-shell-stash
     t3-shell-limit-resume t3-shell-limit-snooze t3-shell-resume-turn t3-shell-goal-resume t3-shell-goal-clear
     t3-shell-cancel-setup t3-shell-choose-folder t3-shell-leave-project t3-shell-check-folder
     t3-shell-queue t3-shell-viewport-reply t3-shell-viewport-follow-up t3-shell-open-waiting-child)
    ("This thread" t3-shell-help t3-shell-viewport-help t3-shell-details t3-shell-subagents t3-shell-recall-reader
     t3-shell-diff-set-base t3-shell-diff-toggle-whitespace t3-shell-diff-toggle-tests t3-shell-find t3-shell-review-work t3-shell-viewport-toggle t3-shell-set-tool-visibility t3-shell-fork t3-shell-fork-at-point
     t3-shell-side-chat t3-shell-side-chats t3-shell-parent t3-shell-merge-back t3-shell-summarize-to-parent
     t3-shell-rename t3-shell-regenerate-title t3-shell-undo-last t3-shell-settle t3-shell-snooze t3-shell-pin
     t3-shell-mark-unread t3-shell-set-thread-group t3-shell-set-auto-settle t3-shell-archive t3-shell-unarchive
     t3-shell-restart-agent t3-shell-move-thread t3-shell-delete
     t3-shell-rewind-at-point t3-shell-checkpoint-patch t3-shell-open-row-thread t3-shell-sidebar-activate t3-shell-sidebar-peek
     t3-shell-sidebar-group-menu)
    ("Marked threads")
    ("This page")
    ("This pull request" t3-shell-pull-request-files t3-shell-pull-request-review t3-shell-pull-diff-remove-comment t3-shell-forge-reply t3-shell-forge-resolve
     t3-shell-pull-request-ask t3-shell-pull-request-fix t3-shell-pull-request-resolve-conflicts t3-shell-pull-request-checkout
     t3-shell-forge-change-state t3-shell-forge-comment t3-shell-pull-request-edit t3-shell-pull-request-set-reviewers
     t3-shell-pull-request-set-labels)
    ("This issue" t3-shell-issue-work t3-shell-issue-link t3-shell-issue-set-assignees)
    ("Project and model" t3-shell-set-destination t3-shell-turn-into-project t3-shell-set-checkout t3-shell-set-model
     t3-shell-toggle-favorite-model t3-shell-set-effort t3-shell-set-option t3-shell-set-runtime-mode t3-shell-set-interaction-mode)
    ("Workspace" t3-shell-terminal-clear t3-shell-terminal-restart t3-shell-terminal-close t3-shell-project-scripts
     t3-shell-remote-file-edit t3-shell-remote-file-finish t3-shell-remote-file-comment t3-shell-remote-file-download
     t3-shell-remote-file-refresh t3-shell-remote-file-preview t3-shell-remote-file-copy-location
     t3-shell-find-file t3-shell-search-files t3-shell-terminal t3-shell-browser t3-shell-browser-watch t3-shell-stop-dev-server t3-shell-git t3-shell-restore-branch t3-shell-thread-pull-requests
     t3-shell-thread-issues
     t3-shell-new-on-branch t3-shell-new-thread
     t3-shell-projects-open t3-shell-projects-new-thread t3-shell-projects-search t3-shell-sidebar-new t3-shell-sidebar-search)
    ("Copy and link" t3-shell-links-menu t3-shell-links-copy t3-shell-links-copy-message t3-shell-copy-block
     t3-shell-export-plan)
    ("Go elsewhere" t3-shell-choose-project t3-shell-switch t3-shell-recall t3-shell-recall-read t3-shell-show-archived
     t3-shell-sidebar-jump-to-attention t3-shell-projects-index t3-shell-pull-requests t3-shell-issues
     t3-shell-scheduled-tasks t3-shell-usage t3-shell-settings t3-shell-mcp-servers t3-shell-access t3-shell-connections
     t3-shell-connect t3-shell-connect-ssh t3-shell-workflows
     t3-shell-disconnect))
  "Menu headings in display order, each with the commands it holds.")

(defun t3-shell-actions--group (choice)
  "The heading CHOICE is listed under, or nil."
  (pcase (nth 3 choice)
    ('row "This thread")
    ('marked "Marked threads")
    ('here "This page")
    ('issue "This issue")
    (_ (car (seq-find (lambda (group) (memq (cadr choice) (cdr group))) t3-shell-actions--groups)))))

(defun t3-shell-actions--group-index (choice)
  (or (seq-position t3-shell-actions--groups (t3-shell-actions--group choice)
                    (lambda (group heading) (equal (car group) heading)))
      (length t3-shell-actions--groups)))

(defun t3-shell-actions--key (command)
  "COMMAND's key in this buffer's keymaps, or nil."
  (t3-shell-thread-key command))

(defun t3-shell-actions--command (command)
  "COMMAND, or outside the shell one that runs it there, whose session it reads."
  (if-let* (((derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)))
      (if (memq command t3-shell-actions--shell-commands)
          (t3-shell-viewport--in-shell command (t3-shell-viewport--live-shell))
        command)
    (if-let* ((session (t3-shell-actions--view-session))
              (shell (t3-shell-session-buffer session)))
        (if (eq command 't3-shell-jump-to-request)
            (lambda () (interactive) (pop-to-buffer shell t3-shell-display-action) (call-interactively command))
          (require 't3-shell-viewport)
          (t3-shell-viewport--in-shell command shell))
      command)))

(defun t3-shell-actions--run (command about)
  "Run COMMAND of a choice whose ABOUT says which threads it is for."
  ;; Only the entries for the marked threads act on the marks.
  (let ((t3-shell-sidebar--menu-entry (and (eq 'row about) (t3-shell-sidebar--entry-at-point))))
    (call-interactively (t3-shell-actions--command command))))

(defun t3-shell-actions--table (choices annotate)
  "Complete CHOICES' labels in order, under their headings, annotated by ANNOTATE."
  (let ((labels (mapcar #'car choices))
        (group (lambda (label transform)
                 (if transform label (t3-shell-actions--group (assoc label choices))))))
    (lambda (string predicate action)
      (if (eq action 'metadata)
          `(metadata (category . t3-shell-action) (annotation-function . ,annotate) (group-function . ,group)
                     (display-sort-function . identity) (cycle-sort-function . identity))
        (complete-with-action action labels string predicate)))))

;;;###autoload
(defun t3-shell-choose-project ()
  "Choose a project thread or start a draft, regardless of the session strategy.
This is \\[universal-argument] \\[universal-argument] \\[t3-shell]."
  (interactive)
  (t3-shell '(16)))

(define-obsolete-function-alias 't3-shell-new-in-project #'t3-shell-new-thread "0.4.0")

(defun t3-shell-inspect-request-in-shell ()
  "Show this viewport's pending request in its shell; keep the draft."
  (declare (obsolete t3-shell-jump-to-request "0.4.0"))
  (interactive nil t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (pop-to-buffer (t3-shell-session-buffer (t3-shell-current-session)) t3-shell-display-action)
  (t3-shell-jump-to-request))

(defun t3-shell-actions--child-parent ()
  "Return the displayed parent (ENV . ID); never infer it from a title or marks."
  (if-let* ((s (t3-shell-actions--session)) (id (t3-shell-session-thread-id s)))
      (and (or (null (t3-shell-session-env-id s))
               (equal (t3-shell-session-env-id s) (t3-shell-env-id (t3-shell-session-env s))))
           (cons (t3-shell-session-env s) id))
    (when-let* (((derived-mode-p 't3-shell-sidebar-mode)) (entry (t3-shell-sidebar--entry-at-point)))
      (cons (car entry) (alist-get 'id (cdr entry))))))

(defun t3-shell-actions--waiting-children ()
  (when-let* ((parent (t3-shell-actions--child-parent))
              ((t3-shell-env-ready-p (car parent))))
    (seq-filter (lambda (child) (t3-shell-env-ready-p (car child)))
                (t3-shell-child-inputs (car parent) (cdr parent)))))

(defun t3-shell-actions--child-key (entry)
  (pcase-let ((`(,env . ,row) entry))
    (list (t3-shell-env-url env) (t3-shell-env-id env) (alist-get 'id row)
          (alist-get 'id (alist-get 'pendingRuntimeRequest row)) (t3-shell--request-kind row))))

;;;###autoload
(defun t3-shell-open-waiting-child ()
  "Open the exact child waiting on you.  This does not answer or approve it."
  (interactive)
  (let* ((parent (t3-shell-actions--child-parent))
         (parent-key (and parent (list (t3-shell-env-url (car parent)) (t3-shell-env-id (car parent)) (cdr parent))))
         (choices (mapcar (lambda (entry) (cons (t3-shell-child-attention-label entry t)
                                               (t3-shell-actions--child-key entry)))
                          (t3-shell-actions--waiting-children)))
         (key (cond ((null choices) (user-error "No connected child of this thread is waiting"))
                    ((not (cdr choices)) (cdar choices))
                    (t (cdr (assoc (t3-shell-read-choice "Open waiting child (no response sent): " choices)
                                   choices)))))
         (now (t3-shell-actions--child-parent))
         (entry (and now (equal parent-key (list (t3-shell-env-url (car now)) (t3-shell-env-id (car now)) (cdr now)))
                     (seq-find (lambda (child) (equal key (t3-shell-actions--child-key child)))
                               (t3-shell-actions--waiting-children)))))
    (unless entry (user-error "That child request changed; reopen Actions"))
    (if (derived-mode-p 't3-shell-sidebar-mode)
        (t3-shell-sidebar--open-entry entry)
      (t3-shell-open-thread (car entry) (alist-get 'id (cdr entry)) t))))

(defun t3-shell-actions--choices ()
  "The (LABEL COMMAND [SHORTCUT-COMMAND ABOUT]) choices here, in menu order.
In the sidebar ABOUT is `row' for the thread at point and `marked' for the
marked ones, whose commands are the same; `here' marks a server view's own.
For Undo and plan export it identifies the targets.
`t3-shell-actions--groups' has the headings."
  ;; `sort' is stable: each group keeps its entries' order, safe navigation first.
  (sort (copy-sequence (t3-shell-actions--raw-choices (t3-shell-actions--session)))
        (lambda (a b) (< (t3-shell-actions--group-index a) (t3-shell-actions--group-index b)))))

(defun t3-shell-actions--raw-choices (s)
  "The choices for session S, or for no session, before grouping."
  (append
   (when (bound-and-true-p t3-shell-terminal--state)
     '(("Clear terminal" t3-shell-terminal-clear)
       ("Restart terminal" t3-shell-terminal-restart)
       ("Close server terminal" t3-shell-terminal-close)))
   (when s '(("Toggle live thread details" t3-shell-details)
             ("Inspect subagents and child threads" t3-shell-subagents)
             ("Run or edit project scripts" t3-shell-project-scripts)
             ("Open terminal in checkout" t3-shell-terminal)
             ("Preview in system browser" t3-shell-browser)))
   (when (and s (t3-shell-session-thread-id s))
     '(("Watch the agent's browser tab" t3-shell-browser-watch)
       ("Stop a development server" t3-shell-stop-dev-server)
       ("Pull requests of this thread: read, link, watch or unlink" t3-shell-thread-pull-requests)
       ("Issues of this thread: read, link or unlink" t3-shell-thread-issues)))
   (when (and s (t3-shell-session-thread-id s) (t3-shell--context-workspace s))
     '(("Git status and actions" t3-shell-git)))
   (when (or (and s (t3-shell--context-workspace s)) (t3-shell-actions--project-row-p)
             (derived-mode-p 't3-shell-file-search-mode) (bound-and-true-p t3-shell-file--remote-context))
     '(("Find a file in this checkout" t3-shell-find-file)
       ("Search the files of this checkout" t3-shell-search-files)))
   (when (bound-and-true-p t3-shell-file--remote-context)
     `(,(if (bound-and-true-p t3-shell-remote-file-edit-mode) '("Finish editing this file" t3-shell-remote-file-finish)
          '("Edit this file" t3-shell-remote-file-edit))
       ("Comment on these lines" t3-shell-remote-file-comment)
       ("Download this file" t3-shell-remote-file-download)
       ("Reload this file" t3-shell-remote-file-refresh)
       ("Preview this file in the browser" t3-shell-remote-file-preview)
       ("Copy this file's location" t3-shell-remote-file-copy-location)))
   (when-let* ((limit (and s (t3-shell-limit--state s))) ((plist-get limit :schedule)))
     (append `((,(cond ((plist-get limit :passed) "Resume this thread now")
                       ((plist-get limit :resumes) "Cancel resuming when the usage limit resets")
                       (t "Resume when the usage limit resets"))
                t3-shell-limit-resume))
             (unless (plist-get limit :passed)
               `((,(if (plist-get limit :snoozed) "Wake this thread" "Snooze until the usage limit resets")
                  t3-shell-limit-snooze)))))
   (when s (mapcar (pcase-lambda (`(,label ,command))
                     (list (if (eq command 't3-shell-check-folder) "Check again for this thread's folder" label) command))
                   (t3-shell-workspace-folder-choices s)))
   (when (and s (t3-shell-truthy (alist-get 'cancellable (t3-shell-workspace-setup s))))
     '(("Cancel setting up this thread's worktree" t3-shell-cancel-setup)))
   (when-let* ((change (and s (t3-shell-workspace-branch-change s)))
               ((not (t3-shell-string (alist-get 'archivedAt (t3-shell-session-thread s))))))
     `((,(format "Restore this thread's branch: %s" (car change)) t3-shell-restore-branch)))
   ;; The last element names what is acted on: a choice made for one goal or turn
   ;; does not go to the next.
   (when-let* ((run (and s (not (t3-shell-workspace-missing s)) (t3-shell-agent-resumable-run s))))
     `(("Resume the stopped turn" t3-shell-resume-turn nil nil ,run)))
   (when-let* ((goal (and s (t3-shell-agent-goal s))) (objective (alist-get 'objective goal)))
     (append (when (t3-shell-agent-goal-can-p s 'canResume)
               `(("Resume the agent's goal" t3-shell-goal-resume nil nil ,objective)))
             (when (t3-shell-agent-goal-can-p s 'canClear)
               `(("Clear the agent's goal" t3-shell-goal-clear nil nil ,objective)))))
   (when s (t3-shell-guest-choices s))
   (when (and s (t3-shell--movable-draft-p s))
     '(("Change this draft's project" t3-shell-set-destination)))
   (unless (derived-mode-p 't3-shell-sidebar-mode) (t3-shell-actions--undo-choices))
   (when s (append (t3-shell-actions--thread-choices s) (t3-shell-actions--settings-choices s)))
   (when (derived-mode-p 't3-shell-diff-mode) (t3-shell-diff-choices))
   (when (t3-shell-actions--waiting-children)
     '(("Open waiting child (inspect only)" t3-shell-open-waiting-child)))
   (when (and s (t3-shell-actions--waiting-p s))
     '(("Inspect pending request in this thread" t3-shell-jump-to-request)))
   (when (and s (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode))
     (t3-shell-actions--reading-choices s))
   (cond
    ((and s (derived-mode-p 't3-shell-mode))
     '(("Go to this thread's prompt" t3-shell-goto-prompt)
       ("Show or hide tool calls" t3-shell-set-tool-visibility)
       ("Show available keys" t3-shell-help)))
    ((and s (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode))
     (append (when (derived-mode-p 't3-shell-viewport-view-mode)
               '(("Compose a reply to this thread" t3-shell-viewport-reply)
                 ("Follow up from the minibuffer" t3-shell-viewport-follow-up)
                 ("Show or hide tool calls" t3-shell-set-tool-visibility)))
             '(("Return to this thread's shell" t3-shell-viewport-toggle)
               ("Show available keys" t3-shell-viewport-help))))
    ((derived-mode-p 't3-shell-forge-mode 't3-shell-forge-detail-mode 't3-shell-pull-diff-mode)
     (or (t3-shell-pull-request-choices) (t3-shell-issue-choices)))
    ((bound-and-true-p t3-shell-dashboard-choices-function)
     (mapcar (pcase-lambda (`(,label ,command)) (list label command nil 'here)) (funcall t3-shell-dashboard-choices-function)))
    ((t3-shell-actions--project-row-p)
     '(("Browse threads in this project" t3-shell-projects-open)
       ("New draft in this project" t3-shell-projects-new-thread)
       ("Search messages and titles in this project" t3-shell-projects-search)))
    ((derived-mode-p 't3-shell-sidebar-mode)
     (append (when (t3-shell-sidebar--entry-at-point) '(("Open this thread" t3-shell-sidebar-activate)))
             (t3-shell-actions--undo-choices)
             (when-let* ((entry (t3-shell-sidebar--entry-at-point)))
               `(("Preview this thread" t3-shell-sidebar-peek)
                 ,@(mapcar (pcase-lambda (`(,label . ,command)) (list label command nil 'row))
                           (t3-shell-sidebar--menu-items entry))))
             (when (get-text-property (point) 't3-shell-sidebar-thread-group)
               '(("Change this group: pin, settle, snooze, rename or ungroup" t3-shell-sidebar-group-menu)))
             (mapcar (pcase-lambda (`(,label . ,command)) (list label command nil 'marked))
                     (t3-shell-sidebar--marked-items))
             (when t3-shell-sidebar--scope
               '(("New draft in this sidebar's project scope" t3-shell-sidebar-new)
                 ("Search messages and titles in this sidebar" t3-shell-sidebar-search))))))
   (when (and s (derived-mode-p 't3-shell-mode 't3-shell-viewport-compose-mode))
     (append (t3-shell-actions--submission s)
             (when (or t3-shell-compose--files (not (string-blank-p (t3-shell--input)))
                       (progn (require 't3-shell-stash) (t3-shell-stash-entries)))
               '(("Stash the prompt or restore a stashed one" t3-shell-stash)))
             (unless (or (t3-shell-session-thread-id s) (plist-get (t3-shell-session-draft s) :side-parent))
               '(("Send this prompt to several models" t3-shell-send-to-models)))
             (when (t3-shell-env-has-p (t3-shell-session-env s) "secrets.storePasted")
               '(("Add a secret without showing it to the chat" t3-shell-add-secret)))
             '(("Dictate into draft" t3-shell-dictate))))
   (when (and s (t3-shell-session-thread-id s))
     (append '(("Read this transcript without editing" t3-shell-recall-reader))
             (when (fboundp 't3-shell-review-work) '(("Review work in this thread" t3-shell-review-work)))
             (when (t3-shell--queued-entries (t3-shell-session-projection s))
               '(("Inspect queued prompts" t3-shell-queue)))))
   (unless s '(("Choose a project thread or start a new draft" t3-shell-choose-project)))
   (when (and s (t3-shell-session-project-id s)
              (equal (t3-shell-session-env-id s) (t3-shell-env-id (t3-shell-session-env s))))
     '(("New thread in this project" t3-shell-new-thread)))
   '(("Switch or resume by thread title" t3-shell-switch)
     ("Search messages and open a live thread" t3-shell-recall)
     ("Search messages and read a transcript" t3-shell-recall-read)
     ("Open an archived thread" t3-shell-show-archived)
     ("Needs input: open a waiting thread" t3-shell-sidebar-jump-to-attention)
     ("Browse projects and checkouts" t3-shell-projects-index)
     ("Browse pull requests" t3-shell-pull-requests)
     ("Browse issues" t3-shell-issues)
     ("Manage scheduled tasks" t3-shell-scheduled-tasks)
     ("Browse workflow runs" t3-shell-workflows)
     ("Inspect usage and account limits" t3-shell-usage)
     ("Manage providers and server settings" t3-shell-settings)
     ("Manage the MCP servers of a server" t3-shell-mcp-servers)
     ("Manage who can connect to a server, and linked machines" t3-shell-access))
   (when (fboundp 't3-shell-connections) '(("Inspect server connections" t3-shell-connections)))
   '(("Connect to a server" t3-shell-connect) ("Connect to a host over SSH" t3-shell-connect-ssh))
   (when (t3-shell--environments-on) '(("Disconnect a server" t3-shell-disconnect)))))

;;;###autoload
(defun t3-shell-actions ()
  "Choose a workflow in this buffer.  Opening or cancelling does not contact T3.
A prefix argument is passed on to the chosen command; for example,
\\[universal-argument] then \"Open terminal in checkout\" opens a fresh terminal."
  (interactive)
  (let* ((buffer (current-buffer)) (target (t3-shell-actions--target))
         (choices (t3-shell-actions--choices))
         ;; Do not send a different draft that arrived during completion.
         ;; Check only the composer, not streamed changes to the transcript.
         (draft (when (seq-some (lambda (choice) (memq (cadr choice) t3-shell-actions--send-commands)) choices)
                  (cons (t3-shell-prompt-text)
                        (copy-tree t3-shell-compose--files))))
         (table (t3-shell-actions--table
                 choices
                 (lambda (item)
                   (let* ((action (assoc item choices))
                          (key (and action (buffer-live-p buffer) (with-current-buffer buffer
                                             (t3-shell-actions--key (or (nth 2 action) (cadr action)))))))
                     (if key (concat "  " (key-description key)) "")))))
         (selected (assoc (completing-read "T3 Actions: " table nil t) choices)))
    (when selected
      (unless (and (eq (current-buffer) buffer) (equal target (t3-shell-actions--target))
                   (member selected (t3-shell-actions--choices))
                   (or (not (memq (cadr selected) t3-shell-actions--send-commands))
                       (and (equal-including-properties (car draft) (t3-shell-prompt-text))
                            (equal (cdr draft) t3-shell-compose--files))))
        (user-error "T3 context changed; reopen Actions before continuing"))
      (t3-shell-actions--run (cadr selected) (nth 3 selected)))))

(provide 't3-shell-actions)
;;; t3-shell-actions.el ends here
