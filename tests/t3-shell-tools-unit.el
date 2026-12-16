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
