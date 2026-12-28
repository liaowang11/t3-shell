;;; t3-shell-agent-unit.el --- The agent's goal, a stopped turn, its session -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-actions)
(require 't3-shell-viewport)

(defmacro t3-agent-test--with (fields &rest body)
  "Run BODY in the shell of a thread whose projection has FIELDS.
`calls' collects requests, newest first; `reply' is the (RESULT FAILURE) each gets."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (t3-shell--session-buffer session))
          reply calls)
     (setf (t3-shell-session-status session) 'done
           (t3-shell-session-projection session) (append ,fields '((thread . ((id . "t1"))))))
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback _timeout)
                  (push (cons method params) calls)
                  (when callback (apply callback (or reply '(nil nil)))))))
       (unwind-protect (with-current-buffer shell (t3-shell-rerender) ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-agent-test--press (label)
  "Press the button LABEL of this buffer."
  (goto-char (point-min))
  (search-forward (format "[ %s ]" label))
  (goto-char (match-beginning 0))
  (t3-shell-ui-press))

(defun t3-agent-test--viewport (shell)
  "The reading page of SHELL, drawn."
  (let ((viewport (t3-shell-viewport-buffer shell)))
    (with-current-buffer viewport (t3-shell-viewport--render))
    viewport))

(defun t3-agent-test--labels ()
  (mapcar #'car (t3-shell-actions--choices)))

(defconst t3-agent-test--goal
  '((goal . ((title . "Goal paused") (objective . "Ship the\nrelease") (usage . "12k / 50k tokens · 5m 0s")
             (canClear . t) (canResume . t)))))

(ert-deftest t3-shell-agent-goal-is-shown-and-changed ()
  (t3-agent-test--with t3-agent-test--goal
    (should (string-search "Goal paused · 12k / 50k tokens · 5m 0s" (buffer-string)))
    (should (string-search "Ship the release" (buffer-string)))
    (goto-char (point-max))
    (insert "my draft")
    (t3-agent-test--press "Resume goal")
    (should (equal '("send" (threadId . "t1") (text . "/goal resume")) (car calls)))
    (t3-agent-test--press "Clear goal")
    (should (equal "/goal clear" (alist-get 'text (cdar calls))))
    (should (equal "my draft" (t3-shell--input)))
    (should (member "Resume the agent's goal" (t3-agent-test--labels)))
    (with-current-buffer (t3-agent-test--viewport shell)
      (should (string-search "Goal paused" (buffer-string)))
      (t3-agent-test--press "Clear goal")
      (should (= 3 (length calls))))))

(ert-deftest t3-shell-agent-goal-offers-only-what-the-provider-takes ()
  (t3-agent-test--with '((goal . ((title . "Pursuing goal") (objective . "Ship it") (usage) (canClear . t) (canResume . :false))))
    (should (string-search "◎ Pursuing goal  [ Clear goal ]" (buffer-string)))
    (should-not (string-search "Resume goal" (buffer-string)))
    (should-error (t3-shell-goal-resume) :type 'user-error)
    (should-not calls)
    (should (member "Clear the agent's goal" (t3-agent-test--labels)))
    (should-not (member "Resume the agent's goal" (t3-agent-test--labels))))
  (t3-agent-test--with nil
    (should-not (string-search "oal" (buffer-string)))
    (should-error (t3-shell-goal-clear) :type 'user-error)))

;;;; Resuming a stopped turn

(defun t3-agent-test--hint ()
  (and t3-shell--busy-hint (overlay-get t3-shell--busy-hint 'after-string)))

(defun t3-agent-test--key (key)
  (call-interactively (key-binding (kbd key) t)))

(ert-deftest t3-shell-agent-resumes-a-stopped-turn ()
  (t3-agent-test--with '((resumableRunId . "r1"))
    (goto-char (point-max))
    (t3-shell--update-busy-hint)
    (should (string-search "RET: resume the stopped turn" (t3-agent-test--hint)))
    (should (member "Resume the stopped turn" (t3-agent-test--labels)))
    ;; Typed text is what RET sends.
    (insert "go left")
    (t3-shell--update-busy-hint)
    (should-not (t3-agent-test--hint))
    (t3-agent-test--key "RET")
    (should (equal "send" (caar calls)))
    (setq calls nil)
    (cl-letf (((symbol-function 't3-shell-request) (lambda (_e method params &rest _) (push (cons method params) calls))))
      (t3-agent-test--key "RET")
      (should (equal '("resume-turn" (threadId . "t1") (runId . "r1")) (car calls)))
      ;; While the request is on its way there is nothing more to press.
      (should-not (string-search "[ Resume turn ]" (buffer-string)))
      (should-error (t3-agent-test--key "RET") :type 'user-error)
      (should (= 1 (length calls))))))

(ert-deftest t3-shell-agent-offers-resume-again-after-a-failure ()
  (t3-agent-test--with '((resumableRunId . "r1"))
    (setq reply '(nil "no"))
    (t3-agent-test--press "Resume turn")
    (should (string-search "[ Resume turn ]" (buffer-string)))
    (setq reply nil)
    (t3-agent-test--press "Resume turn")
    (should (= 2 (length calls)))
    (should-not (string-search "[ Resume turn ]" (buffer-string)))
    ;; The next turn was stopped too.
    (setf (alist-get 'resumableRunId (t3-shell-session-projection session)) "r2")
    (t3-shell-rerender)
    (should (string-search "[ Resume turn ]" (buffer-string)))))

(ert-deftest t3-shell-agent-empty-ret-without-a-stopped-turn-sends-nothing ()
  (t3-agent-test--with nil
    (goto-char (point-max))
    (should-error (t3-agent-test--key "RET") :type 'user-error)
    (should-error (t3-shell-resume-turn) :type 'user-error)
    (should-not (member "Resume the stopped turn" (t3-agent-test--labels)))
    (should-not calls)))

(ert-deftest t3-shell-agent-resumes-from-the-viewport ()
  (t3-agent-test--with '((resumableRunId . "r1"))
    (with-current-buffer (t3-agent-test--viewport shell)
      (should (string-search "[ Resume turn ]" (buffer-string)))
      (t3-shell-viewport-reply)
      (should (string-search "resume the stopped turn" (substring-no-properties (string-join (t3-shell-viewport--submit-hints nil) " "))))
      (insert "text")
      (should-not (string-search "resume" (substring-no-properties (string-join (t3-shell-viewport--submit-hints nil) " "))))
      (erase-buffer)
      (t3-agent-test--key "C-c C-c")
      (should (equal "resume-turn" (caar calls)))
      (should (derived-mode-p 't3-shell-viewport-view-mode)))))

(ert-deftest t3-shell-agent-usage-limit-has-its-own-resume ()
  "Before the reset only the limit's own buttons show, and an empty RET sends nothing."
  (t3-agent-test--with '((resumableRunId . "r1"))
    (cl-letf (((symbol-function 't3-shell-limit--state) (lambda (_) '(:run "r1" :reset "2030-01-01T00:00:00Z" :schedule t))))
      (t3-shell-rerender)
      (should-not (string-search "[ Resume turn ]" (buffer-string)))
      (goto-char (point-max))
      (should-error (t3-agent-test--key "RET") :type 'user-error)
      ;; The command still works, for an account with new credit.
      (t3-shell-resume-turn)
      (should (equal "resume-turn" (caar calls))))))

(provide 't3-shell-agent-unit)
;;; t3-shell-agent-unit.el ends here
