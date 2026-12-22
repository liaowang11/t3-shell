;;; t3-shell-suggest-unit.el --- The suggested next prompt -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)

(defmacro t3-shell-suggest-test--with-shell (&rest body)
  "Run BODY in an idle shell of thread t1; SENT collects request methods."
  (declare (indent 0) (debug t))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "unit" :state 'connected :id "env"))
          (session (t3-shell-make-session env "t1"))
          (shell (progn (setf (t3-shell-session-projection session)
                              '((thread . ((id . "t1") (title . "Unit"))) (visibleTurnItems))
                              (t3-shell-session-status session) 'idle)
                        (t3-shell--session-buffer session)))
          sent)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method _params &optional _callback _timeout) (push method sent))))
       (unwind-protect
           (save-window-excursion
             (switch-to-buffer shell)
             (goto-char (point-max))
             ,@body)
         (when-let* ((viewport (t3-shell-viewport-buffer shell t))) (kill-buffer viewport))
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-shell-suggest-test--offer (env text)
  "Deliver the helper's suggestion TEXT for thread t1 of ENV."
  (run-hook-with-args 't3-shell-client-event-functions env
                      `((event . "prompt-suggestion") (threadId . "t1") (text . ,text))))

(defun t3-shell-suggest-test--shown ()
  "The suggestions this buffer draws, without properties."
  (cl-loop for ov in (overlays-in (point-min) (point-max))
           when (overlay-get ov 't3-shell-suggestion)
           collect (substring-no-properties (overlay-get ov 'after-string))))

(ert-deftest t3-shell-suggest-shows-at-an-empty-prompt-and-m-n-takes-it ()
  (t3-shell-suggest-test--with-shell
    (t3-shell-suggest-test--offer env "Run the tests")
    (should (equal '("Run the tests  M-n") (t3-shell-suggest-test--shown)))
    ;; It is drawn, not written, and the cursor stays where typing starts.
    (should (equal "" (t3-shell--input)))
    (should (get-text-property 0 'cursor (overlay-get (car (overlays-in (point-max) (point-max))) 'after-string)))
    (call-interactively (key-binding (kbd "M-n")))
    (should (equal "Run the tests" (t3-shell--input)))
    (should-not (t3-shell-suggest-test--shown))
    (should-not (memq 'send sent))
    ;; It is a draft like any other: history keeps it, and an emptied prompt offers it again.
    (t3-shell--set-input "")
    (run-hooks 'post-command-hook)
    (should (= 1 (length (t3-shell-suggest-test--shown))))))

;; `t3-shell-insert-context' writes from another buffer, whose command ends there.
(ert-deftest t3-shell-suggest-gives-way-to-text-from-another-buffer ()
  (t3-shell-suggest-test--with-shell
    (t3-shell-suggest-test--offer env "Run the tests")
    (should (t3-shell-suggest-test--shown))
    (with-temp-buffer
      (with-current-buffer shell (goto-char (point-max)) (insert "@src/a.el")))
    (should-not (t3-shell-suggest-test--shown))))

(ert-deftest t3-shell-suggest-never-stands-beside-a-draft-or-a-running-turn ()
  (t3-shell-suggest-test--with-shell
    (t3-shell-suggest-test--offer env "Run the tests")
    (insert "m")
    (run-hooks 'post-command-hook)
    (should-not (t3-shell-suggest-test--shown))
    (should-error (t3-shell-next-input 1) :type 'user-error)
    (should (equal "m" (t3-shell--input)))
    (t3-shell--set-input "")
    (dolist (hide (list (lambda () (setq t3-shell-compose--files '((:path "/a.png" :mime "image/png"))))
                        (lambda () (setf (t3-shell-session-status session) 'working))
                        (lambda () (setf (t3-shell-session-status session) 'blocked))))
      (run-hooks 'post-command-hook)
      (should (t3-shell-suggest-test--shown))
      (funcall hide)
      (run-hooks 'post-command-hook)
      (should-not (t3-shell-suggest-test--shown))
      (should-not (t3-shell-suggest-accept))
      (setq t3-shell-compose--files nil)
      (setf (t3-shell-session-status session) 'idle))
    ;; Withdrawn by the server, or gone with the connection.
    (run-hooks 'post-command-hook)
    (should (t3-shell-suggest-test--shown))
    (t3-shell-suggest-test--offer env nil)
    (should-not (t3-shell-suggest-test--shown))
    (t3-shell-suggest-test--offer env "Commit")
    (setf (t3-shell-env-state env) 'disconnected)
    (t3-shell-suggest--on-state env)
    (setf (t3-shell-env-state env) 'connected)
    (run-hooks 'post-command-hook)
    (should-not (t3-shell-suggest-test--shown))))

(ert-deftest t3-shell-suggest-serves-the-compose-page-and-leaves-with-it ()
  (t3-shell-suggest-test--with-shell
    (let ((viewport (t3-shell-viewport-compose)))
      (with-current-buffer viewport
        (t3-shell-suggest-test--offer env "Run the tests")
        (should (equal '("Run the tests  M-n") (t3-shell-suggest-test--shown)))
        (t3-shell-viewport-previous-page)
        (should-not (t3-shell-suggest-test--shown))
        (t3-shell-viewport-reply)
        (run-hooks 'post-command-hook)
        (call-interactively (key-binding (kbd "M-n")))
        (should (equal "Run the tests" (buffer-string)))
        (should-not (t3-shell-suggest-test--shown))))))
