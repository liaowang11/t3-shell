;;; t3-shell-dashboard.el --- Host-bound T3 views -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell)

(defvar-local t3-shell-dashboard--env nil)
(defvar-local t3-shell-dashboard--id nil)
(defvar-local t3-shell-dashboard--generation 0)
(defvar-local t3-shell-dashboard--refresh nil)
(defvar-local t3-shell-dashboard--failed nil
  "The error text this view shows in place of rows, if any.")

(defun t3-shell-dashboard-host ()
  "Return the original connected host, rejecting an environment replacement."
  (unless t3-shell-dashboard--env (user-error "Not in a T3 dashboard"))
  (unless (t3-shell-env-ready-p t3-shell-dashboard--env) (t3-shell-not-connected t3-shell-dashboard--env))
  (unless (equal t3-shell-dashboard--id (t3-shell-env-id t3-shell-dashboard--env))
    (user-error "A different T3 server now answers at %s.  Open this view again" (t3-shell-env-url t3-shell-dashboard--env)))
  t3-shell-dashboard--env)

(defun t3-shell-dashboard--context-env ()
  "The server this view belongs to, for `t3-shell-context-environment-function'."
  t3-shell-dashboard--env)

(defun t3-shell-dashboard-ensure (what &rest modes)
  "Signal a user error naming WHAT unless the current buffer is in one of MODES."
  (unless (apply #'derived-mode-p modes) (user-error "Not in %s" what)))

(defun t3-shell-dashboard-refresh ()
  "Reload this view from its original server."
  (declare (modes t3-shell-usage-mode t3-shell-settings-mode t3-shell-scheduled-mode t3-shell-deliveries-mode t3-shell-delivery-mode t3-shell-mcp-mode t3-shell-access-mode
                  t3-shell-forge-mode t3-shell-forge-detail-mode t3-shell-git-mode
                  t3-shell-workflows-mode t3-shell-workflow-run-mode))
  (interactive)
  (unless (functionp t3-shell-dashboard--refresh) (user-error "Not in a T3 dashboard"))
  (funcall t3-shell-dashboard--refresh))

(defun t3-shell-dashboard--buffer-name (env title)
  "The name of the buffer showing TITLE on ENV."
  (format "*T3 %s · %s*" title (t3-shell-env-display-label env t)))

(defun t3-shell-dashboard-open (env title mode refresh)
  "Open TITLE on ENV, using MODE and REFRESH."
  (let ((buffer (get-buffer-create (t3-shell-dashboard--buffer-name env title))))
    (with-current-buffer buffer
      (unless (and (derived-mode-p mode) (eq env t3-shell-dashboard--env)
                   (equal (t3-shell-env-id env) t3-shell-dashboard--id))
        ;; A new server at the same URL must never inherit the old rows, marks or actions.
        (let ((inhibit-read-only t)) (erase-buffer))
        (funcall mode))
      (setq t3-shell-dashboard--env env t3-shell-dashboard--id (t3-shell-env-id env)
            t3-shell-dashboard--refresh refresh
            header-line-format (list (propertize (concat " " (string-replace "%" "%%" title) "  ") 'face 'bold)
                                     (string-replace "%" "%%" (t3-shell-env-display-label env))
                                     (format "    %s refresh   q close" (t3-shell-refresh-key))))
      (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-dashboard-refresh)))
      (setq-local t3-shell-context-environment-function #'t3-shell-dashboard--context-env))
    (pop-to-buffer buffer)
    buffer))

;;;; Asking the server

(defun t3-shell-dashboard-connected-p ()
  "Non-nil when this view's own server is connected."
  (and t3-shell-dashboard--env (t3-shell-env-ready-p t3-shell-dashboard--env)
       (equal t3-shell-dashboard--id (t3-shell-env-id t3-shell-dashboard--env))))

(defun t3-shell-dashboard--same ()
  "Return a function that says whether this view still shows this server.
Another server at the same URL takes over the buffer when the view is
opened again.  What was asked, typed or answered for the first must not
reach the second."
  (let ((buffer (current-buffer)) (env t3-shell-dashboard--env) (host t3-shell-dashboard--id))
    (lambda ()
      (and (eq buffer (current-buffer)) (eq env t3-shell-dashboard--env) (equal host t3-shell-dashboard--id)))))

(defun t3-shell-dashboard-ask (read &rest args)
  "Call READ, which prompts, with ARGS and return its answer.
Signal a user error if this view shows another server by then."
  (let ((same (t3-shell-dashboard--same)))
    (prog1 (apply read args)
      (unless (funcall same) (user-error "This view shows another T3 server now; nothing was sent")))))

(defun t3-shell-dashboard-later (function)
  "Call FUNCTION here after the current reply, where it can prompt.
Signal a user error instead if this view's server was replaced by then."
  (let ((buffer (current-buffer)) (same (t3-shell-dashboard--same)))
    (t3-shell--continue-later
     (lambda ()
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (unless (funcall same) (user-error "This view shows another T3 server now; start again"))
           (t3-shell-dashboard-host)
           (funcall function)))))))

(defun t3-shell-dashboard-reread ()
  "Read this view again after a reply; return nil if its server is gone.
Then the reply says so already, and a refusal here would hide it."
  (when (t3-shell-dashboard-connected-p)
    (funcall t3-shell-dashboard--refresh)
    t))

(defun t3-shell-dashboard-call (method params then &optional failed timeout)
  "Send METHOD with PARAMS to this view's server; call THEN here with the result.
On an error show it and call FAILED, if given.  Neither runs once the view is
gone or shows another server.  TIMEOUT is in seconds."
  (let ((env (t3-shell-dashboard-host)) (buffer (current-buffer)) (same (t3-shell-dashboard--same)))
    (t3-shell-request
     env method params
     (lambda (result failure)
       (when failure (message "T3: %s" failure))
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (when (funcall same)
             (if failure (when failed (funcall failed)) (funcall then result))))))
     (or timeout 60))))

