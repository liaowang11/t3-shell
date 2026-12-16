;;; t3-shell-dashboard.el --- Host-bound T3 views -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell)

(defvar-local t3-shell-dashboard--env nil)
(defvar-local t3-shell-dashboard--id nil)
(defvar-local t3-shell-dashboard--generation 0)
(defvar-local t3-shell-dashboard--refresh nil)

(defun t3-shell-dashboard-host ()
  "Return the original connected host, rejecting an environment replacement."
  (unless (and t3-shell-dashboard--env (t3-shell-env-ready-p t3-shell-dashboard--env)
               (equal t3-shell-dashboard--id (t3-shell-env-id t3-shell-dashboard--env)))
    (user-error "Reconnect the original server or reopen this view"))
  t3-shell-dashboard--env)

(defun t3-shell-dashboard-refresh ()
  "Reload this view from its original server."
  (interactive)
  (funcall t3-shell-dashboard--refresh))

(defun t3-shell-dashboard-open (env title mode refresh)
  "Open TITLE on ENV, using MODE and REFRESH."
  (let* ((label (t3-shell-env-display-label env t))
         (buffer (get-buffer-create (format "*T3 %s · %s*" title label))))
    (with-current-buffer buffer
      (unless (derived-mode-p mode) (funcall mode))
      (setq t3-shell-dashboard--env env t3-shell-dashboard--id (t3-shell-env-id env)
            t3-shell-dashboard--refresh refresh
            header-line-format (list (propertize (concat " " title "  ") 'face 'bold) label "    g refresh   q close"))
      (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-dashboard-refresh))))
    (pop-to-buffer buffer)
    buffer))

(defun t3-shell-dashboard-read (method params render)
  "Read METHOD with PARAMS.  RENDER only the latest result for this buffer."
  (let* ((env (t3-shell-dashboard-host)) (buffer (current-buffer))
         (id (t3-shell-env-id env)) (generation (cl-incf t3-shell-dashboard--generation)))
    (setq mode-line-process " Loading…")
    (force-mode-line-update)
    (t3-shell-request
     env method params
     (lambda (result failure)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (when (and (eq env t3-shell-dashboard--env) (= generation t3-shell-dashboard--generation))
             (setq mode-line-process nil)
             (force-mode-line-update)
             (if-let* ((error-text (or failure (unless (equal id (t3-shell-env-id env)) "Server identity changed"))))
                 (progn (setq mode-line-process " Refresh failed")
                        (when (= (point-min) (point-max))
                          (let ((inhibit-read-only t)) (insert error-text "\n")))
                        (message "T3: %s" error-text))
               (funcall render result)))))) 60)))

(provide 't3-shell-dashboard)
;;; t3-shell-dashboard.el ends here
