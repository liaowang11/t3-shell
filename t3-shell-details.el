;;; t3-shell-details.el --- Live thread details and progress -*- lexical-binding: t; -*-

;;; Commentary:
;; The side window follows the selected T3 shell or viewport. It never opens
;; a second subscription to the server or changes the user's draft.

;;; Code:

(require 't3-shell)
(require 'button)
(autoload 't3-shell-review-work "t3-shell-review" nil t)
(autoload 't3-shell-project-scripts "t3-shell-tools" nil t)
(autoload 't3-shell-terminal "t3-shell-tools" nil t)
(autoload 't3-shell-browser "t3-shell-tools" nil t)
(autoload 't3-shell-browser-watch "t3-shell-browser-watch" nil t)
(autoload 't3-shell-forge-open-issue "t3-shell-forge")

(defconst t3-shell-details--name "*T3 Details*")
(defvar-local t3-shell-details--session nil)
(defvar-local t3-shell-details--subscription nil)
(defvar-local t3-shell-details--content nil)
(defvar t3-shell-details--shown-agent nil
  "What `*T3 Agent*' shows or waits for, a new object for each request.")

(defun t3-shell-details--row-key ()
  "What the line at point shows, so a redraw can find it again."
  (pcase (get-text-property (point) 't3-shell-agent)
    (`(,host ,child ,agent ,_) (list host child (alist-get 'id agent)))
    (_ (get-text-property (point) 't3-shell-details-row))))

(defun t3-shell-details--field (name value)
  (when value
    (insert (propertize (concat name "  ") 'face 'shadow 't3-shell-details-row name)
            (t3-shell--one-line (format "%s" value)) "\n")))

(defun t3-shell-details--heading (label)
  (insert "\n" (propertize label 'face '(bold font-lock-function-name-face)
                           't3-shell-details-row (car (split-string label " · ")))
          "\n"))

(defun t3-shell-details--button (label command)
  "Insert LABEL invoking COMMAND in the shell this panel represents."
  (let ((session t3-shell-details--session))
    (insert-text-button
     label 'follow-link t 't3-shell-details-row command
     'action (lambda (_button)
               (unless (and (eq session t3-shell-details--session) (t3-shell-session-live-p session))
                 (user-error "The thread changed. Reopen details"))
               (with-current-buffer (t3-shell-session-buffer session) (call-interactively command))))
    (insert "\n")))

(defun t3-shell-details--agents (session)
  "Join projected agents to their exact child rows, including remote tasks."
  (let* ((env (t3-shell-session-env session))
         (children (gethash (cons (t3-shell-env-url env) (t3-shell-session-thread-id session))
                            (t3-shell--children-by-parent)))
         (seen (make-hash-table :test #'equal)) records)
    (dolist (agent (alist-get 'subagents (t3-shell-session-projection session)))
      (let* ((remote (alist-get 'remoteChild agent))
             (host (if remote (alist-get 'environmentId remote) (t3-shell-session-env-id session)))
             (child (or (alist-get 'threadId remote) (alist-get 'childThreadId agent)))
             (owner (and host (t3-shell-env-by-id host)))
             (row (and owner child (t3-shell-row owner child))))
        (when child (puthash (cons host child) t seen))
        (push (list host child agent row) records)))
    (dolist (entry children)
      (let ((host (t3-shell-env-id (car entry))) (child (alist-get 'id (cdr entry))))
        (unless (or (gethash (cons host child) seen) (equal (alist-get 'shelf (cdr entry)) "archive"))
          (push (list host child nil (cdr entry)) records))))
    (nreverse records)))

(defun t3-shell-details--steps-thread (agent)
  "The thread whose steps T3 can read for AGENT, or nil.
Only Antigravity's own subagents leave them out of their thread."
  (and (equal "provider_native" (alist-get 'origin agent)) (equal "antigravity" (alist-get 'driver agent))
       (alist-get 'childThreadId agent)))

(defun t3-shell-details--insert-agents (agents)
  (let ((start (point)))
    (t3-shell-details--heading (format "Subagents & children · %d" (length agents)))
    (put-text-property start (point) 't3-shell-agents-heading t))
  (when agents (insert (propertize (substitute-command-keys
                                      "\\<t3-shell-details-mode-map>\\[t3-shell-details-open-child] inspect   \\[t3-shell-details-stop-agent] stop agent\n")
                                     'face 'shadow)))
  (when (seq-some (lambda (record) (t3-shell-details--steps-thread (nth 2 record))) agents)
    (insert (propertize (substitute-command-keys
                         "\\<t3-shell-details-mode-map>\\[t3-shell-details-agent-steps] read what a subagent did\n")
                        'face 'shadow)))
  (dolist (record agents)
    (pcase-let* ((`(,host ,child ,agent ,row) record)
                 (owner (and host (t3-shell-env-by-id host)))
                 (name (or (alist-get 'title row) (alist-get 'title agent) (alist-get 'id agent) child))
                 (status (or (alist-get 'attention row) (alist-get 'status agent) (alist-get 'status row) "idle"))
                 (pos (point)))
      (insert (propertize (t3-shell--one-line name) 'face 'link) " @ "
              (if owner (t3-shell-env-display-label owner) (or host "unavailable")) "\n  "
              (propertize status 'face (if (alist-get 'attention row) 'warning 'shadow))
              (if-let* ((model (or (alist-get 'executedModel agent) (alist-get 'model agent))))
                  (concat " · " model) "")
              (if-let* ((workflow (alist-get 'workflow agent)))
                  (format " · workflow of %d agents" (length (alist-get 'agents workflow))) "")
              "\n")
      (when-let* ((progress (t3-shell-string (alist-get 'progress agent))))
        (insert "  " (t3-shell--one-line progress) "\n"))
      (put-text-property pos (point) 't3-shell-agent record))))

(defun t3-shell-details--require-panel ()
  "Signal a `user-error' outside the thread details panel."
  (unless (derived-mode-p 't3-shell-details-mode)
    (user-error "Open the thread details panel first")))

(defun t3-shell-details-open-child ()
  "Open the exact child thread at point, or inspect a provider-native task."
  (interactive nil t3-shell-details-mode)
  (t3-shell-details--require-panel)
  (if-let* ((button (button-at (point)))) (button-activate button)
    (pcase-let* ((`(,host ,child ,agent ,_) (or (get-text-property (point) 't3-shell-agent)
                                               (user-error "Move to a subagent")))
                 (owner (and host (t3-shell-env-by-id host))))
      (if child
          (progn
            (unless (and owner (t3-shell-env-ready-p owner)) (t3-shell-not-connected (or owner host)))
            (when-let* ((window (seq-find (lambda (w) (not (window-parameter w 'window-side))) (window-list))))
              (select-window window))
            (t3-shell-open-thread owner child t))
        (setq t3-shell-details--shown-agent (list agent))
        (with-help-window "*T3 Agent*"
          (dolist (field '(title status prompt progress result))
            (when-let* ((text (t3-shell-string (alist-get field agent))))
              (princ (format "%s\n%s\n\n" (capitalize (symbol-name field)) text)))))))))

(defun t3-shell-details--step-label (name)
  "T3's step type or status NAME, in words."
  (let ((words (downcase (string-replace "_" " " name))))
    (concat (upcase (substring words 0 (min 1 (length words)))) (substring words (min 1 (length words))))))

(defun t3-shell-details--insert-steps (child)
  "Insert the role, prompt and steps of CHILD, one of T3's native child records."
  (insert (propertize (or (t3-shell-string (alist-get 'role child)) "Subagent") 'face 'bold) "\n"
          (alist-get 'prompt child) "\n\n")
  (when (t3-shell-truthy (alist-get 'truncated child))
    (insert (propertize "Earlier steps are not shown." 'face 'shadow) "\n\n"))
  (unless (alist-get 'steps child) (insert (propertize "No transcript yet." 'face 'shadow) "\n\n"))
  (seq-doseq (step (alist-get 'steps child))
    (let ((status (t3-shell-string (alist-get 'status step))))
      (insert (propertize (concat (t3-shell-details--step-label (alist-get 'type step))
                                  (if (or (null status) (equal status "DONE")) ""
                                    (concat " · " (t3-shell-details--step-label status))))
                          'face 'font-lock-function-name-face)
              "\n"))
    (seq-doseq (call (alist-get 'toolCalls step))
      (insert (propertize (format "%s %s" (alist-get 'name call) (alist-get 'input call)) 'face 'fixed-pitch) "\n"))
    (when-let* ((text (t3-shell-string (alist-get 'text step)))) (insert text "\n"))
    (insert "\n")))

(defun t3-shell-details-agent-steps ()
  "Read what the provider's own subagent at point did.
You cannot send it messages.  Call this again for its newer steps."
  (interactive nil t3-shell-details-mode)
  (t3-shell-details--require-panel)
  (let* ((agent (nth 2 (or (get-text-property (point) 't3-shell-agent) (user-error "Move to a subagent"))))
         (thread (or (t3-shell-details--steps-thread agent)
                     (user-error "The steps of this subagent are in its thread: %s"
                                 (substitute-command-keys "\\<t3-shell-details-mode-map>\\[t3-shell-details-open-child]"))))
         (title (or (t3-shell-string (alist-get 'title agent)) "Subagent"))
         (panel (current-buffer))
         (session t3-shell-details--session)
         (request (list agent)))
    (setq t3-shell-details--shown-agent request)
    (t3-shell-session-call
     session "native-child-work" `((childThreadId . ,thread))
     (lambda (result failure)
       (cond
        ;; You asked for another subagent since, or left this thread's panel.
        ((not (and (eq request t3-shell-details--shown-agent) (buffer-live-p panel)
                   (eq session (buffer-local-value 't3-shell-details--session panel)))))
        (failure (message "T3: %s" failure))
        (t (with-help-window "*T3 Agent*"
             (with-current-buffer standard-output
               (insert (propertize title 'face 'bold) "\n\n")
               (if-let* ((children (append (alist-get 'children result) nil)))
                   (mapc #'t3-shell-details--insert-steps children)
                 (insert "The provider has no record of which subagents this call started.\n"))))))))))

(defun t3-shell-details-stop-agent ()
  "Stop only the selected running task, after confirmation.
On a workflow, stop all its agents."
  (interactive nil t3-shell-details-mode)
  (t3-shell-details--require-panel)
  (let* ((session t3-shell-details--session)
         (agent (nth 2 (get-text-property (point) 't3-shell-agent)))
         (workflow (alist-get 'workflow agent)))
    ;; T3 stops a workflow only while it runs.
    (unless (and (alist-get 'runId agent)
                 (member (alist-get 'status agent) (if workflow '("running") '("running" "waiting" "pending"))))
      (user-error "Move to a running subagent"))
    (let ((name (or (alist-get 'title agent) (alist-get 'id agent))))
      (when (y-or-n-p (if workflow (format "Stop the whole workflow %s, with its %d agents? " name (length (alist-get 'agents workflow)))
                        (format "Stop %s? " name)))
        (t3-shell-session-call session (if workflow "stop-workflow" "stop-subagent")
                               `((subagentId . ,(alist-get 'id agent)) (runId . ,(alist-get 'runId agent)))
                               (lambda (_result failure) (when failure (message "T3: %s" failure))))))))

(defun t3-shell-details--render ()
  "Update this panel, leaving each window on the line it shows."
  (let* ((session t3-shell-details--session)
         (env (t3-shell-session-env session))
         (thread (t3-shell-session-thread session))
         (projection (t3-shell-session-projection session))
         (model (car (t3-shell--settings session)))
         ;; The names come from the options its shell has read.
         (labels (when model
                   (with-current-buffer (if (buffer-live-p (t3-shell-session-buffer session)) (t3-shell-session-buffer session)
                                          (current-buffer))
                     (list (t3-shell--provider-label model) (t3-shell--model-label model)))))
         (agents (t3-shell-details--agents session))
         (steps (alist-get 'tasks projection))
         (usage (alist-get 'contextWindow projection))
         (pr (t3-shell--pull-request session))
         (issues (t3-shell-issues-of session))
         (title (t3-shell-session-title session))
         (workspace (t3-shell--context-workspace session))
         (project (t3-shell-project-name env (t3-shell-session-project-id session)))
         (group (or (t3-shell-get thread 'group 'name) (t3-shell-get (plist-get (t3-shell-session-draft session) :group) 'name)))
         (state (list title project workspace (t3-shell-env-state env) (t3-shell-session-status session)
                      (t3-shell--branch-label session) labels group steps usage pr issues agents (t3-shell-session-thread-id session))))
    (unless (equal state t3-shell-details--content)
      (let ((inhibit-read-only t))
        (t3-shell-redraw #'t3-shell-details--row-key
          (erase-buffer)
          (insert (propertize (t3-shell--one-line title) 'face 'bold) "\n")
          (t3-shell-details--field "Server" (t3-shell-env-label env))
          (t3-shell-details--field "Project" project)
          (t3-shell-details--field "Group" group)
          (t3-shell-details--field "Checkout" workspace)
          (t3-shell-details--field "Branch" (t3-shell--branch-label session))
          (t3-shell-details--field "Status" (if (eq (t3-shell-env-state env) 'connected)
                                               (t3-shell-session-status session) (t3-shell-env-state env)))
          (when model
            (t3-shell-details--field "Provider" (car labels))
            (t3-shell-details--field "Model" (cadr labels)))
          (when (t3-shell-session-project-id session)
            (t3-shell-details--button "Project scripts" #'t3-shell-project-scripts))
          (when workspace (t3-shell-details--button "Terminal" #'t3-shell-terminal))
          (t3-shell-details--button "Browser preview" #'t3-shell-browser)
          (when (t3-shell-session-thread-id session)
            (t3-shell-details--button "Watch the agent's browser" #'t3-shell-browser-watch))
          (when pr (t3-shell-details--button (t3-shell-pull-request-label pr) #'t3-shell-open-pull-request))
          (dolist (issue issues)
            (t3-shell-details--button (t3-shell-issue-label issue)
                                      (lambda () (interactive) (t3-shell-session-check-server session) (t3-shell-forge-open-issue env issue))))
          (when (t3-shell-session-thread-id session)
            (t3-shell-details--button "Review changes" #'t3-shell-review-work))
          (when usage
            (t3-shell-details--heading "Context")
            (let ((used (alist-get 'usedTokens usage)) (size (alist-get 'maxTokens usage))
                  (percent (alist-get 'usedPercentage usage)) (compact (alist-get 'autoCompactThreshold usage)))
              (t3-shell-details--field
               "Used" (and used (concat (t3-shell-token-count used) (and size (concat " of " (t3-shell-token-count size)))
                                        (and percent (format " · %d%%" (round percent))))))
              (t3-shell-details--field "Auto-compact at" (and compact (t3-shell-token-count compact)))))
          (when steps
            (t3-shell-details--heading (format "Tasks · %d/%d"
                                               (seq-count (lambda (s) (equal "completed" (alist-get 'status s))) steps)
                                               (length steps)))
            (seq-doseq (step steps)
              (insert (pcase (alist-get 'status step)
                        ("completed" (propertize "[x] " 'face 'success))
                        ("running" (propertize "[>] " 'face 'warning))
                        (_ "[ ] "))
                      (t3-shell--one-line (alist-get 'text step)) "\n")
              (put-text-property (pos-bol 0) (point) 't3-shell-details-row (alist-get 'text step))))
          (t3-shell-details--insert-agents agents)))
      (setq t3-shell-details--content state))))

(defun t3-shell-details--update (&optional event)
  (when-let* ((buffer (get-buffer t3-shell-details--name)))
    (with-current-buffer buffer
      (when (and t3-shell-details--session
                 (or (null event) (eq t3-shell-details--session (plist-get event :session))))
        (if (equal (plist-get event :event) "clean-up") (kill-buffer buffer)
          (when (or (null event) (member (plist-get event :event) '("projection" "connection" "state-changed" "branch-changed")))
            (t3-shell-details--render)))))))

(defun t3-shell-details--follow (frame)
  (when-let* ((panel (get-buffer t3-shell-details--name))
              ((get-buffer-window panel frame))
              (session (with-current-buffer (window-buffer (frame-selected-window frame))
                         (when (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
                           (t3-shell-current-session)))))
    (with-current-buffer panel
      (unless (eq session t3-shell-details--session)
        (setq t3-shell-details--session session t3-shell-details--content nil)
        (t3-shell-details--render)))))

(defun t3-shell-details--cleanup ()
  (t3-shell-unsubscribe t3-shell-details--subscription)
  (remove-hook 't3-shell-rows-changed-hook #'t3-shell-details--update)
  (remove-hook 'window-selection-change-functions #'t3-shell-details--follow)
  (remove-hook 'window-buffer-change-functions #'t3-shell-details--follow))

(defun t3-shell-details--revert (&rest _)
  "Redraw this panel from scratch, for `revert-buffer'."
  (setq t3-shell-details--content nil)
  (t3-shell-details--render))

(defvar-keymap t3-shell-details-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "q" #'kill-current-buffer
  "RET" #'t3-shell-details-open-child
  "s" #'t3-shell-details-stop-agent
  "w" #'t3-shell-details-agent-steps
  "TAB" #'forward-button
  "<tab>" #'forward-button
  "<backtab>" #'backward-button)

(define-derived-mode t3-shell-details-mode special-mode "T3 Details"
  "Live status, checkout, tasks and context for the current thread.

\\{t3-shell-details-mode-map}"
  (setq-local revert-buffer-function #'t3-shell-details--revert)
  (t3-shell-wrap-lines)
  (setq t3-shell-details--subscription (t3-shell-subscribe-to :on-event #'t3-shell-details--update))
  (add-hook 'kill-buffer-hook #'t3-shell-details--cleanup nil t)
  (add-hook 't3-shell-rows-changed-hook #'t3-shell-details--update)
  (add-hook 'window-selection-change-functions #'t3-shell-details--follow)
  (add-hook 'window-buffer-change-functions #'t3-shell-details--follow))
;; After the mode: `g' comes from `special-mode-map', the parent keymap.
(t3-shell--evil-panel-keys t3-shell-details-mode-map "RET" "s" "w" "q" "TAB" "<tab>" "<backtab>")

(defun t3-shell-details ()
  "Toggle the live thread details panel beside a shell or viewport."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session))
         (panel (get-buffer-create t3-shell-details--name)))
    (if (and (get-buffer-window panel) (eq session (buffer-local-value 't3-shell-details--session panel)))
        (kill-buffer panel)
      (with-current-buffer panel
        (unless (derived-mode-p 't3-shell-details-mode) (t3-shell-details-mode))
        (setq t3-shell-details--session session t3-shell-details--content nil)
        (t3-shell-details--render))
      (display-buffer-in-side-window panel '((side . right) (slot . 0) (window-width . 38))))))

(defun t3-shell-subagents ()
  "Focus the first subagent in the live thread panel."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((panel (get-buffer t3-shell-details--name)))
    (unless (and panel (get-buffer-window panel)
                 (eq (buffer-local-value 't3-shell-details--session panel) (t3-shell-current-session)))
      (t3-shell-details))
    (select-window (get-buffer-window t3-shell-details--name))
    (goto-char (or (text-property-not-all (point-min) (point-max) 't3-shell-agent nil)
                   ;; The heading follows a blank line of its own.
                   (when-let* ((heading (text-property-any (point-min) (point-max) 't3-shell-agents-heading t)))
                     (1+ heading))
                   (point-min)))))

(provide 't3-shell-details)
;;; t3-shell-details.el ends here
