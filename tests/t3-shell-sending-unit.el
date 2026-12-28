;;; t3-shell-sending-unit.el --- A prompt on its way to T3 shows in the transcript -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)
(require 't3-shell-stash)

(defmacro t3-sending-test--with (thread-id &rest body)
  "Run BODY in the shell of THREAD-ID, or of a draft when it is nil.
Requests wait in `calls', newest first, each (METHOD PARAMS CALLBACK).
Timers wait in `timers', newest first, each (SECONDS . THUNK)."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :state 'connected))
          (session (t3-shell-make-session env ,thread-id '(:project-id "p1")))
          (shell (t3-shell--session-buffer session))
          calls timers)
     (setf (t3-shell-session-status session) 'done)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback _timeout) (push (list method params callback) calls)))
               ((symbol-function 'run-at-time)
                (lambda (seconds _repeat function &rest args)
                  (push (cons seconds (lambda () (apply function args))) timers))))
       (unwind-protect (with-current-buffer shell ,@body)
         (when-let* ((viewport (and (buffer-live-p shell) (t3-shell-viewport-buffer shell t)))) (kill-buffer viewport))
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-sending-test--sent (calls)
  "The newest call of CALLS that carries a prompt."
  (seq-find (lambda (call) (member (car call) '("send" "launch" "side-chat-create"))) calls))

(defun t3-sending-test--elapse (timers seconds)
  "Run the newest of TIMERS that is due in SECONDS."
  (funcall (cdr (assoc seconds timers))))

(defun t3-sending-test--count (text)
  (how-many (regexp-quote text) (point-min) (point-max)))

(defun t3-sending-test--arrive (session &rest fields)
  "Give SESSION a projection with FIELDS, as T3's stream does."
  (setf (t3-shell-session-projection session) (append fields '((thread . ((id . "t1"))))))
  (t3-shell--emit "projection" session)
  (t3-shell-rerender))

(defun t3-sending-test--user-row (id text)
  `((visibility . "local") (sourceThreadId . "t1") (sourceItemId . "i1")
    (item . ((id . "i1") (type . "user_message") (messageId . ,id) (text . ,text) (status . "completed")))))

(ert-deftest t3-shell-sending-shows-a-slow-send-once ()
  (t3-sending-test--with "t1"
    (t3-shell--set-input "Fix the *parser*")
    (t3-shell-send-input)
    (let* ((call (t3-sending-test--sent calls)) (id (alist-get 'messageId (nth 1 call))))
      (should (stringp id))
      ;; A fast send never shows it.
      (should-not (string-search "Sending…" (buffer-string)))
      (t3-sending-test--elapse timers t3-shell-sending--delay)
      (should (= 1 (t3-sending-test--count "Fix the *parser*")))
      (should (= 1 (t3-sending-test--count "Sending…")))
      (should (string-empty-p (t3-shell--input)))
      ;; T3 confirms before its row is here: the text stays.
      (funcall (nth 2 call) nil nil)
      (t3-shell-rerender)
      (should (= 1 (t3-sending-test--count "Sending…")))
      ;; Another message is not this one.
      (t3-sending-test--arrive session `(visibleTurnItems . (,(t3-sending-test--user-row "other" "Something else"))))
      (should (= 1 (t3-sending-test--count "Sending…")))
      (t3-sending-test--arrive session `(visibleTurnItems . (,(t3-sending-test--user-row id "Fix the *parser*"))))
      (should-not (string-search "Sending…" (buffer-string)))
      (should (= 1 (t3-sending-test--count "Fix the *parser*"))))))

(ert-deftest t3-shell-sending-row-before-the-reply ()
  "The row can come before the reply, and before the delay is over."
  (t3-sending-test--with "t1"
    (t3-shell--set-input "Quick")
    (t3-shell-send-input)
    (let* ((call (t3-sending-test--sent calls)) (id (alist-get 'messageId (nth 1 call))))
      (t3-sending-test--arrive session `(visibleTurnItems . (,(t3-sending-test--user-row id "Quick"))))
      (t3-sending-test--elapse timers t3-shell-sending--delay)
      (should-not (string-search "Sending…" (buffer-string)))
      (funcall (nth 2 call) nil nil)
      (t3-shell-rerender)
      (should-not (string-search "Sending…" (buffer-string)))
      (should (= 1 (t3-sending-test--count "Quick"))))))

(ert-deftest t3-shell-sending-failure-gives-the-text-back ()
  (t3-sending-test--with "t1"
    (t3-shell--set-input "Lost?")
    (t3-shell-send-input)
    (t3-sending-test--elapse timers t3-shell-sending--delay)
    (funcall (nth 2 (t3-sending-test--sent calls)) nil "no network")
    (should-not (string-search "Sending…" (buffer-string)))
    (should (equal "Lost?" (t3-shell--input)))
    (should (= 1 (t3-sending-test--count "Lost?")))))

(ert-deftest t3-shell-sending-delivered-prompt-does-not-come-back ()
  "T3 can have the prompt although the request for it timed out."
  (dolist (queued '(nil t))
    (t3-sending-test--with "t1"
      (t3-shell--set-input "Once")
      (if queued (t3-shell-queue-input) (t3-shell-send-input))
      (let* ((call (t3-sending-test--sent calls)) (id (alist-get 'messageId (nth 1 call))))
        (if queued
            (t3-sending-test--arrive session `(runs . (((id . "r2") (status . "queued") (ordinal . 2) (userMessageId . ,id))))
                                     `(messages . (((id . ,id) (text . "Once")))))
          (t3-sending-test--arrive session `(visibleTurnItems . (,(t3-sending-test--user-row id "Once")))))
        (funcall (nth 2 call) nil "T3 did not answer; an unacknowledged request may have run")
        (should (string-empty-p (t3-shell--input)))
        (should (= 0 t3-shell-compose--sending))
        (should-not (t3-shell-stash-entries))
        (should (= 1 (t3-sending-test--count "Once")))))))

(ert-deftest t3-shell-sending-delivered-from-the-compose-page ()
  (t3-sending-test--with "t1"
    (with-current-buffer (t3-shell-viewport-buffer shell)
      (t3-shell-viewport-reply)
      (insert "From the page")
      (t3-shell-viewport-compose-submit)
      (let ((call (t3-sending-test--sent calls)))
        (with-current-buffer shell
          (t3-sending-test--arrive session `(visibleTurnItems . (,(t3-sending-test--user-row (alist-get 'messageId (nth 1 call)) "From the page")))))
        (funcall (nth 2 call) nil "timed out")
        (t3-shell-viewport-reply)
        (should (equal "" (buffer-string)))))))

(ert-deftest t3-shell-sending-late-arrival-says-so ()
  (t3-sending-test--with "t1"
    (t3-shell--set-input "Lost?")
    (t3-shell-send-input)
    (let* ((call (t3-sending-test--sent calls)) (id (alist-get 'messageId (nth 1 call))) said)
      (funcall (nth 2 call) nil "timed out")
      (should (equal "Lost?" (t3-shell--input)))
      (should-not (t3-shell-sending-p session))
      (cl-letf (((symbol-function 'message) (lambda (format &rest args) (when format (push (apply #'format format args) said)))))
        (t3-sending-test--arrive session `(visibleTurnItems . (,(t3-sending-test--user-row id "Lost?")))))
      (should (seq-some (lambda (text) (string-search "did get this prompt" text)) said))
      ;; The text is the user's to keep or delete.
      (should (equal "Lost?" (t3-shell--input))))))

(ert-deftest t3-shell-sending-that-cannot-start-gives-the-text-back ()
  (dolist (thread '("t1" nil))
    (t3-sending-test--with thread
      (t3-shell--set-input "Keep me")
      (let ((t3-shell-compose-params-functions (list (lambda (_) (user-error "No")))))
        (should-error (t3-shell-send-input) :type 'user-error))
      (should-not (t3-sending-test--sent calls))
      (should (equal "Keep me" (t3-shell--input)))
      (should (= 0 t3-shell-compose--sending))
      (should-not (t3-shell-sending-p session))
      ;; It can go out again.
      (t3-shell-send-input)
      (should (equal "Keep me" (alist-get 'text (nth 1 (t3-sending-test--sent calls)))))))
  ;; As /side in a started thread.
  (t3-sending-test--with "t1"
    (t3-shell--set-input "/side keep this")
    (let ((t3-shell-compose-params-functions (list (lambda (_) (user-error "No")))))
      (should-error (t3-shell-send-input) :type 'user-error))
    (should-not (t3-sending-test--sent calls))
    (should (equal "/side keep this" (t3-shell--input)))
    (should (= 0 t3-shell-compose--sending))))

(ert-deftest t3-shell-sending-queued-prompt-becomes-its-card ()
  (t3-sending-test--with "t1"
    (setf (t3-shell-session-status session) 'working)
    (t3-shell--set-input "Later")
    (t3-shell-queue-input)
    (let* ((call (t3-sending-test--sent calls)) (id (alist-get 'messageId (nth 1 call))))
      (should (equal "queue" (alist-get 'mode (nth 1 call))))
      (t3-sending-test--elapse timers t3-shell-sending--delay)
      (should (= 1 (t3-sending-test--count "Sending…")))
      (t3-sending-test--arrive session `(runs . (((id . "r2") (status . "queued") (ordinal . 2) (userMessageId . ,id))))
                               `(messages . (((id . ,id) (text . "Later")))))
      (should-not (string-search "Sending…" (buffer-string)))
      (should (= 1 (t3-sending-test--count "Later"))))))

(ert-deftest t3-shell-sending-launch-and-files ()
  (t3-sending-test--with nil
    (t3-shell--set-input "Start here")
    (setq t3-shell-compose--files (list (list :path "/tmp/notes.txt" :mime "text/plain")))
    (t3-shell-send-input)
    (let ((call (t3-sending-test--sent calls)))
      (should (equal "launch" (car call)))
      (should (stringp (alist-get 'messageId (nth 1 call))))
      (t3-sending-test--elapse timers t3-shell-sending--delay)
      (should (= 1 (t3-sending-test--count "Start here")))
      (should (= 1 (t3-sending-test--count "◈ notes.txt")))
      (funcall (nth 2 call) '((threadId . "t1")) nil)
      (should (= 1 (t3-sending-test--count "Sending…")))
      (t3-sending-test--arrive session `(visibleTurnItems . (,(t3-sending-test--user-row (alist-get 'messageId (nth 1 call)) "Start here"))))
      (should-not (string-search "Sending…" (buffer-string)))
      (should (= 1 (t3-sending-test--count "Start here"))))))

(ert-deftest t3-shell-sending-side-chat ()
  (t3-sending-test--with nil
    (let ((parent (t3-shell--session-buffer (t3-shell-make-session env "parent" nil))))
      (setf (t3-shell-session-draft session) '(:project-id "p1" :side-parent "parent"))
      (t3-shell--set-input "On the side")
      (t3-shell-send-input)
      (let ((call (t3-sending-test--sent calls)))
        (should (equal "side-chat-create" (car call)))
        (should (stringp (alist-get 'messageId (nth 1 call))))
        (t3-sending-test--elapse timers t3-shell-sending--delay)
        (should (= 1 (t3-sending-test--count "On the side")))
        (should (= 1 (t3-sending-test--count "Sending…"))))
      (kill-buffer parent))))

(ert-deftest t3-shell-sending-does-not-stay-forever ()
  "A message that T3 took but never shows goes after a while."
  (t3-sending-test--with "t1"
    (t3-shell--set-input "/compact")
    (t3-shell-send-input)
    (t3-sending-test--elapse timers t3-shell-sending--delay)
    (funcall (nth 2 (t3-sending-test--sent calls)) nil nil)
    (should (= 1 (t3-sending-test--count "Sending…")))
    (t3-sending-test--elapse timers t3-shell-sending--patience)
    (should-not (string-search "Sending…" (buffer-string)))
    (should (string-empty-p (t3-shell--input)))))

(ert-deftest t3-shell-sending-from-the-compose-page ()
  (t3-sending-test--with "t1"
    (with-current-buffer (t3-shell-viewport-buffer shell)
      (t3-shell-viewport-reply)
      (insert "From the page")
      (t3-shell-viewport-compose-submit)
      (should (derived-mode-p 't3-shell-viewport-view-mode))
      (t3-sending-test--elapse timers t3-shell-sending--delay)
      (should (= 1 (t3-sending-test--count "From the page")))
      (should (= 1 (t3-sending-test--count "Sending…")))
      (let ((id (alist-get 'messageId (nth 1 (t3-sending-test--sent calls)))))
        (with-current-buffer shell
          (t3-sending-test--arrive session `(visibleTurnItems . (,(t3-sending-test--user-row id "From the page")))))
        (t3-shell-viewport--render)
        (should-not (string-search "Sending…" (buffer-string)))
        (should (= 1 (t3-sending-test--count "From the page")))))))

(provide 't3-shell-sending-unit)
;;; t3-shell-sending-unit.el ends here
