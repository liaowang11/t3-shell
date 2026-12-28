;;; t3-shell-terminal-unit.el --- Ghostel T3 PTY bridge and shell fallback -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell-tools)
(require 't3-shell-actions)

(defmacro t3-terminal-test--with-stubs (env session &rest body)
  "Run BODY with mocked Ghostel primitives and RPC recorder RPC-CALLS."
  (declare (indent 2))
  `(let* ((t3-shell-terminal--views (make-hash-table :test #'equal))
          (t3-shell-terminal--counter 0)
          (t3-shell-terminal-backend 'auto)
          (t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell--sessions (list ,session))
          (t3-shell-remote-file-name-function nil)
          ghostel-log
          rpc-calls
          shell-calls)
     (puthash (t3-shell-env-url ,env) ,env t3-shell--environments)
     (cl-letf (((symbol-function 'require)
                (let ((orig (symbol-function 'require)))
                  (lambda (feature &optional filename noerror)
                    (if (eq feature 'ghostel) t (funcall orig feature filename noerror)))))
               ((symbol-function 'ghostel--new) #'ignore)
               ((symbol-function 'ghostel-window-size) (lambda () '(100 . 30)))
               ((symbol-function 'ghostel-make-terminal)
                (lambda (buf-or-name &rest args)
                  (let ((buf (get-buffer-create buf-or-name)))
                    (push (list 'make (buffer-name buf) (plist-get args :size)) ghostel-log)
                    (with-current-buffer buf
                      (kill-all-local-variables)
                      (setq-local t3-terminal-test--send (plist-get args :send))
                      (setq-local t3-terminal-test--resize (plist-get args :resize))
                      (setq-local t3-terminal-test--ended nil))
                    buf)))
               ((symbol-function 'ghostel-write-output)
                (lambda (bytes &optional no-reply)
                  (push (list 'write bytes no-reply (multibyte-string-p bytes)) ghostel-log)
                  ;; Simulate a synchronous VT DA query response from Ghostel when not no-reply.
                  (when (and (not no-reply) (string-search "\e[c" bytes)
                             (bound-and-true-p t3-terminal-test--send))
                    (funcall t3-terminal-test--send "\e[?62;c"))))
               ((symbol-function 'ghostel-set-size)
                (lambda (size)
                  (push (list 'set-size size) ghostel-log)))
               ((symbol-function 'ghostel-end-terminal)
                (lambda ()
                  (setq-local t3-terminal-test--ended t)
                  (push (list 'end (buffer-name)) ghostel-log)))
               ((symbol-function 't3-shell-tools--open-shell)
                (lambda (s &optional fresh)
                  (push (list s fresh) shell-calls)
                  (generate-new-buffer "*stub-shell*"))))
       (unwind-protect
           (progn ,@body)
         (dolist (buf (buffer-list))
           (when (string-prefix-p "*T3 Terminal" (buffer-name buf))
             (let ((kill-buffer-query-functions nil))
               (kill-buffer buf))))
         (when-let* ((stub (get-buffer "*stub-shell*")))
           (kill-buffer stub))))))

(defun t3-terminal-test--session (&optional thread-id bridge-cap)
  (let* ((env (t3-shell-env--make
               :url "https://box.invalid" :id "env-1" :name "box" :state 'connected
               :helper-info `((helperCapabilities
                               . ((terminalBridge . ,(if (eq bridge-cap 'missing) nil t)))))))
         (session (t3-shell-session--make
                   :env env :env-id "env-1" :thread-id thread-id
                   :projection `((thread . ((projectId . "p1")
                                            (title . "Build")
                                            (worktreePath . "/srv/wt")
                                            (modelSelection . ((instanceId . "claude")))))))))
    (cons env session)))

(ert-deftest t3-shell-terminal-falls-back-to-shell-when-ghostel-or-thread-unavailable ()
  ;; 1. Missing Ghostel falls back to Emacs shell.
  (pcase-let* ((`(,env . ,session) (t3-terminal-test--session "th-1"))
               (t3-shell--sessions (list session))
               (fallback-calls 0))
    (cl-letf (((symbol-function 't3-shell-terminal--ghostel-ready-p) (lambda () nil))
              ((symbol-function 't3-shell-tools--open-shell)
               (lambda (&rest _) (cl-incf fallback-calls) 'shell-buf)))
      (with-temp-buffer
        (setq-local t3-shell--session session)
        (should (eq 'shell-buf (t3-shell-terminal)))
        (should (= 1 fallback-calls)))))
  ;; 2. Unsent draft (nil thread-id) falls back to shell even when Ghostel is ready.
  (pcase-let* ((`(,env . ,session) (t3-terminal-test--session nil)))
    (t3-terminal-test--with-stubs env session
      (with-temp-buffer
        (setq-local t3-shell--session session)
        (t3-shell-terminal)
        (should (= 1 (length shell-calls)))
        (should-not ghostel-log))))
  ;; 3. Explicit `shell` backend preference falls back to shell.
  (pcase-let* ((`(,env . ,session) (t3-terminal-test--session "th-1")))
    (t3-terminal-test--with-stubs env session
      (let ((t3-shell-terminal-backend 'shell))
        (with-temp-buffer
          (setq-local t3-shell--session session)
          (t3-shell-terminal)
          (should (= 1 (length shell-calls)))))))
  ;; 4. Helper lacking terminalBridge capability falls back to shell.
  (pcase-let* ((`(,env . ,session) (t3-terminal-test--session "th-1" 'missing)))
    (t3-terminal-test--with-stubs env session
      (with-temp-buffer
        (setq-local t3-shell--session session)
        (t3-shell-terminal)
        (should (= 1 (length shell-calls)))))))

(ert-deftest t3-shell-terminal-bridge-lifecycle-io-resize-and-reconnect ()
  (pcase-let* ((`(,env . ,session) (t3-terminal-test--session "th-1"))
               (server-terms nil)
               (buf nil))
    (t3-terminal-test--with-stubs env session
      (cl-letf (((symbol-function 't3-shell-request-sync)
                 (lambda (_env method params &optional _timeout)
                   (push (list 'sync method params) rpc-calls)
                   (pcase method
                     ("terminal-list" server-terms))))
                ((symbol-function 't3-shell-request)
                 (lambda (_env method params &optional cb _timeout)
                   (push (list 'async method params) rpc-calls)
                   (when cb (funcall cb nil nil))
                   1)))
        (with-temp-buffer
          (setq-local t3-shell--session session)
          ;; 0 existing server terminals -> attaches default "term-1".
          (setq buf (save-current-buffer (t3-shell-terminal))))
        (should (buffer-live-p buf))
        (let* ((attach (seq-find (lambda (c) (equal (nth 1 c) "terminal-attach")) rpc-calls))
               (sub-id (alist-get 'subscriptionId (nth 2 attach))))
          (should attach)
          (should (equal "term-1" (alist-get 'terminalId (nth 2 attach))))
          (should (equal "/srv/wt" (alist-get 'cwd (nth 2 attach))))
          (should (equal "claude" (alist-get 'providerInstanceId (nth 2 attach))))
          (should (equal '(100 . 30) (cons (alist-get 'cols (nth 2 attach))
                                           (alist-get 'rows (nth 2 attach)))))
          ;; Reusing returns the same buffer without opening a second attach.
          (with-temp-buffer
            (setq-local t3-shell--session session)
            (should (eq buf (save-current-buffer (t3-shell-terminal)))))
          (should (= 1 (cl-count "terminal-attach" rpc-calls :key #'cadr :test #'equal)))
          ;; Snapshot replays history with no-reply=t and updates sequence/generation.
          (t3-shell-terminal--on-event
           env `((event . "terminal") (subscriptionId . ,sub-id) (type . "snapshot")
                 (threadId . "th-1") (terminalId . "term-1") (status . "running")
                 (label . "zsh") (sequence . 12) (sessionGeneration . "gen-a")
                 (cols . 120) (rows . 40)
                 (historyBase64 . ,(base64-encode-string "hist\e[c" t))))
          (let ((writes (seq-filter (lambda (e) (eq (car e) 'write)) ghostel-log)))
            (should (equal "hist\e[c" (nth 1 (car writes))))
            (should (eq t (nth 2 (car writes))))
            (should-not (nth 3 (car writes))))
          ;; Server cols/rows must NOT echo terminal-resize back.
          (should-not (seq-find (lambda (c) (equal (nth 1 c) "terminal-resize")) rpc-calls))
          ;; Live output containing \e[c emits reply=t on terminal-write; normal keystroke omits reply.
          (setq rpc-calls nil)
          (t3-shell-terminal--on-event
           env `((event . "terminal") (subscriptionId . ,sub-id) (type . "output")
                 (threadId . "th-1") (terminalId . "term-1") (sequence . 13)
                 (dataBase64 . ,(base64-encode-string "ok\e[c" t))))
          (let ((reply-write (car rpc-calls)))
            (should (equal "terminal-write" (nth 1 reply-write)))
            (should (eq t (alist-get 'reply (nth 2 reply-write))))
            (should (equal "\e[?62;c" (base64-decode-string (alist-get 'dataBase64 (nth 2 reply-write))))))
          (setq rpc-calls nil)
          (with-current-buffer buf
            (funcall t3-terminal-test--send "ls\n")
            (let ((user-write (car rpc-calls)))
              (should (equal "terminal-write" (nth 1 user-write)))
              (should-not (assq 'reply (nth 2 user-write)))
              (should (equal "ls\n" (base64-decode-string (alist-get 'dataBase64 (nth 2 user-write))))))
            ;; Window resize sends terminal-resize once per changed size.
            (setq rpc-calls nil)
            (funcall t3-terminal-test--resize '(132 . 44))
            (funcall t3-terminal-test--resize '(132 . 44))
            (should (= 1 (length rpc-calls)))
            (should (equal '(132 . 44) (cons (alist-get 'cols (nth 2 (car rpc-calls)))
                                             (alist-get 'rows (nth 2 (car rpc-calls)))))))
          ;; Reconnect re-attaches with afterSequence and sessionGeneration.
          (setq rpc-calls nil)
          (setf (t3-shell-env-state env) 'disconnected)
          (t3-shell-terminal--on-state env)
          (setf (t3-shell-env-state env) 'connected)
          (cl-incf (t3-shell-env-connect-generation env))
          (t3-shell-terminal--on-state env)
          (let ((reattach (car rpc-calls)))
            (should (equal "terminal-attach" (nth 1 reattach)))
            (should (eq t (alist-get 'resume (nth 2 reattach))))
            (should (= 13 (alist-get 'afterSequence (nth 2 reattach))))
            (should (equal "gen-a" (alist-get 'sessionGeneration (nth 2 reattach)))))
          ;; Non-incremental snapshot resets terminal while preserving permanent-local state & hook.
          (setq ghostel-log nil)
          (t3-shell-terminal--on-event
           env `((event . "terminal") (subscriptionId . ,sub-id) (type . "snapshot")
                 (threadId . "th-1") (terminalId . "term-1") (status . "running")
                 (label . "zsh") (sequence . 1) (sessionGeneration . "gen-b")
                 (incremental . :false)
                 (historyBase64 . ,(base64-encode-string "restarted" t))))
          (should (seq-find (lambda (e) (eq (car e) 'make)) ghostel-log))
          (with-current-buffer buf
            (should t3-shell-terminal--state)
            (should (memq #'t3-shell-terminal--on-kill kill-buffer-hook))
            ;; Clear, actions, and close/restart.
            (setq rpc-calls nil)
            (t3-shell-terminal-clear)
            (should (equal "terminal-clear" (nth 1 (car rpc-calls))))
            (let ((actions (mapcar #'car (t3-shell-actions--choices))))
              (should (member "Close server terminal" actions))
              (should (member "Clear terminal" actions))
              (should (member "Restart terminal" actions))))
          ;; Exited ends the Ghostel terminal; restart re-attaches with restartIfNotRunning=t.
          (t3-shell-terminal--on-event
           env `((event . "terminal") (subscriptionId . ,sub-id) (type . "exited")
                 (threadId . "th-1") (terminalId . "term-1") (exitCode . 0)))
          (with-current-buffer buf
            (should t3-terminal-test--ended)
            (setq rpc-calls nil)
            (t3-shell-terminal-restart)
            (let ((restart (seq-find (lambda (c) (equal (nth 1 c) "terminal-attach")) rpc-calls)))
              (should (eq t (alist-get 'restartIfNotRunning (nth 2 restart))))))
          ;; Killing buffer detaches only, never closes server PTY.
          (setq rpc-calls nil)
          (let ((kill-buffer-query-functions nil)) (kill-buffer buf))
          (should (equal "terminal-detach" (nth 1 (car rpc-calls))))
          (should-not (seq-find (lambda (c) (equal (nth 1 c) "terminal-close")) rpc-calls)))))))

(ert-deftest t3-shell-terminal-multi-picker-fresh-id-and-close ()
  (pcase-let* ((`(,env . ,session) (t3-terminal-test--session "th-1"))
               (server-terms '(((threadId . "th-1") (terminalId . "term-1") (label . "zsh") (status . "running"))
                               ((threadId . "th-1") (terminalId . "term-2") (label . "vite") (status . "running"))))
               (buf-picked nil)
               (buf-fresh nil))
    (t3-terminal-test--with-stubs env session
      (cl-letf (((symbol-function 't3-shell-request-sync)
                 (lambda (_env method params &optional _timeout)
                   (push (list 'sync method params) rpc-calls)
                   (pcase method
                     ("terminal-list" server-terms))))
                ((symbol-function 't3-shell-request)
                 (lambda (_env method params &optional cb _timeout)
                   (push (list 'async method params) rpc-calls)
                   (when cb (funcall cb nil nil))
                   1)))
        (with-temp-buffer
          (setq-local t3-shell--session session)
          ;; >1 server terminals prompts and attaches chosen one.
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_prompt choices &rest _)
                       (seq-find (lambda (c) (string-search "term-2" c))
                                 (all-completions "" choices)))))
            (setq buf-picked (save-current-buffer (t3-shell-terminal))))
          (should (equal "term-2"
                         (t3-shell-terminal--state-terminal-id
                          (buffer-local-value 't3-shell-terminal--state buf-picked))))
          ;; Fresh (C-u) allocates next unused term-N -> term-3.
          (setq buf-fresh (save-current-buffer (t3-shell-terminal t)))
          (should (equal "term-3"
                         (t3-shell-terminal--state-terminal-id
                          (buffer-local-value 't3-shell-terminal--state buf-fresh)))))
        ;; Close prompts yes-or-no-p and calls terminal-close.
        (with-current-buffer buf-fresh
          (setq rpc-calls nil)
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
            (t3-shell-terminal-close))
          (let ((close (seq-find (lambda (c) (equal (nth 1 c) "terminal-close")) rpc-calls)))
            (should close)
            (should (equal "term-3" (alist-get 'terminalId (nth 2 close))))
            (should t3-terminal-test--ended)))))))

;; New ids fill the lowest free number, as stock does.  When the server's list could not be
;; read, an id also gets a random suffix so it cannot reattach a terminal the list would show.
(ert-deftest t3-shell-terminal-new-id-fills-gaps-and-is-unique-without-a-server-list ()
  (should (equal "term-2" (t3-shell-terminal--allocate-id '("term-1" "terminal-3-ab12" "custom") t)))
  (should (equal "term-1" (t3-shell-terminal--allocate-id '("term-x" "term-2") t)))
  (should (string-match-p "\\`term-4-[[:xdigit:]]\\{6\\}\\'"
                          (t3-shell-terminal--allocate-id '("term-1" "term-2" "term-3-ff") nil)))
  (pcase-let ((`(,env . ,_session) (t3-terminal-test--session "th-1")))
    (cl-letf (((symbol-function 't3-shell-request-sync)
               (lambda (&rest _) (error "Helper unreachable"))))
      (should (string-match-p "\\`term-1-[[:xdigit:]]\\{6\\}\\'"
                              (t3-shell-terminal--pick-id env "th-1" nil t)))))
  ;; Sizes sent to the server stay inside the protocol's bounds.
  (should (equal '(1000 . 1) (t3-shell-terminal--clamp-size '(5000 . 0))))
  (should (equal '(80 . 24) (t3-shell-terminal--clamp-size nil))))

;; Typed text that did not arrive must not vanish without a word, nor tell it for every key.
(ert-deftest t3-shell-terminal-lost-input-is-told-once-in-a-row ()
  (pcase-let* ((`(,env . ,_session) (t3-terminal-test--session "th-1"))
               (state (t3-shell-terminal--make-state :env env :thread-id "th-1" :terminal-id "term-1"))
               (failure "No such terminal") (said nil))
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (_env _method _params callback &rest _) (funcall callback nil failure)))
              ((symbol-function 'message) (lambda (format &rest args) (push (apply #'format format args) said))))
      (t3-shell-terminal--send-bytes state "l")
      (t3-shell-terminal--send-bytes state "s")
      (should (equal '("T3: No such terminal.  What you typed in the terminal was not sent") said))
      (setq failure nil)
      (t3-shell-terminal--send-bytes state "l")
      (should (= 1 (length said)))
      (setq failure "No such terminal")
      ;; The terminal program's own replies are not what the user typed.
      (let ((t3-shell-terminal--in-vt-output t)) (t3-shell-terminal--send-bytes state "\e[0n"))
      (should (= 1 (length said)))
      (t3-shell-terminal--send-bytes state "s")
      (should (= 2 (length said))))))

;; Keys typed into an ended terminal, or while the server is away, must not reach the PTY;
;; a live one gets them as UTF-8 bytes.
(ert-deftest t3-shell-terminal-keys-reach-only-a-live-connected-terminal ()
  (pcase-let* ((`(,env . ,_session) (t3-terminal-test--session "th-1"))
               (state (t3-shell-terminal--make-state :env env :thread-id "th-1" :terminal-id "term-1"))
               (writes nil))
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (_env method params &rest _) (push (cons method params) writes))))
      (t3-shell-terminal--send-bytes state "é")
      (should (equal "terminal-write" (caar writes)))
      (should (equal "term-1" (alist-get 'terminalId (cdar writes))))
      (should (equal (encode-coding-string "é" 'utf-8)
                     (base64-decode-string (alist-get 'dataBase64 (cdar writes)))))
      (setq writes nil)
      (setf (t3-shell-env-state env) 'disconnected)
      (t3-shell-terminal--send-bytes state "ls\n")
      (setf (t3-shell-env-state env) 'connected
            (t3-shell-terminal--state-ended state) t)
      (t3-shell-terminal--send-bytes state "ls\n")
      (should-not writes))))

(ert-deftest t3-shell-terminal-buffer-commands-stay-in-bridged-terminals ()
  (with-temp-buffer
    (dolist (command '(t3-shell-terminal-clear t3-shell-terminal-restart t3-shell-terminal-close))
      (should-not (funcall (function-get command 'completion-predicate) command (current-buffer)))
      (should-error (call-interactively command) :type 'user-error))
    (setq-local t3-shell-terminal--state (t3-shell-terminal--make-state))
    (dolist (command '(t3-shell-terminal-clear t3-shell-terminal-restart t3-shell-terminal-close))
      (should (funcall (function-get command 'completion-predicate) command (current-buffer))))))

(ert-deftest t3-shell-terminal-choice-needs-an-answer ()
  (pcase-let ((`(,env . ,session) (t3-terminal-test--session "th-1")))
    (t3-terminal-test--with-stubs env session
      (cl-letf (((symbol-function 't3-shell-request-sync)
                 (lambda (&rest _) '(((threadId . "th-1") (terminalId . "term-1")) ((threadId . "th-1") (terminalId . "term-2")))))
                ((symbol-function 'completing-read) (lambda (&rest _) "")))
        (with-temp-buffer
          (setq-local t3-shell--session session)
          (should-error (t3-shell-terminal) :type 'user-error))))))

(ert-deftest t3-shell-terminal-header-shows-percent-signs ()
  (with-temp-buffer
    (setq t3-shell-terminal--state
          (t3-shell-terminal--make-state :env (t3-shell-env--make :url "u" :name "box" :state 'connected)
                                         :terminal-id "term-1" :label "/tmp/a%20b" :error "100% full"))
    (t3-shell-terminal--update-header-line)
    (should (string-search "/tmp/a%%20b" header-line-format))
    (should (string-search "100%% full" header-line-format))))

(ert-deftest t3-shell-terminal-opens-an-ended-one-again ()
  (pcase-let ((`(,env . ,session) (t3-terminal-test--session "th-1")))
    (t3-terminal-test--with-stubs env session
      (cl-letf (((symbol-function 't3-shell-request-sync) #'ignore)
                ((symbol-function 't3-shell-request)
                 (lambda (_env method params &optional _cb _timeout) (push (list 'async method params) rpc-calls))))
        (let* ((open (lambda () (with-temp-buffer (setq-local t3-shell--session session) (save-current-buffer (t3-shell-terminal)))))
               (attach (lambda () (nth 2 (seq-find (lambda (c) (equal (nth 1 c) "terminal-attach")) rpc-calls))))
               (buf (funcall open)))
          ;; T3 starts nothing for an attach that only resumes.
          (should-not (assq 'resume (funcall attach)))
          (should (eq t (alist-get 'restartIfNotRunning (funcall attach))))
          (dolist (end (list (lambda ()
                               (t3-shell-terminal--on-event
                                env `((event . "terminal") (subscriptionId . ,(alist-get 'subscriptionId (funcall attach)))
                                      (type . "output") (dataBase64 . ,(base64-encode-string "$ "))))
                               (t3-shell-terminal--on-event
                                env `((event . "terminal") (subscriptionId . ,(alist-get 'subscriptionId (funcall attach)))
                                      (type . "exited") (exitCode . 0))))
                             (lambda ()
                               (cl-letf (((symbol-function 'yes-or-no-p) #'always))
                                 (with-current-buffer buf (t3-shell-terminal-close))))))
            (funcall end)
            (should (t3-shell-terminal--state-ended (buffer-local-value 't3-shell-terminal--state buf)))
            (setq rpc-calls nil)
            (should (eq buf (funcall open)))
            (should (eq t (alist-get 'restartIfNotRunning (funcall attach))))
            (should-not (assq 'afterSequence (funcall attach)))
            (should-not (t3-shell-terminal--state-ended (buffer-local-value 't3-shell-terminal--state buf)))))))))

;; T3 looks at a terminal device after you type; when a new shell has got that device meanwhile, it dies
;; unseen.  Any real shell shows a prompt before it ends.
(ert-deftest t3-shell-terminal-starts-a-shell-that-died-unseen-again ()
  (pcase-let ((`(,env . ,session) (t3-terminal-test--session "th-1")))
    (t3-terminal-test--with-stubs env session
      (cl-letf (((symbol-function 't3-shell-request-sync) #'ignore)
                ((symbol-function 't3-shell-request) (lambda (_env method params &rest _) (push (list method params) rpc-calls))))
        (let* ((buf (t3-shell-terminal--open-ghostel session))
               (state (buffer-local-value 't3-shell-terminal--state buf))
               (sub (t3-shell-terminal--state-subscription-id state)))
          (cl-flet ((event (type &rest more)
                      (t3-shell-terminal--on-event env `((event . "terminal") (subscriptionId . ,sub) (type . ,type) ,@more)))
                    (starts () (seq-count (lambda (call) (equal "terminal-attach" (car call))) rpc-calls)))
            (should (= 1 (starts)))
            (event "snapshot" '(status . "running"))
            (event "exited" '(exitCode . 0) '(exitSignal . 0))
            (should (= 2 (starts)))
            (should-not (t3-shell-terminal--state-ended state))
            ;; Not for ever.
            (dotimes (_ 5) (event "snapshot" '(status . "running")) (event "exited" '(exitCode . 0) '(exitSignal . 0)))
            (should (= 3 (starts)))
            (should (t3-shell-terminal--state-ended state))
            ;; One that said something has really ended, and so has one that failed.
            (with-current-buffer buf (t3-shell-terminal-restart))
            (event "snapshot" '(status . "running"))
            (event "output" `(dataBase64 . ,(base64-encode-string "$ ")))
            (event "exited" '(exitCode . 0) '(exitSignal . 0))
            (should (= 4 (starts)))
            (with-current-buffer buf (t3-shell-terminal-restart))
            (event "snapshot" '(status . "running"))
            (event "exited" '(exitCode . 127) '(exitSignal . 0))
            (should (= 5 (starts)))
            (should (string-search "exited — exit code 127" (buffer-local-value 'header-line-format buf)))
            (with-current-buffer buf (t3-shell-terminal-restart))
            (event "snapshot" '(status . "running"))
            (event "exited" '(exitCode . 0) '(exitSignal . 9))
            (should (= 6 (starts)))
            (should (string-search "exited — signal 9" (buffer-local-value 'header-line-format buf)))))))))

(ert-deftest t3-shell-terminal-says-why-an-installed-ghostel-is-not-used ()
  ;; An old build loads but lacks the bridge functions: a local shell opened with no word of it.
  (pcase-let* ((`(,env . ,session) (t3-terminal-test--session "th-1"))
               (said nil))
    (unwind-protect
        (t3-terminal-test--with-stubs env session
          (cl-letf (((symbol-function 'ghostel-make-terminal) nil)
                    ((symbol-function 'message) (lambda (format &rest args) (push (apply #'format format args) said))))
            (with-temp-buffer
              (setq-local t3-shell--session session)
              ;; Without Ghostel there is nothing to repair.
              (t3-shell-terminal)
              (should (= 1 (length shell-calls)))
              (should-not said)
              (provide 'ghostel)
              (t3-shell-terminal)
              (should (= 2 (length shell-calls)))
              (should (string-match-p "Ghostel.*ghostel-make-terminal.*local shell" (or (car said) "")))
              (let ((t3-shell-terminal-backend 'ghostel))
                (should (string-match-p "ghostel-make-terminal" (cadr (should-error (t3-shell-terminal) :type 'user-error))))))))
      (setq features (remq 'ghostel features)))))

(provide 't3-shell-terminal-unit)
;;; t3-shell-terminal-unit.el ends here
