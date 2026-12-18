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
(autoload 't3-shell-git "t3-shell-git" nil t)
(autoload 't3-shell-pull-requests "t3-shell-forge" nil t)
(autoload 't3-shell-issues "t3-shell-forge" nil t)
(autoload 't3-shell-scheduled-tasks "t3-shell-scheduled" nil t)
(autoload 't3-shell-project-scripts "t3-shell-tools" nil t)
(autoload 't3-shell-terminal "t3-shell-tools" nil t)
(autoload 't3-shell-terminal-clear "t3-shell-terminal" nil t)
(autoload 't3-shell-terminal-restart "t3-shell-terminal" nil t)
(autoload 't3-shell-terminal-close "t3-shell-terminal" nil t)
(autoload 't3-shell-browser "t3-shell-tools" nil t)
(autoload 't3-shell-recall "t3-shell-recall" nil t)
(autoload 't3-shell-projects-index "t3-shell-projects" nil t)
(autoload 't3-shell-sidebar-jump-to-attention "t3-shell-sidebar" nil t)
(autoload 't3-shell-recall-reader "t3-shell-recall" nil t)
(declare-function t3-shell-sidebar--open-entry "t3-shell-sidebar")
(declare-function t3-shell-sidebar--entry-at-point "t3-shell-sidebar")
(declare-function t3-shell-projects--members "t3-shell-projects")
(defvar t3-shell-viewport--shell)
(defvar t3-shell-sidebar--scope)

(defun t3-shell-actions--session ()
  (if (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
      (and (boundp 't3-shell-viewport--shell) (t3-shell-buffer-session t3-shell-viewport--shell))
    t3-shell--session))

(defun t3-shell-actions--project-row-p ()
  (and (derived-mode-p 't3-shell-projects-mode)
       (memq (car-safe (tabulated-list-get-id)) '(group checkout))))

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
         ((derived-mode-p 't3-shell-sidebar-mode)
          (cons t3-shell-sidebar--scope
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
                          (and (not (t3-shell-session-thread-id session)) (> t3-shell-compose--sending 0))
                          (and viewport (or t3-shell-compose--files (not (string-blank-p (t3-shell--input)))))))))
      (if-let* ((busy (with-current-buffer shell (t3-shell--busy-key-actions))))
          (list (list "Steer running turn now" send (if (eq 'steer (car busy)) primary alt))
                (list "Queue prompt after this turn" queue (if (eq 'queue (car busy)) primary alt)))
        (list (list (if (t3-shell-session-thread-id session) "Send prompt" "Send first prompt and start thread")
                    send primary))))))

(defun t3-shell-actions--viewport-shell-choices (session)
  "Shell commands a viewport of SESSION runs in its shell."
  (when (t3-shell-session-thread-id session)
    (append (when (fboundp 't3-shell-review-work)
              '(("Review work in this thread" t3-shell-viewport-review-work)))
            (when (t3-shell--queued-entries (t3-shell-session-projection session))
              '(("Inspect queued prompts" t3-shell-viewport-queue))))))

(defun t3-shell-actions--start ()
  "Open the project picker, regardless of the automatic session strategy."
  (interactive)
  (t3-shell '(16)))

(defun t3-shell-actions--new-here ()
  "Start an empty draft in this session's project (not its worktree)."
  (interactive)
  (let ((s (t3-shell-actions--session)))
    (t3-shell-new (t3-shell-session-env s) (t3-shell-session-project-id s) nil t)))

(defun t3-shell-actions--inspect-in-shell ()
  "Visit the owning shell's pending request; leave the viewport draft untouched."
  (interactive)
  (let ((shell (t3-shell-session-buffer (t3-shell-actions--session))))
    (pop-to-buffer shell t3-shell-display-action)
    (t3-shell-jump-to-request)))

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
                    (t (cdr (assoc (completing-read "Open waiting child (no response sent): " choices nil t)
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
  "List (LABEL COMMAND [SHORTCUT-COMMAND]) choices, with safe navigation first."
  (let ((s (t3-shell-actions--session)))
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
     (when (and s (t3-shell-session-thread-id s) (t3-shell--context-workspace s))
       '(("Git status and actions" t3-shell-git)))
     (when (derived-mode-p 't3-shell-mode 't3-shell-viewport-compose-mode)
       '(("Dictate into draft" t3-shell-dictate)))
     (when (t3-shell-actions--waiting-children)
       '(("Open waiting child (inspect only)" t3-shell-open-waiting-child)))
     (when (and s (t3-shell-actions--waiting-p s)
                (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode))
       '(("Inspect pending request in owning shell" t3-shell-actions--inspect-in-shell)))
     (cond
      ((and s (derived-mode-p 't3-shell-mode))
       (append
        (when (t3-shell-actions--waiting-p s) '(("Inspect pending request in this thread" t3-shell-jump-to-request)))
        '(("Go to this thread's prompt" t3-shell-goto-prompt))
        (t3-shell-actions--submission s)
        (when (t3-shell-session-thread-id s)
          (append '(("Read this transcript without editing" t3-shell-recall-reader)
                    ("Find a message in this thread" t3-shell-find))
                  (when (fboundp 't3-shell-review-work) '(("Review work in this thread" t3-shell-review-work)))
                  (when (t3-shell--queued-entries (t3-shell-session-projection s))
                    '(("Inspect queued prompts" t3-shell-queue)))))))
      ((and s (derived-mode-p 't3-shell-viewport-view-mode))
       (append '(("Compose a reply to this thread" t3-shell-viewport-reply)
                 ("Follow up from the minibuffer" t3-shell-viewport-follow-up)
                 ("Return to this thread's shell" t3-shell-viewport-toggle))
               (when (t3-shell-session-thread-id s)
                 '(("Find a message in this thread" t3-shell-find)))
               (t3-shell-actions--viewport-shell-choices s)))
      ((and s (derived-mode-p 't3-shell-viewport-compose-mode))
       (append '(("Return to this thread's shell" t3-shell-viewport-toggle))
               (t3-shell-actions--submission s)
               (t3-shell-actions--viewport-shell-choices s)))
      ((t3-shell-actions--project-row-p)
       '(("Browse threads in this project" t3-shell-projects-open)
         ("New draft in this project" t3-shell-projects-new-thread)
         ("Search messages and titles in this project" t3-shell-projects-search)))
      ((derived-mode-p 't3-shell-sidebar-mode)
       (append (when (t3-shell-sidebar--entry-at-point)
                 '(("Open this thread" t3-shell-sidebar-activate)
                   ("Preview this thread" t3-shell-sidebar-peek)))
               (when t3-shell-sidebar--scope
                 '(("New draft in this sidebar's project scope" t3-shell-sidebar-new)
                   ("Search messages and titles in this sidebar" t3-shell-sidebar-search))))))
     (unless s '(("Choose a project thread or start a new draft" t3-shell-actions--start)))
     (when (and s (t3-shell-session-project-id s)
                (equal (t3-shell-session-env-id s) (t3-shell-env-id (t3-shell-session-env s))))
       '(("New draft in this project (root checkout)" t3-shell-actions--new-here)))
     '(("Switch or resume by thread title" t3-shell-switch)
       ("Search messages and open a live thread" t3-shell-recall)
       ("Search messages and read a transcript" t3-shell-recall-read)
       ("Needs input: open a waiting thread" t3-shell-sidebar-jump-to-attention)
       ("Browse projects and checkouts" t3-shell-projects-index)
       ("Browse pull requests" t3-shell-pull-requests)
       ("Browse issues" t3-shell-issues)
       ("Manage scheduled tasks" t3-shell-scheduled-tasks)
       ("Inspect usage and account limits" t3-shell-usage)
       ("Manage providers and server settings" t3-shell-settings))
     (when (fboundp 't3-shell-connections) '(("Inspect server connections" t3-shell-connections)))
     '(("Connect to a server" t3-shell-connect)))))

;;;###autoload
(defun t3-shell-actions ()
  "Choose a workflow in this buffer.  Opening or cancelling does not contact T3."
  (interactive)
  (let* ((buffer (current-buffer)) (target (t3-shell-actions--target))
         (choices (t3-shell-actions--choices))
         (session (t3-shell-actions--session))
         ;; Do not send a different draft that arrived during completion.
         ;; Check only the composer, not streamed changes to the transcript.
         (draft (when (seq-some #'caddr choices)
                  (cons (buffer-substring t3-shell--input-start (point-max))
                        (copy-tree t3-shell-compose--files))))
         (prompt (if session (format "T3 Actions (%s): " (t3-shell--destination-label session t)) "T3 Actions: "))
         (table (t3-shell--completion-table
                 (mapcar #'car choices) 't3-shell-action
                 (lambda (item)
                   (let* ((action (assoc item choices))
                          (key (and action (buffer-live-p buffer) (with-current-buffer buffer
                                             (where-is-internal (or (nth 2 action) (cadr action)) nil t)))))
                     (if key (concat "  " (key-description key)) "")))))
         (selected (assoc (completing-read prompt table nil t) choices)))
    (when selected
      (unless (and (eq (current-buffer) buffer) (equal target (t3-shell-actions--target))
                   (member selected (t3-shell-actions--choices))
                   (or (not (nth 2 selected))
                       (and (equal-including-properties (car draft) (buffer-substring t3-shell--input-start (point-max)))
                            (equal (cdr draft) t3-shell-compose--files))))
        (user-error "T3 context changed; reopen Actions before continuing"))
      (let ((current-prefix-arg nil)) (call-interactively (cadr selected))))))

(provide 't3-shell-actions)
;;; t3-shell-actions.el ends here
