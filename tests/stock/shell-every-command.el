;;; shell-every-command.el --- T3 Shell: every command in every buffer -*- lexical-binding: t; -*-
;; Calls each T3 Shell command that a buffer offers, in each kind of buffer, and fails when one
;; signals a raw Lisp error, hangs, or reports an error from a callback.  Refusing with a
;; `user-error' is fine.  Its passes: prompts are quit, first with only the
;; libraries a user would have loaded; prompts take their first candidate (yes-or-no ones say no);
;; and prompts are quit once the server is disconnected.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(defun t3-sweep-load-all ()
  "Load every T3 Shell library; until then only first use loads most of them, as for a user."
  (dolist (file (directory-files (file-name-directory (locate-library "t3-shell")) nil "\\`t3-shell-.*\\.el\\'"))
    (unless (string-match-p "autoloads\\|-pkg" file) (require (intern (file-name-sans-extension file))))))

(defconst t3-sweep-skipped
  ;; They install software, replace the helper, read the pasteboard, or record the screen or sound.
  '(t3-shell-install-helper t3-shell-build-helper t3-shell-restart-helpers t3-shell-paste-image
    t3-shell-attach-screenshot t3-shell-dictate
    ;; They end or replace the connection the sweep runs on.
    t3-shell-disconnect t3-shell-unpair t3-shell-update-token t3-shell-pair t3-shell-connect
    t3-shell-connect-configured t3-shell-setup
    ;; It archives the sweep's own project; `shell-projects-manage' covers it.
    t3-shell-projects-toggle-archive
    ;; They leave the minibuffer that `t3-shell-viewport-draft-reply' reads in.
    t3-shell-viewport-draft-reply-send t3-shell-viewport-draft-reply-alternate-send))

(defvar t3-sweep-answer nil "Whether prompts are answered rather than quit.")
(defvar t3-sweep-now nil "The (CONTEXT . COMMAND) being called.")
(defvar t3-sweep-failures nil)

(defun t3-sweep-fail (what)
  (let ((failure (format "%s in %s: %s" (cdr t3-sweep-now) (car t3-sweep-now) what)))
    (unless (member failure t3-sweep-failures)
      (push failure t3-sweep-failures)
      (princ (concat "BAD " failure "\n")))))

(defun t3-sweep-commands ()
  (let (commands)
    (mapatoms (lambda (symbol)
                (when (and (commandp symbol) (string-prefix-p "t3-shell" (symbol-name symbol))
                           (not (memq symbol t3-sweep-skipped)) (not (string-suffix-p "-mode" (symbol-name symbol))))
                  (push symbol commands))))
    (sort commands #'string<)))

(defmacro t3-sweep-with-answers (&rest body)
  "Run BODY with nobody at the keyboard."
  `(cl-letf ,(append
              '(((symbol-function 'completing-read)
                 (lambda (_prompt table &optional predicate &rest _)
                   (if t3-sweep-answer (or (car (all-completions "" table predicate)) "") (signal 'quit nil))))
                ((symbol-function 'y-or-n-p) #'ignore) ((symbol-function 'yes-or-no-p) #'ignore)
                ((symbol-function 'browse-url) #'ignore))
              (mapcar (lambda (reader) `((symbol-function ',(car reader))
                                         (lambda (&rest _) (if t3-sweep-answer ,(cadr reader) (signal 'quit nil)))))
                      '((completing-read-multiple nil) (read-string "x") (read-from-minibuffer "x") (read-number 1)
                        (read-file-name (expand-file-name "swept.txt" (getenv "FIXTURE")))
                        (read-directory-name (getenv "FIXTURE"))))
              (mapcar (lambda (reader) `((symbol-function ',reader) (lambda (&rest _) (signal 'quit nil))))
                      '(read-passwd read-char read-char-choice read-char-exclusive read-event read-key read-key-sequence
                        read-multiple-choice)))
     ,@body))

(defun t3-sweep-call (command)
  (condition-case err
      (with-timeout (15 (t3-sweep-fail "no return within 15 s"))
        (t3-sweep-with-answers
         (let ((last-command-event ?1) (this-command command)) (call-interactively command))))
    ;; `end-of-file' is a prompt nobody answers.
    ((quit user-error end-of-file beginning-of-buffer end-of-buffer) nil)
    (error (unless (string-match-p "mark is not set now" (error-message-string err)) (t3-sweep-fail (prin1-to-string err)))))
  (accept-process-output nil 0.01))

(defun t3-sweep-pass (name contexts)
  "Call every command in each of CONTEXTS, an alist of (NAME . BUFFER-FUNCTION)."
  (let ((windows (current-window-configuration)) (calls 0))
    (dolist (context contexts)
      (setq t3-sweep-now (cons (format "%s (%s)" (car context) name) 'setup))
      (dolist (command (t3-sweep-commands))
        (when (fboundp 'transient--emergency-exit) (transient--emergency-exit))
        (set-window-configuration windows)
        (switch-to-buffer (or (funcall (cdr context)) (error "No %s buffer" (car t3-sweep-now))))
        (when (or (null (command-modes command)) (apply #'derived-mode-p (command-modes command)))
          (setcdr t3-sweep-now command)
          (cl-incf calls)
          (t3-sweep-call command))))
    (when (fboundp 'transient--emergency-exit) (transient--emergency-exit))
    (set-window-configuration windows)
    (princ (format "%s: %d calls in %d kinds of buffer.\n" name calls (length contexts)))))

(t3-shell-test-run
 (lambda ()
   ;; Whatever a command writes under the home directory stays in the fixture.
   (setenv "HOME" (getenv "FIXTURE"))
   (setq auth-sources nil)
   (kill-new "swept text")
   ;; An interactive "s" reads from C, past the replaced readers.  Batch ends it with
   ;; `end-of-file'; do the same where there is a keyboard to wait for.
   (add-hook 'minibuffer-setup-hook (lambda () (signal 'end-of-file nil)))
   (advice-add 'message :before
               (lambda (format-string &rest args)
                 (let ((text (and (stringp format-string) (ignore-errors (apply #'format format-string args)))))
                   (when (and text t3-sweep-now
                              ;; A prompt opened from a timer has no keyboard to read in batch.
                              (not (string-match-p "end-of-file" text))
                              (string-match-p "callback error\\|Wrong type\\|Args out of range\\|is void\\|running timer\\|in process filter" text))
                     (t3-sweep-fail text)))))
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_SWEEP")))
          (find-mode (lambda (mode) (seq-find (lambda (b) (eq mode (buffer-local-value 'major-mode b))) (buffer-list))))
          shell blocked
          (get-shell (lambda ()
                       (unless (buffer-live-p shell)
                         (setq shell (t3-shell-new env project '(:runtime-mode "full-access") t))
                         (t3-shell-test-type shell "SWEEP hello")
                         (t3-shell-test-wait "the reply" (lambda () (eq 'done (t3-shell-test-status shell)))))
                       (with-current-buffer shell (t3-shell--set-input ""))
                       shell))
          (get-blocked (lambda ()
                         (unless (and (buffer-live-p blocked) (eq 'blocked (t3-shell-test-status blocked)))
                           (setq blocked (t3-shell-new env project '(:runtime-mode "approval-required") t))
                           (t3-shell-test-type blocked "SWEEP approval")
                           (t3-shell-test-wait "the approval" (lambda () (eq 'blocked (t3-shell-test-status blocked)))))
                         blocked))
          (opened (lambda (command mode)
                    (lambda ()
                      (or (funcall find-mode mode)
                          (progn (switch-to-buffer (funcall get-shell))
                                 (call-interactively command)
                                 (t3-shell-test-wait (symbol-name mode) (lambda () (funcall find-mode mode)) 10)
                                 (funcall find-mode mode))))))
          (contexts
           `(("another buffer" . ,(lambda () (get-buffer-create "*scratch*")))
             ("a draft" . ,(lambda ()
                             (or (seq-find (lambda (b) (with-current-buffer b
                                                         (and (derived-mode-p 't3-shell-mode)
                                                              (not (t3-shell-session-thread-id t3-shell--session)))))
                                           (buffer-list))
                                 (t3-shell-new env project nil t))))
             ("the prompt" . ,(lambda () (with-current-buffer (funcall get-shell) (goto-char (point-max))) shell))
             ("the transcript" . ,(lambda () (with-current-buffer (funcall get-shell) (goto-char (point-min))) shell))
             ,@(mapcar (lambda (entry) (cons (symbol-name (cadr entry)) (apply opened entry)))
                       '((t3-shell-sidebar t3-shell-sidebar-mode) (t3-shell-viewport-view t3-shell-viewport-view-mode)
                         (t3-shell-viewport-compose t3-shell-viewport-compose-mode)
                         (t3-shell-projects-index t3-shell-projects-mode) (t3-shell-projects-clones t3-shell-projects-clones-mode)
                         (t3-shell-connections t3-shell-connections-mode) (t3-shell-details t3-shell-details-mode)
                         (t3-shell-git t3-shell-git-mode) (t3-shell-scheduled-tasks t3-shell-scheduled-mode)
                         (t3-shell-settings t3-shell-settings-mode) (t3-shell-usage t3-shell-usage-mode)
                         (t3-shell-recall-reader t3-shell-recall-reader-mode))))))
     (t3-sweep-pass "libraries loaded on first use" contexts)
     (t3-sweep-load-all)
     (t3-sweep-pass "prompts quit" contexts)
     (t3-sweep-pass "waiting for approval" `(("a blocked shell" . ,get-blocked)))
     (let ((t3-sweep-answer t)) (t3-sweep-pass "prompts answered" contexts))
     ;; Every buffer is open now, so none has to be made without a server.
     (dolist (context contexts) (funcall (cdr context)))
     (setq t3-sweep-now nil)
     (t3-shell-disconnect env)
     (t3-shell-test-wait "the disconnection" (lambda () (not (eq 'connected (t3-shell-env-state env)))) 10)
     (t3-sweep-pass "disconnected" contexts))
   (when t3-sweep-failures (error "%d commands failed badly" (length t3-sweep-failures)))
   (princ "PASS shell-every-command\n")))
