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
    ;; T3 took it, but its turn is not here yet: the stopped one is no longer to resume.
    (setq calls nil)
    (should-not (string-search "[ Resume turn ]" (buffer-string)))
    (t3-shell--update-busy-hint)
    (should-not (t3-agent-test--hint))
    (should-error (t3-agent-test--key "RET") :type 'user-error)
    (should-not calls)
    ;; It never becomes a turn, as with a command of the provider's own.
    (mapc #'t3-shell-sending--forget t3-shell-sending--prompts)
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

(ert-deftest t3-shell-agent-resume-waits-for-the-prompt-being-sent ()
  (t3-agent-test--with '((resumableRunId . "r1"))
    (let (answers)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_e method params &optional callback &rest _) (push (cons method params) calls) (push callback answers))))
        (goto-char (point-max)) (insert "go left")
        (t3-agent-test--key "RET")
        (should-error (t3-agent-test--key "RET") :type 'user-error)
        (should-error (t3-shell-resume-turn) :type 'user-error)
        (should (equal '("send") (mapcar #'car calls)))
        ;; Refused: the turn can be resumed again.
        (funcall (car answers) nil "no")
        (t3-shell--set-input "")
        (t3-agent-test--key "RET")
        (should (equal '("resume-turn" "send") (mapcar #'car calls)))
        ;; A late failure of one resume does not reopen another.
        (let ((first (car answers)))
          (setf (alist-get 'resumableRunId (t3-shell-session-projection session)) "r2")
          (t3-agent-test--key "RET")
          (should (= 3 (length calls)))
          (funcall first nil "late")
          (should-error (t3-agent-test--key "RET") :type 'user-error)
          (should (= 3 (length calls))))))))

