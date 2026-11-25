;;; shell-reconnect.el --- T3 Shell across a dropped connection -*- lexical-binding: t; -*-
;; Two drops, each followed by the environment's own reconnect timer:
;;  1. the helper process dies (the server stays up): while the shell is cut off, another client
;;     runs a turn and renames the thread; after the reconnect the transcript shows that turn,
;;     the row and buffer carry the new title, and the shell's thread is live again;
;;  2. the stock server stops and starts again on the same port and --base-dir; the env retries
;;     on its own (1 s backoff here) until the server is back.
;; In both, a prompt typed while disconnected is refused and kept in the input, as stock's
;; composer keeps its draft ("Not connected: message not sent"); it is sent after the reconnect.
(defconst t3-shell-test--dir (file-name-directory (or load-file-name buffer-file-name)))
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require (quote t3-shell-sidebar))

(defun t3-shell-test-input (buffer)
  (with-current-buffer buffer (string-trim (t3-shell--input))))

(defun t3-shell-test-refused-offline (buffer text)
  "Type TEXT in BUFFER while disconnected: the send must be refused and TEXT kept."
  (let ((refusal (condition-case err
                     (progn (t3-shell-test-type buffer text) nil)
                   (user-error (error-message-string err)))))
    (unless (and refusal (string-match-p "not connected" refusal))
      (error "A prompt typed while disconnected was not refused: %S" refusal))
    (unless (equal (t3-shell-test-input buffer) text)
      (error "The refused prompt was not kept: input is %S" (t3-shell-test-input buffer)))
    (with-current-buffer buffer
      (unless (zerop t3-shell-compose--sending) (error "The refused prompt is still counted as sending")))
    refusal))

(defun t3-shell-test-fire-reconnect (env)
  "Run ENV's pending reconnect timer now: the reconnect still goes through the env's own timer."
  (let ((timer (t3-shell-env-reconnect-timer env)))
    (unless (timerp timer) (error "No reconnect is scheduled"))
    (cancel-timer timer)
    (timer-set-time timer (current-time))
    (timer-activate timer)))

(defun t3-shell-test-second-client (thread text reply &optional title)
  "Run TEXT in THREAD from a second T3 Shell client (a child Emacs with its own helper);
wait for REPLY there, then rename the thread to TITLE."
  (let ((process-environment (append (list (concat "T3_SECOND_THREAD=" thread) (concat "T3_SECOND_TEXT=" text)
                                           (concat "T3_SECOND_REPLY=" reply))
                                     (and title (list (concat "T3_SECOND_TITLE=" title)))
                                     process-environment)))
    (with-temp-buffer
      (unless (zerop (call-process (expand-file-name invocation-name invocation-directory) nil t nil
                                   "-Q" "--batch" "-L" (file-name-directory (locate-library "t3-shell"))
                                   "-l" (expand-file-name "shell-second-client-lib.el" t3-shell-test--dir)))
        (error "The second client failed: %s" (buffer-string))))))

