;;; shell-import-codex.el --- T3 Shell: import a native Codex session from the project index -*- lexical-binding: t; -*-
;; As shell-import, for a Codex rollout transcript: scan, import into a new project, read the
;; imported history, import again.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-projects)

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (root (file-truename (getenv "T3_TEST_IMPORT_ROOT")))
          (old (getenv "T3_TEST_OLD_TEXT"))
          (index (t3-shell-projects-index))
          (offered nil)
          (import (lambda ()
                    (cl-letf (((symbol-function 'completing-read)
                               (lambda (_prompt choices &rest _)
                                 (setq offered (mapcar #'car choices))
                                 (car (seq-find (lambda (c) (equal root (file-truename (alist-get 'path (cdr c))))) choices)))))
                      (with-current-buffer index (call-interactively #'t3-shell-projects-import-sessions)))))
          (at-root (lambda () (seq-filter (lambda (p) (equal root (file-truename (alist-get 'workspaceRoot p))))
                                          (append (t3-shell-request-sync env "projects" nil 10) nil))))
          (threads (lambda (id) (append (alist-get 'threads (t3-shell-request-sync env "threads" `((projectId . ,id) (olderPages . 0)) 10)) nil)))
          project)
     (funcall import)
     (unless (seq-find (lambda (label) (and (string-search root label) (string-suffix-p "  codex · 1 thread" label))) offered)
       (error "The scan offered %S" offered))
     (t3-shell-test-wait "the imported project" (lambda () (setq project (car (funcall at-root)))) 30)
     (let* ((id (alist-get 'id project))
            (row (list 'group (with-current-buffer index
                                (seq-some (lambda (g) (and (seq-find (lambda (e) (equal id (alist-get 'id (cdr e)))) (cdr g)) (car g)))
                                          (t3-shell-projects--groups))))))
       (t3-shell-test-wait "the index row with one thread"
                           (lambda () (when-let* ((cells (cadr (assoc row (buffer-local-value 'tabulated-list-entries index)))))
                                        (equal "1" (aref cells 1))))
                           30)
       (princ "I scanned the server, offered the native Codex session, and imported it as a project with one thread.\n")
       (let* ((thread (alist-get 'id (car (funcall threads id))))
              (shell (t3-shell-open-thread env thread t))
              (stored (lambda () (alist-get 'modelSelection (alist-get 'thread (t3-shell-session-projection (t3-shell-test-session shell)))))))
         (t3-shell-test-wait "the imported history" (lambda () (and (t3-shell-test-text shell old) (t3-shell-test-text shell "IMPORTED-CODEX-REPLY"))) 30)
         (let ((selection (funcall stored)))
           (unless (equal "codex" (alist-get 'instanceId selection))
             (error "The imported thread's model is %S, not Codex's" selection)))
         ;; The stored model (stock's import default) is not in the fake catalog: the header shows
         ;; the catalog default, as stock's composer does.
         (t3-shell-test-wait "the header's catalog default"
                             (lambda () (with-current-buffer shell
                                          (string-search "Codex (fake) ➤ Fake Codex Main" (substring-no-properties (t3-shell--header-line)))))
                             30)
         (unless (equal '((instanceId . "codex") (model . "fake-codex-main")) (car (t3-shell--settings (t3-shell-test-session shell))))
           (error "The shown model is %S" (car (t3-shell--settings (t3-shell-test-session shell)))))
         (switch-to-buffer shell)
         (delete-other-windows)
         (t3-stock-snap "01-imported" :path (t3-shell-test-web-path shell))
         (princ (format "The imported thread is a Codex thread (stored %s) and showed the native prompt and reply; the header shows Fake Codex Main.\n"
                        (alist-get 'model (funcall stored))))
       (funcall import)
       ;; The second import finds nothing new: same project, still one thread.
       (t3-shell-test-wait "the second import" (lambda () (with-current-buffer "*Messages*" (t3-shell-test-text (current-buffer) "imported 0 threads"))) 30)
       (let ((projects (funcall at-root)))
         (unless (and (= 1 (length projects)) (equal id (alist-get 'id (car projects))) (= 1 (length (funcall threads id))))
           (error "A second import duplicated: %S" projects)))
       (princ "Importing again added no project or thread.\n")
       ;; A send moves the thread to the shown model first, as stock's send carries it.  (The fake
       ;; Codex runs no turn, so the turn itself fails; only the model is checked.)
       (let ((shell (t3-shell-open-thread env (alist-get 'id (car (funcall threads id))))))
         (t3-shell-test-type shell "Continue the native session")
         (t3-shell-test-wait "the thread's model to follow the composer"
                             (lambda () (equal "fake-codex-main" (alist-get 'model (alist-get 'modelSelection (alist-get 'thread (t3-shell-session-projection (t3-shell-test-session shell))))))))
                             30)
         (princ "Sending set the thread's model to fake-codex-main before the prompt.\n")))
     (princ "PASS shell-import-codex\n"))))
