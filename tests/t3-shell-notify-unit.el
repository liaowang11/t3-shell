;;; t3-shell-notify-unit.el --- News about threads out of sight -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-notify-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)
(require 't3-shell-notify)

(defun t3-notify--row (id status &rest fields)
  "A row for thread ID in STATUS (a T3 run status, or `approval' or `question')."
  (append fields
          (pcase status
            ('approval '((status . "running") (pendingRuntimeRequest . ((id . "r1") (kind . "command")))))
            ('question '((status . "running") (pendingRuntimeRequest . ((id . "r1") (kind . "user_input")))))
            (_ `((status . ,status))))
          `((id . ,id) (title . ,(concat "Thread " id)) (latestRunId . "run") (shelf . "active"))))

(defmacro t3-notify--with (&rest body)
  "Run BODY with two connected hosts HOME and WORK.
SAID collects what is reported when (flush) ends a burst."
  (declare (indent 0))
  `(save-window-excursion
     (let* ((t3-shell--environments (make-hash-table :test #'equal)) (t3-shell--rows (make-hash-table :test #'equal))
            (t3-shell--row-order (make-hash-table :test #'equal)) (t3-shell--sessions nil)
            (t3-shell--thread-statuses (make-hash-table :test #'eq)) (t3-shell-rows-changed-hook nil)
            (t3-shell-client-state-functions '(t3-shell--on-state))
            (t3-shell-notify--pending nil) (t3-shell-notify--timer nil) said
            (t3-shell-notify-function (lambda (text _changes) (push text said)))
            (home (t3-shell-env--make :url "https://home.invalid" :id "home" :name "home" :state 'connected))
            (work (t3-shell-env--make :url "https://work.invalid" :id "work" :name "work" :state 'disconnected)))
       (dolist (env (list home work)) (puthash (t3-shell-env-url env) env t3-shell--environments))
       (cl-flet ((rows (env &rest rows) (t3-shell--apply-rows env rows))
                 (flush () (when t3-shell-notify--timer (timer-event-handler t3-shell-notify--timer))
                        (prog1 (nreverse said) (setq said nil))))
         (ignore #'rows #'flush)
         (cl-letf (((symbol-function 't3-shell-request) #'ignore))
           (unwind-protect (progn ,@body)
             (when (timerp t3-shell-notify--timer) (cancel-timer t3-shell-notify--timer))
             (dolist (session t3-shell--sessions)
               (when (t3-shell-session-live-p session)
                 (let (kill-buffer-query-functions) (kill-buffer (t3-shell-session-buffer session)))))))))))

(ert-deftest t3-shell-notify-says-what-each-thread-needs ()
  (t3-notify--with
    (rows home (t3-notify--row "a" "running") (t3-notify--row "b" "running") (t3-notify--row "c" "running")
          (t3-notify--row "d" "running"))
    ;; The first sight of a thread is not news.
    (should-not (flush))
    (rows home (t3-notify--row "a" "completed") (t3-notify--row "b" 'approval)
          (t3-notify--row "c" "failed" '(lastErrorClass . "usage_limit")) (t3-notify--row "d" 'question))
    ;; One line for a burst, first those that wait.
    (should (equal '("T3: Thread b needs approval · Thread d needs an answer · Thread a finished · 1 more") (flush)))
    (rows home (t3-notify--row "a" "completed") (t3-notify--row "b" 'approval))
    (should-not (flush))
    ;; Answered elsewhere before the line was due.
    (rows home (t3-notify--row "a" "running") (t3-notify--row "b" "running"))
    (rows home (t3-notify--row "a" 'approval) (t3-notify--row "b" "running"))
    (rows home (t3-notify--row "a" "running") (t3-notify--row "b" "running"))
    (should-not (flush))))

(ert-deftest t3-shell-notify-says-that-a-guest-wrote ()
  (t3-notify--with
    (let ((ended '(latestRunCompletedAt . "2026-12-08T01:00:00.000Z")) (asks '(pendingGuestMessageCount . 1)))
      (rows home (t3-notify--row "a" "completed" ended) (t3-notify--row "b" "running"))
      (rows home (t3-notify--row "a" "completed" ended asks) (t3-notify--row "b" "running" asks))
      (should (equal '("T3: Thread a has a message from a guest · Thread b has a message from a guest") (flush)))
      ;; Its turn ended before: dismissing the message is no news.
      (rows home (t3-notify--row "a" "completed" ended) (t3-notify--row "b" 'approval asks))
      (should (equal '("T3: Thread b needs approval") (flush)))
      ;; Sent: the turn that answers the guest is reported as any other.
      (rows home (t3-notify--row "a" "completed" ended asks))
      (flush)
      (rows home (t3-notify--row "a" "running" ended))
      (rows home (t3-notify--row "a" "completed" '(latestRunCompletedAt . "2026-12-08T02:00:00.000Z")))
      (should (equal '("T3: Thread a finished") (flush))))))

(ert-deftest t3-shell-notify-says-that-a-guest-wrote-again ()
  (t3-notify--with
    (cl-flet ((wait (count) (rows home (t3-notify--row "a" "running" `(pendingGuestMessageCount . ,count))) (flush)))
      (wait 0)
      (should (wait 1))
      (should (equal '("T3: Thread a has a message from a guest") (wait 2)))
      (dolist (count '(2 1 0)) (should-not (wait count))))))

(ert-deftest t3-shell-notify-tells-a-turn-from-a-guest ()
  (t3-notify--with
    (let ((ended '(latestRunCompletedAt . "2026-12-08T01:00:00.000Z")) (asks '(pendingGuestMessageCount . 1)))
      (rows home (t3-notify--row "a" "running") (t3-notify--row "b" "completed" ended))
      (rows home (t3-notify--row "a" "running" asks) (t3-notify--row "b" "completed" ended asks))
      ;; Another client dismisses it before the line is due.
      (rows home (t3-notify--row "a" "running" asks) (t3-notify--row "b" "completed" ended))
      (should (equal '("T3: Thread a has a message from a guest") (flush)))
      ;; The turn fails while the message waits, and is reported once.
      (rows home (t3-notify--row "a" "failed" ended asks))
      (should (equal '("T3: Thread a failed") (flush)))
      (rows home (t3-notify--row "a" "failed" ended))
      (should-not (flush))
      ;; Both at once are two things to know.
      (rows home (t3-notify--row "a" "running" ended))
      (flush)
      (rows home (t3-notify--row "a" "completed" '(latestRunCompletedAt . "2026-12-08T03:00:00.000Z") asks))
      (should (equal '("T3: Thread a has a message from a guest · Thread a finished") (flush))))))

(ert-deftest t3-shell-notify-reports-a-directly-following-request-or-turn ()
  (t3-notify--with
    (rows home (t3-notify--row "a" 'approval) (t3-notify--row "b" "completed" '(latestRunCompletedAt . "2026-01-01T00:00:01.000Z")))
    (rows home '((id . "a") (title . "Thread a") (status . "running") (pendingRuntimeRequest . ((id . "r2") (kind . "command"))))
          (t3-notify--row "b" "completed" '(latestRunCompletedAt . "2026-01-01T00:00:09.000Z")))
    (should (equal '("T3: Thread a needs approval · Thread b finished") (flush)))
    ;; A rewind makes an older turn the latest one again.
    (rows home (t3-notify--row "b" "completed" '(latestRunCompletedAt . "2026-01-01T00:00:01.000Z")))
    (should-not (flush))))

(ert-deftest t3-shell-notify-skips-quiet-threads-and-children ()
  (t3-notify--with
    (let ((child '(lineage . ((relationshipToParent . "subagent") (parentThreadId . "p")))))
      (rows home (t3-notify--row "s" "running") (t3-notify--row "z" "running") (t3-notify--row "o" "running")
            (t3-notify--row "p" "running") (t3-notify--row "k" "running" child) (t3-notify--row "m" "running"))
      (rows home (t3-notify--row "s" "completed" '(shelf . "settled")) (t3-notify--row "z" 'approval '(shelf . "snoozed"))
            ;; The user stopped this one.
            (t3-notify--row "o" "interrupted")
            ;; What a child asks is its parent's news.
            (t3-notify--row "p" "running" '(attention . "approval")) (t3-notify--row "k" 'approval child)
            (t3-notify--row "m" "completed" '(pendingBackgroundTasks . (((id . "t"))))))
      (should (equal '("T3: Thread p needs approval · Thread m finished; background work goes on") (flush)))
      ;; The turn was already reported.
      (rows home (t3-notify--row "m" "completed"))
      (should-not (flush)))))

(ert-deftest t3-shell-notify-reports-an-outage-once-and-names-the-host ()
  (t3-notify--with
    (rows home (t3-notify--row "a" "running"))
    (setf (t3-shell-env-state home) 'disconnected)
    (run-hook-with-args 't3-shell-client-state-functions home)
    (should-not (flush))
    (setf (t3-shell-env-state home) 'connected (t3-shell-env-state work) 'connected)
    (dotimes (_ 2) (rows home (t3-notify--row "a" "completed")))
    (should (equal '("T3: Thread a @ home finished") (flush)))
    ;; Another environment at that address has other threads.
    (puthash (t3-shell-env-url home) "home" t3-shell--last-env-ids)
    (setf (t3-shell-env-id home) "replaced")
    (run-hook-with-args 't3-shell-client-state-functions home)
    (rows home (t3-notify--row "a" "failed"))
    (should-not (flush))))

(ert-deftest t3-shell-notify-skips-a-thread-on-screen ()
  (t3-notify--with
    (rows home (t3-notify--row "a" "running") (t3-notify--row "b" "running"))
    (let* ((session (t3-shell-make-session home "a")) (shell (t3-shell--session-buffer session)) (focus t))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) focus)))
        (switch-to-buffer "*scratch*")
        (switch-to-buffer-other-window shell)
        (other-window 1)
        (rows home (t3-notify--row "a" 'approval) (t3-notify--row "b" "running"))
        (should-not (flush))
        ;; Emacs is in the background: it is not seen.
        (setq focus nil)
        (rows home (t3-notify--row "a" "completed") (t3-notify--row "b" "running"))
        (should (equal '("T3: Thread a finished") (flush)))
        ;; The viewport shows it as well; so does looking at it before the line is due.
        (delete-other-windows (get-buffer-window "*scratch*"))
        (rows home (t3-notify--row "a" "failed"))
        (setq focus t)
        (switch-to-buffer (with-current-buffer shell (t3-shell-viewport-view)))
        (should-not (flush))))))

(ert-deftest t3-shell-notify-echo-waits-for-the-prompt-to-end ()
  (t3-notify--with
    (let ((t3-shell-notify-function #'t3-shell-notify-echo) (busy t) messages)
      (rows home (t3-notify--row "a" "running" '(title . "100% done\nnow")))
      (rows home (t3-notify--row "a" 'approval '(title . "100% done\nnow")))
      (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (push (apply #'format fmt args) messages)))
                ((symbol-function 'active-minibuffer-window) (lambda () busy)))
        (flush)
        (should-not messages)
        (setq busy nil)
        (let ((isearch-mode t)) (flush))
        (should-not messages)
        (flush)
        (should (equal '("T3: 100% done now needs approval") messages))
        ;; Off.
        (setq t3-shell-notify-function nil)
        (rows home (t3-notify--row "a" "completed"))
        (should-not t3-shell-notify--timer)))))

(ert-deftest t3-shell-notify-desktop-passes-text-as-data ()
  (let ((system-type 'darwin) (real-featurep (symbol-function 'featurep)) (text "T3: \" & (do shell script \"x\") finished") call said)
    (cl-letf (((symbol-function 'featurep) (lambda (feature &rest args)
                                             (and (not (eq feature 'dbusbind)) (apply real-featurep feature args))))
              ((symbol-function 'executable-find) (lambda (name &rest _) name))
              ((symbol-function 'call-process) (lambda (&rest args) (setq call args) nil))
              ((symbol-function 'message) (lambda (_ said-text) (setq said said-text))))
      (t3-shell-notify-desktop text)
      (should (equal "osascript" (car call)))
      (should (equal (list "--" text) (last call 2)))
      (should-not (string-search "do shell" (string-join (seq-filter #'stringp (butlast call)) " ")))
      (should-not said)
      ;; Nothing to notify with: still say it.
      (let ((system-type 'gnu/linux)) (t3-shell-notify-desktop text))
      (should (equal text said)))))
