;;; t3-shell-tools-unit.el --- Native tool targets -*- lexical-binding: t; -*-
(require 'ert)
(require 't3-shell-tools)

(ert-deftest t3-shell-tools-remote-checkout-never-falls-through-to-local-directory ()
  (let* ((env (t3-shell-env--make :url "https://builder.invalid" :id "remote" :state 'connected))
         (session (t3-shell-session--make :env env :env-id "remote" :thread-id "th"
                                          :projection '((thread (worktreePath . "/tmp/checkout")))))
         (t3-shell-remote-file-name-function nil))
    (should-error (t3-shell-tools--directory session) :type 'user-error)
    (setq t3-shell-remote-file-name-function
          (lambda (host root path) (should (eq env host)) (concat "/ssh:builder:" root "/" path)))
    (should (equal "/ssh:builder:/tmp/checkout/" (t3-shell-tools--directory session)))
    (setf (t3-shell-env-id env) "replacement")
    (should-error (t3-shell-tools--directory session) :type 'user-error)))

(ert-deftest t3-shell-preview-never-assumes-remote-loopback-is-local ()
  (let* ((env (t3-shell-env--make :url "https://builder.invalid" :name "builder" :id "remote" :state 'connected))
         (session (t3-shell-session--make :env env :env-id "remote" :thread-id "th"
                                          :projection `((thread (worktreePath . "/project")))))
         (t3-shell-remote-file-name-function (lambda (_ _ _) "/ssh:builder:/project/"))
         (count 0))
    (cl-letf (((symbol-function 'read-string) (lambda (prompt &rest _)
                                               (should (string-search "builder" prompt))
                                               (cl-incf count) "http://localhost:4555/")))
      (should (equal "http://localhost:4555/" (t3-shell-tools--preview-url session "http://localhost:3000/")))
      (should (equal "https://example.org/app" (t3-shell-tools--preview-url session "https://example.org/app")))
      (should-error (t3-shell-tools--preview-url session "file:///tmp/log") :type 'user-error)
      (should-error (t3-shell-tools--preview-url session "https://user:password@example.org") :type 'user-error)
      (should (= 1 count)))))

(ert-deftest t3-shell-terminal-stays-in-own-checkout-and-reuses-its-process ()
  (let* ((root (make-temp-file "t3-terminal" t))
         (env (t3-shell-env--make :url "http://localhost:5544" :id "local" :state 'connected))
         (session (t3-shell-session--make :env env :env-id "local" :thread-id "th"
                                          :projection `((thread (worktreePath . ,root) (projectId . "p")))))
         (explicit-shell-file-name "/bin/sh") (shell-file-name "/bin/sh") buffer)
    (unwind-protect
        (save-window-excursion
          (with-temp-buffer
            (setq-local t3-shell--session session)
            (setq buffer (save-current-buffer (t3-shell-terminal)))
            (let ((process (get-buffer-process buffer)))
              (should (process-live-p process))
              (process-send-string process "pwd > terminal-path\n")
              (let ((deadline (+ 3 (float-time))))
                ;; The shell creates the file before pwd writes to it.
                (while (and (< (float-time) deadline)
                            (zerop (or (file-attribute-size (file-attributes (expand-file-name "terminal-path" root))) 0)))
                  (accept-process-output process 0.05)))
              (with-temp-buffer
                (insert-file-contents (expand-file-name "terminal-path" root))
                (should (file-equal-p root (string-trim (buffer-string)))))
              (should (eq process (get-buffer-process (t3-shell-terminal)))))))
      (when (buffer-live-p buffer)
        (when-let* ((proc (get-buffer-process buffer))) (delete-process proc))
        (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest t3-shell-project-script-runs-in-worktree-with-root-and-worktree ()
  (let* ((root (make-temp-file "t3-tool" t)) (tree (expand-file-name "checkout" root))
         (env (t3-shell-env--make :url "http://localhost:5544" :id "local" :state 'connected))
         (session (t3-shell-session--make :env env :env-id "local" :thread-id "th"
                                          :projection `((thread (worktreePath . ,tree) (projectId . "p")))))
         (t3-shell--projects (make-hash-table :test #'equal)) buffer)
    (unwind-protect
        (save-window-excursion
          (make-directory tree)
          (puthash (t3-shell-env-url env) `(((id . "p") (workspaceRoot . ,root))) t3-shell--projects)
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (text) (should (string-search tree text)) t)))
            (setq buffer (t3-shell-tools--run-script
                          session '((name . "where") (command . "printf '%s|%s|%s' \"$PWD\" \"$T3CODE_PROJECT_ROOT\" \"$T3CODE_WORKTREE_PATH\" > paths")))))
          (let ((process (get-buffer-process buffer)))
            (while (and process (process-live-p process)) (accept-process-output process 0.05)))
          (with-temp-buffer
            (insert-file-contents (expand-file-name "paths" tree))
            (should (equal (buffer-string) (format "%s|%s|%s" tree root tree)))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

;; In the project root itself a script gets no worktree path, even one Emacs inherited; and a
;; declined confirmation runs nothing.
(ert-deftest t3-shell-project-script-in-root-clears-worktree-and-honours-no ()
  (let* ((root (make-temp-file "t3-tool-root" t))
         (env (t3-shell-env--make :url "http://localhost:5544" :id "local" :state 'connected))
         (session (t3-shell-session--make :env env :env-id "local" :thread-id "th"
                                          :projection `((thread (worktreePath . ,root) (projectId . "p")))))
         (t3-shell--projects (make-hash-table :test #'equal))
         (process-environment (cons "T3CODE_WORKTREE_PATH=/stale/inherited" process-environment))
         ;; It runs in the user's shell, as in stock, so use no shell's own syntax.
         (script '((name . "where") (command . "env > paths")))
         buffer)
    (unwind-protect
        (save-window-excursion
          (puthash (t3-shell-env-url env) `(((id . "p") (workspaceRoot . ,root))) t3-shell--projects)
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil))
                    ((symbol-function 'compilation-start) (lambda (&rest _) (ert-fail "Ran a declined script"))))
            ;; Answering no returns quietly.
            (should-not (t3-shell-tools--run-script session script)))
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
            (setq buffer (t3-shell-tools--run-script session script)))
          (let ((process (get-buffer-process buffer)))
            (while (and process (process-live-p process)) (accept-process-output process 0.05)))
          (with-temp-buffer
            (insert-file-contents (expand-file-name "paths" root))
            (should (string-search (format "\nT3CODE_PROJECT_ROOT=%s\n" root) (concat "\n" (buffer-string))))
            (should-not (string-search "T3CODE_WORKTREE_PATH" (buffer-string)))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest t3-shell-tools-an-empty-choice-opens-nothing ()
  (let* ((env (t3-shell-env--make :url "https://one.invalid" :id "one" :state 'connected)) (session (t3-shell-make-session env "t")))
    (cl-letf (((symbol-function 't3-shell-current-session) (lambda () session))
              ((symbol-function 't3-shell-tools--host) (lambda (_) env))
              ((symbol-function 't3-shell-session-project-id) (lambda (_) "p"))
              ((symbol-function 't3-shell-request-sync)
               (lambda (_ method &rest _) (if (equal method "previews") '(((name . "Web") (url . "http://x.invalid")))
                                            '((scripts) (edit . "[]")))))
              ((symbol-function 'completing-read) (lambda (&rest _) ""))
              ((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Went on to ask for a URL")))
              ((symbol-function 't3-shell-dashboard-edit) (lambda (&rest _) (ert-fail "Opened the script editor"))))
      (should-error (t3-shell-project-scripts) :type 'user-error)
      (should-error (t3-shell-browser) :type 'user-error))))

(ert-deftest t3-shell-stop-dev-server-stops-the-chosen-server-of-the-thread ()
  (let* ((env (t3-shell-env--make :url "https://one.invalid" :id "one" :state 'connected)) (session (t3-shell-make-session env "t"))
         (rows '(((name . "Web") (url . "http://localhost:5173/") (pid . 11) (port . 5173))
                 ((name . "Docs") (url . "http://localhost:4000/"))
                 ((name . "vite") (url . "http://localhost:5174/") (pid . 12) (port . 5174))))
         (answer t) offered asked sent said failure)
    (cl-letf (((symbol-function 't3-shell-current-session) (lambda () session))
              ((symbol-function 't3-shell-tools--host) (lambda (_) env))
              ((symbol-function 't3-shell-session-project-id) (lambda (_) "p"))
              ((symbol-function 't3-shell--continue-later) #'funcall)
              ((symbol-function 't3-shell-request)
               (lambda (_ method params callback &rest _)
                 (if (equal method "previews") (funcall callback rows nil)
                   (push (cons method params) sent)
                   (funcall callback nil failure))))
              ((symbol-function 't3-shell-read-choice)
               (lambda (_ choices &rest _) (setq offered choices) (cadr choices)))
              ((symbol-function 'yes-or-no-p) (lambda (prompt) (setq asked prompt) answer))
              ((symbol-function 'message) (lambda (&rest args) (setq said (apply #'format args)))))
      (t3-shell-stop-dev-server)
      ;; Docs was not started by this thread.
      (should (equal offered '("Web  http://localhost:5173/" "vite  http://localhost:5174/")))
      (should (string-search "vite  http://localhost:5174/" asked))
      (should (equal sent '(("preview-stop" (pid . 12) (port . 5174)))))
      (should (string-search "Stopped vite" said))
      (setq failure "This server shares a process group.")
      (t3-shell-stop-dev-server)
      (should (string-search failure said))
      (setq answer nil sent nil)
      (t3-shell-stop-dev-server)
      (should-not sent)
      (setq rows (list (nth 1 rows)))
      (should-error (t3-shell-stop-dev-server) :type 'user-error))))

(ert-deftest t3-shell-project-script-names-the-machine-it-runs-on ()
  (let* ((root (file-name-as-directory (file-truename (make-temp-file "t3-share-" t))))
         (t3-shell--projects (make-hash-table :test #'equal))
         (env (t3-shell-env--make :url "https://box.invalid" :id "e" :name "box" :state 'connected))
         (session (t3-shell-session--make :env env :env-id "e" :thread-id "t"
                                          :projection '((thread . ((projectId . "p"))))))
         asked)
    (puthash "https://box.invalid" '(((id . "p") (workspaceRoot . "/home/me/app"))) t3-shell--projects)
    (unwind-protect
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (setq asked prompt) nil)))
          (let ((t3-shell-remote-file-name-function (lambda (_e _w path) (expand-file-name path root))))
            (t3-shell-tools--run-script session '((name . "t") (command . "make"))))
          (should (string-search "on this machine" asked))
          (should-not (string-search "box" asked)))
      (delete-directory root t))))
