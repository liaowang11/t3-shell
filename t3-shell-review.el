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

(defvar-keymap t3-shell-review-diff-mode-map
  :parent special-mode-map
  "M-g f" #'t3-shell-checkpoint-goto-file)

(define-derived-mode t3-shell-review-diff-mode special-mode "T3 Checkout Diff"
  "Display a diff from another checkout without applying it to local files."
  (setq-local font-lock-defaults diff-font-lock-defaults
              t3-shell-checkpoint-files (t3-shell-checkpoint-index)))

(defun t3-shell-review--checkout (session title cwd method)
  "Ask SESSION to review CWD via read-only METHOD, labeled TITLE."
  (t3-shell-session-call
   session method `((checkout . ,cwd))
   (lambda (result failure)
     (cond (failure (message "T3 review: %s" failure))
           ((equal method "review-checkout-diff")
            (let ((buffer (generate-new-buffer "*T3 Checkout Diff*")))
              (with-current-buffer buffer
                (setq default-directory temporary-file-directory)
                (insert (or (t3-shell-string (alist-get 'diff result))
                            (if (t3-shell-truthy (alist-get 'partial result)) "No patch text in this preview."
                              "No uncommitted changes reported.")))
                (t3-shell-review-diff-mode)
                (setq header-line-format
                      (list (concat (replace-regexp-in-string "\n" " · " title) " · working tree"
                                    (if (t3-shell-truthy (alist-get 'partial result)) " (partial preview)" ""))))
                (goto-char (point-min))
                (set-buffer-modified-p nil))
              (pop-to-buffer buffer)))
           (t
            (with-help-window "*T3 Worktree Cleanup*"
              (princ (concat title "\n\n"
                             (pcase (alist-get 'status result)
                               ("root" "This is a project checkout, not a removable linked worktree.")
                               ("shared" "Another thread uses this worktree. Keep it.")
                               ("dirty" "There are uncommitted files. Commit or save them before considering cleanup.")
                               ("clean" "No working-tree changes or other T3 threads were reported.\nThis does not prove the branch is merged or that ignored files are safe to lose.\nCheck the PR or branch on this host and preserve any ignored files first.")
                               (_ "The server could not verify this worktree. Keep it."))
                             "\n\nThis check does not remove files or delete the thread. T3's Settings → Worktrees → Cleanup controls automatic cleanup.\n"))))))))

;;;###autoload
(defun t3-shell-review-work ()
  "Review a thread's changes and choose one separate finishing action.
Nothing is changed when the menu opens. Return on the default closes it."
  (interactive nil t3-shell-mode)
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
         (title (format "%s (%s) · %s [%s]\nCheckout: %s%s"
                        (t3-shell-env-label env) (t3-shell-env-url env)
                        (t3-shell-session-title session) id (or cwd "unknown")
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
                               (format "Review work · %s\nGit merging is separate; settle/archive organize the conversation.\nAction: " title)
                               choices nil t nil nil (caar choices))
                              choices))))
      (unless (or (eq choice 'close) (null choice))
        (unless (and (eq (t3-shell-env-state env) 'connected) (not (t3-shell-env-handshake-in-flight env))
                     (eq session t3-shell--session) (equal id (t3-shell-session-thread-id session))
                     (equal host (t3-shell-env-id env)) (equal cwd (t3-shell--context-workspace session)))
          (user-error "The thread or checkout changed. Reopen Review work"))
        (pcase choice
          ('git (t3-shell-git))
          ('diff (t3-shell-review--checkout session title cwd "review-checkout-diff"))
          ('cleanup (t3-shell-review--checkout session title cwd "review-worktree-cleanup"))
          ('checkpoint (t3-shell-lifecycle--checkpoint-diff session id (alist-get 'runId cp)))
          ('pr (browse-url url))
          ('merge-back (t3-shell-merge-back))
          ((pred stringp)
           (t3-shell-session-call session "thread-organize" `((action . ,choice))
                                  (lambda (_result failure)
                                    (message "%s" (or failure (format "T3: %s (%s)" (t3-shell-session-title session) choice)))))))))))

(provide 't3-shell-review)
;;; t3-shell-review.el ends here
