;;; t3-shell-review.el --- Review a thread before finishing it -*- lexical-binding: t; -*-

;;; Commentary:
;; Review is a chooser, not a macro: each selection does exactly one thing.
;; Its paths belong to the thread's server; never open a namesake local checkout.

;;; Code:

(require 't3-shell)
(require 't3-shell-lifecycle)
(autoload 't3-shell-git "t3-shell-git" nil t)

(defun t3-shell-review--latest-checkpoint (session)
  "Return the latest recorded, reviewable checkpoint in SESSION's thread."
  (let (best)
    (dolist (cp (alist-get 'checkpoints (t3-shell-session-projection session)) best)
      (when (and (equal (alist-get 'status cp) "ready") (t3-shell-string (alist-get 'runId cp))
                 (> (or (alist-get 'appRunOrdinal cp) 0) (or (alist-get 'appRunOrdinal best) 0)))
        (setq best cp)))))

(defun t3-shell-review--checkout-diff (session title cwd &optional path)
  "Show the uncommitted changes of SESSION's checkout CWD, labeled TITLE.
Start at the changes of PATH, if given."
  (t3-shell-diff-open
   (list 'checkout (t3-shell-env-url (t3-shell-session-env session)) (t3-shell-session-thread-id session) cwd)
   (format "*T3 Checkout Diff · %s*" (t3-shell-session-title session))
   session (t3-shell-session-thread-id session)
   (lambda (show)
     (t3-shell-session-call
      session "review-checkout-diff" `((checkout . ,cwd))
      (lambda (result failure)
        (let ((partial (t3-shell-truthy (alist-get 'partial result))))
          (funcall show
                   (or (t3-shell-string (alist-get 'diff result))
                       (if partial "No patch text in this preview." "No uncommitted changes reported."))
                   (concat (if partial "Partial preview" "Working tree") " · " title)
                   failure)))))
   nil path))

(defun t3-shell-review--cleanup (session title cwd)
  "Ask SESSION whether its worktree CWD, labeled TITLE, is safe to remove."
  (t3-shell-session-call
   session "review-worktree-cleanup" `((checkout . ,cwd))
   (lambda (result failure)
     (if failure (message "T3 review: %s" failure)
       (with-help-window "*T3 Worktree Cleanup*"
         (princ (concat title "\n\n"
                        (pcase (alist-get 'status result)
                          ("root" "This is a project checkout, not a removable linked worktree.")
                          ("shared" "Another thread uses this worktree. Keep it.")
                          ("dirty" "There are uncommitted files. Commit or save them before considering cleanup.")
                          ("clean" "No working-tree changes or other T3 threads were reported.\nThis does not prove the branch is merged or that ignored files are safe to lose.\nCheck the PR or branch on this host and preserve any ignored files first.")
                          (_ "The server could not verify this worktree. Keep it."))
                        "\n\nThis check does not remove files or delete the thread. T3's Settings → Worktrees → Cleanup controls automatic cleanup.\n")))))))

;;;###autoload
(defun t3-shell-review-work ()
  "Review a thread's changes and choose one separate finishing action.
Nothing is changed when the menu opens. Return on the default closes it."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  ;; What it opens reads the shell's session.
  (set-buffer (t3-shell--in-session-shell (current-buffer)))
  (let* ((session (t3-shell-lifecycle--live-session))
         (thread (t3-shell-session-thread session))
         (env (t3-shell-session-env session))
         (id (t3-shell-session-thread-id session))
         (host (t3-shell-env-id env))
         (cwd (t3-shell--context-workspace session))
         (branch (t3-shell-string (alist-get 'branch thread)))
         (cp (t3-shell-review--latest-checkpoint session))
         (pr (t3-shell--pull-request session))
         (url (t3-shell-string (alist-get 'url pr)))
         (fork (equal "fork" (t3-shell-get thread 'lineage 'relationshipToParent)))
         (archived (t3-shell-string (alist-get 'archivedAt thread)))
         (settled (or (equal "settled" (alist-get 'settledOverride thread))
                      (equal "settled" (alist-get 'shelf (t3-shell-session-row session)))))
         (title (format "%s · %s\nCheckout: %s%s"
                        (t3-shell-env-display-label env) (t3-shell-session-title session) (or cwd "unknown")
                        (if branch (format "  [%s]" branch) "")))
         (choices `(("Close without changes" . close)
                    ,@(when cwd '(("View uncommitted checkout diff" . diff) ("Git status and actions" . git)))
                    ,@(when cp `((,(format "View recorded checkpoint (turn %s)" (alist-get 'appRunOrdinal cp)) . checkpoint)))
                    ,@(when (and url (string-match-p "\\`https?://" url))
                        `((,(format "Open pull request %s" (t3-shell-pull-request-label pr)) . pr)))
                    ,@(when fork '(("Send fork context to source conversation (not a Git merge)" . merge-back)))
                    ,@(unless archived
                        `((,(if settled "Move thread back to active" "Settle thread (mark done)") . ,(if settled "unsettle" "settle"))))
                    (,(if archived "Restore archived thread" "Archive thread (hide from active list)") . ,(if archived "restore" "archive"))
                    ,@(when (and cwd (t3-shell-string (alist-get 'worktreePath thread)))
                        '(("Check worktree cleanup (read-only)" . cleanup))))))
    (unless (and (eq (t3-shell-env-state env) 'connected) (not (t3-shell-env-handshake-in-flight env))
                 (t3-shell-string host) (equal (t3-shell-session-env-id session) host) thread)
      (user-error "Reconnect to the thread's own server and reopen it to review"))
    (let ((choice (cdr (assoc (completing-read
                               "Review work: "
                               choices nil t nil nil (caar choices))
                              choices))))
      (unless (or (eq choice 'close) (null choice))
        (unless (and (eq (t3-shell-env-state env) 'connected) (not (t3-shell-env-handshake-in-flight env))
                     (eq session t3-shell--session) (equal id (t3-shell-session-thread-id session))
                     (equal host (t3-shell-env-id env)) (equal cwd (t3-shell--context-workspace session)))
          (user-error "The thread or checkout changed. Reopen Review work"))
        (pcase choice
          ('git (t3-shell-git))
          ('diff (t3-shell-review--checkout-diff session title cwd))
          ('cleanup (t3-shell-review--cleanup session title cwd))
          ('checkpoint (t3-shell-lifecycle--checkpoint-diff session id (alist-get 'runId cp)))
          ('pr (browse-url url))
          ('merge-back (t3-shell-merge-back))
          ((pred stringp)
           (t3-shell-session-call session "thread-organize" `((action . ,choice))
                                  (lambda (_result failure)
                                    (message "%s" (or failure (format "T3: %s (%s)" (t3-shell-session-title session) choice)))))))))))

(provide 't3-shell-review)
;;; t3-shell-review.el ends here
