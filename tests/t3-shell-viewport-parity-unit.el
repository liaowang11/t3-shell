;;; t3-shell-viewport-parity-unit.el --- The viewport does what the shell does -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-viewport-parity-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)
(require 't3-shell-queue)
(require 't3-shell-review)

(defvar t3-parity-unit--calls nil "Session calls of a test: (METHOD . PARAMS), newest first.")

(defun t3-parity-unit--session (env id)
  "A connected session of ENV's thread ID with one turn."
  (let ((session (t3-shell-make-session env id)))
    (setf (t3-shell-session-projection session)
          `((thread . ((id . ,id) (title . ,id)))
            (messages . (((id . "m1") (text . "hi"))))
            (visibleTurnItems . (((sourceItemId . "s1")
                                  (item . ((id . "u1") (type . "user_message") (text . "hi") (status . "completed"))))))))
    session))

(defmacro t3-parity-unit--with (&rest body)
  "Run BODY with SESSION, its SHELL and VIEWPORT, which the selected window shows."
  (declare (indent 0))
  `(let* ((t3-shell--sessions nil)
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell-display-action '((display-buffer-same-window)))
          (env (t3-shell-env--make :url "parity-unit" :state 'connected :capabilities '((freshContext . t))))
          (session (t3-parity-unit--session env "t1"))
          (shell (t3-shell--session-buffer session))
          (viewport (with-current-buffer shell (t3-shell-viewport-buffer shell)))
          (t3-parity-unit--calls nil))
     (cl-letf (((symbol-function 't3-shell-session-call)
                (lambda (_session method params callback)
                  (push (cons method params) t3-parity-unit--calls)
                  (funcall callback (and (equal method "queued-prompt-edit") '((text . "queued text"))) nil)))
               ((symbol-function 't3-shell-compose-check-edit) #'ignore)
               ;; A question would wait for input in batch.
               ((symbol-function 'y-or-n-p) (lambda (prompt) (error "Asked: %s" prompt)))
               ((symbol-function 'completing-read) (lambda (prompt &rest _) (error "Asked: %s" prompt))))
       (unwind-protect
           (save-window-excursion
             (switch-to-buffer viewport)
             (t3-shell-viewport-refresh)
             ,@body)
         (when (buffer-live-p viewport) (kill-buffer viewport))
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-parity-unit--header ()
  (substring-no-properties (t3-shell-viewport--header-line)))

(ert-deftest t3-shell-viewport-clear-starts-a-fresh-session ()
  (t3-parity-unit--with
    (t3-shell-viewport-reply)
    (should-not (string-search "fresh session" (t3-parity-unit--header)))
    ;; What the completion of /clear runs, in the page it was completed on.
    (t3-shell-compose-run-builtin "clear")
    (should (string-search "fresh session" (t3-parity-unit--header)))
    (insert "start over")
    (t3-shell-viewport-compose-submit)
    (should (equal "send" (caar t3-parity-unit--calls)))
    (should (eq t (alist-get 'freshContext (cdar t3-parity-unit--calls))))))

(ert-deftest t3-shell-viewport-cancel-keeps-the-session-before-the-draft ()
  (t3-parity-unit--with
    (t3-shell-viewport-reply)
    (insert "draft")
    (t3-shell-compose-run-builtin "clear")
    (t3-shell-viewport-compose-cancel)
    (should (derived-mode-p 't3-shell-viewport-compose-mode))
    (should (equal "draft" (buffer-string)))
    (should-not (string-search "fresh session" (t3-parity-unit--header)))
    (should-not (buffer-local-value 't3-shell-compose--fresh shell))))

(ert-deftest t3-shell-viewport-queued-edit-shows-the-prompt ()
  (t3-parity-unit--with
    (t3-shell-viewport-reply)
    (insert "draft")
    (t3-shell-viewport-previous-page)
    ;; The queue card's Edit button runs in the shell.
    (with-current-buffer shell (t3-shell-queue-edit "r1"))
    (should (eq shell (window-buffer (selected-window))))
    (with-current-buffer shell
      (should (equal "queued text" (t3-shell--input)))
      (t3-shell-cancel-edit)
      (should (equal "draft" (t3-shell--input))))))

(ert-deftest t3-shell-queue-edit-leaves-other-windows-alone ()
  (t3-parity-unit--with
    (switch-to-buffer (get-buffer-create "*parity other*"))
    (with-current-buffer shell (t3-shell-queue-edit "r1"))
    (should (equal "*parity other*" (buffer-name (window-buffer (selected-window)))))))

(ert-deftest t3-shell-queue-in-a-viewport-means-its-own-thread ()
  (t3-parity-unit--with
    (let ((other (t3-shell--session-buffer (t3-parity-unit--session env "t2"))))
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-queue--runs)
                     (lambda (s) (and (equal "t2" (t3-shell-session-thread-id s)) '((((id . "r2"))))))))
            (should (eq shell (t3-shell-queue--shell))))
        (kill-buffer other)))))

(ert-deftest t3-shell-review-work-in-a-viewport-settles-its-thread ()
  (t3-parity-unit--with
    (setf (t3-shell-env-id env) "machine" (t3-shell-session-env-id session) "machine")
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt choices &rest _)
                 (car (seq-find (lambda (c) (equal "settle" (cdr c))) choices)))))
      (call-interactively #'t3-shell-review-work))
    (should (equal '("thread-organize" (action . "settle")) (car t3-parity-unit--calls)))
    (with-temp-buffer
      (should-error (call-interactively #'t3-shell-review-work) :type 'user-error))))

(ert-deftest t3-shell-viewport-reading-marks-the-thread-read ()
  (t3-parity-unit--with
    (let ((unread (lambda () (setq t3-parity-unit--calls nil)
                    (puthash "t1" (list (cons 'id "t1") (cons 'unread t)) (t3-shell-rows env))))
          (visited (lambda () (assoc "thread-organize" t3-parity-unit--calls)))
          (focus t))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&optional _) focus)))
        ;; A turn ends while its viewport is read.
        (funcall unread)
        (with-current-buffer shell (t3-shell--maybe-visit))
        (should (equal "visit" (alist-get 'action (cdr (funcall visited)))))
        ;; Coming back to Emacs, on either page.
        (dolist (page (list #'ignore #'t3-shell-viewport-reply))
          (funcall page)
          (funcall unread)
          (funcall after-focus-change-function)
          (should (funcall visited)))
        ;; Selecting the viewport's window.
        (funcall unread)
        (run-hook-with-args 'window-selection-change-functions (selected-window))
        (should (funcall visited))
        ;; Not while another buffer is read.
        (funcall unread)
        (switch-to-buffer (get-buffer-create "*parity other*"))
        (with-current-buffer shell (t3-shell--maybe-visit))
        (should-not (funcall visited))))))

(ert-deftest t3-shell-viewport-shows-live-notices-on-the-newest-page ()
  (t3-parity-unit--with
    (let ((t3-shell--provider-banners (make-hash-table :test #'equal))
          (reset (format-time-string "%FT%TZ" (time-add nil 3600) t)))
      (setf (t3-shell-session-projection session)
            '((thread . ((id . "t1") (modelSelection . ((instanceId . "mine")))))
              (visibleTurnItems . (((sourceItemId . "s1") (item . ((id . "u1") (type . "user_message") (text . "one"))))
                                   ((sourceItemId . "s2") (item . ((id . "u2") (type . "user_message") (text . "two"))))))))
      (t3-shell--emit "projection" session)
      ;; No new projection accompanies these events.
      (puthash (t3-shell-env-url env) '(((instanceId . "mine") (title . "Sign in again"))
                                        ((instanceId . "other") (title . "Wrong provider"))) t3-shell--provider-banners)
      (t3-shell--emit "provider-banners" session)
      (should (string-search "Sign in again" (buffer-string)))
      (should-not (string-search "Wrong provider" (buffer-string)))
      (setf (t3-shell-session-failure session) "Could not run")
      (t3-shell--emit "error" session)
      (should (string-search "Could not run" (buffer-string)))
      (puthash "t1" `((id . "t1") (status . "failed") (latestRunId . "r1")
                      (lastErrorClass . "usage_limit") (usageLimitResetAt . ,reset)) (t3-shell-rows env))
      (t3-shell--set-status session 'limited nil)
      (goto-char (point-min))
      (should (search-forward "Resume at reset" nil t))
      (t3-shell-viewport-return)
      (should (equal `("thread-organize" (action . "limit-recovery") (runId . "r1") (resetAt . ,reset) (autoResume . t))
                     (car t3-parity-unit--calls)))
      (t3-shell-viewport-previous-page)
      (should (string-search "one" (buffer-string)))
      (should-not (string-match-p "Sign in again\\|Could not run\\|Resume at reset" (buffer-string)))
      (t3-shell-viewport-last-page)
      (remhash "t1" (t3-shell-rows env))
      (clrhash t3-shell--provider-banners)
      (setf (t3-shell-session-failure session) nil)
      (t3-shell--emit "notices-changed" session)
      (should-not (string-match-p "Sign in again\\|Could not run\\|Resume at reset" (buffer-string))))))

(ert-deftest t3-shell-viewport-shows-opening-failure-before-any-prompt ()
  (t3-parity-unit--with
    (setf (t3-shell-session-projection session) nil
          (t3-shell-session-failure session) "Thread unavailable")
    (t3-shell--emit "error" session)
    (should (string-search "Thread unavailable" (buffer-string)))
    (should-not (string-search "Press r" (buffer-string)))))

(ert-deftest t3-shell-viewport-shares-the-running-clock-while-blocked ()
  (t3-parity-unit--with
    (let ((elapsed "14s"))
      (cl-letf (((symbol-function 't3-shell-ui-working-seconds) (lambda (_) elapsed)))
        (setf (alist-get 'runs (t3-shell-session-projection session))
              '(((id . "r1") (status . "running") (startedAt . "2026-01-01T00:00:00Z"))))
        (t3-shell--set-status session 'working nil)
        (should (string-search "Working for 14s" (buffer-string)))
        (t3-shell--set-status session 'blocked 'permission)
        (setq elapsed "15s")
        (with-current-buffer shell (t3-shell--tick))
        (should (string-search "Working for 15s" (buffer-string)))
        (should-not t3-shell--tick-timer)
        (t3-shell-viewport-reply)
        (insert "draft")
        (setq elapsed "16s")
        (with-current-buffer shell (t3-shell--tick))
        (should (equal "draft" (buffer-string)))
        (t3-shell-viewport-previous-page)
        (should (string-search "Working for 16s" (buffer-string)))
        (t3-shell--set-status session 'done nil)
        (should-not (string-search "Working" (buffer-string)))))))

(ert-deftest t3-shell-viewport-hints-at-a-new-request-without-moving-point ()
  (t3-parity-unit--with
    (let (said)
      (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (when fmt (setq said (apply #'format fmt args)))))
                ((symbol-function 'current-idle-time) (lambda () (seconds-to-time 20))))
        (goto-char (point-min))
        (t3-shell--emit "question-request" session)
        (should (equal "Your answer is needed: C-c C-a" (substring-no-properties (or said ""))))
        (should (= (point) (point-min)))))))

(ert-deftest t3-shell-viewport-interrupt-declines-the-visible-permission ()
  (t3-parity-unit--with
    (let ((t3-shell-confirm-interrupt nil))
      (setf (t3-shell-session-status session) 'blocked
            (alist-get 'runtimeRequests (t3-shell-session-projection session))
            '(((id . "a") (status . "pending")) ((id . "b") (status . "pending")))
            (alist-get 'visibleTurnItems (t3-shell-session-projection session))
            (append (alist-get 'visibleTurnItems (t3-shell-session-projection session))
                    (mapcar (lambda (id)
                              `((sourceItemId . ,id) (item . ((id . ,id) (type . "approval_request")
                                                              (requestId . ,id) (requestKind . "command") (prompt . ,id)))))
                            '("a" "b"))))
      (t3-shell--emit "projection" session)
      (with-current-buffer shell (t3-shell-jump-to-request))
      (goto-char (text-property-any (point-min) (point-max) 't3-shell-request-kind 'permission))
      ;; Evil's shield hides the card map.  The mode binding must still act here.
      (overlay-put (make-overlay (point-min) (point-max)) 'keymap (t3-shell-ui--evil-shield-map 'normal))
      (call-interactively (key-binding (kbd "C-c C-c")))
      (should (equal '(("respond" (requestId . "a") (decision . "decline"))) t3-parity-unit--calls))
      (goto-char (point-min))
      (call-interactively (key-binding (kbd "C-c C-c")))
      (should (equal '("stop") (car t3-parity-unit--calls))))))

(ert-deftest t3-shell-interrupt-respects-the-permission-options ()
  (t3-parity-unit--with
    (let ((t3-shell-confirm-interrupt nil))
      (setf (t3-shell-session-status session) 'blocked)
      (dolist (options '((((decision . "cancel") (label . "Cancel"))) []))
        (setf (t3-shell-session-projection session)
              `((thread . ((id . "t1")))
                (runtimeRequests . (((id . "r") (status . "pending"))))
                (visibleTurnItems . (((sourceItemId . "s")
                                      (item . ((id . "i") (type . "approval_request") (requestId . "r")
                                               (requestKind . "command") (prompt . "run") (options . ,options))))))))
        (t3-shell--emit "projection" session)
        (dolist (buffer (list shell viewport))
          (with-current-buffer buffer
            (setq t3-parity-unit--calls nil)
            (t3-shell-jump-to-request)
            (if (length> options 0)
                (progn
                  (call-interactively (key-binding (kbd "C-c C-c")))
                  (should (equal '(("respond" (requestId . "r") (decision . "cancel"))) t3-parity-unit--calls)))
              (should-error (call-interactively (key-binding (kbd "C-c C-c"))) :type 'user-error)
              (should-not t3-parity-unit--calls))))))))

(provide 't3-shell-viewport-parity-unit)
;;; t3-shell-viewport-parity-unit.el ends here