(defvar-local t3-shell-dashboard-choices-function nil
  "Function that returns this view's own (LABEL COMMAND) choices.
`t3-shell-actions' lists them first.")

(defun t3-shell-dashboard-show-at (property wanted)
  "Move this view and its windows to the row WANTED says yes to.
WANTED gets the value of PROPERTY of each row.  Return non-nil when found."
  (goto-char (point-min))
  (when-let* ((row (text-property-search-forward property nil (lambda (_ value) (and value (funcall wanted value))))))
    (goto-char (prop-match-beginning row))
    (dolist (window (get-buffer-window-list nil nil t)) (set-window-point window (point)))
    t))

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
  (declare (modes t3-shell-settings-mode t3-shell-scheduled-mode t3-shell-deliveries-mode t3-shell-mcp-mode t3-shell-access-mode t3-shell-forge-mode
                  t3-shell-forge-detail-mode
                  t3-shell-workflows-mode t3-shell-workflow-run-mode))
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
  (declare (modes t3-shell-settings-mode t3-shell-scheduled-mode t3-shell-deliveries-mode t3-shell-mcp-mode t3-shell-access-mode t3-shell-forge-mode
                  t3-shell-forge-detail-mode
                  t3-shell-workflows-mode t3-shell-workflow-run-mode))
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
                        ;; With no rows to keep, show the latest reason rather than the first.
                        (when (member (buffer-string) (list "" t3-shell-dashboard--failed))
                          (let ((inhibit-read-only t)) (erase-buffer) (insert error-text "\n"))
                          (setq t3-shell-dashboard--failed (buffer-string)))
                        (message "T3: %s" error-text))
               (funcall render result)))))) 60)))

;;;; Drawing

(defun t3-shell-dashboard-redraw (property identity draw)
  "Erase this view and call DRAW, leaving each window on its row.
Each row carries its data in the text property PROPERTY; IDENTITY maps
that to what names the row across refreshes.  When the view had no rows
yet, start on the first one."
  (let ((inhibit-read-only t)
        (first (not (text-property-not-all (point-min) (point-max) property nil))))
    (t3-shell-redraw (lambda ()
                       (when-let* ((data (get-text-property (point) property))) (funcall identity data)))
      (erase-buffer)
      (funcall draw))
    (when-let* ((start (and first (text-property-not-all (point-min) (point-max) property nil))))
      (goto-char start)
      (dolist (window (get-buffer-window-list nil nil t)) (set-window-point window start)))))

;;;; Editors

(defvar-local t3-shell-dashboard--save nil)
(defvar-local t3-shell-dashboard--saving nil)
(defvar-local t3-shell-dashboard--may-be-empty nil
  "Non-nil when this editor's text can be sent empty.")
(defvar-local t3-shell-dashboard--original nil
  "The text this editor's draft began with, if any.")

(defun t3-shell-dashboard--confirm-discard ()
  "Non-nil when this editor has no unsent edits or the user gives them up."
  (or (not (buffer-modified-p))
      (y-or-n-p (format "Discard your edits to %s? " (or (car t3-shell-dashboard--save) "this view")))))

(defun t3-shell-dashboard--editor (env title &rest submit)
  "Set the current buffer up to edit TITLE for ENV; SUBMIT says how to send it."
  (setq t3-shell-dashboard--env env t3-shell-dashboard--id (t3-shell-env-id env)
        t3-shell-dashboard--save (cons title submit))
  (setq-local buffer-auto-save-file-name nil)
  (setq-local t3-shell-context-environment-function #'t3-shell-dashboard--context-env)
  (add-hook 'kill-buffer-query-functions #'t3-shell-dashboard--confirm-discard nil t))

(defun t3-shell-dashboard--close ()
  "Kill this editor and give back the window it opened, keeping the user's focus."
  (set-buffer-modified-p nil)
  (let ((window (get-buffer-window nil t)))
    (cond ((null window) (kill-buffer))
          ((eq window (selected-window)) (quit-window t window))
          (t (save-selected-window (quit-window t window))))))

(defun t3-shell-dashboard-cancel ()
  "Close this editor, asking first when it has unsaved edits."
  (interactive nil t3-shell-dashboard-edit-mode t3-shell-dashboard-compose-mode)
  (t3-shell-dashboard-ensure "a T3 edit buffer" 't3-shell-dashboard-edit-mode 't3-shell-dashboard-compose-mode)
  (when (t3-shell-dashboard--confirm-discard) (t3-shell-dashboard--close)))

;;;; Writing text

(defvar-keymap t3-shell-dashboard-compose-mode-map
  "C-c C-c" #'t3-shell-dashboard-send
  "C-c C-k" #'t3-shell-dashboard-cancel)

(define-derived-mode t3-shell-dashboard-compose-mode text-mode "T3 Compose"
  "Write text to send to a server.
\\<t3-shell-dashboard-compose-mode-map>\\[t3-shell-dashboard-send] sends it and \
\\[t3-shell-dashboard-cancel] discards it.  The text stays until the server accepts it.")

(defun t3-shell-dashboard-compose (env title verb submit &optional text may-be-empty)
  "Write TITLE for ENV in a buffer; a draft already started for it is kept.
VERB names what sending does.  Sending calls SUBMIT there with the text
and a function to call with nil once accepted, or with an error message.
A signal from SUBMIT leaves the text as it was.  Start from TEXT, if given.
With MAY-BE-EMPTY, there need not be any text.  Return the buffer."
  (let ((buffer (get-buffer-create (t3-shell-dashboard--buffer-name env title))))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-dashboard-compose-mode) (t3-shell-dashboard-compose-mode))
      ;; A draft for the server that answered at this address before is not one for this.
      (unless (or (null t3-shell-dashboard--id) (equal t3-shell-dashboard--id (t3-shell-env-id env)))
        (unless (t3-shell-dashboard--confirm-discard) (user-error "Kept the draft for the server before"))
        (let ((inhibit-read-only t)) (erase-buffer))
        (set-buffer-modified-p nil))
      (t3-shell-dashboard--editor env title submit)
      ;; Text that was edited stays, also when nothing is left of it.
      (when (and text (not t3-shell-dashboard--saving) (not (buffer-modified-p)))
        (erase-buffer)
        (insert text)
        (setq t3-shell-dashboard--original text)
        (set-buffer-modified-p nil))
      (setq t3-shell-dashboard--may-be-empty may-be-empty
            header-line-format
            ;; The title may name a long path.
            (list (concat (substitute-command-keys
                           (format " \\<t3-shell-dashboard-compose-mode-map>\\[t3-shell-dashboard-send] %s   \
\\[t3-shell-dashboard-cancel] cancel   " verb))
                          (string-replace "%" "%%" title)))))
    (pop-to-buffer buffer)
    buffer))

(defun t3-shell-dashboard-send ()
  "Send the text written in this buffer, keeping it until it is accepted."
  (interactive nil t3-shell-dashboard-compose-mode)
  (t3-shell-dashboard-ensure "a T3 compose buffer" 't3-shell-dashboard-compose-mode)
  (when t3-shell-dashboard--saving (user-error "Already sending"))
  (let ((text (string-trim (buffer-substring-no-properties (point-min) (point-max)) "\\(?:[ \t]*\n\\)+"))
        (buffer (current-buffer)) sent)
    (when (and (string-blank-p text) (not t3-shell-dashboard--may-be-empty)) (user-error "Write something first"))
    (t3-shell-dashboard-host)
    (setq t3-shell-dashboard--saving t buffer-read-only t)
    (unwind-protect
        (progn
          (funcall (nth 1 t3-shell-dashboard--save) text
                   (lambda (failure)
                     (when failure (message "T3: %s" failure))
                     (when (buffer-live-p buffer)
                       (with-current-buffer buffer
                         (if failure (t3-shell-dashboard--unlock) (t3-shell-dashboard--close))))))
          (setq sent t)
          ;; SUBMIT may have asked something first.
          (when (and (buffer-live-p buffer) (buffer-local-value 't3-shell-dashboard--saving buffer))
            (with-current-buffer buffer (setq mode-line-process " Sending…") (force-mode-line-update))))
      (unless sent (t3-shell-dashboard--unlock)))))

(defun t3-shell-dashboard--unlock ()
  "Let the user edit again after a save that was refused or not started."
  (setq t3-shell-dashboard--saving nil buffer-read-only nil mode-line-process nil)
  (force-mode-line-update))

;;;; Editing JSON

(defvar-keymap t3-shell-dashboard-edit-mode-map
  "C-c C-c" #'t3-shell-dashboard-save
  "C-x C-s" #'t3-shell-dashboard-save
  "C-c C-k" #'t3-shell-dashboard-cancel)

(define-derived-mode t3-shell-dashboard-edit-mode text-mode "T3 Edit"
  "Review JSON and save it on the named host.
\\<t3-shell-dashboard-edit-mode-map>\\[t3-shell-dashboard-save] validates and saves it; \
\\[t3-shell-dashboard-cancel] discards the edits.")

(defun t3-shell-dashboard-edit (env title text method params &optional success)
  "Edit TEXT for TITLE. Save with METHOD and PARAMS on ENV, then call SUCCESS."
  (require 'json)
  (let ((buffer (generate-new-buffer (format "*T3 Edit · %s*" title))))
    (with-current-buffer buffer
      (t3-shell-dashboard-edit-mode)
      (t3-shell-dashboard--editor env title method params success)
      (setq header-line-format
            (concat (t3-shell-mode-line-escape (format " %s · %s   " title (t3-shell-env-display-label env)))
                    (substitute-command-keys
                     "\\<t3-shell-dashboard-edit-mode-map>\\[t3-shell-dashboard-save] save   \
\\[t3-shell-dashboard-cancel] cancel")))
      (insert text "\n")
      (json-pretty-print-buffer)
      (set-buffer-modified-p nil)
      (goto-char (point-min)))
    (pop-to-buffer buffer)))

(defun t3-shell-dashboard--json ()
  "The JSON value this buffer shows; on an error, go to it and name its line."
  (condition-case failure (json-parse-string (buffer-string))
    (json-error
     ;; (json-parse-error LINE nil POSITION); the position is past the last character read.
     (let ((at (car (last failure))))
       (when (natnump at) (goto-char (min (point-max) (+ (point-min) (max 0 (1- at)))))))
     (user-error "Invalid JSON at line %d, column %d. Correct it before saving"
                 (line-number-at-pos) (current-column)))))

(defun t3-shell-dashboard-save ()
  "Confirm and submit the displayed JSON, preserving edits on failure."
  (interactive nil t3-shell-dashboard-edit-mode)
  (t3-shell-dashboard-ensure "a T3 edit buffer" 't3-shell-dashboard-edit-mode)
  (when t3-shell-dashboard--saving (user-error "Save in progress"))
  (pcase-let* ((`(,title ,method ,params ,success) t3-shell-dashboard--save)
               (buffer (current-buffer)) (tick (buffer-chars-modified-tick))
               (env (t3-shell-dashboard-host))
               (value (t3-shell-dashboard--json)))
    (unless (yes-or-no-p (format "Save %s? " title))
      (user-error "Not saved"))
    (unless (and (= tick (buffer-chars-modified-tick)) (eq env (t3-shell-dashboard-host)))
      (user-error "The editor changed. Review it again"))
    (setq t3-shell-dashboard--saving t buffer-read-only t)
    (t3-shell-request
     env method (cons (cons 'value value) params)
     (lambda (result failure)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (t3-shell-dashboard--unlock)
           (when (and (not failure) (= tick (buffer-chars-modified-tick)))
             (t3-shell-dashboard--close))))
       (if failure (message "T3: %s" failure)
         (message "T3: Saved %s" title)
         (when success (funcall success result)))) 60)))

(provide 't3-shell-dashboard)
;;; t3-shell-dashboard.el ends here
