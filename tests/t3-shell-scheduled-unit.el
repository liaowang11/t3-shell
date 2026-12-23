;;; t3-shell-scheduled-unit.el --- Scheduled task controls -*- lexical-binding: t; -*-
(require 'ert)
(require 't3-shell-scheduled)

(ert-deftest t3-shell-dashboard-reopening-a-replaced-server-drops-stale-actions ()
  (let* ((env (t3-shell-env--make :url "https://old.invalid" :name "Host" :id "first" :state 'connected))
         (title "Isolated task test") buffer)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (t3-shell-dashboard-open env title #'t3-shell-scheduled-mode #'t3-shell-scheduled--refresh))
            (let ((inhibit-read-only t))
              (insert (propertize "Old task" 't3-shell-task '((id . "old")))) (goto-char (point-min)))
            (setf (t3-shell-env-id env) "replacement")
            (t3-shell-dashboard-open env title #'t3-shell-scheduled-mode #'t3-shell-scheduled--refresh)
            (should-error (t3-shell-scheduled--task) :type 'user-error)
            (should-not (string-search "Old task" (buffer-string)))
            (should (equal "replacement" (t3-shell-env-id (t3-shell-dashboard-host)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest t3-shell-scheduled-confirms-specific-host-and-task ()
  (with-temp-buffer
    (t3-shell-scheduled-mode)
    (setq t3-shell-dashboard--env (t3-shell-env--make :url "unit" :name "Builder" :id "host" :state 'connected)
          t3-shell-dashboard--id "host")
    (t3-shell-scheduled--render '((timeZone . "UTC") (tasks . (((id . "id1") (title . "Review") (enabled . :false)
                                (updatedAt . "v1") (lastRunStatus . "never")
                                (schedule (type . "fixed_time") (timeOfDay . "11:00") (weekdays . (1 3))))))))
    (should (string-search "11:00" (buffer-string)))
    (should (string-search "UTC" (buffer-string)))
    (let (requests)
      ;; Enabling is reversible, so it asks with y-or-n-p.
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (ert-fail "Asked yes-or-no for a reversible toggle")))
                ((symbol-function 'y-or-n-p) (lambda (prompt) (should (string-search "Review" prompt))
                                               (should (string-search "Builder" prompt)) t))
                ((symbol-function 't3-shell-request) (lambda (_ method params &rest _) (push (cons method params) requests))))
        (t3-shell-scheduled-toggle)
        (should (equal "scheduled-enable" (caar requests)))
        (should (equal "id1" (alist-get 'id (cdar requests))))
        (should (eq t (alist-get 'enabled (cdar requests))))
        (setf (t3-shell-env-id t3-shell-dashboard--env) "new")
        (should-error (t3-shell-scheduled-delete) :type 'user-error)
        (should (= 1 (length requests)))))))

(ert-deftest t3-shell-scheduled-describes-each-schedule-kind ()
  (should (equal "Every 90 minutes" (t3-shell-scheduled--schedule '((type . "interval") (everyMs . 5400000)))))
  (should (equal "Every 0.5 minutes" (t3-shell-scheduled--schedule '((type . "interval") (everyMs . 30000)))))
  ;; Weekdays count from Sunday as 0, as JavaScript's getDay.
  (should (equal "Sun, Mon, Sat at 07:30"
                 (t3-shell-scheduled--schedule '((type . "fixed_time") (timeOfDay . "07:30") (weekdays . (0 1 6))))))
  (should (equal "Daily at 09:00" (t3-shell-scheduled--schedule '((type . "fixed_time") (timeOfDay . "09:00") (weekdays)))))
  (should (equal "Once at 2026-12-24T09:00:00+08:00"
                 (t3-shell-scheduled--schedule '((type . "once") (runAt . "2026-12-24T09:00:00+08:00")))))
  (should (equal "Webhook" (t3-shell-scheduled--schedule '((type . "webhook"))))))

(ert-deftest t3-shell-scheduled-one-change-at-a-time-and-reselects-after-refresh ()
  (with-temp-buffer
    (t3-shell-scheduled-mode)
    (setq t3-shell-dashboard--env (t3-shell-env--make :url "unit" :name "Builder" :id "host" :state 'connected)
          t3-shell-dashboard--id "host")
    (let ((tasks '((tasks . (((id . "a") (title . "First") (enabled . t) (updatedAt . "v1") (lastRunStatus . "ok")
                              (schedule (type . "webhook")))
                             ((id . "b") (title . "Second") (enabled . t) (updatedAt . "v7") (lastRunStatus . "failed")
                              (lastRunError . "Provider offline") (schedule (type . "webhook")))))))
          (confirm nil) requests)
      (t3-shell-scheduled--render tasks)
      (should (string-search "Provider offline" (buffer-string)))
      (goto-char (point-min)) (search-forward "Second")
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) confirm))
                ((symbol-function 'message) #'ignore)
                ((symbol-function 't3-shell-request)
                 (lambda (_ method params callback &rest _) (push (list method params callback) requests))))
        ;; No confirmation, no request.
        (should-error (t3-shell-scheduled-run) :type 'user-error)
        (should-not requests)
        (setq confirm t)
        (t3-shell-scheduled-run)
        (should (equal "scheduled-run" (car (car requests))))
        (should (equal '((id . "b") (revision . "v7")) (nth 1 (car requests))))
        ;; A second change waits for the first.
        (should-error (t3-shell-scheduled-delete) :type 'user-error)
        (should (= 1 (length requests)))
        ;; A failed change frees the view; a refresh keeps the selected task.
        (funcall (nth 2 (car requests)) nil "Busy")
        (t3-shell-scheduled-delete)
        (should (= 2 (length requests)))
        (goto-char (point-min))
        (search-forward "Second")
        (t3-shell-scheduled--render tasks)
        (should (equal "b" (alist-get 'id (t3-shell-scheduled--task))))
        ;; A task with no bound thread has nothing to open.
        (should-error (t3-shell-scheduled-open) :type 'user-error)))))

;; A schedule type this client does not know, or a task that has not run, still lists every task.
(ert-deftest t3-shell-scheduled-lists-unknown-schedules-and-unrun-tasks ()
  (with-temp-buffer
    (t3-shell-scheduled-mode)
    (setq t3-shell-dashboard--env (t3-shell-env--make :url "unit" :name "Builder" :id "host" :state 'connected))
    (t3-shell-scheduled--render '((tasks . (((id . "a") (title . "Cron task") (enabled . t) (schedule (type . "cron")) (lastRunStatus . "ok"))
                                            ((id . "b") (title . "Fresh task") (enabled . t) (schedule (type . "webhook")))))))
    (should (string-search "Cron task  ·  cron" (buffer-string)))
    (should (string-search "Fresh task  ·  Webhook" (buffer-string)))
    (should (string-search "·  never" (buffer-string)))))

(ert-deftest t3-shell-scheduled-keys-and-new-task-project-default ()
  "c creates a task (n and p move between tasks); the new task's project defaults to the task at point."
  (with-temp-buffer
    (t3-shell-scheduled-mode)
    (should (eq 't3-shell-scheduled-new (key-binding "c")))
    (should (eq 't3-shell-dashboard-next-row (key-binding "n")))
    (should (eq 't3-shell-dashboard-previous-row (key-binding "p")))
    (setq t3-shell-dashboard--env (t3-shell-env--make :url "unit" :name "Builder" :id "host" :state 'connected)
          t3-shell-dashboard--id "host")
    (cl-letf (((symbol-function 't3-shell-project-name) (lambda (_env id) id)))
      (t3-shell-scheduled--render '((tasks . (((id . "a") (title . "First") (projectId . "p-a") (schedule (type . "webhook")))
                                              ((id . "b") (title . "Second") (projectId . "p-b") (schedule (type . "webhook"))))))))
    (should (string-search "c new" (buffer-string)))
    (goto-char (point-min))
    (t3-shell-dashboard-next-row)
    (should (looking-at "On   First\\|Off  First"))
    (t3-shell-dashboard-next-row)
    (should (equal "b" (alist-get 'id (t3-shell-scheduled--task))))
    (let (default)
      (cl-letf (((symbol-function 't3-shell-read-project)
                 (lambda (_env &optional preset) (setq default preset) (throw 'read nil))))
        (catch 'read (call-interactively #'t3-shell-scheduled-new)))
      (should (equal "p-b" default)))))

(ert-deftest t3-shell-scheduled-shows-times-in-the-servers-zone ()
  (with-temp-buffer
    (t3-shell-scheduled-mode)
    (setq t3-shell-dashboard--env (t3-shell-env--make :url "unit" :name "Builder" :id "host" :state 'connected))
    (let ((tasks '(((id . "a") (title . "Nightly") (enabled . t) (nextRunAt . "2026-12-24T01:00:00.000Z")
                    (schedule (type . "fixed_time") (timeOfDay . "09:00")))
                   ((id . "b") (title . "Later") (enabled . t)
                    (schedule (type . "once") (runAt . "2026-12-31T23:30:00-08:00"))))))
      (t3-shell-scheduled--render `((timeZone . "Asia/Shanghai") (tasks . ,tasks)))
      (should (string-search "Next Thu 2026-12-24 09:00\n" (buffer-string)))
      (should (string-search "Once at Fri 2027-01-01 15:30\n" (buffer-string)))
      ;; Without the server's zone the raw time, which names its own offset, is the honest one.
      (t3-shell-scheduled--render `((tasks . ,tasks)))
      (should (string-search "Next 2026-12-24T01:00:00.000Z" (buffer-string))))))

(ert-deftest t3-shell-scheduled-new-checks-the-server-before-asking-for-text ()
  "A server that cannot supply defaults says so before a title and prompt are typed."
  (with-temp-buffer
    (t3-shell-scheduled-mode)
    (setq t3-shell-dashboard--env (t3-shell-env--make :url "unit" :name "Builder" :id "host" :state 'connected)
          t3-shell-dashboard--id "host")
    (let ((answer (lambda () (user-error "Timed out"))))
      (cl-letf (((symbol-function 't3-shell-read-project) (lambda (&rest _) '((id . "p"))))
                ((symbol-function 't3-shell-request-sync) (lambda (&rest _) (funcall answer)))
                ((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Asked for text"))))
        (should-error (t3-shell-scheduled-new) :type 'user-error)
        (setq answer (lambda () '((defaults (modelSelection (instanceId . "i") (model . "m"))))))
        ;; An empty schedule choice opens no editor.
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "text"))
                  ((symbol-function 'completing-read) (lambda (&rest _) ""))
                  ((symbol-function 't3-shell-dashboard-edit) (lambda (&rest _) (ert-fail "Opened an editor"))))
          (should-error (t3-shell-scheduled-new) :type 'user-error))))
    (should (eq 't3-shell-scheduled-delete (key-binding "D")))
    (should-not (commandp (lookup-key t3-shell-scheduled-mode-map "d")))))

(ert-deftest t3-shell-scheduled-new-task-shows-what-was-typed ()
  (let ((env (t3-shell-env--make :url "https://unit" :name "Builder" :id "host" :state 'connected)) edit)
    (save-window-excursion
      (with-temp-buffer
        (t3-shell-scheduled-mode)
        (setq t3-shell-dashboard--env env t3-shell-dashboard--id "host")
        (cl-letf (((symbol-function 't3-shell-read-project) (lambda (&rest _) '((id . "p"))))
                  ((symbol-function 't3-shell-request-sync)
                   (lambda (&rest _) '((defaults . ((modelSelection . ((instanceId . "codex") (model . "gpt-5"))))))))
                  ((symbol-function 'read-string) (lambda (prompt &rest _) (if (string-prefix-p "Task" prompt) "每日回顾" "列出 “改动” 🌿")))
                  ((symbol-function 't3-shell-read-choice) (lambda (&rest _) "webhook")))
          (t3-shell-scheduled-new)
          (setq edit (current-buffer)))
        (unwind-protect
            (let ((value (t3-shell-dashboard--json)))
              (should (string-search "每日回顾" (buffer-string)))
              (should (equal "每日回顾" (gethash "title" value)))
              (should (equal "列出 “改动” 🌿" (gethash "prompt" value))))
          (with-current-buffer edit (set-buffer-modified-p nil))
          (kill-buffer edit))))))

