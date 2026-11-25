;;; shell-acp.el --- T3 Shell: list, import and delete an ACP agent's native sessions -*- lexical-binding: t; -*-
;; Ports stock's AcpSessionManagementSection against tests/stock/stub-acp.mjs: list the agent's
;; sessions for the project at point in the project index (`i'), import one and read its replayed
;; history, list again (imported, nothing re-imported), and delete a session never imported (C-u i).
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-projects)
(require 't3-shell-acp)

(defun shell-acp--stub-log (method)
  "How many METHOD requests the stub agent received."
  (with-temp-buffer
    (insert-file-contents (getenv "T3_TEST_ACP_LOG"))
    (seq-count (lambda (line) (equal method (alist-get 'method (json-parse-string line :object-type 'alist))))
               (split-string (buffer-string) "\n" t))))

(defun shell-acp--state-ids ()
  (with-temp-buffer
    (insert-file-contents (getenv "T3_TEST_ACP_STATE"))
    (mapcar (lambda (s) (alist-get 'sessionId s))
            (alist-get 'sessions (json-parse-string (buffer-string) :object-type 'alist :array-type 'list)))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (root (file-truename (getenv "T3_TEST_ACP_ROOT")))
          (project (t3-shell-test-project env root))
          (threads (lambda () (append (alist-get 'threads (t3-shell-request-sync env "threads" `((projectId . ,project) (olderPages . 0)) 10)) nil)))
          (index (t3-shell-projects-index))
          (offered nil)
          (settings-shot (lambda (name wait) (t3-stock-web-snap name :path "/settings/providers?instanceId=acpStub"
                                                                :clickText ["List sessions"] :waitText wait)))
          ;; Answers the session prompt with the candidate whose label starts with PICK; records what it
          ;; offered, with annotations, and in a terminal Emacs shows them as *Completions* for SHOT.
          (run (lambda (pick &optional delete shot)
                 (cl-letf (((symbol-function 'completing-read)
                            (lambda (prompt choices &rest _)
                              (let ((annotate (plist-get completion-extra-properties :annotation-function)))
                                (setq offered (mapcar (lambda (c) (cons c (and annotate (funcall annotate c)))) choices))
                                (when (and shot (not noninteractive))
                                  (with-current-buffer-window "*Completions*" nil nil
                                    (insert prompt "\n")
                                    (display-completion-list (mapcar (lambda (o) (list (car o) (or (cdr o) ""))) offered)))
                                  (t3-stock-snap shot)))
                              (or (seq-find (lambda (c) (string-prefix-p pick c)) choices)
                                  (error "%s did not offer %s: %S" prompt pick offered))))
                           ((symbol-function 'yes-or-no-p) (lambda (_) t)))
                   (let ((current-prefix-arg (and delete '(4))))
                     (t3-shell-test-key index "i")))))
          before shell)
     (t3-shell-test-wait "the stub agent's session capability"
                         (lambda () (t3-shell-acp--usable-instances (append (t3-shell-request-sync env "acp-instances" nil 10) nil)))
                         120)
     (t3-shell-test-wait "the project row"
                         (lambda () (with-current-buffer index
                                      (goto-char (point-min))
                                      (while (and (not (eobp)) (not (seq-find (lambda (e) (equal project (alist-get 'id (cdr e))))
                                                                              (ignore-errors (t3-shell-projects--members)))))
                                        (forward-line 1))
                                      (not (eobp))))
                         30)
     (setq before (length (funcall threads)))
     ;; The server's own reason reaches Emacs, not a generic fallback.
     (let ((err (condition-case e (progn (t3-shell-request-sync env "acp-sessions" `((instanceId . "noSuchAcp") (projectId . ,project)) 30) nil)
                  (error (error-message-string e)))))
       (unless (and err (string-match-p "noSuchAcp was not found" err)) (error "Unknown instance error: %S" err)))
     (switch-to-buffer index)
     (delete-other-windows)
     (funcall settings-shot "00-sessions" "Beta native session")
     (funcall run "Alpha native session" nil "00-sessions")
     (unless (and (equal '("Alpha native session  stub-session-alpha" "Beta native session  stub-session-beta") (mapcar #'car offered))
                  (string-match-p "2026-11-20 10:00 · .*acp-root · Import\\'" (cdar offered)))
       (error "The list offered %S" offered))
     (princ "i in the project index listed the stub agent's two sessions with time, directory and Import.\n")
     (t3-shell-test-wait "the imported thread's shell"
                         (lambda () (setq shell (seq-find (lambda (b) (and (buffer-local-value 't3-shell--session b)
                                                                           (t3-shell-test-text b "ACP-ALPHA-REPLAYED-ANSWER")))
                                                          (buffer-list))))
                         150)
     (unless (t3-shell-test-text shell "acp-alpha-history-question") (error "The user turn was not replayed"))
     (unless (= (1+ before) (length (funcall threads))) (error "The import did not add exactly one thread"))
     (unless (= 1 (shell-acp--stub-log "session/load")) (error "Expected one session/load"))
     (switch-to-buffer shell)
     (delete-other-windows)
     (t3-stock-snap "01-imported" :path (t3-shell-test-web-path shell))
     (princ "Importing opened a new thread showing the session's replayed question and answer.\n")
     ;; Listing again marks the session imported; choosing it opens the same thread, no second import.
     (switch-to-buffer index)
     (funcall run "Alpha native session" nil "02-relisted")
     (funcall settings-shot "02-relisted" "Imported")
     (unless (string-suffix-p "· Imported" (cdar offered)) (error "The re-list did not mark the import: %S" offered))
     (t3-shell-test-wait "the existing thread" (lambda () (eq shell (window-buffer (selected-window)))) 10)
     (unless (and (= 1 (shell-acp--stub-log "session/load")) (= (1+ before) (length (funcall threads))))
       (error "Choosing an imported session imported it again"))
     (princ "Listing again marked it Imported, and choosing it reopened the same thread without a second import.\n")
     ;; C-u i deletes: only the never-imported session is offered, as stock disables Delete otherwise.
     (switch-to-buffer index)
     (funcall run "Beta native session" t)
     (unless (equal '("Beta native session  stub-session-beta") (mapcar #'car offered))
       (error "Delete offered %S" offered))
     (t3-shell-test-wait "the native deletion" (lambda () (equal '("stub-session-alpha") (shell-acp--state-ids))) 90)
     (switch-to-buffer index)
     (delete-other-windows)
     (funcall run "Alpha native session" nil "03-deleted")
     (unless (equal '("Alpha native session  stub-session-alpha") (mapcar #'car offered))
       (error "After deletion the list offered %S" offered))
     (funcall settings-shot "03-deleted" "Imported")
     (princ "C-u i offered only the session never imported and deleted it from the agent.\n")
     (princ "PASS shell-acp\n"))))
