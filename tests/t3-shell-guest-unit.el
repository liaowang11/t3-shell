;;; t3-shell-guest-unit.el --- A guest's message on a shared thread -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-guest-unit.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 't3-shell)
(require 't3-shell-actions)
(require 't3-shell-switch)
(require 't3-shell-viewport)

(defun t3-guest-test--message (id text &rest fields)
  `(,@fields (id . ,id) (text . ,text) (status . "pending") (submittedAt . "2026-12-08T01:00:00.000Z")))

(defun t3-guest-test--share (session &rest messages)
  "Give SESSION's thread a guest called Ana who wrote MESSAGES, and draw it."
  (setf (t3-shell-session-projection session)
        `((thread . ((id . "t1") (guestShare . ((id . "s1") (guestName . "Ana") (messages . ,messages)))))))
  (t3-shell-rerender))

(defmacro t3-guest-test--with (messages &rest body)
  "Run BODY in the shell of a thread whose guest wrote MESSAGES.
`calls' collects requests, newest first; `answer' is the callback of the last."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (t3-shell--session-buffer session))
          answer calls said)
     (setf (t3-shell-session-status session) 'done)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback _timeout)
                  (push (cons method params) calls) (setq answer callback)))
               ((symbol-function 'message) (lambda (format &rest args) (when format (setq said (apply #'format format args))))))
       (unwind-protect
           (with-current-buffer shell
             (apply #'t3-guest-test--share session ,messages)
             ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-guest-test--press (label &optional nth)
  "Press the button LABEL of this buffer, or the NTH one."
  (goto-char (point-min))
  (search-forward (format "[ %s ]" label) nil nil nth)
  (goto-char (match-beginning 0))
  (t3-shell-ui-press))

(defun t3-guest-test--choices ()
  (seq-filter (lambda (choice) (memq (cadr choice) '(t3-shell-guest-send t3-shell-guest-dismiss)))
              (t3-shell-actions--choices)))

(defconst t3-guest-test--file '((type . "file") (id . "f1") (name . "plan.pdf")))

(ert-deftest t3-shell-guest-message-is-shown-with-its-answers ()
  (t3-guest-test--with (list (t3-guest-test--message "g0" "Old" '(status . "sent"))
                             (t3-guest-test--message "g1" "Try tabs\nnot spaces")
                             (t3-guest-test--message "g2" "" `(attachments . (,t3-guest-test--file))))
    (goto-char (point-max))
    (insert "my draft")
    (cl-flet ((check ()
                (should-not (string-search "Old" (buffer-string)))
                (should (= 2 (how-many "Message from Ana  \\[ Send to agent \\]  \\[ Dismiss \\]" (point-min) (point-max))))
                (should (string-search "Try tabs\nnot spaces\n" (buffer-string)))
                (goto-char (point-min))
                (search-forward "plan.pdf")
                (should (equal "f1" (get-text-property (1- (point)) 't3-shell-attachment)))))
      (check)
      (with-current-buffer (t3-shell-viewport-buffer shell)
        (t3-shell-viewport--render)
        (check)
        (t3-guest-test--press "Dismiss" 2)
        (should (equal '("answer-guest-message" (threadId . "t1") (guestMessageId . "g2") (decision . "dismiss")
                         (text . "") (attachmentIds . ["f1"]))
                       (car calls)))))
    (t3-guest-test--press "Send to agent")
    (should (equal '("answer-guest-message" (threadId . "t1") (guestMessageId . "g1") (decision . "send")
                     (text . "Try tabs\nnot spaces") (attachmentIds . []))
                   (car calls)))
    (should (equal "my draft" (t3-shell--input)))
    ;; The guest's message does not hold up the agent, so the prompt still sends.
    (should (eq 'done (t3-shell-session-status session)))
    (should-not (t3-shell-actions--waiting-p session))))

(ert-deftest t3-shell-guest-message-is-answered-once ()
  (t3-guest-test--with (list (t3-guest-test--message "g1" "Try tabs"))
    (t3-shell-guest-send)
    (should (string-search "Message from Ana  Answering…" (buffer-string)))
    (should-not (string-search "Send to agent" (buffer-string)))
    (should-error (t3-shell-guest-dismiss) :type 'user-error)
    (should (= 1 (length calls)))
    ;; Refused, as when another client was first: say so and offer it again.
    (funcall answer nil "This guest's message was answered already, or the guest link ended.")
    (should (equal "T3: This guest's message was answered already, or the guest link ended." said))
    (should (string-search "[ Send to agent ]" (buffer-string)))
    ;; Taken: no second answer before T3 stops listing it.
    (t3-shell-guest-dismiss)
    (funcall answer nil nil)
    (should-not (string-search "[ Dismiss ]" (buffer-string)))
    (t3-guest-test--share session (t3-guest-test--message "g1" "Try tabs" '(status . "dismissed")))
    (should-not (string-search "Ana" (buffer-string)))
    (should-not (t3-guest-test--choices))))

(ert-deftest t3-shell-guest-message-stays-when-the-server-is-away ()
  (t3-guest-test--with (list (t3-guest-test--message "g1" "Try tabs"))
    (cl-letf (((symbol-function 't3-shell-request) (lambda (&rest _) (user-error "Not connected"))))
      (should-error (t3-shell-guest-send) :type 'user-error))
    (should (string-search "[ Send to agent ]" (buffer-string)))))

(ert-deftest t3-shell-guest-commands-ask-which-message ()
  (t3-guest-test--with (list (t3-guest-test--message "g1" "Try tabs")
                             (t3-guest-test--message "g2" "" `(attachments . (,t3-guest-test--file))))
    (cl-letf (((symbol-function 't3-shell-read-choice)
               (lambda (_prompt choices)
                 (should (equal '("1. Try tabs" "2. plan.pdf") (mapcar #'car choices)))
                 "2. plan.pdf")))
      (with-current-buffer (t3-shell-viewport-buffer shell) (t3-shell-guest-dismiss)))
    (should (equal "g2" (alist-get 'guestMessageId (cdar calls))))
    ;; That one is on its way, so only the other is left.
    (t3-shell-guest-send)
    (should (equal "g1" (alist-get 'guestMessageId (cdar calls))))))

(ert-deftest t3-shell-guest-actions-stay-with-the-message-they-were-for ()
  (t3-guest-test--with (list (t3-guest-test--message "g1" "Try tabs"))
    (should (equal '("Send Ana's message to the agent" "Dismiss Ana's message") (mapcar #'car (t3-guest-test--choices))))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _)
                 (t3-guest-test--share session (t3-guest-test--message "g2" "Delete everything"))
                 "Send Ana's message to the agent")))
      (should-error (t3-shell-actions) :type 'user-error))
    (should-not calls)
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Send Ana's message to the agent")))
      (t3-shell-actions))
    (should (equal "g2" (alist-get 'guestMessageId (cdar calls))))))

(ert-deftest t3-shell-guest-commands-need-a-message ()
  (t3-guest-test--with nil
    (should-not (t3-guest-test--choices))
    (should-error (t3-shell-guest-send) :type 'user-error)
    (should-error (t3-shell-guest-dismiss) :type 'user-error)
    (should-not calls)))

(ert-deftest t3-shell-guest-thread-is-one-that-needs-you-in-the-switcher ()
  (cl-letf (((symbol-function 't3-shell-switch--candidate-target) #'identity)
            ((symbol-function 't3-shell-switch--info)
             (lambda (count) `(:row ((id . "t1") (latestRunId . "r") (status . "completed") (pendingGuestMessageCount . ,count))))))
    (should (t3-shell-switch--narrow-p ?! 1 nil))
    (should-not (t3-shell-switch--narrow-p ?! 0 nil))
    (should (equal "Request" (t3-shell-switch--status-label (t3-shell-switch--info 1))))))

;;; t3-shell-guest-unit.el ends here
