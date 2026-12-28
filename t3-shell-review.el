;;; t3-shell-review.el --- Review a thread before finishing it -*- lexical-binding: t; -*-

;;; Commentary:
;; Review is a chooser, not a macro: each selection does exactly one thing.
;; Its paths belong to the thread's server; never open a namesake local checkout.

;;; Code:

(require 't3-shell)
(autoload 't3-shell-forge-open-pull-request "t3-shell-forge")
(require 't3-shell-lifecycle)
(autoload 't3-shell-git "t3-shell-git" nil t)

(defun t3-shell-review--latest-checkpoint (session)
  "Return the latest recorded, reviewable checkpoint in SESSION's thread."
  (let (best)
    (dolist (cp (alist-get 'checkpoints (t3-shell-session-projection session)) best)
      (when (and (equal (alist-get 'status cp) "ready") (t3-shell-string (alist-get 'runId cp))
                 (> (or (alist-get 'appRunOrdinal cp) 0) (or (alist-get 'appRunOrdinal best) 0)))
        (setq best cp)))))

(defvar-local t3-shell-review--chosen-base nil
  "The base branch chosen in this shell, as (CHECKOUT . REF), or nil.")

(defun t3-shell-review--base (session cwd)
  "The base branch chosen for the changes of SESSION in CWD, or nil."
  (when-let* ((shell (t3-shell-session-buffer session)) ((buffer-live-p shell))
              (chosen (buffer-local-value 't3-shell-review--chosen-base shell)) ((equal cwd (car chosen))))
    (cdr chosen)))

(defun t3-shell-review--checkout-diff (session title cwd &optional path base commit)
  "Show the uncommitted changes of SESSION's checkout CWD, labeled TITLE.
Start at the changes of PATH, if given.  With BASE, show all changes since the
branch left its base, and with COMMIT, as T3 lists it, those of that commit."
  (t3-shell-diff-open
   (list (cond (commit 'commit) (base 'branch) (t 'checkout))
         (t3-shell-env-url (t3-shell-session-env session)) (t3-shell-session-thread-id session) cwd)
   (format (cond (commit "*T3 Commit · %s*") (base "*T3 Branch Diff · %s*") (t "*T3 Checkout Diff · %s*")) (t3-shell-session-title session))
   session (t3-shell-session-thread-id session)
   (lambda (show)
     (t3-shell-session-call
      session "review-checkout-diff"
      `((checkout . ,cwd)
        ,@(cond (commit `((commit . ,(alist-get 'sha commit))))
                (base `((base . t) ,@(when-let* ((ref (t3-shell-review--base session cwd))) `((baseRef . ,ref))))))
        ,@(and (t3-shell-diff-ignore-whitespace-p) '((ignoreWhitespace . t))))
      (lambda (result failure)
        (let ((partial (t3-shell-truthy (alist-get 'partial result))))
          (funcall show
                   (or (t3-shell-string (alist-get 'diff result))
                       (cond (partial "No patch text in this preview.") (commit "No changes in this commit.")
                             (base "No changes since the base branch.") (t "No uncommitted changes reported.")))
                   (concat (if partial "Partial preview · " "")
                           (cond (commit (concat "Commit " (t3-shell-review--commit-name commit)))
                                 (base (format "Since %s" (or (alist-get 'base result) "the base branch"))) (t "Working tree"))
                           " · " title)
                   failure (alist-get 'folder result) (alist-get 'tests result))))))
   nil path :whitespace t
   :base (when (and base (not commit)) (lambda () (t3-shell-review--choose-base session title cwd)))))

(defun t3-shell-review--check-checkout (session cwd)
  "Signal a user error unless SESSION still works in CWD on its server."
  (t3-shell-session-check-server session)
  (unless (and (t3-shell-session-live-p session) (equal cwd (t3-shell--context-workspace session)))
    (user-error "The thread or checkout changed. Reopen Review work")))

(defun t3-shell-review--ask (session cwd method params callback)
  "Call METHOD of SESSION in CWD with PARAMS, then CALLBACK, which may prompt.
It gets the result, unless the user has left the page shown now by then."
  ;; Called from the reading page, the current buffer is the shell.
  (let ((origin (t3-shell-shown)))
    (t3-shell-session-call
     session method `((checkout . ,cwd) ,@params)
     (lambda (result failure)
       (if failure (message "T3 review: %s" failure)
         (t3-shell--continue-later
          (lambda ()
            (when (equal origin (t3-shell-shown))
              (t3-shell-review--check-checkout session cwd)
              (funcall callback result)))))))))

(defun t3-shell-review--choose-base (session title cwd)
  "Ask what the changes of SESSION in CWD, labeled TITLE, are against; show them."
  (t3-shell-review--ask
   session cwd "thread-list-refs" nil
   (lambda (refs)
     (let* ((others (seq-remove (lambda (ref) (t3-shell-truthy (alist-get 'current ref))) refs))
            (choices (t3-shell-distinct-choices
                      `(("Automatic") ,@(mapcar (lambda (ref) (cons (t3-shell-lifecycle-ref-label ref) (alist-get 'name ref))) others))
                      (lambda (name) (if name "branch" "let T3 choose"))))
            (chosen (car (rassoc (t3-shell-review--base session cwd) choices)))
            (ref (cdr (assoc (t3-shell-read-choice (format-prompt "Base branch" chosen) (t3-shell-table-in-order choices) nil chosen) choices)))
            (shell (t3-shell-session-buffer session)))
       (t3-shell-review--check-checkout session cwd)
       (when (buffer-live-p shell)
         (with-current-buffer shell (setq t3-shell-review--chosen-base (cons cwd ref))))
       (t3-shell-review--checkout-diff session title cwd nil t)))))

(defun t3-shell-review--commit-name (commit)
  "COMMIT by its short id and subject."
  (format "%s %s" (substring (alist-get 'sha commit) 0 7) (t3-shell--one-line (alist-get 'subject commit))))

(defun t3-shell-review--commits (session title cwd)
  "Ask for a commit of the branch of SESSION in CWD, labeled TITLE; show it."
  (t3-shell-review--ask
   session cwd "review-commits" (when-let* ((ref (t3-shell-review--base session cwd))) `((baseRef . ,ref)))
   (lambda (result)
     (let* ((commits (alist-get 'commits result))
            (choices (t3-shell-distinct-choices
                      (mapcar (lambda (commit)
                                (cons (concat (t3-shell-review--commit-name commit)
                                              (when-let* ((age (t3-shell-age (alist-get 'committedAt commit)))) (concat " · " age)))
                                      commit))
                              commits)
                      (lambda (commit) (alist-get 'sha commit)))))
       (if (null choices) (message "No commits since the base branch")
         (let ((commit (cdr (assoc (t3-shell-read-choice (if (t3-shell-truthy (alist-get 'truncated result))
                                                             (format "Commit (newest %d): " (length commits)) "Commit: ")
                                                         (t3-shell-table-in-order choices))
                                   choices))))
           (t3-shell-review--check-checkout session cwd)
           (t3-shell-review--checkout-diff session title cwd nil nil commit)))))))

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
  (let* ((session (t3-shell-lifecycle--live-session))
         (thread (t3-shell-session-thread session))
         (env (t3-shell-session-env session))
         (id (t3-shell-session-thread-id session))
         (host (t3-shell-env-id env))
         (cwd (t3-shell--context-workspace session))
         (branch (t3-shell--branch-label session))
         (cp (t3-shell-review--latest-checkpoint session))
         (pr (t3-shell--pull-request session))
         (url (t3-shell-string (alist-get 'url pr)))
         (fork (equal "fork" (t3-shell-get thread 'lineage 'relationshipToParent)))
         (title (format "%s · %s\nCheckout: %s%s"
                        (t3-shell-env-display-label env) (t3-shell-session-title session) (or cwd "unknown")
                        (if branch (format "  [%s]" branch) "")))
         (choices `(("Close without changes" . close)
                    ,@(when cwd '(("View uncommitted checkout diff" . diff) ("View all changes since the base branch" . base)
                                  ("View all changes since another branch…" . choose-base) ("View the changes of one commit…" . commit)
                                  ("Git status and actions" . git)))
                    ,@(when cp `((,(format "View recorded checkpoint (turn %s)" (alist-get 'appRunOrdinal cp)) . checkpoint)))
                    ,@(when (and url (string-match-p "\\`https?://" url))
                        `((,(format "Open pull request in the browser: %s" (t3-shell-pull-request-label pr)) . pr)))
                    ,@(when (and (t3-shell-string (alist-get 'host pr)) (t3-shell-string (alist-get 'repository pr)))
                        `((,(format "Read pull request here: %s" (t3-shell-pull-request-label pr)) . pr-here)))
                    ,@(when fork '(("Send fork context to source conversation (not a Git merge)" . merge-back)))
                    ,@(when (and cwd (t3-shell-string (alist-get 'worktreePath thread)))
                        '(("Check worktree cleanup (read-only)" . cleanup))))))
    (t3-shell-session-check-server session)
    (unless (and (t3-shell-string host) (equal (t3-shell-session-env-id session) host) thread)
      (user-error "T3 has not opened this thread yet; open it again to review its work"))
    (let ((choice (cdr (assoc (completing-read
                               "Review work: "
                               choices nil t nil nil (caar choices))
                              choices))))
      (unless (or (eq choice 'close) (null choice))
        (unless (and (eq (t3-shell-env-state env) 'connected) (not (t3-shell-env-handshake-in-flight env))
                     (eq session (t3-shell-lifecycle--session)) (equal id (t3-shell-session-thread-id session))
                     (equal host (t3-shell-env-id env)) (equal cwd (t3-shell--context-workspace session)))
          (user-error "The thread or checkout changed. Reopen Review work"))
        (pcase choice
          ('git (t3-shell-git))
          ('diff (t3-shell-review--checkout-diff session title cwd))
          ('base (t3-shell-review--checkout-diff session title cwd nil t))
          ('choose-base (t3-shell-review--choose-base session title cwd))
          ('commit (t3-shell-review--commits session title cwd))
          ('cleanup (t3-shell-review--cleanup session title cwd))
          ('checkpoint (t3-shell-lifecycle--checkpoint-diff session id (alist-get 'runId cp)))
          ('pr (browse-url url))
          ('pr-here (t3-shell-forge-open-pull-request env (alist-get 'projectId thread) pr))
          ('merge-back (t3-shell-merge-back)))))))

(provide 't3-shell-review)
;;; t3-shell-review.el ends here
