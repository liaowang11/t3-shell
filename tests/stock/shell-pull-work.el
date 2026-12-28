;;; shell-pull-work.el --- Work on a pull request from its page -*- lexical-binding: t; -*-
;; Stock T3 checks the pull request out from its fork, a file:// remote, and a fake provider answers.
(eval-and-compile (load (expand-file-name "shell-pull-lib" (file-name-directory (macroexp-file-name))) nil t))

(defun t3-pull-stock--git (directory &rest args)
  "The output of git ARGS in DIRECTORY."
  (string-trim (with-output-to-string (with-current-buffer standard-output
                                        (unless (eq 0 (apply #'process-file "git" nil t nil "-C" directory args)) (error "git %S failed" args))))))

(defun t3-pull-stock--draft (page)
  "Wait for the shell that replaces PAGE and return it."
  (t3-shell-test-wait "the draft" (lambda () (with-current-buffer (window-buffer) (derived-mode-p 't3-shell-mode))) 100)
  (when (eq page (window-buffer)) (error "Still on the page"))
  (window-buffer))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect)) (root (file-truename (getenv "T3_TEST_FIXTURE"))) page draft thread-id)
     (t3-shell-pull-requests env)
     (t3-pull-stock--sees (window-buffer) "Fixture pull request")
     (setq page (t3-pull-stock--key (window-buffer) "RET" "Fixture pull request"))
     (t3-pull-stock--sees page "unit tests · required")
     ;; Fix: a worktree at the head, and a prompt that quotes what failed.  Nothing is sent.
     (t3-pull-stock--act page "Fix failing checks and review comments" "New thread in its own worktree")
     (setq draft (t3-pull-stock--draft page))
     (let* ((session (t3-shell-test-session draft)) (prompt (with-current-buffer draft (t3-shell--input)))
            (worktree (t3-shell-get (plist-get (t3-shell-session-draft session) :workspace-strategy) 'worktreePath)))
       (dolist (part '("Fix the actionable findings on PR #7" "> maintainer: Why two?" "> unit tests"))
         (unless (string-search part prompt) (error "The prompt lacks %S: %s" part prompt)))
       (when (string-search "Settled already" prompt) (error "The prompt has a resolved thread"))
       (when (t3-shell-session-thread-id session) (error "The prompt was sent"))
       (unless (equal (getenv "T3_TEST_PR_HEAD_OID") (t3-pull-stock--git worktree "rev-parse" "HEAD"))
         (error "The worktree is not at the head of the pull request"))
       (unless (equal "main" (t3-pull-stock--git root "branch" "--show-current")) (error "The project's own checkout moved"))
       (delete-other-windows)
       (t3-stock-snap "01-draft")
       (princ "Fix prepared a worktree at the head and an unsent prompt with the check and the open thread.\n")
       ;; RET sends it, and the new thread is the pull request's.
       (with-current-buffer draft (goto-char (point-max)) (call-interactively #'t3-shell-return))
       (t3-shell-test-wait "the thread" (lambda () (setq thread-id (t3-shell-session-thread-id session))) 60)
       (t3-shell-test-wait "its link" (lambda () (equal 7 (alist-get 'number (car (alist-get 'pullRequests (t3-shell-row env thread-id)))))) 60)
       (t3-pull-stock--sees draft "GITHUB-ACK reply."))
     ;; A question can go to that thread.
     (let* ((places (car (t3-pull-stock--act page "Ask an agent about this pull request" "In thread: ")))
            (shell (t3-pull-stock--draft page)))
       (unless (and (eq draft shell) (= 2 (length places))) (error "Asked in %S, offered %S" shell places))
       (unless (string-search "Do not change any code" (with-current-buffer shell (t3-shell--input))) (error "No question draft"))
       (princ "A question about it is drafted in the thread that is linked to it.\n"))
     ;; Check out here: the project's own checkout switches, with an empty draft on it.
     (t3-pull-stock--act page "Check out this pull request" "New thread in the project's own checkout")
     (let ((shell (t3-pull-stock--draft page)))
       (unless (string-blank-p (with-current-buffer shell (t3-shell--input))) (error "A checkout wrote a prompt"))
       (when (equal "main" (t3-pull-stock--git root "branch" "--show-current")) (error "The checkout did not switch"))
       (princ (format "The project's own checkout is on %s.\n" (t3-pull-stock--git root "branch" "--show-current"))))
     (princ "PASS shell-pull-work\n"))))
