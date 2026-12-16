;;; t3-shell-details.el --- Live thread details and progress -*- lexical-binding: t; -*-

;;; Commentary:
;; The side window follows the selected T3 shell or viewport. It never opens
;; a second subscription to the server or changes the user's draft.

;;; Code:

(require 't3-shell)
(require 'button)
(autoload 't3-shell-review-work "t3-shell-review" nil t)

(defconst t3-shell-details--name "*T3 Details*")
(defvar-local t3-shell-details--session nil)
(defvar-local t3-shell-details--subscription nil)
(defvar-local t3-shell-details--content nil)

(defun t3-shell-details--field (name value)
  (when value
    (insert (propertize (concat name "  ") 'face 'shadow) (t3-shell--one-line (format "%s" value)) "\n")))

(defun t3-shell-details--heading (label)
  (insert "\n" (propertize label 'face '(bold font-lock-function-name-face)) "\n"))

(defun t3-shell-details--button (label command)
  "Insert LABEL invoking COMMAND in the shell this panel represents."
  (let ((session t3-shell-details--session))
    (insert-text-button
     label 'follow-link t
     'action (lambda (_button)
               (unless (and (eq session t3-shell-details--session) (t3-shell-session-live-p session))
                 (user-error "The thread changed. Reopen details"))
               (with-current-buffer (t3-shell-session-buffer session) (call-interactively command))))
    (insert "\n")))

(defun t3-shell-details--render ()
  "Update this panel, keeping point stable across streaming updates."
  (interactive)
  (let* ((session t3-shell-details--session)
         (env (t3-shell-session-env session))
         (thread (t3-shell-session-thread session))
         (projection (t3-shell-session-projection session))
         (model (car (t3-shell--settings session)))
         (steps (alist-get 'tasks projection))
         (usage (alist-get 'contextWindow projection))
         (pr (t3-shell--pull-request session))
         (title (t3-shell-session-title session))
         (workspace (t3-shell--context-workspace session))
         (project (t3-shell-project-name env (t3-shell-session-project-id session)))
         (group (or (t3-shell-get thread 'group 'name) (t3-shell-get (plist-get (t3-shell-session-draft session) :group) 'name)))
         (state (list title project workspace (t3-shell-env-state env) (t3-shell-session-status session)
                      (alist-get 'branch thread) model group steps usage pr (t3-shell-session-thread-id session))))
    (unless (equal state t3-shell-details--content)
      (let ((inhibit-read-only t) (line (line-number-at-pos)))
        (erase-buffer)
        (insert (propertize (t3-shell--one-line title) 'face 'bold) "\n")
        (t3-shell-details--field "Host" (t3-shell-env-label env))
        (t3-shell-details--field "Project" project)
        (t3-shell-details--field "Group" group)
        (t3-shell-details--field "Checkout" workspace)
        (t3-shell-details--field "Branch" (alist-get 'branch thread))
        (t3-shell-details--field "Status" (if (eq (t3-shell-env-state env) 'connected)
                                             (t3-shell-session-status session) (t3-shell-env-state env)))
        (when model
          (t3-shell-details--field "Provider" (t3-shell--provider-label model))
          (t3-shell-details--field "Model" (t3-shell--model-label model)))
        (when pr (t3-shell-details--button (t3-shell-pull-request-label pr) #'t3-shell-open-pull-request))
        (when (t3-shell-session-thread-id session)
          (t3-shell-details--button "Review changes" #'t3-shell-review-work))
        (when usage
          (t3-shell-details--heading "Context")
          (t3-shell-details--field "Used" (alist-get 'usedTokens usage))
          (t3-shell-details--field "Capacity" (alist-get 'maxTokens usage))
          (t3-shell-details--field "Remaining" (alist-get 'remainingTokens usage))
          (t3-shell-details--field "Auto-compact at" (alist-get 'autoCompactThreshold usage)))
        (when steps
          (t3-shell-details--heading (format "Tasks · %d/%d"
                                             (seq-count (lambda (s) (equal "completed" (alist-get 'status s))) steps)
                                             (length steps)))
          (seq-doseq (step steps)
            (insert (pcase (alist-get 'status step)
                      ("completed" (propertize "[x] " 'face 'success))
                      ("running" (propertize "[>] " 'face 'warning))
                      (_ "[ ] "))
                    (t3-shell--one-line (alist-get 'text step)) "\n")))
        (goto-char (point-min))
        (forward-line (1- line))
        (setq t3-shell-details--content state)))))

(defun t3-shell-details--update (&optional event)
  (when-let* ((buffer (get-buffer t3-shell-details--name)))
    (with-current-buffer buffer
      (when (and t3-shell-details--session
                 (or (null event) (eq t3-shell-details--session (plist-get event :session))))
        (if (equal (plist-get event :event) "clean-up") (kill-buffer buffer)
          (when (or (null event) (member (plist-get event :event) '("projection" "connection" "state-changed")))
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
  (remove-hook 'window-selection-change-functions #'t3-shell-details--follow))

(defvar-keymap t3-shell-details-mode-map
  "q" #'kill-current-buffer
  "C-c i" #'kill-current-buffer
  "TAB" #'forward-button
  "<backtab>" #'backward-button
  "g" #'t3-shell-details--render)

(define-derived-mode t3-shell-details-mode special-mode "T3 Details"
  "Live status, checkout, tasks and context for the current thread."
  (setq-local word-wrap t)
  (setq-local truncate-lines nil)
  (setq t3-shell-details--subscription (t3-shell-subscribe-to :on-event #'t3-shell-details--update))
  (add-hook 'kill-buffer-hook #'t3-shell-details--cleanup nil t)
  (add-hook 't3-shell-rows-changed-hook #'t3-shell-details--update)
  (add-hook 'window-selection-change-functions #'t3-shell-details--follow))

;;;###autoload
(defun t3-shell-details ()
  "Toggle the live thread details panel beside a shell or viewport."
  (interactive)
  (let* ((session (t3-shell-current-session))
         (panel (get-buffer-create t3-shell-details--name)))
    (if (and (get-buffer-window panel) (eq session (buffer-local-value 't3-shell-details--session panel)))
        (kill-buffer panel)
      (with-current-buffer panel
        (unless (derived-mode-p 't3-shell-details-mode) (t3-shell-details-mode))
        (setq t3-shell-details--session session t3-shell-details--content nil)
        (t3-shell-details--render))
      (display-buffer-in-side-window panel '((side . right) (slot . 0) (window-width . 38))))))

(provide 't3-shell-details)
;;; t3-shell-details.el ends here
