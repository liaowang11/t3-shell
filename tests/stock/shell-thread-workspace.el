;;; shell-thread-workspace.el --- T3 Shell: where a started thread runs -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lifecycle-lib" (file-name-directory (macroexp-file-name))) nil t))

(defun t3-ws-notices (shell) (with-current-buffer shell (buffer-substring-no-properties (point-min) t3-shell--input-start)))

(defun t3-ws-look (shell)
  "Show SHELL and have it check its branch now."
  (switch-to-buffer shell)
  (setq t3-shell--branch-checked 0)
  (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t))) (t3-shell--visit-shown)))

(defun t3-ws-branch (shell) (alist-get 'branch (t3-shell-test-thread shell)))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (root (file-truename (getenv "T3_TEST_ROOT")))
          (project (t3-shell-test-project env root))
          (on (lambda () (t3-lc-git root "branch" "--show-current")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access" :workspace-strategy ((type . "root") (branch . "main"))) t)))
     ;; Restore: somebody else checked out another branch in the project folder.
     (t3-lc-turn shell "workspace: start on main" "WORKSPACE-REPLY")
     (unless (equal "main" (t3-ws-branch shell)) (error "The thread is on %S" (t3-ws-branch shell)))
     (t3-lc-git root "switch" "topic")
     (with-temp-buffer (insert "changed\n") (write-region nil nil (expand-file-name "README.md" root)))
     (t3-ws-look shell)
     (t3-shell-test-wait "the notice" (lambda () (string-search "Branch changed from main to topic" (t3-ws-notices shell))) 30)
     (t3-lc-snap "01-branch-changed")
     (let (asked)
       (cl-letf (((symbol-function 'yes-or-no-p) (lambda (q) (push q asked) t)))
         (with-current-buffer shell
           (goto-char (point-min))
           (search-forward "[ Restore branch")
           (t3-shell-ui-press)
           (goto-char (point-max)))
         (t3-shell-test-wait "main again" (lambda () (equal "main" (funcall on))) 30))
       (unless (and (= 1 (length asked)) (string-search "uncommitted changes" (car asked))) (error "Asked %S" asked)))
     (t3-shell-test-wait "the notice to go" (lambda () (not (string-search "Branch changed" (t3-ws-notices shell)))) 30)
     (unless (equal "changed\n" (t3-lc-read-file (expand-file-name "README.md" root))) (error "The restore lost the changes"))
     (t3-lc-git root "checkout" "README.md")
     (princ "Restore branch: the notice named both branches, asked about uncommitted changes and kept them.\n")
     ;; Or go on where the checkout is now: the prompt makes that branch the thread's.
     (t3-lc-git root "switch" "topic")
     (t3-ws-look shell)
     (t3-shell-test-wait "the notice again" (lambda () (string-search "Branch changed from main to topic" (t3-ws-notices shell))) 30)
     (t3-lc-turn shell "workspace: go on here" "WORKSPACE-REPLY")
     (t3-shell-test-wait "the recorded branch" (lambda () (equal "topic" (t3-ws-branch shell))) 30)
     (when (string-search "Branch changed" (t3-ws-notices shell)) (error "The notice stayed after the prompt"))
     (princ "A prompt sent on the other branch made it the thread's branch.\n")
     (princ "PASS shell-thread-workspace\n"))))
