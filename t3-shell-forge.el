;;; t3-shell-forge.el --- Review changes from T3 projects -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)
(require 'string-edit)                  ; its keymap names the comment keys

(defvar-local t3-shell-forge--kind 'pr)
(defvar-local t3-shell-forge--rows nil)
(defvar-local t3-shell-forge--cursors nil)
(defvar-local t3-shell-forge--state "open")
(defvar-local t3-shell-forge--involvement "all")
(defvar-local t3-shell-forge--query nil)
(defvar-local t3-shell-forge--ref nil)
(defvar-local t3-shell-forge--detail nil)
(defvar-local t3-shell-forge--source nil)
(defvar-local t3-shell-forge--writing nil)

(defun t3-shell-forge--reference (row)
  "The exact target on its original host, independent of its display label."
  (mapcar (lambda (key) (assq key row))
          (if (eq t3-shell-forge--kind 'pr) '(projectId host repository number) '(projectId host tracker scope key))))

(defun t3-shell-forge--label (row)
  (if (eq t3-shell-forge--kind 'pr)
      (format "%s #%d" (alist-get 'repository row) (alist-get 'number row))
    (format "%s %s" (alist-get 'scope row) (alist-get 'displayKey row))))

(defun t3-shell-forge--state-label (row)
  (cond ((eq t3-shell-forge--kind 'issue) (t3-shell-get row 'state 'name))
        ((t3-shell-truthy (alist-get 'isDraft row)) "draft")
        (t (alist-get 'state row))))

(defun t3-shell-forge--list (result append-page)
  "Merge RESULT into this query when APPEND-PAGE is non-nil."
  (let ((inhibit-read-only t) (known (make-hash-table :test #'equal))
        (previous (get-text-property (point) 't3-shell-forge-row)))
    (dolist (row (append (and append-page t3-shell-forge--rows) (alist-get 'entries result)))
      (puthash (t3-shell-forge--reference row) row known))
    (setq t3-shell-forge--cursors (alist-get 'nextCursors result)
          t3-shell-forge--rows (sort (hash-table-values known)
                                     :key (lambda (row) (list (alist-get 'updatedAt row) (t3-shell-forge--label row)))
                                     :reverse t :in-place t))
    (erase-buffer)
    (insert (format "%d results  ·  %s  ·  %s  %s\n" (length t3-shell-forge--rows)
                    t3-shell-forge--state t3-shell-forge--involvement (or t3-shell-forge--query ""))
            (propertize (substitute-command-keys
                         (concat "\\<t3-shell-forge-mode-map>\\[t3-shell-forge-detail] details   "
                                 "\\[t3-shell-forge-search] search   \\[t3-shell-forge-filter] filters   "
                                 "\\[t3-shell-forge-browse] browser   \\[t3-shell-forge-next-page] more\n\n"))
                        'face 'shadow))
    (dolist (problem (alist-get 'errors result))
      (insert (propertize (format "%s  %s\n" (alist-get 'projectTitle problem) (alist-get 'message problem)) 'face 'warning)))
    (dolist (provider (or (alist-get 'providers result) (alist-get 'trackers result)))
      (unless (t3-shell-truthy (alist-get 'configured provider))
        (insert (propertize (format "%s  %s\n" (alist-get 'host provider) (or (alist-get 'detail provider) "Not configured")) 'face 'warning))))
    (dolist (row t3-shell-forge--rows)
      (let ((start (point)))
        (insert (propertize (t3-shell-forge--label row) 'face 'link) "  "
                (propertize (t3-shell--one-line (alist-get 'title row)) 'face 'bold) "\n  "
                (string-join (delq nil (list (t3-shell-forge--state-label row) (t3-shell-get row 'author 'login)
                                             (alist-get 'reviewDecision row) (alist-get 'checksState row)
                                             (alist-get 'host row) (t3-shell-age (alist-get 'updatedAt row)))) " · ") "\n")
        (add-text-properties start (point) `(t3-shell-forge-row ,row mouse-face highlight))))
    (when t3-shell-forge--cursors (insert "\n] Load more\n"))
    (when (and (null t3-shell-forge--cursors) (t3-shell-truthy (alist-get 'truncated result)))
      (insert "Results truncated. Narrow the search.\n"))
    (goto-char (point-min))
    (let* ((ref (and previous (t3-shell-forge--reference previous)))
           (selected (and ref (gethash ref known))))
      (goto-char (or (and selected (text-property-any (point-min) (point-max) 't3-shell-forge-row selected))
                     (text-property-not-all (point-min) (point-max) 't3-shell-forge-row nil) (point-min))))))

(defun t3-shell-forge--fetch (&optional more)
  (when (and more (null t3-shell-forge--cursors)) (user-error "No more results"))
  (t3-shell-dashboard-read
   (format "%s-list" t3-shell-forge--kind)
   `((state . ,t3-shell-forge--state) (involvement . ,t3-shell-forge--involvement) (limit . 50)
     ,@(when t3-shell-forge--query `((query . ,t3-shell-forge--query)))
     ,@(when more `((cursors . ,t3-shell-forge--cursors))))
   (lambda (result) (t3-shell-forge--list result more))))

(defun t3-shell-forge-next-page ()
  "Read another page of matching items."
  (interactive nil t3-shell-forge-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue list" 't3-shell-forge-mode)
  (t3-shell-forge--fetch t))

(defun t3-shell-forge-search (query)
  "Search the host for QUERY. Empty text clears the search."
  (interactive (progn (t3-shell-dashboard-ensure "a T3 pull request or issue list" 't3-shell-forge-mode)
                      (list (read-string "Search: " t3-shell-forge--query)))
               t3-shell-forge-mode)
  (setq t3-shell-forge--query (t3-shell-string (string-trim query)) t3-shell-forge--cursors nil)
  (t3-shell-forge--fetch))

(defun t3-shell-forge-filter ()
  "Filter by state and involvement; the current filters are the defaults."
  (interactive nil t3-shell-forge-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue list" 't3-shell-forge-mode)
  (let* ((pr (eq t3-shell-forge--kind 'pr))
         (state (completing-read (format-prompt "State" t3-shell-forge--state)
                                 (if pr '("open" "closed" "merged" "all") '("open" "closed" "all"))
                                 nil t nil nil t3-shell-forge--state))
         (who (completing-read (format-prompt "Involvement" t3-shell-forge--involvement)
                               (if pr '("all" "reviewing" "authored") '("all" "assigned" "authored" "mentioned"))
                               nil t nil nil t3-shell-forge--involvement)))
    (setq t3-shell-forge--state state t3-shell-forge--involvement who t3-shell-forge--cursors nil)
    (t3-shell-forge--fetch)))

(defun t3-shell-forge--row ()
  (or t3-shell-forge--detail (get-text-property (point) 't3-shell-forge-row) (user-error "Select an item")))

(defun t3-shell-forge-browse ()
  "Open the selected page in the configured browser."
  (interactive nil t3-shell-forge-mode t3-shell-forge-detail-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue view" 't3-shell-forge-mode 't3-shell-forge-detail-mode)
  (let ((url (alist-get 'url (t3-shell-forge--row))))
    (unless (and url (string-match-p "\\`https?://" url)) (user-error "No web URL"))
    (browse-url url)))

(defun t3-shell-forge--insert-comment (comment)
  (insert "\n" (propertize (or (t3-shell-get comment 'author 'login) "Unknown") 'face 'bold)
          (if (t3-shell-truthy (alist-get 'internal comment)) " · internal" "") "\n"
          (t3-shell-markdown-render (or (alist-get 'body comment) "")) "\n"))

(defun t3-shell-forge--render (detail)
  (let ((inhibit-read-only t))
    (setq t3-shell-forge--detail detail)
    (erase-buffer)
    (insert (propertize (t3-shell--one-line (alist-get 'title detail)) 'face 'bold) "\n"
            (t3-shell-forge--state-label detail) " · " (alist-get 'url detail) "\n"
            (propertize (substitute-command-keys
                         (concat "\\<t3-shell-forge-detail-mode-map>\\[t3-shell-forge-comment] comment   "
                                 "\\[t3-shell-forge-change-state] change state   \\[t3-shell-forge-browse] browser   "
                                 "\\[quit-window] back\n"))
                        'face 'shadow))
    (if (eq t3-shell-forge--kind 'pr)
        (insert (format "%s → %s   +%d −%d   %s\n" (alist-get 'headBranch detail) (alist-get 'baseBranch detail)
                        (alist-get 'additions detail) (alist-get 'deletions detail) (alist-get 'mergeability detail)))
      (insert "Assignees  " (mapconcat (lambda (a) (alist-get 'login a)) (alist-get 'assignees detail) ", ") "\n"))
    (when-let* ((labels (alist-get 'labels detail)))
      (insert "Labels  " (mapconcat (lambda (l) (alist-get 'name l)) labels ", ") "\n"))
    (when-let* ((sha (alist-get 'headSha detail))) (insert "Head  " sha "\n"))
    (dolist (check (alist-get 'checks detail))
      (insert (format "  %-14s %s\n" (alist-get 'status check) (alist-get 'name check))))
    (insert "\n" (t3-shell-markdown-render (alist-get 'body detail)) "\n")
    (when (t3-shell-truthy (alist-get 'commentsUnavailable detail)) (insert "Comments unavailable.\n"))
    (when (alist-get 'commentsCursor detail) (insert "] Load older comments\n"))
    (dolist (comment (alist-get 'comments detail)) (t3-shell-forge--insert-comment comment))
    (dolist (thread (alist-get 'reviewThreads detail))
      (insert "\n" (propertize (or (alist-get 'path thread) "Review") 'face 'bold) "\n")
      (dolist (comment (alist-get 'comments thread)) (t3-shell-forge--insert-comment comment)))
    (when (t3-shell-truthy (alist-get 'commentsTruncated detail)) (insert "Some comments are only available in the browser.\n"))
    (goto-char (point-min))))

(defun t3-shell-forge-more-comments ()
  "Read the next page of older issue comments."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue view" 't3-shell-forge-detail-mode)
  (let* ((detail t3-shell-forge--detail) (cursor (alist-get 'commentsCursor detail)))
    (unless cursor (user-error "No more comments"))
    (t3-shell-dashboard-read
     "issue-comments" (cons (cons 'cursor cursor) t3-shell-forge--ref)
     (lambda (page)
       (setf (alist-get 'commentsCursor detail) (alist-get 'nextCursor page)
             (alist-get 'comments detail) (append (alist-get 'comments page) (alist-get 'comments detail)))
       (t3-shell-forge--render detail)))))

(defun t3-shell-forge--reload ()
  (t3-shell-dashboard-read (format "%s-detail" t3-shell-forge--kind) t3-shell-forge--ref #'t3-shell-forge--render))

(defun t3-shell-forge-detail ()
  "Open details and conversation for the item at point."
  (interactive nil t3-shell-forge-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue list" 't3-shell-forge-mode)
  (let* ((row (t3-shell-forge--row)) (ref (t3-shell-forge--reference row))
         (kind t3-shell-forge--kind) (source (current-buffer))
         (title (format "%s · %s" (alist-get 'host row) (t3-shell-forge--label row))))
    (t3-shell-dashboard-open (t3-shell-dashboard-host) title #'t3-shell-forge-detail-mode #'t3-shell-forge--reload)
    (unless (equal ref t3-shell-forge--ref)
      (setq t3-shell-forge--detail nil)
      (let ((inhibit-read-only t)) (erase-buffer)))
    (setq t3-shell-forge--ref ref t3-shell-forge--kind kind t3-shell-forge--source source)
    (t3-shell-forge--reload)))

(defun t3-shell-forge--write (method extra description)
  "Confirm DESCRIPTION and submit METHOD with EXTRA once to this host."
  (when t3-shell-forge--writing (user-error "A change is still pending"))
  (let* ((detail t3-shell-forge--detail) (ref t3-shell-forge--ref)
         (env (t3-shell-dashboard-host)) (buffer (current-buffer)) (source t3-shell-forge--source))
    (unless (yes-or-no-p (format "%s\n%s · %s on %s as %s? " description (alist-get 'title detail) (alist-get 'url detail)
                                 (t3-shell-env-display-label env) (or (alist-get 'viewer detail) "the current account")))
      (user-error "Cancelled"))
    (unless (and (eq env (t3-shell-dashboard-host)) (eq detail t3-shell-forge--detail) (equal ref t3-shell-forge--ref))
      (user-error "The selected item changed. Review it again"))
    (setq t3-shell-forge--writing t)
    (t3-shell-request env method (append ref extra)
                      (lambda (_ failure)
                        (when (buffer-live-p buffer)
                          (with-current-buffer buffer
                            (setq t3-shell-forge--writing nil)
                            (when (and (not failure) (equal ref t3-shell-forge--ref)) (t3-shell-forge--reload))))
                        (if failure (message "T3: %s" failure)
                          (when (buffer-live-p source) (with-current-buffer source (t3-shell-forge--fetch)))
                          (message "T3: Change accepted"))) 60)))

(defun t3-shell-forge-comment ()
  "Compose a comment on this item in a buffer, then confirm posting it."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue view" 't3-shell-forge-detail-mode)
  (let ((detail t3-shell-forge--detail))
    (unless (and (or (eq t3-shell-forge--kind 'pr) (t3-shell-truthy (alist-get 'writable detail)))
                 (t3-shell-truthy (t3-shell-get detail 'capabilities 'comment))
                 (t3-shell-truthy (t3-shell-get detail 'viewerPermissions 'comment)))
      (user-error "Comments unavailable for this account"))
    (let* ((audience (and (t3-shell-truthy (alist-get 'commentAudiences detail))
                          (completing-read (format-prompt "Audience" "internal") '("internal" "public")
                                           nil t nil nil "internal")))
           (body (read-string-from-buffer
                  (substitute-command-keys
                   (format "Comment on %s.  \\<string-edit-minor-mode-map>\\[string-edit-done] to finish, \\[string-edit-abort] to cancel."
                           (t3-shell--one-line (or (alist-get 'title detail) "this item"))))
                  "")))
      (when (string-blank-p body) (user-error "Empty comment"))
      (unless (eq detail t3-shell-forge--detail) (user-error "Review the updated item first"))
      (t3-shell-forge--write (format "%s-comment" t3-shell-forge--kind)
                             `((body . ,body) ,@(when audience `((audience . ,audience))))
                             (format "Post %s comment\n%s" (or audience "tracker") body)))))

(defun t3-shell-forge-change-state ()
  "Choose a permitted state change. Merges require a reviewed head commit."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue view" 't3-shell-forge-detail-mode)
  (if (eq t3-shell-forge--kind 'pr) (t3-shell-forge--pr-state)
    (let* ((detail t3-shell-forge--detail)
           (states (remove (t3-shell-get detail 'state 'name)
                           (mapcar (lambda (s) (alist-get 'name s)) (alist-get 'states detail)))))
      (unless (and states (t3-shell-truthy (alist-get 'writable detail))
                   (t3-shell-truthy (t3-shell-get detail 'viewerPermissions 'setState)))
        (user-error "No permitted issue state changes"))
      (let ((name (completing-read "New state: " states nil t)))
        (unless (eq detail t3-shell-forge--detail) (user-error "Review the updated issue first"))
        (t3-shell-forge--write "issue-state" `((state . ,name)) (concat "Move to " name))))))

(defun t3-shell-forge--pr-state ()
  (let* ((detail t3-shell-forge--detail)
         (allowed (seq-intersection (t3-shell-get detail 'capabilities 'actions)
                                    (t3-shell-get detail 'viewerPermissions 'actions)))
         (open (equal "open" (alist-get 'state detail)))
         (head (alist-get 'headSha detail))
         (draft (t3-shell-truthy (alist-get 'isDraft detail)))
         (methods (seq-filter (lambda (name) (t3-shell-truthy (t3-shell-get detail 'mergeCapabilities (intern name))))
                              (t3-shell-get detail 'capabilities 'mergeMethods)))
         (choices (seq-intersection allowed
                                    (cond (open (delq nil (list "close" (if draft "ready" "draft")
                                                               (and head methods (not draft) "merge"))))
                                          ((equal "closed" (alist-get 'state detail)) '("reopen"))))))
    (unless choices (user-error "No permitted state changes"))
    (let* ((action (completing-read "Action: " choices nil t))
           (merge (and (equal action "merge") (completing-read "Merge method: " methods nil t))))
      (unless (eq detail t3-shell-forge--detail) (user-error "Review the updated pull request first"))
      (t3-shell-forge--write "pr-action" `((action . ,action) ,@(and merge `((mergeMethod . ,merge) (expectedHeadSha . ,head))))
                             (if merge (format "Merge %s using %s" head merge) (capitalize action))))))

(defvar-keymap t3-shell-forge-mode-map
  :parent special-mode-map
  "f" #'t3-shell-forge-filter "/" #'t3-shell-forge-search
  "RET" #'t3-shell-forge-detail "b" #'t3-shell-forge-browse "]" #'t3-shell-forge-next-page
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)
(define-derived-mode t3-shell-forge-mode special-mode "T3 Tracker"
  "Search and browse a server's project trackers.

\\{t3-shell-forge-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-forge-row))
(t3-shell--evil-panel-keys t3-shell-forge-mode-map "RET" "/" "f" "b" "]")

(defvar-keymap t3-shell-forge-detail-mode-map
  :parent special-mode-map
  "]" #'t3-shell-forge-more-comments
  "c" #'t3-shell-forge-comment "s" #'t3-shell-forge-change-state
  "b" #'t3-shell-forge-browse)
(define-derived-mode t3-shell-forge-detail-mode special-mode "T3 Review"
  "Review an item, post comments and change its state with confirmation."
  (setq-local word-wrap t))
(t3-shell--evil-panel-keys t3-shell-forge-detail-mode-map "c" "s" "b" "]")

;;;###autoload
(defun t3-shell-pull-requests (env)
  "List pull requests from the projects of ENV, the current buffer's server.
With a prefix argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "Pull requests on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Pull requests" #'t3-shell-forge-mode #'t3-shell-forge--fetch)
  (t3-shell-forge--fetch))

;;;###autoload
(defun t3-shell-issues (env)
  "List issues from the trackers configured on ENV, the current buffer's server.
With a prefix argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "Issues on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Issues" #'t3-shell-forge-mode #'t3-shell-forge--fetch)
  (setq t3-shell-forge--kind 'issue)
  (t3-shell-forge--fetch))

(provide 't3-shell-forge)
;;; t3-shell-forge.el ends here
