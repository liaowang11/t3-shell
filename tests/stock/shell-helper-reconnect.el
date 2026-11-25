;;; shell-helper-reconnect.el --- Run tests/reconnect.mjs against a thread seeded through T3 Shell -*- lexical-binding: t; -*-
;; Seeds one completed thread with T3 Shell's helper, disconnects, then runs the Node check: it
;; proxies the helper's TCP connection, renames the thread from a second WebSocket client while
;; the helper is cut off, and expects a replay, then (after 129 renames) a server-selected
;; replacement snapshot.  (Was the old UI's `reconnect' scenario.)
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect t))
          (project (alist-get 'id (t3-shell-request-sync env "project-add" `((workspaceRoot . ,(getenv "T3_TEST_RECONNECT_ROOT"))
                                                                             (title . "Reconnect fixture"))
                                                         30)))
          (thread (alist-get 'threadId (t3-shell-request-sync env "launch" `((projectId . ,project) (text . "Reconnect fixture prompt")
                                                                              (title . "Reconnect fixture"))
                                                              60))))
     (t3-shell-test-wait "the seeded run to complete"
                         (lambda () (alist-get 'latestRunCompletedAt
                                               (seq-find (lambda (row) (equal thread (alist-get 'id row)))
                                                         (t3-shell-request-sync env "threads" nil 30))))
                         60)
     (t3-shell-disconnect env)
     (let* ((script (expand-file-name "../reconnect.mjs" (file-name-directory (or load-file-name buffer-file-name))))
            (status (with-temp-buffer
                      (prog1 (call-process "node" (getenv "T3_TEST_TOKEN_FILE") t nil script (getenv "T3_TEST_URL") thread)
                        (princ (buffer-string))))))
       (unless (eql status 0) (error "tests/reconnect.mjs exited with %s" status)))
     (princ "PASS shell-helper-reconnect\n"))))
