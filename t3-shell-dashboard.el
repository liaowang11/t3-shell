;;; t3-shell-dashboard.el --- Host-bound T3 views -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell)

(defvar-local t3-shell-dashboard--env nil)
(defvar-local t3-shell-dashboard--id nil)
(defvar-local t3-shell-dashboard--generation 0)
(defvar-local t3-shell-dashboard--refresh nil)

(defun t3-shell-dashboard-host ()
  "Return the original connected host, rejecting an environment replacement."
  (unless t3-shell-dashboard--env (user-error "Not in a T3 dashboard"))
  (unless (and (t3-shell-env-ready-p t3-shell-dashboard--env)
               (equal t3-shell-dashboard--id (t3-shell-env-id t3-shell-dashboard--env)))
    (user-error "Reconnect %s or reopen this view" (t3-shell-env-display-label t3-shell-dashboard--env t)))
  t3-shell-dashboard--env)

(defun t3-shell-dashboard--context-env ()
  "The server this view belongs to, for `t3-shell-context-environment-function'."
  t3-shell-dashboard--env)

(defun t3-shell-dashboard-ensure (what &rest modes)
  "Signal a user error naming WHAT unless the current buffer is in one of MODES."
  (unless (apply #'derived-mode-p modes) (user-error "Not in %s" what)))

(defun t3-shell-dashboard-refresh ()
  "Reload this view from its original server."
  (declare (modes t3-shell-usage-mode t3-shell-settings-mode t3-shell-scheduled-mode
                  t3-shell-forge-mode t3-shell-forge-detail-mode t3-shell-git-mode))
  (interactive)
  (unless (functionp t3-shell-dashboard--refresh) (user-error "Not in a T3 dashboard"))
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
      (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-dashboard-refresh)))
      (setq-local t3-shell-context-environment-function #'t3-shell-dashboard--context-env))
    (pop-to-buffer buffer)
    buffer))

;;;; Rows

(defvar-local t3-shell-dashboard-row-property nil
  "Text property whose runs are this view's rows, for row motion.")

(defun t3-shell-dashboard--row-starts ()
  "Start positions of this view's rows, in buffer order."
  (let ((prop t3-shell-dashboard-row-property) (pos (point-min)) starts)
    (while (< pos (point-max))
      (when-let* ((value (get-text-property pos prop)))
        (unless (and (> pos (point-min)) (eq value (get-text-property (1- pos) prop)))
          (push pos starts)))
      (setq pos (next-single-property-change pos prop nil (point-max))))
    (nreverse starts)))

(defun t3-shell-dashboard-next-row (&optional n)
  "Move to the start of the next row.
With a prefix argument N, move N rows; a negative N moves back."
  (declare (modes t3-shell-settings-mode t3-shell-scheduled-mode t3-shell-forge-mode))
  (interactive "p")
  (unless t3-shell-dashboard-row-property (user-error "This view has no rows"))
  (let ((n (or n 1)) (starts (t3-shell-dashboard--row-starts)))
    (dotimes (_ (abs n))
      (let* ((here (point))
             (target (if (> n 0)
                         (seq-find (lambda (start) (> start here)) starts)
                       (let ((current (if (get-text-property here t3-shell-dashboard-row-property)
                                          (car (last (seq-filter (lambda (start) (<= start here)) starts)))
                                        here)))
                         (car (last (seq-filter (lambda (start) (< start current)) starts)))))))
        (unless target (user-error (if (> n 0) "No next row" "No previous row")))
        (goto-char target)))))

(defun t3-shell-dashboard-previous-row (&optional n)
  "Move to the start of the previous row.
With a prefix argument N, move N rows back."
  (declare (modes t3-shell-settings-mode t3-shell-scheduled-mode t3-shell-forge-mode))
  (interactive "p")
  (t3-shell-dashboard-next-row (- (or n 1))))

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
  "C-c C-k" #'t3-shell-dashboard-cancel)

(define-derived-mode t3-shell-dashboard-edit-mode text-mode "T3 Edit"
  "Review JSON and save it on the named host.
\\<t3-shell-dashboard-edit-mode-map>\\[t3-shell-dashboard-save] validates and saves it; \
\\[t3-shell-dashboard-cancel] discards the edits."
  (setq-local buffer-auto-save-file-name nil)
  (setq-local t3-shell-context-environment-function #'t3-shell-dashboard--context-env))

(defun t3-shell-dashboard-edit (env title text method params &optional success)
  "Edit TEXT for TITLE. Save with METHOD and PARAMS on ENV, then call SUCCESS."
  (require 'json)
  (let ((buffer (generate-new-buffer (format "*T3 Edit · %s*" title))))
    (with-current-buffer buffer
      (t3-shell-dashboard-edit-mode)
      (setq t3-shell-dashboard--env env t3-shell-dashboard--id (t3-shell-env-id env)
            t3-shell-dashboard--save (list title method params success)
            header-line-format
            (concat (format " %s · %s   " title (t3-shell-env-display-label env))
                    (substitute-command-keys
                     "\\<t3-shell-dashboard-edit-mode-map>\\[t3-shell-dashboard-save] save   \
\\[t3-shell-dashboard-cancel] cancel")))
      (insert text "\n")
      (json-pretty-print-buffer)
      (set-buffer-modified-p nil)
      (goto-char (point-min)))
    (pop-to-buffer buffer)))

(defun t3-shell-dashboard-cancel ()
  "Close this editor, asking first when it has unsaved edits."
  (interactive nil t3-shell-dashboard-edit-mode)
  (t3-shell-dashboard-ensure "a T3 edit buffer" 't3-shell-dashboard-edit-mode)
  (when (or (not (buffer-modified-p))
            (y-or-n-p (format "Discard your edits to %s? " (or (car t3-shell-dashboard--save) "this view"))))
    (set-buffer-modified-p nil)
    (kill-buffer (current-buffer))))

(defun t3-shell-dashboard-save ()
  "Confirm and submit the displayed JSON, preserving edits on failure."
  (interactive nil t3-shell-dashboard-edit-mode)
  (t3-shell-dashboard-ensure "a T3 edit buffer" 't3-shell-dashboard-edit-mode)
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
