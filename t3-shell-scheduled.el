;;; t3-shell-scheduled.el --- T3 scheduled tasks -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)
(require 't3-shell-ui)

(defvar-local t3-shell-scheduled--busy nil)
(defvar-local t3-shell-scheduled--wanted nil "Id of the task to go to once the view has loaded.")

(defvar-local t3-shell-scheduled--delivery-task nil "The task whose requests this view lists.")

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
                             (lambda () (t3-shell-scheduled--insert result)))
  (when-let* ((wanted t3-shell-scheduled--wanted))
    (setq t3-shell-scheduled--wanted nil)
    (t3-shell-dashboard-show-at 't3-shell-task (lambda (task) (equal wanted (alist-get 'id task))))))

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
        (when (t3-shell-truthy (alist-get 'webhook task))
          (insert "     Webhook URL  " (t3-shell-ui-button "Copy" #'t3-shell-scheduled-copy-url "Copy the URL; it is a password, so it is not shown")
                  " " (t3-shell-ui-button "Renew" #'t3-shell-scheduled-renew-url "Replace the URL; the current one stops working")
                  " " (t3-shell-ui-button "Deliveries" #'t3-shell-scheduled-deliveries "Recent requests to this URL") "\n"))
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
     (lambda (saved)
       (when (buffer-live-p source)
         (with-current-buffer source
           (setq t3-shell-scheduled--wanted (alist-get 'id saved))
           (t3-shell-scheduled--refresh)))
       (when (t3-shell-truthy (alist-get 'webhook saved))
         (message "T3: Saved %s.  %s" (alist-get 'title saved)
                  (substitute-command-keys
                   "\\<t3-shell-scheduled-mode-map>\\[t3-shell-scheduled-copy-url] on the task copies its webhook URL")))))))

(defun t3-shell-scheduled-edit ()
  "Edit the selected task. The server checks the original revision on save."
  (interactive nil t3-shell-scheduled-mode)
  (t3-shell-dashboard-ensure "a T3 scheduled tasks view" 't3-shell-scheduled-mode)
  (let ((task (t3-shell-scheduled--task)))
    (t3-shell-scheduled--edit (alist-get 'edit task) task)))

(defconst t3-shell-scheduled--kinds
  '(("At a time of day" . "fixed_time") ("Every so many minutes" . "interval") ("Once" . "once") ("When a webhook is called" . "webhook"))
  "What starts a task, by T3's name for it.")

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
         (kind (cdr (assoc (t3-shell-read-choice "Schedule: " t3-shell-scheduled--kinds) t3-shell-scheduled--kinds)))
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
  (let* ((env (t3-shell-dashboard-host)) (task (t3-shell-scheduled--task)))
    (when t3-shell-scheduled--busy (user-error "Wait for the previous operation"))
    (unless (funcall (if reversible #'y-or-n-p #'yes-or-no-p)
                     (format "%s “%s” on %s? " verb (alist-get 'title task) (t3-shell-env-display-label env t)))
      (user-error "Cancelled"))
    (unless (and (eq env (t3-shell-dashboard-host)) (eq task (t3-shell-scheduled--task)))
      (user-error "The task changed. Select it again"))
    (setq t3-shell-scheduled--busy t)
    (t3-shell-dashboard-call method `((id . ,(alist-get 'id task)) (revision . ,(alist-get 'updatedAt task)) ,@params)
                             (lambda (_)
                               (setq t3-shell-scheduled--busy nil)
                               (t3-shell-scheduled--refresh))
                             (lambda () (setq t3-shell-scheduled--busy nil)))))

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

;;;; Webhooks

(defun t3-shell-scheduled--webhook ()
  "The task at point, which must run on a webhook."
  (t3-shell-dashboard-ensure "a T3 scheduled tasks view" 't3-shell-scheduled-mode)
  (let ((task (t3-shell-scheduled--task)))
    (unless (t3-shell-truthy (alist-get 'webhook task)) (user-error "This task has no webhook URL"))
    task))

(defun t3-shell-scheduled--url-copied (result)
  "Put the webhook URL of RESULT in the kill ring and say who can call it."
  ;; Whoever has the URL can start the task: never show it.
  (kill-new (alist-get 'url result))
  (message "Copied the webhook URL.%s" (if-let* ((note (t3-shell-string (alist-get 'note result)))) (concat "  " note) "")))

(defun t3-shell-scheduled-copy-url ()
  "Copy the webhook URL of the task at point to the kill ring.
Anyone who has it can start the task, so it is not shown."
  (interactive nil t3-shell-scheduled-mode)
  (t3-shell-dashboard-call "webhook-url" `((id . ,(alist-get 'id (t3-shell-scheduled--webhook)))) #'t3-shell-scheduled--url-copied))

(defun t3-shell-scheduled-renew-url ()
  "Replace the webhook URL of the task at point and copy the new one."
  (interactive nil t3-shell-scheduled-mode)
  (let ((task (t3-shell-scheduled--webhook)))
    (unless (t3-shell-dashboard-ask #'yes-or-no-p (format "Replace the webhook URL of “%s”?  The current URL stops working. " (alist-get 'title task)))
      (user-error "Cancelled"))
    (t3-shell-dashboard-call "webhook-renew" `((id . ,(alist-get 'id task)))
                             (lambda (result)
                               (t3-shell-scheduled--url-copied result)
                               (t3-shell-scheduled--refresh)))))

(defun t3-shell-scheduled--deliveries (task)
  "Show the recent requests to the webhook of TASK in this view."
  (t3-shell-dashboard-read
   "webhook-deliveries" `((id . ,(alist-get 'id task)))
   (lambda (deliveries)
     (t3-shell-dashboard-redraw
      't3-shell-delivery (lambda (row) (alist-get 'id row))
      (lambda ()
        (seq-doseq (row deliveries)
          (let ((start (point)) (missing (length (alist-get 'missingFields row))))
            (insert (format "%-16s %-6s %4s" (alist-get 'label row) (alist-get 'method row)
                            (or (t3-shell-age (alist-get 'receivedAt row)) ""))
                    (if-let* ((problem (t3-shell-string (alist-get 'error row))))
                        (concat "  " (propertize (t3-shell--one-line problem) 'face 'warning)) "")
                    (if (> missing 0) (format "  %d empty placeholder%s" missing (if (= missing 1) "" "s")) "")
                    "\n")
            (put-text-property start (point) 't3-shell-delivery row)))
        (when (seq-empty-p deliveries) (insert "No requests yet.\n")))))))

(defun t3-shell-scheduled-deliveries ()
  "List the recent requests to the webhook of the task at point."
  (interactive nil t3-shell-scheduled-mode)
  (let* ((task (t3-shell-scheduled--webhook)) (refresh (lambda () (t3-shell-scheduled--deliveries task))))
    (t3-shell-dashboard-open (t3-shell-dashboard-host) (concat "Deliveries · " (alist-get 'title task)) #'t3-shell-deliveries-mode refresh)
    (setq t3-shell-scheduled--delivery-task task)
    (funcall refresh)))

(defun t3-shell-delivery-show ()
  "Show the request at point: what it held and the prompt it became."
  (interactive nil t3-shell-deliveries-mode)
  (t3-shell-dashboard-ensure "a list of webhook requests" 't3-shell-deliveries-mode)
  (let* ((row (or (get-text-property (point) 't3-shell-delivery) (user-error "Select a request")))
         (task t3-shell-scheduled--delivery-task)
         (params `((id . ,(alist-get 'id task)) (deliveryId . ,(alist-get 'id row))))
         (refresh (lambda () (t3-shell-dashboard-read "webhook-delivery" params #'t3-shell-scheduled--render-delivery))))
    (t3-shell-dashboard-open (t3-shell-dashboard-host) (concat "Request · " (alist-get 'title task)) #'t3-shell-delivery-mode refresh)
    (funcall refresh)))

(defun t3-shell-scheduled--render-delivery (delivery)
  "Show the webhook request DELIVERY."
  (let ((inhibit-read-only t)
        (part (lambda (title text) (insert "\n" (propertize title 'face 'bold) "\n" text "\n"))))
    (erase-buffer)
    (insert (propertize (alist-get 'label delivery) 'face 'bold)
            (format "  %s  ·  %s" (alist-get 'method delivery) (if-let* ((time (t3-shell-time (alist-get 'receivedAt delivery)))) (format-time-string "%a %Y-%m-%d %H:%M:%S" time) ""))
            (if (t3-shell-truthy (alist-get 'signatureVerified delivery)) "  ·  Signature verified" "") "\n")
    (when-let* ((problem (t3-shell-string (alist-get 'error delivery)))) (insert (propertize problem 'face 'warning) "\n"))
    (let ((pending (t3-shell-truthy (alist-get 'pendingWindow delivery))))
      (funcall part (if pending "Scheduled run" "Prompt sent to the agent")
               (or (t3-shell-string (alist-get 'renderedPrompt delivery))
                   (if pending "Run scheduled when the window closes; no run started yet." "No run was started for this request."))))
    (when-let* ((missing (append (alist-get 'missingFields delivery) nil)))
      (funcall part "Empty placeholders" (string-join missing ", ")))
    (funcall part "Headers" (mapconcat (lambda (header) (format "%s: %s" (car header) (cdr header))) (alist-get 'headers delivery) "\n"))
    (when-let* ((query (t3-shell-string (alist-get 'query delivery)))) (funcall part "Query" query))
    (funcall part (if (t3-shell-truthy (alist-get 'bodyTruncated delivery)) "Body (truncated)" "Body")
             (or (t3-shell-string (alist-get 'body delivery)) "(empty)"))
    (goto-char (point-min))))

(defvar-keymap t3-shell-deliveries-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "RET" #'t3-shell-delivery-show
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)
(define-derived-mode t3-shell-deliveries-mode special-mode "T3 Deliveries"
  "Recent requests to the webhook of one scheduled task.

\\{t3-shell-deliveries-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-delivery))
(t3-shell--evil-panel-keys t3-shell-deliveries-mode-map "RET")

(defvar-keymap t3-shell-delivery-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions)
(define-derived-mode t3-shell-delivery-mode special-mode "T3 Request"
  "One request to the webhook of a scheduled task."
  (t3-shell-wrap-lines))
(t3-shell--evil-panel-keys t3-shell-delivery-mode-map)

(defun t3-shell-scheduled--choices ()
  "What `t3-shell-actions' offers for the task at point."
  (when-let* ((task (get-text-property (point) 't3-shell-task)))
    `(("Edit this task" t3-shell-scheduled-edit)
      (,(if (t3-shell-truthy (alist-get 'enabled task)) "Disable this task" "Enable this task") t3-shell-scheduled-toggle)
      ("Run this task now" t3-shell-scheduled-run)
      ,@(when (t3-shell-truthy (alist-get 'webhook task))
          '(("Copy webhook URL" t3-shell-scheduled-copy-url)
            ("Renew webhook URL" t3-shell-scheduled-renew-url)
            ("Recent webhook deliveries" t3-shell-scheduled-deliveries)))
      ("Delete this task" t3-shell-scheduled-delete))))

(defvar-keymap t3-shell-scheduled-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "c" #'t3-shell-scheduled-new "RET" #'t3-shell-scheduled-edit
  "o" #'t3-shell-scheduled-open "r" #'t3-shell-scheduled-run "e" #'t3-shell-scheduled-toggle
  "D" #'t3-shell-scheduled-delete "w" #'t3-shell-scheduled-copy-url
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)
(define-derived-mode t3-shell-scheduled-mode special-mode "T3 Tasks"
  "Manage scheduled tasks for one T3 server.

\\{t3-shell-scheduled-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-task
              t3-shell-dashboard-choices-function #'t3-shell-scheduled--choices))
(t3-shell--evil-panel-keys t3-shell-scheduled-mode-map "RET" "c" "e" "r" "D" "o" "w")

;;;###autoload
(defun t3-shell-scheduled-tasks (env)
  "Show scheduled tasks on ENV, the current buffer's server.
With a prefix argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "Scheduled tasks on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Scheduled tasks" #'t3-shell-scheduled-mode #'t3-shell-scheduled--refresh)
  (t3-shell-scheduled--refresh))

(provide 't3-shell-scheduled)
;;; t3-shell-scheduled.el ends here