(ert-deftest t3-shell-agent-resume-is-for-a-prompt-that-is-empty-everywhere ()
  (t3-agent-test--with '((resumableRunId . "r1"))
    (goto-char (point-max))
    (insert "hidden")
    (narrow-to-region t3-shell--input-start t3-shell--input-start)
    (should-not (t3-shell-agent-empty-prompt-resumes-p session))
    (widen)
    (t3-shell--set-input "")
    (should (t3-shell-agent-empty-prompt-resumes-p session))
    ;; Just after a stop the row still says that it works.
    (setf (t3-shell-session-status session) 'working)
    (should (t3-shell-agent-empty-prompt-resumes-p session))
    (push '(runs ((id . "r2") (status . "running"))) (t3-shell-session-projection session))
    (should-not (t3-shell-agent-empty-prompt-resumes-p session))
    (pop (t3-shell-session-projection session))
    (let ((viewport (t3-agent-test--viewport shell)))
      (with-current-buffer viewport
        (t3-shell-viewport-reply)
        (insert "my draft")
        (narrow-to-region 1 1)
        (ignore-errors (t3-agent-test--key "C-c C-c"))
        (should-not (assoc "resume-turn" calls))
        (setq calls nil)
        (when (derived-mode-p 't3-shell-viewport-compose-mode)
          (widen)
          (should (equal "my draft" (buffer-string)))))
      ;; Nor from the shell while the viewport has a draft, shown or put aside.
      (with-current-buffer viewport
        (unless (derived-mode-p 't3-shell-viewport-compose-mode) (t3-shell-viewport-reply))
        (erase-buffer) (insert "my draft"))
      (should-not (t3-shell-agent-empty-prompt-resumes-p session))
      (with-current-buffer viewport (t3-shell-viewport--enter-view 'top))
      (should-not (t3-shell-agent-empty-prompt-resumes-p session)))
    (should-not calls)))

(ert-deftest t3-shell-agent-actions-stay-with-the-goal-and-turn-they-were-for ()
  (t3-agent-test--with (copy-tree (append '((resumableRunId . "r1")) t3-agent-test--goal))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _)
                 (setf (alist-get 'objective (alist-get 'goal (t3-shell-session-projection session))) "Another goal")
                 "Clear the agent's goal")))
      (should-error (t3-shell-actions) :type 'user-error))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _)
                 (setf (alist-get 'resumableRunId (t3-shell-session-projection session)) "r2")
                 "Resume the stopped turn")))
      (should-error (t3-shell-actions) :type 'user-error))
    (should-not calls)))

;;;; Restarting the agent

(ert-deftest t3-shell-agent-restart-confirms-only-while-the-agent-works ()
  (t3-agent-test--with nil
    (let (asked (answer t) (said ""))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) answer))
                ((symbol-function 'message) (lambda (format &rest args) (when format (setq said (apply #'format format args))))))
        (setq t3-shell-compose--commands '("codex" . old) reply '(((refreshed . t)) nil))
        (t3-shell-restart-agent)
        (should-not asked)
        (should (equal '("restart-agent" (threadId . "t1")) (car calls)))
        (should (equal "The agent restarts with your next prompt; this conversation stays" said))
        ;; `$' completion reads the new skills.
        (should-not t3-shell-compose--commands)
        (dolist (status '(working blocked background))
          (setf (t3-shell-session-status session) status)
          (setq calls nil asked nil answer nil)
          (should-error (t3-shell-restart-agent) :type 'user-error)
          (should (string-search "stop" asked))
          (should-not calls))
        ;; The thread says that it works before its row does.
        (setf (t3-shell-session-status session) 'done
              (t3-shell-session-projection session) '((thread . ((id . "t1"))) (runs . (((id . "r1") (status . "running"))))))
        (setq asked nil)
        (should-error (t3-shell-restart-agent) :type 'user-error)
        (should asked)
        (setq answer t reply '(((refreshed . :false)) nil))
        (t3-shell-restart-agent)
        (should (equal '("restart-agent" (threadId . "t1") (busy . t)) (car calls)))
        (should (string-search "could not read its skills" said)))
      (should (member "Restart the agent session" (t3-agent-test--labels))))))

;;;; Order of the queue

(defun t3-agent-test--queue (&rest texts)
  "Projection fields of a busy thread with TEXTS queued in this order."
  (let ((ids (mapcar (lambda (text) (concat "run-" text)) texts)))
    `((runs . ,(cl-loop for id in ids for n from 1
                        collect `((id . ,id) (status . "queued") (ordinal . ,(+ 10 (length id))) (queuePosition . ,n)
                                  (userMessageId . ,(concat id "-m")))))
      (messages . ,(cl-loop for id in ids for text in texts
                            collect `((id . ,(concat id "-m")) (text . ,text)))))))

(defun t3-agent-test--on-card (text)
  (goto-char (point-min))
  (search-forward (concat ". " text))
  (goto-char (match-beginning 0)))

(ert-deftest t3-shell-queue-card-moves-a-prompt ()
  (t3-agent-test--with (t3-agent-test--queue "one" "two" "three")
    (t3-agent-test--on-card "two")
    (t3-agent-test--key "M-<up>")
    (should (equal '("reorder-queued-prompt" (threadId . "t1") (runId . "run-two") (beforeRunId . "run-one")) (car calls)))
    (t3-agent-test--key "M-<down>")
    (should (equal '((runId . "run-two") (beforeRunId . :null)) (last (car calls) 2)))
    (t3-agent-test--on-card "one")
    (t3-agent-test--key "M-<down>")
    (should (equal '((runId . "run-one") (beforeRunId . "run-three")) (last (car calls) 2)))
    ;; The ends of the queue have nowhere to go.
    (setq calls nil)
    (should-error (t3-agent-test--key "M-<up>") :type 'user-error)
    (should-not calls)
    (should (= 2 (how-many (regexp-quote "[ ↑ ]") (point-min) (point-max))))
    (should (= 2 (how-many (regexp-quote "[ ↓ ]") (point-min) (point-max))))
    (goto-char (point-min))
    (t3-agent-test--press "↓")
    (should (equal "run-one" (alist-get 'runId (cdar calls))))))

(ert-deftest t3-shell-queue-point-stays-on-the-moved-prompt ()
  (t3-agent-test--with (t3-agent-test--queue "one" "two" "three")
    (dolist (buffer (list shell (t3-agent-test--viewport shell)))
      (with-current-buffer buffer
        (setf (t3-shell-session-projection session) (append (t3-agent-test--queue "one" "two" "three") '((thread . ((id . "t1"))))))
        (if (eq buffer shell) (t3-shell-rerender) (t3-shell-viewport--render))
        (t3-agent-test--on-card "three")
        (let ((column (current-column)))
          (setf (t3-shell-session-projection session) (append (t3-agent-test--queue "three" "one" "two") '((thread . ((id . "t1"))))))
          (if (eq buffer shell) (t3-shell-rerender) (t3-shell-viewport--render))
          (should (equal "run-three" (get-text-property (point) 't3-shell-queue)))
          (should (= column (current-column))))))))

(ert-deftest t3-shell-queue-single-prompt-has-no-moves ()
  (t3-agent-test--with (t3-agent-test--queue "one")
    (should-not (string-search "↑" (buffer-string)))
    (should-not (string-search "↓" (buffer-string)))
    (require 't3-shell-queue)
    (should-not (rassq 'up (t3-shell-queue--actions session "run-one")))))

(ert-deftest t3-shell-queue-picker-offers-the-moves-a-prompt-has ()
  (require 't3-shell-queue)
  (t3-agent-test--with (t3-agent-test--queue "one" "two")
    (should (equal '(down) (seq-intersection '(up down) (mapcar #'cdr (t3-shell-queue--actions session "run-one")))))
    (should (equal '(up) (seq-intersection '(up down) (mapcar #'cdr (t3-shell-queue--actions session "run-two")))))
    (t3-shell-queue-act shell "run-two" 'up)
    (should (equal '((runId . "run-two") (beforeRunId . "run-one")) (last (car calls) 2)))))

(provide 't3-shell-agent-unit)
;;; t3-shell-agent-unit.el ends here
