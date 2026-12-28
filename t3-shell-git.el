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
    ("Commit marked files, push and create a pull request" . "commit_push_pr")
    ("Initialize Git" . "init")
    ("Publish repository" . "publish")))

(defvar-local t3-shell-git--session nil)
(defvar-local t3-shell-git--target nil)
(defvar-local t3-shell-git--status nil)
(defvar-local t3-shell-git--marked nil)
(defvar-local t3-shell-git--busy nil)
(defvar-local t3-shell-git--last nil)
(defvar-local t3-shell-git--repository nil "The name last typed for a new repository.")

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

(defun t3-shell-git--files (status)
  "The changed files of STATUS."
  (alist-get 'files (alist-get 'workingTree status)))

(defun t3-shell-git--keep-marks (status)
  "Drop the marks on files that STATUS no longer lists as they were, and say so."
  (let* ((old (t3-shell-git--files t3-shell-git--status)) (new (t3-shell-git--files status))
         (find (lambda (path files) (seq-find (lambda (file) (equal path (alist-get 'path file))) files)))
         (kept (seq-filter (lambda (path)
                             (let ((before (funcall find path old)) (now (funcall find path new)))
                               (and before now
                                    (equal (alist-get 'insertions before) (alist-get 'insertions now))
                                    (equal (alist-get 'deletions before) (alist-get 'deletions now)))))
                           t3-shell-git--marked))
         (dropped (- (length t3-shell-git--marked) (length kept))))
    (when (> dropped 0)
      (message "T3 Git: unmarked %d changed file%s" dropped (if (= dropped 1) "" "s")))
    (setq t3-shell-git--marked kept)))

(defun t3-shell-git--render (status)
  (unless (equal (alist-get 'revision status) (alist-get 'revision t3-shell-git--status))
    (t3-shell-git--keep-marks status))
  (setq t3-shell-git--status status)
  (when t3-shell-git--busy (setq mode-line-process " Git active…"))
  (t3-shell-dashboard-redraw 't3-shell-git-path #'identity (lambda () (t3-shell-git--insert status))))

(defun t3-shell-git--insert (status)
  "Insert STATUS: the repository, or how to start one."
  (if (or (not (assq 'isRepo status)) (t3-shell-truthy (alist-get 'isRepo status))) (t3-shell-git--insert-repository status)
    (insert (propertize "This folder has no Git repository" 'face 'bold) "\n" (alist-get 'checkout t3-shell-git--target) "\n")
    (when t3-shell-git--last (insert "\n" t3-shell-git--last "\n"))
    (insert (propertize (substitute-command-keys "\n\\<t3-shell-git-mode-map>\\[t3-shell-git-action] initialize Git\n") 'face 'shadow))))

(defun t3-shell-git--insert-repository (status)
  "Insert STATUS: branch, pull request, last outcome and changed files."
  (let ((branch (alist-get 'refName status)) (pr (alist-get 'pr status))
        (ahead (alist-get 'aheadCount status)) (behind (alist-get 'behindCount status)))
    (insert (propertize (or branch "Detached HEAD") 'face 'bold)
            (if (t3-shell-truthy (alist-get 'isDefaultRef status)) (propertize "  default branch" 'face 'warning) "")
            (if (t3-shell-truthy (alist-get 'hasUpstream status)) "  ·  tracking upstream" "  ·  no upstream")
            (format "  ·  %d ahead  %d behind\n" ahead behind)
            (alist-get 'checkout t3-shell-git--target) "\n")
    (when pr
      (insert (format "#%s  %s  ·  %s   " (alist-get 'number pr) (t3-shell--one-line (alist-get 'title pr)) (alist-get 'state pr))
              (substitute-command-keys "\\<t3-shell-git-mode-map>\\[t3-shell-git-open-pr] open\n")))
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
          ((member "publish" (alist-get 'actions status))
           (insert (substitute-command-keys
                    "No remote yet.  \\<t3-shell-git-mode-map>\\[t3-shell-git-action] can publish this repository.\n")))
          ((and (not (t3-shell-truthy (alist-get 'hasUpstream status)))
                (not (t3-shell-truthy (alist-get 'hasPrimaryRemote status))))
           (insert "No upstream or primary remote for publishing.\n")))
    (insert "\n" (propertize (format "Working tree  ·  %d marked\n" (length t3-shell-git--marked)) 'face 'bold))
    (unless (t3-shell-truthy (alist-get 'hasWorkingTreeChanges status)) (insert "No changes.\n"))
    (when (and branch (t3-shell-truthy (alist-get 'hasWorkingTreeChanges status))
               (not (member "commit" (alist-get 'actions status))))
      (insert "T3 could not verify the full file list at this checkout root.\n"))
    (dolist (file (t3-shell-git--files status))
      (let ((path (alist-get 'path file)) (start (point)))
        (insert (if (member path t3-shell-git--marked) (propertize "* " 'face 'success) "  ")
                (t3-shell-git--stat (alist-get 'insertions file) (alist-get 'deletions file))
                (t3-shell-git--path-label path) "\n")
        (put-text-property start (point) 't3-shell-git-path path)))))

(defun t3-shell-git--stat (insertions deletions)
  "Column of INSERTIONS and DELETIONS, blank without either.
Git counts no lines for untracked, binary and renamed files."
  (if (and (eql 0 insertions) (eql 0 deletions)) (make-string 15 ?\s)
    (format "+%-5d -%-5d  " insertions deletions)))

(defun t3-shell-git--path-label (path)
  "PATH on one line, quoted when it holds control characters."
  (if (string-match-p "[[:cntrl:]]" path) (t3-shell-json-text path) path))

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
                      (mapcar (lambda (file) (alist-get 'path file)) (t3-shell-git--files t3-shell-git--status))))
    (t3-shell-git--render t3-shell-git--status)))

(defun t3-shell-git-diff ()
  "Read the current checkout's working-tree diff, from the file at point on."
  (interactive nil t3-shell-git-mode)
  (let* ((env (t3-shell-git--check)) (checkout (alist-get 'checkout t3-shell-git--target)))
    (t3-shell-review--checkout-diff t3-shell-git--session (concat (t3-shell-env-display-label env) "\n" checkout)
                                    checkout (get-text-property (point) 't3-shell-git-path))))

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

(defun t3-shell-git--marked-paths ()
  "The marked files in the order listed, or a user error."
  (or (seq-filter (lambda (path) (member path t3-shell-git--marked))
                  (mapcar (lambda (file) (alist-get 'path file)) (t3-shell-git--files t3-shell-git--status)))
      (user-error (substitute-command-keys
                   "Mark files with \\<t3-shell-git-mode-map>\\[t3-shell-git-mark] before committing"))))

(defun t3-shell-git-action ()
  "Choose and confirm a Git action on the displayed branch and checkout.
A commit's message is written in a buffer that stays until the commit is
made.  Answering no at the confirmation does nothing."
  (interactive nil t3-shell-git-mode)
  (let* ((env (t3-shell-git--check)) (buffer (current-buffer)) (status t3-shell-git--status)
         (choices (seq-filter (lambda (entry) (member (cdr entry) (alist-get 'actions status)))
                              t3-shell-git--actions)))
    (when t3-shell-git--busy (user-error "A Git action is in progress"))
    (unless choices (user-error "No Git action available. Refresh or review the checkout"))
    (let* ((label (t3-shell-read-choice "Git action: " choices))
           (action (or (cdr (assoc label choices)) (user-error "Choose a Git action"))))
      (t3-shell-git--check-status status)
      (cond
       ((equal action "publish") (t3-shell-git--publish))
       ((equal action "init")
        (when (t3-shell-git--confirm label env nil nil)
          (t3-shell-git--send "git-init" nil status (lambda (_) "Git repository created"))))
       ((not (string-prefix-p "commit" action)) (t3-shell-git--run label action))
       (t (t3-shell-git--marked-paths)
        (t3-shell-dashboard-compose
         ;; Threads in other checkouts may have the same title.
         env (format "Commit message · %s · %s" (t3-shell-session-title t3-shell-git--session)
                     (alist-get 'checkout t3-shell-git--target))
         (downcase label)
         (lambda (message done)
           (unless (buffer-live-p buffer) (user-error "Reopen Git status and choose the action again"))
           (with-current-buffer buffer
             (unless (t3-shell-git--run label action message done) (user-error "Not committed"))))))))))

(defun t3-shell-git--check-status (status)
  "Signal a user error unless STATUS, which the user looked at, is still shown."
  (t3-shell-git--check)
  (when (or t3-shell-git--busy (not (eq status t3-shell-git--status)))
    (user-error "Git status or selection changed. Review it again")))

(defun t3-shell-git--confirm (label env branch paths)
  "Ask whether to do LABEL to BRANCH on ENV, committing PATHS if any.
The last line names the target: a long prompt scrolls the first ones away."
  (let ((shown (seq-take paths 5)) (more (- (length paths) 5)))
    (yes-or-no-p
     (concat (cond (paths (concat (format "Stage and commit %d marked file%s\n" (length paths) (if (cdr paths) "s" ""))
                                  (mapconcat (lambda (path) (concat "  " (t3-shell-git--path-label path) "\n")) shown "")
                                  (when (> more 0) (format "  and %d more\n" more))))
                   ((t3-shell-truthy (alist-get 'hasWorkingTreeChanges t3-shell-git--status))
                    "Uncommitted changes stay in the checkout.\n"))
             label " on " (t3-shell-env-display-label env t) " " (alist-get 'checkout t3-shell-git--target)
             (when branch
               (concat " [" branch (when (t3-shell-truthy (alist-get 'isDefaultRef t3-shell-git--status)) ", DEFAULT BRANCH") "]"))
             ". Proceed? "))))

(defun t3-shell-git--run (label action &optional message done)
  "Confirm ACTION, called LABEL, and send it; return nil if the user declines.
MESSAGE commits the marked files.  DONE is called with nil once it
succeeded, else with an error message."
  (let* ((env (t3-shell-git--check)) (status t3-shell-git--status) (branch (alist-get 'refName status))
         (paths (and message (t3-shell-git--marked-paths))))
    (when t3-shell-git--busy (user-error "A Git action is in progress"))
    (unless (member action (alist-get 'actions status)) (user-error "%s is no longer available. Review Git status" label))
    (when (t3-shell-git--confirm label env branch paths)
      (unless (or (not message) (equal paths (t3-shell-git--marked-paths)))
        (user-error "Git status or selection changed. Review it again"))
      (t3-shell-git--send "git-action" `((action . ,action) (expectedBranch . ,branch)
                                         ,@(when message `((filePaths . ,(vconcat paths)) (commitMessage . ,message))))
                          status #'t3-shell-git--summary message done)
      t)))

(defun t3-shell-git--send (method params status describe &optional committed done)
  "Send METHOD with PARAMS for the checkout, whose STATUS the user confirmed.
DESCRIBE makes the outcome's text of the answer.  COMMITTED and DONE are the
MESSAGE and DONE of `t3-shell-git--run'."
  (let ((env (t3-shell-git--check)) (buffer (current-buffer)) (target t3-shell-git--target)
        (branch (or (alist-get 'refName status) (alist-get 'checkout t3-shell-git--target))))
    (t3-shell-git--check-status status)
    (setq t3-shell-git--busy t mode-line-process " Git active…")
    (force-mode-line-update)
    (t3-shell-request
     env method `(,@target (revision . ,(alist-get 'revision status))
                  ,@(when-let* ((head (alist-get 'headSha status))) `((expectedHead . ,head))) ,@params)
     (lambda (result failure)
       (when done (funcall done failure))
       (let ((summary (or failure (funcall describe result))))
         (message "T3 Git · %s · %s" branch summary)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (setq t3-shell-git--busy nil mode-line-process nil)
             (when (eq target t3-shell-git--target)
               (t3-shell-git--finish summary failure committed branch))))))
     180)))

;;;; Publishing

(defun t3-shell-git--publish ()
  "Ask where to publish the repository without a remote, then for the rest."
  (let ((buffer (current-buffer)) (status t3-shell-git--status))
    (message "Reading where T3 can publish…")
    (t3-shell-request
     (t3-shell-git--check) "git-publish-hosts" t3-shell-git--target
     (lambda (hosts failure)
       (cond (failure (message "%s" failure))
             ((buffer-live-p buffer)
              (t3-shell--continue-later
               (lambda ()
                 (when (buffer-live-p buffer)
                   (with-current-buffer buffer (t3-shell-git--publish-to (append hosts nil) status)))))))))))

(defun t3-shell-git--read-repository (host)
  "Read the path of a new repository on HOST, such as owner/name."
  (let* ((session t3-shell-git--session) (env (t3-shell-session-env session))
         ;; A worktree's folder is named after its branch, so the project's is the better name.
         (folder (or (t3-shell-string (alist-get 'workspaceRoot (t3-shell-project env (t3-shell-session-project-id session))))
                     (alist-get 'checkout t3-shell-git--target)))
         (path (or (alist-get 'path host) "owner/name"))
         (one "[^/:[:space:]]+") (more (if (t3-shell-truthy (alist-get 'nested host)) "\\(?:/%s\\)+" "/%s"))
         (name (or t3-shell-git--repository
                   (concat (t3-shell-string (alist-get 'owner host)) "/" (car (last (split-string folder "[/\\]" t)))))))
    (while (progn
             (setq name (string-trim (read-string (format "New repository on %s (%s): " (alist-get 'label host) path) name))
                   t3-shell-git--repository name)
             (not (string-match-p (concat "\\`" one (format more one) "\\'") name))))
    name))

(defun t3-shell-git--publish-to (hosts status)
  "Ask which of HOSTS takes the repository that has STATUS, confirm and publish."
  (t3-shell-git--check-status status)
  (let* ((env (t3-shell-git--check))
         (choices (mapcar (lambda (host) (cons (string-join (delq nil (list (alist-get 'label host) (alist-get 'host host))) " · ") host))
                          hosts))
         (host (cdr (if (cdr choices) (assoc (t3-shell-read-choice "Publish on: " choices) choices) (car choices))))
         (_ (unless (t3-shell-string (alist-get 'host host))
              (user-error "T3 cannot say which %s server it would publish to.  Publish with Git instead" (alist-get 'label host))))
         (repository (t3-shell-git--read-repository host))
         (visibilities (alist-get 'visibilities host))
         ;; T3 wants an answer even where it has no effect.
         (visibility (if (cdr visibilities) (downcase (t3-shell-read-choice "Who can see it: " (mapcar #'capitalize visibilities)))
                       (or (car visibilities) "private"))))
    (when (yes-or-no-p
           (concat (when (t3-shell-truthy (alist-get 'hasWorkingTreeChanges status)) "Uncommitted changes are not published.\n")
                   (unless visibilities (format "The permissions of its project on %s decide who can see it.\n" (alist-get 'label host)))
                   (format "Create the %srepository %s/%s and push %s of %s %s to it? " (if visibilities (concat visibility " ") "")
                           (alist-get 'host host) repository (alist-get 'refName status)
                           (t3-shell-env-display-label env t) (alist-get 'checkout t3-shell-git--target))))
      (t3-shell-git--send "git-publish" `((expectedBranch . ,(alist-get 'refName status)) (provider . ,(alist-get 'provider host))
                                          (repository . ,repository) (visibility . ,visibility)
                                          ,@(when-let* ((expected (alist-get 'expectedHost host))) `((expectedHost . ,expected))))
                          status #'t3-shell-git--published))))

(defun t3-shell-git--published (result)
  "What RESULT says of the new repository."
  (let* ((repository (alist-get 'repository result)) (name (alist-get 'nameWithOwner repository)))
    (concat (if (equal "pushed" (alist-get 'status result)) (format "Published %s, with %s" name (alist-get 'branch result))
              (format "Created %s as remote %s. Commit and push to share your code" name (alist-get 'remoteName result)))
            " · " (alist-get 'url repository))))

(defun t3-shell-git--finish (summary failure committed branch)
  "Show SUMMARY of an action on BRANCH, then read the status again.
FAILURE is its error, if any; COMMITTED says it committed the marked files."
  (setq t3-shell-git--last (propertize summary 'face (if failure 'warning 'success)))
  (when (and committed (not failure)) (setq t3-shell-git--marked nil))
  ;; Before the refresh, which fails when the shell or the connection is gone.
  (t3-shell-git--render t3-shell-git--status)
  (condition-case problem (t3-shell-git--refresh)
    (user-error (message "T3 Git · %s · %s. Not refreshed: %s" branch summary (error-message-string problem)))))

(defvar-keymap t3-shell-git-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "m" #'t3-shell-git-mark "u" #'t3-shell-git-unmark "U" #'t3-shell-git-unmark-all
  "t" #'t3-shell-git-toggle-marks "d" #'t3-shell-git-diff "RET" #'t3-shell-git-diff
  "a" #'t3-shell-git-action "b" #'t3-shell-git-open-pr
  "n" #'next-line "p" #'previous-line)
(define-derived-mode t3-shell-git-mode special-mode "T3 Git"
  "Inspect Git status and confirm actions on a T3 checkout."
  (t3-shell-wrap-lines))
(t3-shell--evil-panel-keys t3-shell-git-mode-map "m" "a" "u" "U" "t" "b" "RET" "d")

;; A title is no identity: another thread may have the same one, so its id settles a clash.
(defun t3-shell-git--title (env session target)
  "Title the Git view of SESSION's TARGET on ENV after its thread."
  (let* ((title (concat "Git · " (t3-shell-session-title session)))
         (taken (get-buffer (t3-shell-dashboard--buffer-name env title)))
         (owner (and taken (buffer-local-value 't3-shell-git--target taken))))
    (if (or (null owner) (equal (alist-get 'threadId owner) (alist-get 'threadId target))) title
      (format "%s [%s]" title (alist-get 'threadId target)))))

;;;###autoload
(defun t3-shell-git ()
  "Show Git status and actions for the current thread on its own host."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session)) (env (t3-shell-session-env session))
         (id (or (t3-shell-session-thread-id session) (user-error "Open a thread first")))
         (cwd (or (t3-shell--context-workspace session) (user-error "No checkout for this thread")))
         (target `((threadId . ,id) (checkout . ,cwd))))
    (t3-shell-session-check-server session)
    (t3-shell-dashboard-open env (t3-shell-git--title env session target) #'t3-shell-git-mode #'t3-shell-git--refresh)
    (unless (and (eq session t3-shell-git--session) (equal target t3-shell-git--target))
      (setq t3-shell-git--session session t3-shell-git--target target t3-shell-git--marked nil
            t3-shell-git--status nil t3-shell-git--last nil)
      (let ((inhibit-read-only t)) (erase-buffer)))
    (t3-shell-git--refresh)
    (current-buffer)))

(provide 't3-shell-git)
;;; t3-shell-git.el ends here
