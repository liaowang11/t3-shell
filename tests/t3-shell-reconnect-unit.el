;;; t3-shell-reconnect-unit.el --- Unit tests for T3 Shell across a dropped connection -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-reconnect-unit.el -f ert-run-tests-batch-and-exit
;; The stock scenario is tests/stock/shell-reconnect.el.
(require 'ert)
(require 't3-shell)

(defmacro t3-shell-reconnect-unit--recording (calls &rest body)
  "Run BODY with `t3-shell-request' stubbed; push (METHOD . PARAMS) onto CALLS."
  (declare (indent 1))
  `(cl-letf (((symbol-function 't3-shell-request)
              (lambda (_env method params &optional _callback _timeout) (push (cons method params) ,calls) 1))
             ((symbol-function 't3-shell-refresh-rows) #'ignore))
     ,@body))

(defun t3-shell-reconnect-unit--shell (state)
  "A launched thread's shell on an environment in STATE."
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:1" :name "unit" :state state :id "e1"))
         (session (t3-shell-make-session env "t1")))
    (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (title . "Unit"))) (visibleTurnItems))
          (t3-shell-session-opened session) t)
    (t3-shell--session-buffer session)))

;; Stock's composer refuses a send while the environment is not connected and keeps the draft
;; ("Not connected: message not sent"); the prompt must not be taken out of the input.
(ert-deftest t3-shell-reconnect-send-while-disconnected-keeps-prompt ()
  (let ((buffer (t3-shell-reconnect-unit--shell 'disconnected)) calls)
    (unwind-protect
        (with-current-buffer buffer
          (t3-shell--set-input "typed while offline")
          (t3-shell-reconnect-unit--recording calls
            (should (string-match-p "not connected"
                                    (cadr (should-error (t3-shell-send-input) :type 'user-error)))))
          (should (equal "typed while offline" (string-trim (t3-shell--input))))
          (should (zerop t3-shell-compose--sending))
          (should-not calls))
      (let ((kill-buffer-query-functions nil)) (kill-buffer buffer)))))

;; A restarted helper has no subscriptions, so the shell must reopen its thread when the
;; environment comes back; otherwise the transcript stays stale and sends say "not open".
(ert-deftest t3-shell-reconnect-reopens-open-threads ()
  (let* ((buffer (t3-shell-reconnect-unit--shell 'connected))
         (session (buffer-local-value 't3-shell--session buffer))
         calls)
    (unwind-protect
        (t3-shell-reconnect-unit--recording calls
          (t3-shell--on-state (t3-shell-session-env session))
          (should (equal '(("open" (threadId . "t1") (keep . t))) calls))
          ;; Not again while that open is in flight (the state hook runs twice per connect).
          (setq calls nil)
          (t3-shell--on-state (t3-shell-session-env session))
          (should-not (assoc "open" calls)))
      (let ((kill-buffer-query-functions nil)) (kill-buffer buffer)))))

(ert-deftest t3-shell-reconnect-skips-drafts-and-disconnects ()
  (let* ((buffer (t3-shell-reconnect-unit--shell 'disconnected))
         (session (buffer-local-value 't3-shell--session buffer))
         (env (t3-shell-session-env session))
         (draft (t3-shell--session-buffer (t3-shell-make-session env nil)))
         calls)
    (unwind-protect
        (t3-shell-reconnect-unit--recording calls
          (t3-shell--on-state env)
          (should-not calls)
          (setf (t3-shell-env-state env) 'connected
                (t3-shell-session-opened session) nil)
          (t3-shell--on-state env)
          (should-not (assoc "open" calls)))
      (let ((kill-buffer-query-functions nil)) (kill-buffer buffer) (kill-buffer draft)))))

;; When the server goes away, the helper may report the kept thread's stream failed just before
;; the socket drops.  That thread is not gone: the connection line explains the outage, and the
;; thread reopens when the environment is back.  A deleted thread stays failed.
(ert-deftest t3-shell-reconnect-reopens-a-thread-lost-with-the-socket ()
  (let* ((buffer (t3-shell-reconnect-unit--shell 'connected))
         (session (buffer-local-value 't3-shell--session buffer))
         (env (t3-shell-session-env session))
         calls)
    (unwind-protect
        (t3-shell-reconnect-unit--recording calls
          (t3-shell--on-event env '((event . "thread-failed") (threadId . "t1")
                                    (message . "Could not synchronize the T3 thread projection.")))
          (should (t3-shell-session-failure session))
          (setf (t3-shell-env-state env) 'disconnected)
          (t3-shell--on-state env)
          (should-not (t3-shell-session-failure session))
          (should-not calls)
          (setf (t3-shell-env-state env) 'connected)
          (t3-shell--on-state env)
          (should (equal '(("open" (threadId . "t1") (keep . t))) calls))
          ;; A deleted thread is not reopened.
          (setq calls nil)
          (setf (t3-shell-session-opening session) nil)
          (t3-shell--on-event env '((event . "thread-deleted") (threadId . "t1")))
          (setf (t3-shell-env-state env) 'disconnected)
          (t3-shell--on-state env)
          (should (t3-shell-session-failure session))
          (setf (t3-shell-env-state env) 'connected)
          (t3-shell--on-state env)
          (should-not (assoc "open" calls)))
      (let ((kill-buffer-query-functions nil)) (kill-buffer buffer)))))

;; Client: a wanted environment that drops schedules its own reconnect, backing off.
(ert-deftest t3-shell-reconnect-client-schedules-and-backs-off ()
  (let ((env (t3-shell-env--make :url "http://127.0.0.1:1" :state 'connected :wanted t))
        (t3-shell-reconnect-delays '(1 2 5))
        (t3-shell-client-state-functions nil)
        scheduled)
    (cl-letf (((symbol-function 'run-at-time)
               (lambda (delay _repeat _fn) (push delay scheduled) (timer-create))))
      (t3-shell--set-state env 'disconnected "gone")
      (should (equal '(1) scheduled))
      (should (= 1 (t3-shell-env-attempt env)))
      ;; A second drop while one is scheduled does not stack another.
      (t3-shell--set-state env 'connecting)
      (t3-shell--set-state env 'disconnected "gone")
      (should (equal '(1) scheduled))
      (setf (t3-shell-env-reconnect-timer env) nil)
      (t3-shell--set-state env 'connecting)
      (t3-shell--set-state env 'disconnected "gone")
      (should (equal '(2 1) scheduled))
      ;; Connecting resets the backoff.
      (t3-shell--set-state env 'connected)
      (should (zerop (t3-shell-env-attempt env))))))

(ert-deftest t3-shell-reconnect-client-unwanted-stays-down ()
  (let ((env (t3-shell-env--make :url "http://127.0.0.1:1" :state 'connected :wanted nil))
        (t3-shell-client-state-functions nil))
    (cl-letf (((symbol-function 'run-at-time) (lambda (&rest _) (error "Scheduled a reconnect"))))
      (t3-shell--set-state env 'disconnected "gone")
      (should-not (t3-shell-env-reconnect-timer env)))))

;; Stock's "Retry now": skip the backoff wait and connect at once.
(ert-deftest t3-shell-reconnect-now-skips-the-wait ()
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:1" :state 'disconnected :wanted t))
         (timer (run-at-time 3600 nil #'ignore))
         connects)
    (puthash (t3-shell-env-url env) env t3-shell--environments)
    (puthash (t3-shell-env-url env) "token" t3-shell--tokens)
    (setf (t3-shell-env-reconnect-timer env) timer)
    (unwind-protect
        (cl-letf (((symbol-function 't3-shell--connect) (lambda (e _callback) (push e connects)))
                ((symbol-function 't3-shell--probe-server) (lambda (&rest _) nil)))
          (t3-shell-reconnect-now env)
          (should (equal (list env) connects))
          (should-not (t3-shell-env-reconnect-timer env))
          (should-not (memq timer timer-list))
          (setf (t3-shell-env-state env) 'connecting)
          (should-error (t3-shell-reconnect-now env) :type 'user-error)
          (setf (t3-shell-env-state env) 'connected)
          (should-error (t3-shell-reconnect-now env) :type 'user-error)
          (should (= 1 (length connects))))
      (cancel-timer timer)
      (remhash (t3-shell-env-url env) t3-shell--environments)
      (remhash (t3-shell-env-url env) t3-shell--tokens))))

(defmacro t3-shell-reconnect-unit--client (env &rest body)
  "Run BODY with ENV registered, and no session listeners or timers left over."
  (declare (indent 1))
  `(let ((t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell--tokens (make-hash-table :test #'equal))
         (t3-shell-client-state-functions nil))
     (puthash (t3-shell-env-url ,env) ,env t3-shell--environments)
     (puthash (t3-shell-env-url ,env) "tok" t3-shell--tokens)
     (unwind-protect (progn ,@body)
       (t3-shell--cancel-reconnect ,env))))

;; The helper refuses the first of two overlapping connects; that reply is not about the second.
(ert-deftest t3-shell-reconnect-client-ignores-a-superseded-attempt ()
  (let ((env (t3-shell-env--make :url "http://127.0.0.1:1" :state 'disconnected :wanted t)) connects settled)
    (t3-shell-reconnect-unit--client env
      (cl-letf (((symbol-function 't3-shell--start-helper) #'ignore)
                ((symbol-function 't3-shell-request)
                 (lambda (_env method _params &optional callback _timeout)
                   (when (equal method "connect") (push callback connects)))))
        (t3-shell--connect env (lambda (_env failure) (push (list 'first failure) settled)))
        (t3-shell--connect env (lambda (e failure) (push (list 'second (and e t) failure) settled)))
        (funcall (cadr connects) nil "The connection attempt was superseded.")
        (should (equal '((first "The connection attempt was superseded.")) settled))
        (should (eq 'connecting (t3-shell-env-state env)))
        (should (t3-shell-env-handshake-in-flight env))
        (should-not (t3-shell-env-reconnect-timer env))
        (funcall (car connects) '((environmentId . "e1")) nil)
        (should (equal '(second t nil) (car settled)))
        (should-not (t3-shell-env-handshake-in-flight env))))))
