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
      (unless (and (derived-mode-p mode) (eq env t3-shell-dashboard--env)
                   (equal (t3-shell-env-id env) t3-shell-dashboard--id))
        ;; A new server at the same URL must never inherit the old rows, marks or actions.
        (let ((inhibit-read-only t)) (erase-buffer))
        (funcall mode))
      (setq t3-shell-dashboard--env env t3-shell-dashboard--id (t3-shell-env-id env)
            t3-shell-dashboard--refresh refresh
            header-line-format (list (propertize (concat " " title "  ") 'face 'bold) label
                                     (if (bound-and-true-p evil-local-mode) "    g r refresh" "    g refresh") "   q close"))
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
           (when (and (eq env t3-shell-dashboard--env) (equal id t3-shell-dashboard--id)
                      (= generation t3-shell-dashboard--generation))
             (setq mode-line-process nil)
             (force-mode-line-update)
             (if-let* ((error-text (or failure (unless (equal id (t3-shell-env-id env)) "Server identity changed"))))
                 (progn (setq mode-line-process " Refresh failed")
                        (when (= (point-min) (point-max))
                          (let ((inhibit-read-only t)) (insert error-text "\n")))
                        (message "T3: %s" error-text))
               (funcall render result)))))) 60)))

(defvar-local t3-shell-dashboard--save nil)
(defvar-local t3-shell-dashboard--saving nil)

(defvar-keymap t3-shell-dashboard-edit-mode-map
  "C-c C-c" #'t3-shell-dashboard-save
  "C-c C-k" #'kill-current-buffer)

(define-derived-mode t3-shell-dashboard-edit-mode text-mode "T3 Edit"
  "Review JSON and press C-c C-c to validate and save it on the named host."
  (setq-local buffer-auto-save-file-name nil))

(defun t3-shell-dashboard-edit (env title text method params &optional success)
  "Edit TEXT for TITLE. Save with METHOD and PARAMS on ENV, then call SUCCESS."
  (require 'json)
  (let ((buffer (generate-new-buffer (format "*T3 Edit · %s*" title))))
    (with-current-buffer buffer
      (t3-shell-dashboard-edit-mode)
      (setq t3-shell-dashboard--env env t3-shell-dashboard--id (t3-shell-env-id env)
            t3-shell-dashboard--save (list title method params success)
            header-line-format (format " %s · %s   C-c C-c save   C-c C-k cancel" title (t3-shell-env-display-label env)))
      (insert text "\n")
      (json-pretty-print-buffer)
      (set-buffer-modified-p nil)
      (goto-char (point-min)))
    (pop-to-buffer buffer)))

(defun t3-shell-dashboard-save ()
  "Confirm and submit the displayed JSON, preserving edits on failure."
  (interactive)
  (when t3-shell-dashboard--saving (user-error "Save in progress"))
  (pcase-let* ((`(,title ,method ,params ,success) t3-shell-dashboard--save)
               (buffer (current-buffer)) (tick (buffer-chars-modified-tick))
               (env (t3-shell-dashboard-host))
               (value (condition-case nil (json-parse-string (buffer-string))
                        (json-error (user-error "Invalid JSON. Correct it before saving")))))
    (unless (yes-or-no-p (format "Save the displayed %s on %s? " title (t3-shell-env-display-label env t)))
      (user-error "Not saved"))
    (unless (and (= tick (buffer-chars-modified-tick)) (eq env (t3-shell-dashboard-host)))
      (user-error "The editor changed. Review it again"))
    (setq t3-shell-dashboard--saving t buffer-read-only t)
    (t3-shell-request
     env method (cons (cons 'value value) params)
     (lambda (result failure)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (setq t3-shell-dashboard--saving nil buffer-read-only nil)
           (when (and (not failure) (= tick (buffer-chars-modified-tick)))
             (set-buffer-modified-p nil) (kill-buffer buffer))))
       (if failure (message "T3: %s" failure)
         (message "T3: Saved %s" title)
         (when success (funcall success result)))) 60)))

(provide 't3-shell-dashboard)
;;; t3-shell-dashboard.el ends here