(t3-shell-test-run
 (lambda ()
   (let* ((t3-shell-reconnect-delays '(3600))
          (env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_RECONNECT_ROOT")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t))
          (session (t3-shell-test-session shell))
          (states '())
          (record (lambda (e) (when (eq e env) (push (t3-shell-env-state e) states))))
          sidebar thread)
     (add-hook 't3-shell-client-state-functions record)
     (t3-shell-test-type shell "reconnect: first prompt")
     (t3-shell-test-wait "the first reply" (lambda () (t3-shell-test-text shell "Scripted fixture reply.")) 90)
     (t3-shell-test-wait "the first run to end" (lambda () (memq (t3-shell-test-status shell) '(done new))) 60)
     (setq thread (t3-shell-session-thread-id session))
     (t3-shell-test-wait "the thread row" (lambda () (t3-shell-row env thread)) 30)
     ;; The sidebar beside the shell, as stock's.
     (setq sidebar (t3-shell-sidebar))
     (select-window (get-buffer-window shell))
     (t3-shell-test-wait "the sidebar row" (lambda () (t3-shell-test-text sidebar (t3-shell-session-title session))) 30)

     ;; 1. The helper dies; the server stays up.
     (setq states nil)
     (signal-process (t3-shell-env-process env) 'SIGKILL)
     (t3-shell-test-wait "the disconnect" (lambda () (eq (t3-shell-env-state env) 'disconnected)) 20)
     (t3-shell-test-wait "the shell's connection line" (lambda () (t3-shell-test-text shell "⚡ stock is ")) 10)
     (unless (timerp (t3-shell-env-reconnect-timer env)) (error "No reconnect was scheduled after the helper died"))
     (unless (t3-shell-test-text shell "⚡ stock is reconnecting") (error "The connection line does not say reconnecting"))
     (unless (string-search "reconnecting" (with-current-buffer shell (t3-shell--header-line))) (error "The cut-off header does not say reconnecting"))
     (princ (format "Helper killed: the shell shows %S; a reconnect is scheduled.\n"
                    (with-current-buffer shell (save-excursion (goto-char (point-min)) (search-forward "⚡")
                                                               (string-trim (buffer-substring-no-properties (1- (point)) (line-end-position)))))))
     (princ (format "Typed while disconnected: refused with %S; the prompt stays in the input.\n"
                    (t3-shell-test-refused-offline shell "reconnect: kept while the helper was down")))
     ;; Another client runs a turn and renames the thread while the shell is cut off.
     (t3-shell-test-second-client thread "reconnect: away from Emacs" "AWAY-TURN-REPLY" "Renamed while away")
     (when (t3-shell-test-text shell "AWAY-TURN-REPLY") (error "The cut-off shell already shows the away turn"))
     (when (t3-shell-test-text sidebar "Renamed while away") (error "The cut-off sidebar already shows the new title"))
     (t3-shell-test-fire-reconnect env)
     (t3-shell-test-wait "the reconnect" (lambda () (eq (t3-shell-env-state env) 'connected)) 30)
     (unless (and (eq 'disconnected (car (last states))) (memq 'connecting states) (eq 'connected (car states)))
       (error "State changes after the helper died: %S" (reverse states)))
     (t3-shell-test-wait "the away turn in the transcript" (lambda () (t3-shell-test-text shell "AWAY-TURN-REPLY")) 30)
     (t3-shell-test-wait "the connection line to clear" (lambda () (not (t3-shell-test-text shell "⚡"))) 10)
     (t3-shell-test-wait "the renamed row" (lambda () (equal "Renamed while away" (alist-get 'title (t3-shell-row env thread)))) 30)
     (t3-shell-test-wait "the renamed buffer" (lambda () (string-match-p "Renamed while away" (buffer-name shell))) 30)
     (t3-shell-test-wait "the renamed sidebar row" (lambda () (t3-shell-test-text sidebar "Renamed while away")) 30)
     (princ "Helper reconnected by itself: the away turn resynced into the transcript; the row, the sidebar and the buffer took the new title.\n")
     ;; The kept prompt goes out now, and the shell's thread is live on the new helper.
     (t3-shell-test-wait "the thread to reopen" (lambda () (and (t3-shell-session-opened session) (not (t3-shell-session-opening session)))) 30)
     (with-current-buffer shell (goto-char (point-max)) (call-interactively #'t3-shell-return))
     (t3-shell-test-wait "the kept prompt's reply" (lambda () (t3-shell-test-text shell "KEPT-PROMPT-REPLY")) 120)
     (t3-shell-test-wait "the run to end" (lambda () (memq (t3-shell-test-status shell) '(done new))) 60)
     (t3-shell-test-type shell "reconnect: helper is new")
     (t3-shell-test-wait "a reply on the new helper" (lambda () (t3-shell-test-text shell "AFTER-HELPER-REPLY")) 120)
     (t3-shell-test-wait "the run to end" (lambda () (memq (t3-shell-test-status shell) '(done new))) 60)
     (princ "The kept prompt was sent after the reconnect; a new prompt ran on the new helper.\n")

     ;; 2. The stock server stops and starts again.
     (t3-stock-snap "00-before-restart" :path (t3-shell-test-web-path shell) :waitText "AFTER-HELPER-REPLY on the new helper.")
     (setq states nil t3-shell-reconnect-delays '(1))
     (unless (eql 0 (call-process (getenv "T3_TEST_SERVER_CTL") nil nil nil "stop")) (error "Could not stop the server"))
     (t3-shell-test-wait "the disconnect" (lambda () (eq (t3-shell-env-state env) 'disconnected)) 30)
     (t3-shell-test-wait "the shell's connection line" (lambda () (t3-shell-test-text shell "⚡ stock is ")) 10)
     (when (t3-shell-session-failure session)
       (error "The open thread failed when the server stopped: %s" (t3-shell-session-failure session)))
     (t3-shell-test-refused-offline shell "reconnect: kept while the server was down")
     (t3-stock-snap "01-server-down" :settle 5000)
     ;; It keeps retrying on its own while the server is down.
     (t3-shell-test-wait "a failed retry" (lambda () (and (memq 'connecting states) (eq 'disconnected (car states)))) 20)
     (unless (eql 0 (call-process (getenv "T3_TEST_SERVER_CTL") nil nil nil "start")) (error "Could not restart the server"))
     (let ((before (t3-shell-env-id env)))
       (t3-shell-test-wait "the reconnect to the restarted server" (lambda () (eq (t3-shell-env-state env) 'connected)) 60)
       (unless (equal before (t3-shell-env-id env)) (error "The environment id changed across the restart")))
     (t3-shell-test-wait "the connection line to clear" (lambda () (not (t3-shell-test-text shell "⚡"))) 10)
     (when (t3-shell-session-failure session) (error "The thread did not recover: %s" (t3-shell-session-failure session)))
     (t3-shell-test-wait "the thread to reopen" (lambda () (and (t3-shell-session-opened session) (not (t3-shell-session-opening session)))) 30)
     (with-current-buffer shell (goto-char (point-max)) (call-interactively #'t3-shell-return))
     (t3-shell-test-wait "the kept prompt's reply" (lambda () (= 2 (t3-shell-test-count shell "KEPT-PROMPT-REPLY"))) 120)
     (t3-shell-test-wait "the run to end" (lambda () (memq (t3-shell-test-status shell) '(done new))) 60)
     (t3-shell-test-type shell "reconnect: restart is over")
     (t3-shell-test-wait "a reply on the restarted server" (lambda () (t3-shell-test-text shell "AFTER-RESTART-REPLY")) 120)
     (t3-shell-test-wait "the run to end" (lambda () (memq (t3-shell-test-status shell) '(done new))) 60)
     (t3-stock-snap "02-after-restart" :path (t3-shell-test-web-path shell) :waitText "AFTER-RESTART-REPLY on the restarted server.")
     (princ (format "Server restarted: %d failed retries while it was down, then connected by itself; the shell recovered and its thread ran again.\n"
                    (1- (seq-count (lambda (s) (eq s 'connecting)) states))))
     (remove-hook 't3-shell-client-state-functions record)
     ;; Stop the restarted server here: run.sh does not wait for it, and it would write into the
     ;; fixture while run.sh deletes it.
     (t3-shell-disconnect env)
     (unless (eql 0 (call-process (getenv "T3_TEST_SERVER_CTL") nil nil nil "stop")) (error "Could not stop the restarted server"))
     (princ "PASS shell-reconnect\n"))))
