;;; shell-pairing.el --- T3 Shell renewable DPoP pairing scenario -*- lexical-binding: t; -*-
;; Drives a real disposable stock server through:
;;  0. `t3-shell-connect-configured' skipping an unpaired :auth pairing server cleanly;
;;  1. `t3-shell-pair' with a one-time pairing link, WS RPC, DPoP HTTP (`project-group-preflight',
;;     `thread-transcript'), opening a thread shell, and live `renew-auth';
;;  2. Helper SIGKILL and automatic reconnect from persisted DPoP auth;
;;  3. Server-side session revocation stopping retries cleanly (`auth-failed' = `re-pair'),
;;     then recovering via `t3-shell-pair' with a fresh pairing link;
;;  4. Method switching between `:auth pairing' and bearer auth on the same URL;
;;  5. `t3-shell-unpair' removing persisted DPoP auth credentials and stopping the helper.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(defun t3-shell-test-pairing-url (url)
  "Mint a one-time pairing link against the scenario server at URL."
  (with-temp-buffer
    (unless (eql 0 (call-process (getenv "T3_TEST_AUTH_CTL") nil t nil "create-pairing" url))
      (error "create-pairing failed: %s" (buffer-string)))
    (alist-get 'pairUrl (json-parse-string (buffer-string) :object-type 'alist))))

(defun t3-shell-test-revoke-paired ()
  "Revoke every active DPoP session on the scenario server."
  (with-temp-buffer
    (unless (eql 0 (call-process (getenv "T3_TEST_AUTH_CTL") nil t nil "revoke-paired"))
      (error "revoke-paired failed: %s" (buffer-string)))))

(t3-shell-test-run
 (lambda ()
   (let* ((url (getenv "T3_TEST_URL"))
          (t3-shell-auth-directory (getenv "T3_TEST_AUTH_DIR"))
          (t3-shell-servers `((:url ,url :name "paired-stock" :auth pairing :client-label "Emacs Test")))
          (t3-shell-reconnect-delays '(1))
          configured-envs configured-done
          env failure done)
     ;; 0. Unpaired `t3-shell-connect-configured' skips non-blockingly and clears wanted/timers.
     (t3-shell-connect-configured (lambda (envs) (setq configured-envs envs configured-done t)))
     (t3-shell-test-wait "unpaired connect-configured skip" (lambda () configured-done) 20)
     (when configured-envs
       (error "Expected unpaired configured server to yield no connected envs, got %S" configured-envs))
     (let ((skipped (t3-shell-env-by-url url)))
       (unless (and skipped
                    (eq (t3-shell-env-state skipped) 'disconnected)
                    (eq (t3-shell-env-auth-failed skipped) 'unpaired)
                    (null (t3-shell-env-wanted skipped))
                    (not (timerp (t3-shell-env-reconnect-timer skipped))))
         (error "Unexpected unpaired skip state: %S" skipped)))

     ;; 1. Pair and connect, exercise WS RPC + DPoP HTTP + live `renew-auth'.
     (let ((link1 (t3-shell-test-pairing-url url)))
       (t3-shell-pair link1 nil nil (lambda (e f) (setq env e failure f done t))))
     (t3-shell-test-wait "initial pair+connect" (lambda () done) 30)
     (when failure (error "pair failed: %s" failure))
     (unless (and (eq 'pairing (t3-shell-env-auth-mode env))
                  (null (t3-shell-env-auth-failed env)))
       (error "Expected connected pairing env, got mode=%S auth-failed=%S"
              (t3-shell-env-auth-mode env) (t3-shell-env-auth-failed env)))
     (t3-shell-test-wait "projects" (lambda () (t3-shell-projects env)) 20)
     (t3-shell-request-sync env "project-group-preflight" nil 20)
     (let* ((project (t3-shell-test-project env (getenv "T3_TEST_PROJECT_ROOT")))
            (thread-id (alist-get 'threadId
                                  (t3-shell-request-sync env "launch"
                                                         `((projectId . ,project)
                                                           (title . "Paired Initial Title"))
                                                         30)))
            (shell (progn
                     (unless (t3-shell-string thread-id) (error "Expected threadId from launch"))
                     (t3-shell-open-thread env thread-id t))))
       (t3-shell-test-wait "open thread buffer"
                           (lambda () (and (t3-shell-session-opened (t3-shell-test-session shell))
                                           (not (t3-shell-session-opening (t3-shell-test-session shell)))
                                           (t3-shell-row env thread-id)))
                           30)
       (let ((transcript (t3-shell-request-sync env "thread-transcript" `((threadId . ,thread-id)) 20)))
         (unless (and (stringp transcript) (string-search thread-id transcript))
           (error "Unexpected thread-transcript: %S" transcript)))
       (let ((renewed (t3-shell-request-sync env "renew-auth" nil 20)))
         (unless (and (t3-shell-string (alist-get 'thumbprint renewed))
                      (eq (t3-shell-env-state env) 'connected))
           (error "Unexpected renew-auth result: %S" renewed)))

       ;; 2. Helper SIGKILL: reconnects automatically from persisted DPoP store without pairing link or bearer token.
       (signal-process (t3-shell-env-process env) 'SIGKILL)
       (t3-shell-test-wait "disconnect after SIGKILL" (lambda () (eq (t3-shell-env-state env) 'disconnected)) 20)
       (t3-shell-test-wait "auto-reconnect via persisted DPoP" (lambda () (eq (t3-shell-env-state env) 'connected)) 30)
       (t3-shell-test-wait "thread reopened"
                           (lambda () (and (t3-shell-session-opened (t3-shell-test-session shell))
                                           (not (t3-shell-session-opening (t3-shell-test-session shell)))))
                           30)
       (t3-shell-request-sync env "thread-organize"
                              `((threadId . ,thread-id) (action . "rename") (title . "Paired After Kill"))
                              20)
       (t3-shell-test-wait "rename after helper SIGKILL"
                           (lambda () (equal "Paired After Kill" (alist-get 'title (t3-shell-row env thread-id))))
                           20)
       (t3-shell-request-sync env "project-group-preflight" nil 20)

       ;; 3. Server-side revocation: live WS drops, retry hits re-pair and halts auto-reconnect cleanly.
       (t3-shell-test-revoke-paired)
       (t3-shell-test-wait "auth failure after revocation"
                           (lambda () (and (eq (t3-shell-env-state env) 'disconnected)
                                           (eq (t3-shell-env-auth-failed env) 're-pair)
                                           (not (t3-shell-env-wanted env))))
                           30)
       (when (timerp (t3-shell-env-reconnect-timer env))
         (error "Reconnect timer must be cleared after revocation"))
       (unless (t3-shell-test-text shell "t3-shell-pair")
         (error "Expected disconnected banner to mention t3-shell-pair, saw none"))

       ;; Re-pair recovers the same environment cleanly.
       (let ((link2 (t3-shell-test-pairing-url url)))
         (setq done nil failure nil)
         (t3-shell-pair link2 nil nil (lambda (e f) (setq env e failure f done t)))
         (t3-shell-test-wait "re-pair connect" (lambda () done) 30)
         (when failure (error "re-pair failed: %s" failure)))
       (t3-shell-test-wait "re-pair thread reopened"
                           (lambda () (and (t3-shell-session-opened (t3-shell-test-session shell))
                                           (not (t3-shell-session-opening (t3-shell-test-session shell)))))
                           30)
       (t3-shell-request-sync env "thread-organize"
                              `((threadId . ,thread-id) (action . "rename") (title . "Paired After Re-pair"))
                              20)
       (t3-shell-test-wait "rename after re-pair"
                           (lambda () (equal "Paired After Re-pair" (alist-get 'title (t3-shell-row env thread-id))))
                           20)
       (t3-shell-request-sync env "project-group-preflight" nil 20)

       ;; 4. Method switching on the same URL: pairing -> bearer -> pairing.
       (setq done nil failure nil)
       (t3-shell-connect url (t3-shell-test-token) "paired-stock" (lambda (e f) (setq env e failure f done t)))
       (t3-shell-test-wait "switch to bearer" (lambda () done) 30)
       (when failure (error "switch to bearer failed: %s" failure))
       (unless (eq 'bearer (t3-shell-env-auth-mode env)) (error "Expected bearer mode after switch"))
       (t3-shell-request-sync env "projects" nil 20)

       (cl-letf (((symbol-function 'completing-read)
                  (lambda (&rest _) (format "paired-stock (%s)" url))))
         (call-interactively #'t3-shell-connect))
       (t3-shell-test-wait "switch back to pairing"
                           (lambda () (and (eq (t3-shell-env-state env) 'connected)
                                           (not (t3-shell-env-handshake-in-flight env))))
                           30)
       (unless (eq 'pairing (t3-shell-env-auth-mode env)) (error "Expected pairing mode after switch back"))
       (when (t3-shell-env-token env) (error "Expected bearer token cleared after switching back to pairing"))
       (t3-shell-request-sync env "project-group-preflight" nil 20)

       ;; 5. `t3-shell-unpair' removes persisted DPoP store files and stops the helper cleanly.
       (let (unpair-removed unpair-err unpair-done)
         (t3-shell-unpair env (lambda (r e) (setq unpair-removed r unpair-err e unpair-done t)))
         (t3-shell-test-wait "unpair callback" (lambda () unpair-done) 20)
         (when unpair-err (error "unpair failed: %s" unpair-err))
         (unless unpair-removed (error "Expected unpair to remove stored credentials"))
         (unless (and (eq (t3-shell-env-state env) 'disconnected)
                      (eq (t3-shell-env-auth-failed env) 'unpaired)
                      (null (directory-files t3-shell-auth-directory nil "\\.json\\'")))
           (error "Unexpected post-unpair state: state=%S auth-failed=%S files=%S"
                  (t3-shell-env-state env) (t3-shell-env-auth-failed env)
                  (directory-files t3-shell-auth-directory nil "\\.json\\'"))))
       (princ "PASS shell-pairing\n")))))
