;;; t3-shell-git.el --- Checkout-aware T3 Git actions -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)
(require 't3-shell-review)

(defconst t3-shell-git--actions
  '(("Commit marked files" . "commit")
    ("Push existing commits only" . "push")
    ("Pull from upstream (fast-forward only)" . "pull")
    ("Push if needed and create a pull request" . "create_pr")
    ("Commit marked files and push" . "commit_push")
    ("Commit marked files, push and create a pull request" . "commit_push_pr")))

(defvar-local t3-shell-git--session nil)
(defvar-local t3-shell-git--target nil)
(defvar-local t3-shell-git--status nil)
(defvar-local t3-shell-git--marked nil)
(defvar-local t3-shell-git--busy nil)
(defvar-local t3-shell-git--last nil)

(defun t3-shell-git--in-buffer ()
  "Signal a `user-error' unless this is a T3 Git buffer."
  (unless (derived-mode-p 't3-shell-git-mode) (user-error "Not in a T3 Git buffer")))

(defun t3-shell-git--check ()
  "Check the host, original thread and server checkout before any request."
  (t3-shell-git--in-buffer)
  (let ((env (t3-shell-dashboard-host)) (session t3-shell-git--session))
    (unless (and (t3-shell-session-live-p session) (eq env (t3-shell-session-env session))
                 (equal (t3-shell-session-env-id session) (t3-shell-env-id env))
                 (equal (t3-shell-session-thread-id session) (alist-get 'threadId t3-shell-git--target))
                 (equal (t3-shell--context-workspace session) (alist-get 'checkout t3-shell-git--target)))
      (user-error "The thread or checkout changed. Reopen Git status"))
    env))

(defun t3-shell-git--render (status)
  (let* ((inhibit-read-only t) (selected (get-text-property (point) 't3-shell-git-path))
         (branch (alist-get 'refName status)) (tree (alist-get 'workingTree status))
         (pr (alist-get 'pr status)) (ahead (alist-get 'aheadCount status)) (behind (alist-get 'behindCount status))
         position)
    (unless (equal (alist-get 'revision status) (alist-get 'revision t3-shell-git--status))
      (setq t3-shell-git--marked nil))
    (setq t3-shell-git--status status)
    (erase-buffer)
    (insert (propertize (or branch "Detached HEAD") 'face 'bold)
            (if (t3-shell-truthy (alist-get 'isDefaultRef status)) (propertize "  default branch" 'face 'warning) "")
            (if (t3-shell-truthy (alist-get 'hasUpstream status)) "  ·  tracking upstream" "  ·  no upstream")
            (format "  ·  %d ahead  %d behind\n" ahead behind)
            (alist-get 'checkout t3-shell-git--target) "\n")
    (when pr (insert (format "#%s  %s  ·  %s   o open\n" (alist-get 'number pr)
                             (t3-shell--one-line (alist-get 'title pr)) (alist-get 'state pr))))
    (when t3-shell-git--last (insert "\n" t3-shell-git--last "\n"))
    (insert (propertize (substitute-command-keys
                         (concat "\n\\<t3-shell-git-mode-map>\\[t3-shell-git-mark] mark   "
                                 "\\[t3-shell-git-unmark] unmark   \\[t3-shell-git-unmark-all] unmark all   "
                                 "\\[t3-shell-git-toggle-marks] toggle all   \\[t3-shell-git-diff] diff   "
                                 "\\[t3-shell-git-action] choose action\n"))
                        'face 'shadow))
    (cond ((not branch) (insert "Check out a branch before changing this repository.\n"))
          ((and (> behind 0) (> ahead 0)) (insert "The branch has diverged. Reconcile it before publishing.\n"))
          ((and (> behind 0) (t3-shell-truthy (alist-get 'hasWorkingTreeChanges status)))
           (insert "Save local changes before pulling.\n"))
          ((and (not (t3-shell-truthy (alist-get 'hasUpstream status)))
                (not (t3-shell-truthy (alist-get 'hasPrimaryRemote status))))
           (insert "No upstream or primary remote for publishing.\n")))
    (insert "\n" (propertize (format "Working tree  ·  %d marked\n" (length t3-shell-git--marked)) 'face 'bold))
    (unless (t3-shell-truthy (alist-get 'hasWorkingTreeChanges status)) (insert "No changes.\n"))
    (when (and branch (t3-shell-truthy (alist-get 'hasWorkingTreeChanges status))
               (not (member "commit" (alist-get 'actions status))))
      (insert "T3 could not verify the full file list at this checkout root.\n"))
    (dolist (file (alist-get 'files tree))
      (let ((path (alist-get 'path file)) (start (point)))
        (when (equal path selected) (setq position start))
        (insert (if (member path t3-shell-git--marked) (propertize "* " 'face 'success) "  ")
                (format "+%-5d -%-5d  %s\n" (alist-get 'insertions file) (alist-get 'deletions file)
                        (if (string-match-p "[[:cntrl:]]" path) (json-serialize path) path)))
        (put-text-property start (point) 't3-shell-git-path path)))
    (goto-char (or position (text-property-not-all (point-min) (point-max) 't3-shell-git-path nil) (point-min)))))

(defun t3-shell-git--refresh ()
  (t3-shell-git--check)
  (t3-shell-dashboard-read "git-status" t3-shell-git--target #'t3-shell-git--render))

(defun t3-shell-git--set-mark (mark)
  "Mark the file at point when MARK is non-nil, else unmark it; move down."
  (t3-shell-git--in-buffer)
  (let ((path (or (get-text-property (point) 't3-shell-git-path) (user-error "Move to a changed file"))))
    (setq t3-shell-git--marked (if mark (cons path (delete path t3-shell-git--marked))
                                 (delete path t3-shell-git--marked)))
    (t3-shell-git--render t3-shell-git--status)
    (forward-line 1)))

(defun t3-shell-git-mark ()
  "Mark the file at point for the next commit and move down."
  (interactive nil t3-shell-git-mode)
  (t3-shell-git--set-mark t))

(defun t3-shell-git-unmark ()
  "Unmark the file at point and move down."
  (interactive nil t3-shell-git-mode)
  (t3-shell-git--set-mark nil))

(defun t3-shell-git-unmark-all ()
  "Clear the selection without touching the Git index."
  (interactive nil t3-shell-git-mode)
  (t3-shell-git--in-buffer)
  (setq t3-shell-git--marked nil)
  (when t3-shell-git--status (t3-shell-git--render t3-shell-git--status)))

(defun t3-shell-git-toggle-marks ()
  "Mark every unmarked changed file and unmark every marked one."
  (interactive nil t3-shell-git-mode)
  (t3-shell-git--in-buffer)
  (when t3-shell-git--status
    (setq t3-shell-git--marked
          (seq-remove (lambda (path) (member path t3-shell-git--marked))
                      (mapcar (lambda (file) (alist-get 'path file))
                              (alist-get 'files (alist-get 'workingTree t3-shell-git--status)))))
    (t3-shell-git--render t3-shell-git--status)))

(defun t3-shell-git-diff ()
  "Read the current checkout's working-tree diff."
  (interactive nil t3-shell-git-mode)
  (let* ((env (t3-shell-git--check)) (path (alist-get 'checkout t3-shell-git--target)))
    (t3-shell-review--checkout t3-shell-git--session (concat (t3-shell-env-display-label env t) " · " path)
                               path "review-checkout-diff")))

(defun t3-shell-git-open-pr ()
  "Open the current pull request in the browser."
  (interactive nil t3-shell-git-mode)
  (t3-shell-git--in-buffer)
  (let ((url (t3-shell-get t3-shell-git--status 'pr 'url)))
    (unless (and url (t3-shell--url-origin url)) (user-error "No web pull request here"))
    (browse-url url)))

(defun t3-shell-git--summary (result)
  (let ((commit (alist-get 'commit result)) (push (alist-get 'push result)) (pr (alist-get 'pr result)))
    (string-join
     (delq nil
           (list (pcase (alist-get 'status result)
                   ("pulled" (format "Pulled %s" (alist-get 'upstreamRef result)))
                   ("skipped_up_to_date" "Already up to date"))
                 (pcase (alist-get 'status commit)
                   ("created" (string-join (delq nil (list "Committed" (alist-get 'commitSha commit) (alist-get 'subject commit))) " "))
                   ("skipped_no_changes" "No changes to commit"))
                 (pcase (alist-get 'status push)
                   ("pushed" (string-join (delq nil (list "Pushed" (alist-get 'upstreamBranch push))) " "))
                   ("skipped_up_to_date" "Remote up to date"))
                 (when (member (alist-get 'status pr) '("created" "opened_existing"))
                   (format "Pull request %s" (or (alist-get 'url pr) (alist-get 'number pr)))))) " · ")))

(defun t3-shell-git-action ()
  "Choose and confirm a Git action on the displayed branch and checkout.
Answering no at the confirmation does nothing."
  (interactive nil t3-shell-git-mode)
  (let* ((env (t3-shell-git--check)) (status t3-shell-git--status) (buffer (current-buffer))
         (target t3-shell-git--target) (branch (alist-get 'refName status))
         (choices (seq-filter (lambda (entry) (member (cdr entry) (alist-get 'actions status))) t3-shell-git--actions)))
    (when t3-shell-git--busy (user-error "A Git action is in progress"))
    (unless choices (user-error "No Git action available. Refresh or review the checkout"))
    (let* ((label (completing-read "Git action: " choices nil t))
           (action (or (cdr (assoc label choices)) (user-error "Choose a Git action")))
           (commit (string-prefix-p "commit" action))
           (paths (when commit
                    (or (reverse t3-shell-git--marked)
                        (user-error (substitute-command-keys
                                     "Mark files with \\<t3-shell-git-mode-map>\\[t3-shell-git-mark] before committing")))))
           (subject (when commit (string-trim (read-string "Commit message: ")))))
      (when (and subject (string-empty-p subject)) (user-error "Enter a commit message"))
      (when (yes-or-no-p
             (concat label " on " (t3-shell-env-display-label env t) "\n" (alist-get 'checkout target) "  [" branch "]"
                     (when (t3-shell-truthy (alist-get 'isDefaultRef status)) "  DEFAULT BRANCH")
                     (when commit (format "\nStage and commit %d marked file(s)\n%s\nMessage: %s" (length paths)
                                          (mapconcat #'json-serialize paths "\n") subject))
                     (when (and (not commit) (t3-shell-truthy (alist-get 'hasWorkingTreeChanges status)))
                       "\nUncommitted changes stay in the checkout.")
                     "\nProceed? "))
        (unless (and (eq env (t3-shell-git--check)) (eq status t3-shell-git--status) (eq target t3-shell-git--target)
                     (not t3-shell-git--busy) (or (not commit) (equal paths (reverse t3-shell-git--marked))))
          (user-error "Git status or selection changed. Review it again"))
        (setq t3-shell-git--busy t mode-line-process " Git active…")
        (force-mode-line-update)
        (t3-shell-request
         env "git-action" `(,@target (action . ,action) (expectedBranch . ,branch) (revision . ,(alist-get 'revision status))
                                     ,@(when commit `((filePaths . ,(vconcat paths)) (commitMessage . ,subject))))
         (lambda (result failure)
           (let ((summary (or failure (t3-shell-git--summary result))))
             (message "T3 Git · %s · %s" branch summary)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq t3-shell-git--busy nil mode-line-process nil)
                 (when (eq target t3-shell-git--target)
                   (setq t3-shell-git--last (propertize summary 'face (if failure 'warning 'success)))
                   (when (and commit (not failure)) (setq t3-shell-git--marked nil))
                   (t3-shell-git--refresh)))))) 180)))))

(defvar-keymap t3-shell-git-mode-map
  :parent special-mode-map
  "m" #'t3-shell-git-mark "u" #'t3-shell-git-unmark "U" #'t3-shell-git-unmark-all
  "t" #'t3-shell-git-toggle-marks "d" #'t3-shell-git-diff
  "a" #'t3-shell-git-action "o" #'t3-shell-git-open-pr "n" #'next-line "p" #'previous-line)
(define-derived-mode t3-shell-git-mode special-mode "T3 Git"
  "Inspect Git status and confirm actions on a T3 checkout.")
(t3-shell--evil-panel-keys t3-shell-git-mode-map "m" "a" "u" "U" "t" "o" "d")

;;;###autoload
(defun t3-shell-git ()
  "Show Git status and actions for the current thread on its own host."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session)) (env (t3-shell-session-env session))
         (id (or (t3-shell-session-thread-id session) (user-error "Open a thread first")))
         (cwd (or (t3-shell--context-workspace session) (user-error "No checkout for this thread")))
         (target `((threadId . ,id) (checkout . ,cwd))))
    (unless (and (t3-shell-env-ready-p env) (t3-shell-session-env-id session)
                 (equal (t3-shell-session-env-id session) (t3-shell-env-id env)))
      (user-error "Reconnect to the thread's original server"))
    (t3-shell-dashboard-open env (concat "Git · " id) #'t3-shell-git-mode #'t3-shell-git--refresh)
    (unless (and (eq session t3-shell-git--session) (equal target t3-shell-git--target))
      (setq t3-shell-git--session session t3-shell-git--target target t3-shell-git--marked nil
            t3-shell-git--status nil t3-shell-git--last nil)
      (let ((inhibit-read-only t)) (erase-buffer)))
    (t3-shell-git--refresh)
    (current-buffer)))

(provide 't3-shell-git)
;;; t3-shell-git.el ends here
