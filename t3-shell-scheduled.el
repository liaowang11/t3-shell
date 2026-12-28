;;; t3-shell-scheduled.el --- T3 scheduled tasks -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)

(defvar-local t3-shell-scheduled--busy nil)

(defun t3-shell-scheduled--time (iso zone)
  "Show the time ISO in ZONE, or as it is when the server reports no zone."
  (if-let* ((zone (t3-shell-string zone)) (time (t3-shell-time iso)))
      (format-time-string "%a %Y-%m-%d %H:%M" time zone)
    iso))

(defun t3-shell-scheduled--schedule (schedule &optional zone)
  "Describe SCHEDULE, with a one-time run's time in ZONE."
  (pcase (alist-get 'type schedule)
    ("interval" (format "Every %g minutes" (/ (alist-get 'everyMs schedule) 60000.0)))
    ("fixed_time"
     (format "%s at %s" (if-let* ((days (alist-get 'weekdays schedule)))
                             (mapconcat (lambda (day) (aref ["Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat"] day)) days ", ")
                           "Daily")
             (alist-get 'timeOfDay schedule)))
    ("once" (concat "Once at " (t3-shell-scheduled--time (alist-get 'runAt schedule) zone)))
    ("webhook" "Webhook")
    (type (format "%s" (or type "unknown schedule")))))

(defun t3-shell-scheduled--task ()
  (or (get-text-property (point) 't3-shell-task) (user-error "Select a scheduled task")))

(defun t3-shell-scheduled--render (result)
  (t3-shell-dashboard-redraw 't3-shell-task (lambda (task) (alist-get 'id task))
                             (lambda () (t3-shell-scheduled--insert result))))

(defun t3-shell-scheduled--insert (result)
  "Insert the tasks of RESULT with times in the server's zone."
  (let ((zone (t3-shell-string (alist-get 'timeZone result))))
    (insert (propertize (format "Server time zone  %s\n" (or zone "not reported")) 'face 'bold)
            (propertize (substitute-command-keys
                         (concat "\\<t3-shell-scheduled-mode-map>\\[t3-shell-scheduled-new] new   "
                                 "\\[t3-shell-scheduled-edit] edit   \\[t3-shell-scheduled-toggle] enable/disable   "
                                 "\\[t3-shell-scheduled-run] run now   \\[t3-shell-scheduled-delete] delete   "
                                 "\\[t3-shell-scheduled-open] open thread\n\n"))
                        'face 'shadow))
    (dolist (task (alist-get 'tasks result))
      (let ((start (point)) (enabled (t3-shell-truthy (alist-get 'enabled task))))
        (insert (propertize (if enabled "On   " "Off  ") 'face (if enabled 'success 'shadow))
                (propertize (t3-shell--one-line (alist-get 'title task)) 'face 'bold)
                "  ·  " (t3-shell-scheduled--schedule (alist-get 'schedule task) zone) "\n     "
                (t3-shell-project-name t3-shell-dashboard--env (alist-get 'projectId task))
                "  ·  " (or (alist-get 'lastRunStatus task) "never"))
        (when-let* ((next (alist-get 'nextRunAt task)))
          (insert "  ·  Next " (t3-shell-scheduled--time next zone)))
        (insert "\n")
        (when-let* ((problem (or (alist-get 'blockedByPolicy task) (alist-get 'lastRunError task))))
          (insert "     " (propertize (t3-shell--one-line problem) 'face 'warning) "\n"))
        (put-text-property start (point) 't3-shell-task task)))
    (unless (alist-get 'tasks result)
      (insert (substitute-command-keys
               "No scheduled tasks. Press \\<t3-shell-scheduled-mode-map>\\[t3-shell-scheduled-new] to create one.\n")))))

(defun t3-shell-scheduled--refresh ()
  (t3-shell-dashboard-read "scheduled-tasks" nil #'t3-shell-scheduled--render))

(defun t3-shell-scheduled--edit (text &optional task)
  (let ((source (current-buffer)))
    (t3-shell-dashboard-edit
     (t3-shell-dashboard-host) (or (alist-get 'title task) "New scheduled task") text "scheduled-save"
     (when task `((id . ,(alist-get 'id task)) (revision . ,(alist-get 'updatedAt task))))
     (lambda (_) (when (buffer-live-p source) (with-current-buffer source (t3-shell-scheduled--refresh)))))))

(defun t3-shell-scheduled-edit ()
  "Edit the selected task. The server checks the original revision on save."
  (interactive nil t3-shell-scheduled-mode)
  (t3-shell-dashboard-ensure "a T3 scheduled tasks view" 't3-shell-scheduled-mode)
  (let ((task (t3-shell-scheduled--task)))
    (t3-shell-scheduled--edit (alist-get 'edit task) task)))

(defun t3-shell-scheduled-new ()
  "Compose a new task with the project's model and a disabled schedule.
The project of the task at point is the default."
  (interactive nil t3-shell-scheduled-mode)
  (t3-shell-dashboard-ensure "a T3 scheduled tasks view" 't3-shell-scheduled-mode)
  (let* ((env (t3-shell-dashboard-host))
         (project (or (alist-get 'id (t3-shell-read-project
                                      env (alist-get 'projectId (get-text-property (point) 't3-shell-task))))
                      (user-error "Choose a project")))
         ;; Before any typing: a server that cannot start a task must not cost the text.
         (defaults (alist-get 'defaults (t3-shell-request-sync env "launch-options" `((projectId . ,project)) 30)))
         (model (or (alist-get 'modelSelection defaults) (user-error "Configure a provider first")))
         (title (read-string "Task title: ")) (prompt (read-string "Prompt: "))
         (kind (t3-shell-read-choice "Schedule: " '("fixed_time" "interval" "once" "webhook")))
         (schedule (pcase kind
                     ("fixed_time" `((timeOfDay . ,(read-string "Server time (HH:MM): " "09:00"))))
                     ("interval" `((everyMs . ,(* 60000 (read-number "Minutes: " 60)))))
                     ("once" `((runAt . ,(read-string "ISO date/time with offset: ")))))))
    (t3-shell-scheduled--edit
     (t3-shell-json-text `((title . ,title) (prompt . ,prompt) (enabled . :false) (projectId . ,project)
                       (schedule . ((type . ,kind) ,@schedule)) (workspaceStrategy . ((type . "root")))
                       (modelSelection . ,(t3-shell--json-selection model))
                       (runtimeMode . ,(alist-get 'runtimeMode defaults)) (interactionMode . "default"))))))

(defun t3-shell-scheduled--change (verb method &optional params reversible)
  "Confirm VERB on the task at point, then send METHOD with PARAMS.
A REVERSIBLE change asks with `y-or-n-p', any other with `yes-or-no-p'."
  (t3-shell-dashboard-ensure "a T3 scheduled tasks view" 't3-shell-scheduled-mode)
  (let* ((env (t3-shell-dashboard-host)) (task (t3-shell-scheduled--task)) (source (current-buffer)))
    (when t3-shell-scheduled--busy (user-error "Wait for the previous operation"))
    (unless (funcall (if reversible #'y-or-n-p #'yes-or-no-p)
                     (format "%s “%s” on %s? " verb (alist-get 'title task) (t3-shell-env-display-label env t)))
      (user-error "Cancelled"))
    (unless (and (eq env (t3-shell-dashboard-host)) (eq task (t3-shell-scheduled--task)))
      (user-error "The task changed. Select it again"))
    (setq t3-shell-scheduled--busy t)
    (t3-shell-request env method `((id . ,(alist-get 'id task)) (revision . ,(alist-get 'updatedAt task)) ,@params)
                      (lambda (_ failure)
                        (when (buffer-live-p source)
                          (with-current-buffer source
                            (setq t3-shell-scheduled--busy nil)
                            (if failure (message "T3: %s" failure) (t3-shell-scheduled--refresh))))))))

(defun t3-shell-scheduled-toggle ()
  "Enable or disable the task at point."
  (interactive nil t3-shell-scheduled-mode)
  (t3-shell-dashboard-ensure "a T3 scheduled tasks view" 't3-shell-scheduled-mode)
  (let ((enabled (t3-shell-truthy (alist-get 'enabled (t3-shell-scheduled--task)))))
    (t3-shell-scheduled--change (if enabled "Disable" "Enable") "scheduled-enable"
                                `((enabled . ,(if enabled :false t))) t)))

(defun t3-shell-scheduled-run ()
  "Run the task now after confirmation."
  (interactive nil t3-shell-scheduled-mode)
  (t3-shell-scheduled--change "Run now" "scheduled-run"))

(defun t3-shell-scheduled-delete ()
  "Delete the selected task after confirmation."
  (interactive nil t3-shell-scheduled-mode)
  (t3-shell-scheduled--change "Delete" "scheduled-delete"))

(defun t3-shell-scheduled-open ()
  "Open this task's bound thread."
  (interactive nil t3-shell-scheduled-mode)
  (t3-shell-dashboard-ensure "a T3 scheduled tasks view" 't3-shell-scheduled-mode)
  (t3-shell-open-thread (t3-shell-dashboard-host)
                        (or (alist-get 'threadId (t3-shell-scheduled--task)) (user-error "No bound thread")) t))

(defvar-keymap t3-shell-scheduled-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "c" #'t3-shell-scheduled-new "RET" #'t3-shell-scheduled-edit
  "o" #'t3-shell-scheduled-open "r" #'t3-shell-scheduled-run "e" #'t3-shell-scheduled-toggle
  "D" #'t3-shell-scheduled-delete
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)
(define-derived-mode t3-shell-scheduled-mode special-mode "T3 Tasks"
  "Manage scheduled tasks for one T3 server.

\\{t3-shell-scheduled-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-task))
(t3-shell--evil-panel-keys t3-shell-scheduled-mode-map "RET" "c" "e" "r" "D" "o")

;;;###autoload
(defun t3-shell-scheduled-tasks (env)
  "Show scheduled tasks on ENV, the current buffer's server.
With a prefix argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "Scheduled tasks on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Scheduled tasks" #'t3-shell-scheduled-mode #'t3-shell-scheduled--refresh)
  (t3-shell-scheduled--refresh))

(provide 't3-shell-scheduled)
;;; t3-shell-scheduled.el ends here
