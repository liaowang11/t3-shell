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
        (cl-letf (((symbol-function 't3-shell--connect) (lambda (e _callback) (push e connects))))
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

(provide 't3-shell-reconnect-unit)
;;; t3-shell-reconnect-unit.el ends here

;; A draft belongs to the T3 environment it was opened on.  If a different server answers
;; at the same URL after a reconnect, launching must not create the thread there.
(ert-deftest t3-shell-reconnect-draft-refuses-a-replaced-environment ()
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:1" :name "unit" :state 'connected :id "e1"))
         (session (t3-shell-make-session env nil '(:project-id "p1")))
         (buffer (t3-shell--session-buffer session))
         calls)
    (unwind-protect
        (with-current-buffer buffer
          (setf (t3-shell-env-id env) "e2")
          (t3-shell--set-input "not for the replacement")
          (t3-shell-reconnect-unit--recording calls
            (should (string-match-p "different T3 environment"
                                    (cadr (should-error (t3-shell-send-input) :type 'user-error)))))
          (should (equal "not for the replacement" (string-trim (t3-shell--input))))
          (should-not (assoc "launch" calls)))
      (let ((kill-buffer-query-functions nil)) (kill-buffer buffer)))))

(ert-deftest t3-shell-environments-keep-connection-order ()
  ;; Lists (switcher, recall, pickers) show servers in the order they were first connected,
  ;; which for `t3-shell-servers' is the configured order.
  (let ((t3-shell--environments (make-hash-table :test #'equal)))
    (dolist (url '("http://a" "http://b" "http://c"))
      (puthash url (t3-shell-env--make :url url) t3-shell--environments))
    (should (equal '("http://a" "http://b" "http://c") (mapcar #'t3-shell-env-url (t3-shell-environments))))))

(ert-deftest t3-shell-reconnect-deduplicates-connect-handshake-and-reopens ()
  (let* ((t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell--tokens (make-hash-table :test #'equal))
         (t3-shell--rows (make-hash-table :test #'equal))
         (t3-shell--row-order (make-hash-table :test #'equal))
         (t3-shell--projects (make-hash-table :test #'equal))
         (t3-shell--projects-loaded (make-hash-table :test #'equal))
         (t3-shell--last-env-ids (make-hash-table :test #'equal))
         (t3-shell--refreshed-generation (make-hash-table :test #'equal))
         (t3-shell--sessions nil)
         (t3-shell-rows-changed-hook nil)
         (env (t3-shell-env--make :url "http://127.0.0.1:1" :name "unit" :state 'disconnected :id "e1"))
         (s1 (t3-shell-make-session env "t1"))
         (b1 (t3-shell--session-buffer s1))
         (s-child (t3-shell-make-session env "t-child"))
         (refresh-count 0)
         requests connect-cb)
    (setf (t3-shell-session-opened s1) t
          (t3-shell-session-opened s-child) t)
    (puthash (t3-shell-env-url env) env t3-shell--environments)
    (puthash (t3-shell-env-url env) "tok" t3-shell--tokens)
    (unwind-protect
        (cl-letf (((symbol-function 't3-shell--start-helper) #'ignore)
                  ((symbol-function 't3-shell-refresh-rows) (lambda (_e &optional _cb) (cl-incf refresh-count)))
                  ((symbol-function 't3-shell-request)
                   (lambda (_e method params &optional cb _t)
                     (push (list method params cb) requests)
                     (when (equal method "connect") (setq connect-cb cb)))))
          (t3-shell--connect env nil)
          ;; Pre-handshake `connected' frame must not trigger premature refresh or open.
          (t3-shell--dispatch env '((event . "connection") (state . "connected")))
          (should (zerop refresh-count))
          (should-not (seq-some (lambda (r) (equal (car r) "open")) requests))
          ;; Now the `connect' RPC settles and runs hooks once.
          (funcall connect-cb '((environmentId . "e1")) nil)
          (should (= 1 refresh-count))
          (let ((opens (seq-filter (lambda (r) (equal (car r) "open")) requests)))
            (should (= 2 (length opens)))
            (let ((open-child (seq-find (lambda (r) (equal "t-child" (alist-get 'threadId (cadr r)))) opens))
                  (open-live (seq-find (lambda (r) (equal "t1" (alist-get 'threadId (cadr r)))) opens)))
              (should (eq :false (alist-get 'focus (cadr open-child))))
              (should-not (assq 'focus (cadr open-live)))))
          ;; Second state notification in the same generation does not repeat refresh or open.
          (setq requests nil)
          (t3-shell--on-state env)
          (should (= 1 refresh-count))
          (should-not (seq-some (lambda (r) (equal (car r) "open")) requests)))
      (let ((kill-buffer-query-functions nil)) (kill-buffer b1)))))

(ert-deftest t3-shell-reconnect-invalidates-launched-session-on-replaced-env ()
  (let* ((t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell--rows (make-hash-table :test #'equal))
         (t3-shell--row-order (make-hash-table :test #'equal))
         (t3-shell--projects (make-hash-table :test #'equal))
         (t3-shell--projects-loaded (make-hash-table :test #'equal))
         (t3-shell--last-env-ids (make-hash-table :test #'equal))
         (t3-shell--refreshed-generation (make-hash-table :test #'equal))
         (t3-shell--sessions nil)
         (t3-shell-rows-changed-hook nil)
         (env (t3-shell-env--make :url "http://127.0.0.1:1" :name "unit" :state 'connected :id "e1"))
         (session (t3-shell-make-session env "t1"))
         (buffer (t3-shell--session-buffer session))
         calls)
    (setf (t3-shell-session-opened session) t)
    (puthash (t3-shell-env-url env) "e1" t3-shell--last-env-ids)
    (puthash "old-t" '((id . "old-t")) (t3-shell-rows env))
    (unwind-protect
        (t3-shell-reconnect-unit--recording calls
          (setf (t3-shell-env-state env) 'disconnected)
          (t3-shell--on-state env)
          (setf (t3-shell-env-state env) 'connected
                (t3-shell-env-id env) "e2")
          (t3-shell--on-state env)
          (should-not (gethash "old-t" (t3-shell-rows env)))
          (should-not (assoc "open" calls))
          (should-not (t3-shell-session-opened session))
          (should (string-match-p "different T3 environment" (t3-shell-session-failure session)))
          (should-error (t3-shell-session-call session "send" '((text . "hi"))) :type 'user-error))
      (let ((kill-buffer-query-functions nil)) (kill-buffer buffer)))))

(ert-deftest t3-shell-reconnect-stops-retrying-on-auth-failure ()
  (let ((t3-shell-client-state-functions nil)
        (t3-shell--tokens (make-hash-table :test #'equal))
        scheduled)
    (cl-letf (((symbol-function 'run-at-time)
               (lambda (delay _repeat _fn) (push delay scheduled) (timer-create))))
      ;; Case A: static token -> stops immediately.
      (let ((env (t3-shell-env--make :url "http://127.0.0.1:1" :state 'connected :wanted t)))
        (puthash "http://127.0.0.1:1" "bad" t3-shell--tokens)
        (t3-shell--set-state env 'disconnected "T3 rejected credential" "auth")
        (should-not scheduled)
        (should (t3-shell-env-auth-failed env))
        (should-not (t3-shell-env-wanted env)))
      ;; Case B: dynamic token returning the exact same token -> stops without scheduling.
      (let ((env (t3-shell-env--make :url "http://127.0.0.1:2" :state 'connected :wanted t
                                     :token-source (list :token (lambda () "same")))))
        (puthash "http://127.0.0.1:2" "same" t3-shell--tokens)
        (t3-shell--set-state env 'disconnected "T3 rejected the session credential." "auth")
        (should-not scheduled)
        (should (t3-shell-env-auth-failed env)))
      ;; Case C: dynamic token returning a new token -> schedules one retry only.
      (let* ((count 0)
             (env (t3-shell-env--make :url "http://127.0.0.1:3" :state 'connected :wanted t
                                      :token-source (list :token (lambda ()
                                                                   (cl-incf count)
                                                                   (if (= count 1) "fresh-2" "fresh-2"))))))
        (puthash "http://127.0.0.1:3" "stale-1" t3-shell--tokens)
        (t3-shell--set-state env 'disconnected "T3 rejected the session credential." "auth")
        (should (= 1 (length scheduled)))
        (should (equal "fresh-2" (t3-shell-env-token env)))
        (setf (t3-shell-env-reconnect-timer env) nil)
        (t3-shell--set-state env 'disconnected "T3 rejected the session credential." "auth")
        (should (= 1 (length scheduled)))
        (should-not (t3-shell-env-wanted env))))))

(ert-deftest t3-shell-client-update-token-and-auth-source ()
  (let* ((t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell--tokens (make-hash-table :test #'equal))
         (env (t3-shell-env--make :url "https://t3.example.com:3773" :state 'connected :auth-failed t))
         requests)
    (puthash (t3-shell-env-url env) env t3-shell--environments)
    (puthash (t3-shell-env-url env) "old" t3-shell--tokens)
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (_e method params &optional cb _t)
                 (push (cons method params) requests)
                 (when cb (funcall cb '((updated . t)) nil)))))
      (t3-shell-update-token env "new-tok")
      (should (equal "new-tok" (t3-shell-env-token env)))
      (should-not (t3-shell-env-auth-failed env))
      (should (equal '(("set-token" (token . "new-tok"))) requests)))
    ;; Opt-in auth-source lookup: ignored when nil, queried when t.
    (cl-letf (((symbol-function 'auth-source-search)
               (lambda (&rest _) (list (list :secret (lambda () "from-auth-source")))))
              ((symbol-function 'read-passwd)
               (lambda (&rest _) "from-prompt")))
      (let ((t3-shell-use-auth-source nil))
        (should (equal "from-prompt"
                       (t3-shell--server-token '(:url "https://t3.example.com:3773")))))
      (let ((t3-shell-use-auth-source t))
        (should (equal "from-auth-source"
                       (t3-shell--server-token '(:url "https://t3.example.com:3773"))))))))

;; Empty / whitespace tokens must fail before mutating state or starting a helper.
(ert-deftest t3-shell-client-rejects-empty-token ()
  (let* ((t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell--tokens (make-hash-table :test #'equal))
         (started nil))
    (cl-letf (((symbol-function 't3-shell--connect)
               (lambda (&rest _) (setq started t))))
      (should-error (t3-shell-connect "http://127.0.0.1:1" "") :type 'user-error)
      (should-error (t3-shell-connect "http://127.0.0.1:1" "  \n") :type 'user-error)
      (should-error (t3-shell-connect "http://127.0.0.1:1" nil) :type 'user-error)
      (should-not started)
      (should (zerop (hash-table-count t3-shell--environments)))
      (should (zerop (hash-table-count t3-shell--tokens)))
      (let ((env (t3-shell-env--make :url "http://127.0.0.1:2" :state 'disconnected :wanted nil)))
        (puthash (t3-shell-env-url env) env t3-shell--environments)
        (puthash (t3-shell-env-url env) "old" t3-shell--tokens)
        (should-error (t3-shell-connect (t3-shell-env-url env) "") :type 'user-error)
        (should-error (t3-shell-update-token env "") :type 'user-error)
        (should-error (t3-shell-update-token env "   ") :type 'user-error)
        (should-not started)
        (should-not (t3-shell-env-wanted env))
        (should (equal "old" (t3-shell-env-token env)))))))
