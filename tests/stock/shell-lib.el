;;; shell-lib.el --- Helpers for T3 Shell stock scenarios -*- lexical-binding: t; -*-
;; Not a scenario: run-all.sh skips files ending in -lib.el.
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'json)
(require 't3-shell)
(when (getenv "T3_TEST_BACKTRACE") (setq debug-on-error t))
;; Batch Emacs has no frame to focus, and a thread counts as read only in a focused one.
(when noninteractive (advice-add 'frame-focus-state :override (lambda (&rest _) t)))

(defun t3-shell-test-run (fn)
  "Run scenario FN in batch Emacs and exit nonzero on failure.
In a terminal Emacs, PASS/FAIL output goes to stderr instead of the echo area."
  (unless noninteractive (setq standard-output #'external-debugging-output))
  (condition-case err
      ;; T3_TEST_BACKTRACE=1 prints the failing frames before the FAIL line.
      (handler-bind ((error (lambda (_) (when (getenv "T3_TEST_BACKTRACE")
                                          (let ((standard-output #'external-debugging-output)) (backtrace))))))
        (funcall fn) (kill-emacs 0))
    (error
     ;; T3_TEST_DUMP=1 prints every T3 buffer's text before the FAIL line.
     (when (getenv "T3_TEST_DUMP")
       (dolist (buffer (buffer-list))
         (when (string-prefix-p "t3-shell" (symbol-name (buffer-local-value 'major-mode buffer)))
           (princ (format "--- %s (%s)\n%s\n" (buffer-name buffer) (buffer-local-value 'major-mode buffer)
                          (with-current-buffer buffer (buffer-substring-no-properties (point-min) (point-max))))))))
     (princ (concat "FAIL: " (error-message-string err) "\n")) (kill-emacs 1))))

(defun t3-shell-test-token ()
  (with-temp-buffer (insert-file-contents (getenv "T3_TEST_TOKEN_FILE")) (string-trim (buffer-string))))

(defun t3-stock-snap (name &rest web)
  "Save a screenshot NAME when the scenario runs under tests/stock/tty-screens.py.
A no-op in batch Emacs. WEB, when given, is a `t3-stock-web-snap' request: the stock web
client's shot of the same moment is saved as NAME.t3.png."
  (when web (apply #'t3-stock-web-snap name (if (eq web t) nil web)))
  (when-let* ((request (and (not noninteractive) (getenv "T3_SCREEN_REQUEST"))))
    (redisplay t)
    (with-temp-file request (insert name))
    (let ((deadline (+ (float-time) 30)))
      (while (and (file-exists-p request) (< (float-time) deadline))
        (sit-for 0.1)))
    (when (file-exists-p request) (error "Screenshot %s was not taken" name))))

(defun t3-stock-web-snap (name &rest request)
  "Save the stock web client's screenshot NAME.t3.png beside the Emacs snapshots.
REQUEST is a plist sent to tests/stock/web-screens.mjs: :path (a web route such as
\"/ENV/THREAD\"), :clickText (list of exact texts to click first), :waitText, :settle (ms).
A no-op unless run.sh started the web client (T3_SCREENS_DIR). Opening a thread in the web
client marks it visited, as the desktop does; take such shots after any unread assertion."""
  (when-let* ((file (getenv "T3_WEB_SCREEN_REQUEST")))
    (let ((tmp (concat file ".tmp")))
      (with-temp-file tmp
        (insert (json-encode (append (list :name name)
                                     (cl-loop for (k v) on request by #'cddr
                                              collect k collect (if (listp v) (vconcat v) v))))))
      (rename-file tmp file t))
    (let ((deadline (+ (float-time) 60)))
      (while (and (file-exists-p file) (< (float-time) deadline))
        (accept-process-output nil 0.1)))
    (when (file-exists-p file) (error "Web screenshot %s was not taken" name))
    (when (file-exists-p (concat file ".error"))
      (let ((message (with-temp-buffer (insert-file-contents (concat file ".error")) (buffer-string))))
        (delete-file (concat file ".error"))
        (error "Web screenshot %s failed: %s" name message)))))

(defun t3-shell-test-wait (what predicate &optional seconds)
  "Wait up to SECONDS (default 60) for PREDICATE; signal an error naming WHAT."
  (let ((deadline (+ (float-time) (or seconds 60))))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.1)
      (unless noninteractive (redisplay)))
    (unless (funcall predicate)
      ;; What T3 Shell told the user is often the reason.
      (error "Timed out waiting for %s; last messages: %S" what
             (with-current-buffer (messages-buffer)
               (buffer-substring-no-properties (save-excursion (goto-char (point-max)) (line-beginning-position -5)) (point-max)))))
    ;; Outside batch a redraw may lag behind the session that satisfied PREDICATE.
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer (when (derived-mode-p 't3-shell-mode) (t3-shell-flush-render))))))

(defun t3-shell-test-text (buffer text)
  "Non-nil when BUFFER shows TEXT."
  (with-current-buffer buffer
    (save-excursion (goto-char (point-min)) (search-forward text nil t))))

(defun t3-shell-test-count (buffer text)
  "How many times BUFFER shows TEXT."
  (with-current-buffer buffer
    (save-excursion (goto-char (point-min)) (let ((n 0)) (while (search-forward text nil t) (cl-incf n)) n))))

(defun t3-shell-test-shown (buffer)
  "Bring the list in BUFFER up to date and return BUFFER.
A hidden list waits for redisplay to show it, which batch Emacs never runs."
  (with-current-buffer buffer (run-hook-with-args 'window-buffer-change-functions (selected-window)))
  buffer)

(defun t3-shell-test-open-folds (buffer prefix)
  "Toggle open every closed fold of BUFFER whose key starts with PREFIX.
\"t:\" is a finished turn's \"Worked for\" row, \"g:\" a group of tool calls."
  (with-current-buffer buffer
    (let (found)
      (while (progn
               (goto-char (point-min))
               (setq found nil)
               (while (and (not found)
                           (setq found (text-property-search-forward
                                        't3-shell-fold nil
                                        (lambda (_ v) (and v (string-prefix-p prefix v))))))
                 (goto-char (prop-match-beginning found))
                 (unless (t3-shell-ui--folded-p (get-text-property (point) 't3-shell-fold)
                                                (get-text-property (point) 't3-shell-fold-default))
                   (goto-char (prop-match-end found))
                   (setq found nil)))
               found)
        ;; The viewport remaps the toggle to its own page-local one.
        (funcall (or (command-remapping 't3-shell-ui-toggle) #'t3-shell-ui-toggle))))))

(defun t3-shell-test-type (buffer text &optional command)
  "Type TEXT at BUFFER's prompt and run COMMAND (default `t3-shell-return')."
  (with-current-buffer buffer
    (goto-char (point-max))
    (insert text)
    (call-interactively (or command #'t3-shell-return))))

(defun t3-shell-test-session (buffer) (buffer-local-value 't3-shell--session buffer))

(defun t3-shell-test-status (buffer) (t3-shell-session-status (t3-shell-test-session buffer)))

(defun t3-shell-test-connect (&optional no-projects)
  "Connect to the scenario's stock server and wait for its projects; return the env.
With NO-PROJECTS, a server without projects is fine."
  (let (env failure done)
    (t3-shell-connect (getenv "T3_TEST_URL") (t3-shell-test-token) "stock"
                      (lambda (e f) (setq env e failure f done t)))
    (t3-shell-test-wait "connect" (lambda () done) 30)
    (when failure (error "connect: %s" failure))
    (unless no-projects (t3-shell-test-wait "projects" (lambda () (t3-shell-projects env)) 20))
    env))

(defun t3-shell-test-project (env root)
  "ENV's project id at ROOT."
  (alist-get 'id (or (cdr (t3-shell-project-for-directory root env)) (error "No project at %s" root))))

(defun t3-shell-test-key (buffer key)
  "Press KEY at point in BUFFER, using the keymap at point."
  (with-current-buffer buffer
    (let ((command (or (and (get-text-property (point) 'keymap)
                            (lookup-key (get-text-property (point) 'keymap) (kbd key)))
                       (key-binding (kbd key)))))
      (unless (commandp command) (error "%s is not bound at point" key))
      (let ((last-command-event (aref (kbd key) (1- (length (kbd key))))))
        (call-interactively command)))))

(defun t3-shell-test-messages (shell)
  (append (alist-get 'messages (t3-shell-session-projection (t3-shell-test-session shell))) nil))

(defun t3-shell-test-records (message)
  (append (alist-get 'records (alist-get 'context message)) nil))

(defun t3-shell-test-complete (shell text)
  "Type TEXT at SHELL's prompt and complete at point."
  (with-current-buffer shell
    (goto-char (point-max))
    (insert text)
    (completion-at-point)))

(defun t3-shell-test-fake-requests ()
  "Requests the fake Anthropic API logged."
  (with-temp-buffer
    (insert-file-contents (getenv "T3_TEST_FAKE_ANTHROPIC_LOG"))
    (mapcar (lambda (line) (json-parse-string line :object-type 'alist :null-object nil :false-object nil))
            (split-string (buffer-string) "\n" t))))

(defun t3-shell-test-web-path (buffer-or-env &optional thread-id)
  "The stock web client's route for a shell BUFFER's thread, or ENV's THREAD-ID."
  (let* ((session (and (bufferp buffer-or-env) (t3-shell-test-session buffer-or-env)))
         (env (if session (t3-shell-session-env session) buffer-or-env))
         (id (or thread-id (and session (t3-shell-session-thread-id session)))))
    (format "/%s/%s" (url-hexify-string (t3-shell-env-id env)) (url-hexify-string id))))

(provide 'shell-lib)
