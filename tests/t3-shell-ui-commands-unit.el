;;; t3-shell-ui-commands-unit.el --- Transcript commands: requests, queue, item motion -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-ui-commands-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)

(defmacro t3-shell-ui-commands-unit--with-shell (projection &rest body)
  "Run BODY in a rendered shell whose session shows PROJECTION."
  (declare (indent 1))
  `(let* ((env (t3-shell-env--make :url "unit" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (buffer (t3-shell--session-buffer session)))
     (setf (t3-shell-session-projection session) ,projection)
     (unwind-protect
         (with-current-buffer buffer
           (t3-shell-rerender)
           ,@body)
       (let ((kill-buffer-query-functions nil)) (kill-buffer buffer)))))

(ert-deftest t3-shell-ui-answer-digit-chooses-an-option-by-label ()
  (t3-shell-ui-commands-unit--with-shell
      '((runtimeRequests . (((id . "q1") (kind . "user_input") (status . "pending")
                             (responseCapability . ((type . "message"))))))
        (visibleTurnItems
         . (((sourceItemId . "s2")
             (item . ((id . "u1") (type . "user_input_request") (requestId . "q1")
                      (questions . (((id . "choice") (header . "Pick") (question . "Which?")
                                     (options . (((label . "One")) ((label . "Two")))))))
                      (status . "pending")))))))
    (t3-shell-jump-to-request)
    (let (offered answered)
      (cl-letf (((symbol-function 'read-number) (lambda (&rest _) (ert-fail "Read a raw number")))
                ((symbol-function 'completing-read) (lambda (_prompt choices &rest _) (setq offered choices) "Two"))
                ((symbol-function 't3-shell-answer-digit) (lambda (id n) (setq answered (list id n)))))
        (call-interactively #'t3-shell-request-answer-digit))
      (should (equal '("One" "Two") offered))
      (should (equal '("q1" 2) answered)))
    (goto-char (point-max))
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "Prompted off a request"))))
      (should-error (call-interactively #'t3-shell-request-answer-digit) :type 'user-error))))

(ert-deftest t3-shell-ui-queue-remove-asks-naming-the-prompt ()
  (t3-shell-ui-commands-unit--with-shell
      '((thread . ((id . "t1")))
        (visibleTurnItems)
        (runs . [((id . "r0") (status . "running") (userMessageId . "m0") (ordinal . 1))
                 ((id . "r1") (status . "queued") (userMessageId . "m1") (ordinal . 2) (queuePosition . 1))])
        (messages . [((id . "m1") (text . "Queued work\nsecond line"))]))
    (goto-char (point-min))
    (search-forward "Queued work")
    (let (asked cancelled (answer nil))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) answer))
                ((symbol-function 't3-shell-queue-action) (lambda (action id) (push (list action id) cancelled))))
        (call-interactively (key-binding "d"))
        (should (string-search "Queued work" asked))
        (should-not (string-search "second line" asked))
        (should-not cancelled)
        (setq answer t)
        (call-interactively (key-binding "d"))
        (should (equal '(("cancel" "r1")) cancelled))))))

(ert-deftest t3-shell-ui-commands-refuse-other-buffers ()
  (with-temp-buffer
    (insert "text")
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "Prompted"))))
      (dolist (command '(t3-shell-ui-next-item t3-shell-ui-previous-item t3-shell-ui-toggle
                         t3-shell-request-accept t3-shell-request-answer-digit))
        (should (command-modes command))
        (should-error (call-interactively command) :type 'user-error)))))

;;; t3-shell-ui-commands-unit.el ends here
