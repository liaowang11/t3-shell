;;; t3-shell-forge.el --- Review changes from T3 projects -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)
(require 'button)

(autoload 't3-shell-pull-request-files "t3-shell-pull-request" nil t)
(autoload 't3-shell-pull-request-review "t3-shell-pull-request" nil t)
(autoload 't3-shell-pull-request-edit "t3-shell-pull-request" nil t)
(autoload 't3-shell-pull-request-insert-pending "t3-shell-pull-request")
(autoload 't3-shell-issue-insert-links "t3-shell-issue")

(defvar-local t3-shell-forge--kind 'pr)
(defvar-local t3-shell-forge--rows nil)
(defvar-local t3-shell-forge--cursors nil)
(defvar-local t3-shell-forge--problems nil
  "The `errors' and `truncated' of the pages shown, as an alist.")
(defvar-local t3-shell-forge--pages 1
  "How many pages of results this list shows, for refreshing all of them.")
(defvar-local t3-shell-forge--state "open")
(defvar-local t3-shell-forge--involvement "all")
(defvar-local t3-shell-forge--query nil)
(defvar-local t3-shell-forge--filters nil
  "What else this list is narrowed by, an alist as T3 takes it.
Its keys are those of `t3-shell-forge--filter-kinds'; `labels' is a list.")
(defvar-local t3-shell-forge--scopes nil
  "The repositories and trackers that a list of issues covers.")
(defvar-local t3-shell-forge--ref nil)
(defvar-local t3-shell-forge--detail nil)
(defvar-local t3-shell-forge--source nil)
(defvar-local t3-shell-forge--writing nil)
(defvar-local t3-shell-forge--unfolded nil
  "The ids of the resolved review threads whose comments are shown.")

(defun t3-shell-forge--noun ()
  "What this buffer shows, for the user."
  (if (eq t3-shell-forge--kind 'pr) "pull request" "issue"))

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
        ((t3-shell-truthy (alist-get 'isDraft row)) "Draft")
        (t (capitalize (or (alist-get 'state row) "")))))

(defun t3-shell-forge--insert-more (label command)
  "Insert a line LABEL that runs COMMAND, naming its key."
  (insert "\n")
  (insert-text-button (substitute-command-keys (format "\\[%s] %s" command label))
                      'follow-link t 'action (lambda (_) (call-interactively command)))
  (insert "\n"))

(defun t3-shell-forge--time (row)
  "The time that this list is sorted by, of ROW."
  (or (and (equal "created" (alist-get 'sort t3-shell-forge--filters)) (alist-get 'createdAt row))
      (alist-get 'updatedAt row)))

(defun t3-shell-forge--list (result append-page)
  "Merge RESULT into this query when APPEND-PAGE is non-nil."
  (let ((known (make-hash-table :test #'equal)))
    (dolist (row (append (and append-page t3-shell-forge--rows) (alist-get 'entries result)))
      (puthash (t3-shell-forge--reference row) row known))
    (setq t3-shell-forge--cursors (alist-get 'nextCursors result)
          t3-shell-forge--problems (list (assq 'errors result) (assq 'truncated result))
          t3-shell-forge--scopes (or (alist-get 'scopes result) t3-shell-forge--scopes)
          t3-shell-forge--rows (sort (hash-table-values known)
                                     :key (lambda (row) (list (float-time (or (t3-shell-time (t3-shell-forge--time row)) 0)) (t3-shell-forge--label row)))
                                     :reverse t :in-place t))
    (t3-shell-dashboard-redraw 't3-shell-forge-row #'t3-shell-forge--reference
                               (lambda () (t3-shell-forge--insert-list result)))))

(defun t3-shell-forge--insert-list (result)
  "Insert the rows of this query and the problems RESULT reports."
  (insert (format "%d %s  ·  %s  ·  %s  %s\n" (length t3-shell-forge--rows)
                  (if (length= t3-shell-forge--rows 1) "result" "results") t3-shell-forge--state t3-shell-forge--involvement (or t3-shell-forge--query ""))
          (propertize (substitute-command-keys
                       (concat "\\<t3-shell-forge-mode-map>\\[t3-shell-forge-detail] details   "
                               "\\[t3-shell-forge-search] search   \\[t3-shell-forge-filter] filters   "
                               "\\[t3-shell-forge-browse] browser   \\[t3-shell-forge-next-page] more"
                               (if (cdr (t3-shell-connected-environments)) "   \\[t3-shell-forge-switch-server] other server" "")
                               "\n\n"))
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
                                           (alist-get 'host row) (t3-shell-age (t3-shell-forge--time row)))) " · ") "\n")
      (add-text-properties start (point) `(t3-shell-forge-row ,row mouse-face highlight))))
  (when t3-shell-forge--cursors (t3-shell-forge--insert-more "Load more" #'t3-shell-forge-next-page))
  (when (and (null t3-shell-forge--cursors) (t3-shell-truthy (alist-get 'truncated result)))
    (insert "Results truncated. Narrow the search.\n")))

(defun t3-shell-forge--read-pages (count cursors before show)
  "Read COUNT pages of this query from CURSORS, then call SHOW with the result.
BEFORE is the result of the pages before.  SHOW sees every row at once, and the
problems of every page: T3 reports each only with the page it met it on."
  (t3-shell-dashboard-read
   (format "%s-list" t3-shell-forge--kind)
   `((state . ,t3-shell-forge--state) (involvement . ,t3-shell-forge--involvement) (limit . 50)
     ,@(when t3-shell-forge--query `((query . ,t3-shell-forge--query)))
     ,@(t3-shell-forge--filter-params)
     ,@(when cursors `((cursors . ,cursors))))
   (lambda (result)
     (let ((all (append `((entries . ,(append (alist-get 'entries before) (alist-get 'entries result) nil))
                          (errors . ,(append (alist-get 'errors before) (alist-get 'errors result) nil))
                          (truncated . ,(or (t3-shell-truthy (alist-get 'truncated before)) (alist-get 'truncated result))))
                        result))
           (next (alist-get 'nextCursors result)))
       (if (and next (> count 1)) (t3-shell-forge--read-pages (1- count) next all show)
         (funcall show all))))))

(defun t3-shell-forge--fetch (&optional more)
  "Read every page shown again, or with MORE only the next one."
  (when (and more (null t3-shell-forge--cursors)) (user-error "No more results"))
  (if more
      (t3-shell-forge--read-pages
       1 t3-shell-forge--cursors t3-shell-forge--problems
       (lambda (result) (cl-incf t3-shell-forge--pages) (t3-shell-forge--list result t)))
    (t3-shell-forge--read-pages t3-shell-forge--pages nil nil
                                (lambda (result) (t3-shell-forge--list result nil)))))

(defun t3-shell-forge--query ()
  "Read the first page of a changed query; the old rows do not answer it."
  (t3-shell-dashboard-host)
  (setq t3-shell-forge--cursors nil t3-shell-forge--rows nil t3-shell-forge--pages 1)
  (let ((inhibit-read-only t)) (erase-buffer))
  (t3-shell-forge--fetch))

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
  (t3-shell-dashboard-host)
  (setq t3-shell-forge--query (t3-shell-string (string-trim query)))
  (t3-shell-forge--query))

(defconst t3-shell-forge--filter-kinds
  '((pr (author . "Author") (labels . "Label") (draft . "Draft") (review . "Review") (checks . "Checks"))
    (issue (labels . "Label") (assignee . "Assignee") (sort . "Sort") (projectId . "Project")))
  "The keys of `t3-shell-forge--filters' and their names, in menu order.")

(defun t3-shell-forge--filter-params ()
  "What this list is narrowed by, as T3 takes it."
  (when t3-shell-forge--filters
    (if (eq t3-shell-forge--kind 'issue)
        (mapcar (pcase-lambda (`(,key . ,value)) (cons key (if (eq key 'labels) (vconcat value) value))) t3-shell-forge--filters)
      `((filters . ,(mapcar (pcase-lambda (`(,key . ,value))
                              ;; Each label must match; T3 takes groups of which one must.
                              (cons key (if (eq key 'labels) (vconcat (mapcar #'vector value)) value)))
                            t3-shell-forge--filters))))))

(defun t3-shell-forge--filter-text (key)
  "The filter KEY as it is shown."
  (let ((value (alist-get key t3-shell-forge--filters)))
    (cond ((null value) (if (eq key 'sort) "updated" "any"))
          ((eq key 'projectId) (t3-shell-project-name t3-shell-dashboard--env value))
          ((listp value) (string-join value "+"))
          (t value))))

(defun t3-shell-forge--filter-line ()
  "What this list is filtered by, for its header line."
  (if (null t3-shell-forge--filters) ""
    (string-replace "%" "%%"
                    (concat "    filtered: "
                            (mapconcat (pcase-lambda (`(,key . ,name)) (concat (downcase name) " " (t3-shell-forge--filter-text key)))
                                       (seq-filter (lambda (kind) (assq (car kind) t3-shell-forge--filters))
                                                   (alist-get t3-shell-forge--kind t3-shell-forge--filter-kinds)) ", ")))))

(defun t3-shell-forge--set-filter (key value)
  "Narrow this list to VALUE of KEY, or not by KEY if nil."
  (t3-shell-dashboard-host)
  (setf (alist-get key t3-shell-forge--filters nil t) value)
  (t3-shell-forge--query))

(defun t3-shell-forge--filter-scopes ()
  "The scopes whose labels and people a filter of issues can name."
  (or t3-shell-forge--scopes
      ;; T3 may not name them; its rows do.
      (seq-uniq (mapcar (lambda (row) (mapcar (lambda (key) (assq key row)) '(projectId tracker host scope))) t3-shell-forge--rows)
                (lambda (a b) (equal (cdr a) (cdr b))))))

(defun t3-shell-forge--read-filter-option (key)
  "Fetch and offer the values the filter KEY can have.
KEY is `author', `assignee' or `labels'."
  (let ((list (current-buffer)) (kind `(kind . ,(pcase key ('author "authors") ('assignee "assignees") (_ "labels")))))
    (message "Loading the choices…")
    (t3-shell-request
     (t3-shell-dashboard-host) (format "%s-filter-options" t3-shell-forge--kind)
     (if (eq t3-shell-forge--kind 'pr) (list kind) `(,kind (scopes . ,(vconcat (t3-shell-forge--filter-scopes)))))
     (lambda (names failure)
       (if failure (message "T3: %s" failure)
         (t3-shell--continue-later
          (lambda ()
            (when (eq list (window-buffer))
              (with-current-buffer list
                (t3-shell-dashboard-host)
                (t3-shell-forge--set-filter
                 key (if (eq key 'labels) (delete "" (completing-read-multiple "Labels, all to match (empty for any): " names))
                       (t3-shell-string (completing-read (format "%s (empty for any): " (capitalize (symbol-name key))) names nil nil)))))))))))))

(defun t3-shell-forge--filter-by ()
  "Choose what to narrow this list by, or clear that."
  (let* ((pr (eq t3-shell-forge--kind 'pr))
         (choices `(,@(when (or t3-shell-forge--filters (not (equal '("open" "all") (list t3-shell-forge--state t3-shell-forge--involvement))))
                        '(("Clear all filters" . clear)))
                    (,(concat "State: " t3-shell-forge--state) . state)
                    (,(concat "Involvement: " t3-shell-forge--involvement) . involvement)
                    ,@(mapcar (pcase-lambda (`(,key . ,name)) (cons (concat name ": " (t3-shell-forge--filter-text key)) key))
                              (alist-get t3-shell-forge--kind t3-shell-forge--filter-kinds))))
         (key (cdr (assoc (t3-shell-read-choice "Filter by: " choices) choices)))
         (among (lambda (values) (let ((value (t3-shell-read-choice (format "%s: " (capitalize (symbol-name key))) values)))
                                   (unless (equal value "any") value)))))
    (t3-shell-dashboard-host)
    (pcase key
      ('clear (setq t3-shell-forge--filters nil t3-shell-forge--state "open" t3-shell-forge--involvement "all") (t3-shell-forge--query))
      ('state (setq t3-shell-forge--state (funcall among `("open" "closed" ,@(and pr '("merged")) "all"))) (t3-shell-forge--query))
      ('involvement (setq t3-shell-forge--involvement (funcall among (if pr '("all" "reviewing" "authored") '("all" "assigned" "authored" "mentioned"))))
                    (t3-shell-forge--query))
      ((or 'author 'assignee 'labels) (t3-shell-forge--read-filter-option key))
      ('draft (t3-shell-forge--set-filter key (funcall among '("any" "only" "hide"))))
      ('review (t3-shell-forge--set-filter key (funcall among '("any" "approved" "changes-requested" "review-required" "none"))))
      ('checks (t3-shell-forge--set-filter key (funcall among '("any" "passing" "failing"))))
      ('sort (t3-shell-forge--set-filter key (car (member (funcall among '("updated" "created")) '("created")))))
      ('projectId (let ((projects (t3-shell-project-choices t3-shell-dashboard--env)))
                    (t3-shell-forge--set-filter
                     key (alist-get 'id (cdr (assoc (t3-shell-read-choice "Project: " (cons "any" projects)) projects)))))))))

(defun t3-shell-forge-switch-server ()
  "Show this list for another connected server."
  (interactive nil t3-shell-forge-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue list" 't3-shell-forge-mode)
  (let ((others (remq t3-shell-dashboard--env (t3-shell-connected-environments))))
    (unless others (user-error "No other server is connected"))
    (funcall (if (eq t3-shell-forge--kind 'pr) #'t3-shell-pull-requests #'t3-shell-issues)
             (t3-shell-read-environment "Show the list of: " t others))))

(defun t3-shell-forge-filter ()
  "Choose what to filter by; the header line names what a list is narrowed to.
Issues can also be sorted by when they were created."
  (interactive nil t3-shell-forge-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue list" 't3-shell-forge-mode)
  (t3-shell-forge--filter-by))

(defun t3-shell-forge--row ()
  (or t3-shell-forge--detail (get-text-property (point) 't3-shell-forge-row) (user-error "Select an item")))

(defun t3-shell-forge-browse ()
  "Open the selected page in the configured browser."
  (interactive nil t3-shell-forge-mode t3-shell-forge-detail-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue view" 't3-shell-forge-mode 't3-shell-forge-detail-mode)
  (let ((url (alist-get 'url (t3-shell-forge--row))))
    (unless (and url (string-match-p "\\`https?://" url)) (user-error "No web URL"))
    (browse-url url)))

(defun t3-shell-forge--body (text)
  "TEXT, a Markdown body or nil, as it shows on one of these pages."
  (string-trim-right (t3-shell-markdown-align-tables (t3-shell-markdown-render (or text ""))) "\n+"))

(defun t3-shell-forge--insert-comment (comment)
  (insert "\n")
  (let ((start (point)) (age (t3-shell-age (alist-get 'createdAt comment))))
    (insert (propertize (or (t3-shell-get comment 'author 'login) "Unknown") 'face 'bold)
            (if (t3-shell-truthy (alist-get 'internal comment)) " · internal" "")
            (if age (propertize (concat " · " age) 'face 'shadow 'help-echo
                                (format-time-string "Written %a %F %T" (t3-shell-time (alist-get 'createdAt comment))))
              "")
            "\n" (t3-shell-forge--body (alist-get 'body comment)) "\n")
    (put-text-property start (point) 't3-shell-forge-comment (or (alist-get 'id comment) (alist-get 'body comment)))))

(defun t3-shell-forge--insert-checks (checks)
  "Insert CHECKS with what each says and a link to its page."
  (dolist (check checks)
    (let* ((status (alist-get 'status check)) (name (alist-get 'name check)) (url (alist-get 'url check))
           (description (t3-shell-string (alist-get 'description check))))
      (insert "  " (propertize (format "%-15s" status) 'face
                               (pcase status ("success" 'success) ((or "failure" "action-required") 'error) (_ 'shadow))))
      (if (and url (string-match-p "\\`https?://" url))
          (insert-text-button name 'follow-link t 'help-echo url 'action (lambda (_) (browse-url url)))
        (insert name))
      (insert (if (t3-shell-truthy (alist-get 'required check)) " · required" "")
              (if description (concat " · " (t3-shell--one-line description)) "") "\n"))))

(defun t3-shell-forge--thread-place (thread)
  "Where in the change review THREAD is."
  (let ((path (t3-shell-string (alist-get 'path thread))) (line (alist-get 'line thread)))
    (cond ((null path) "Whole change") (line (format "%s:%d" path line)) (t path))))

(defun t3-shell-forge--insert-thread (thread)
  "Insert review THREAD; one that is resolved shows its comments when asked."
  (let* ((start (point)) (id (alist-get 'id thread)) (comments (alist-get 'comments thread))
         (resolved (t3-shell-truthy (alist-get 'isResolved thread)))
         (count (max (or (alist-get 'commentCount thread) 0) (length comments))))
    (insert "\n")
    (let ((heading (point)))
      (insert (propertize (t3-shell-forge--thread-place thread) 'face (if resolved 'shadow 'bold))
              (if resolved " · resolved" "")
              (if (t3-shell-truthy (alist-get 'isOutdated thread)) " · outdated" "") "\n")
      (put-text-property heading (point) 't3-shell-forge-comment (list 'thread id)))
    (if (and resolved (not (member id t3-shell-forge--unfolded)))
        (progn (insert-text-button (format "Show %d comment%s" count (if (= count 1) "" "s")) 'follow-link t
                                   'action (lambda (_)
                                             (push id t3-shell-forge--unfolded)
                                             (t3-shell-forge--render t3-shell-forge--detail)))
               (insert "\n"))
      (dolist (comment comments) (t3-shell-forge--insert-comment comment))
      (when-let* ((cursor (t3-shell-string (alist-get 'nextCommentsCursor thread)))
                  (more (max 1 (- count (length comments)))))
        (insert-text-button (format "Load %d more repl%s" more (if (= more 1) "y" "ies")) 'follow-link t
                            'action (lambda (_) (t3-shell-forge--more-replies thread cursor)))
        (insert "\n")))
    (put-text-property start (point) 't3-shell-forge-thread thread)))

(defun t3-shell-forge-visit ()
  "Go to the line of the review thread at point in the files changed.
On a button or link, follow that."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-forge--ensure-page)
  ;; In Evil's states this command comes before the button's own key.
  (cond
   ((button-at (point)) (button-activate (button-at (point))))
   ((get-text-property (point) 't3-shell-link) (t3-shell-markdown-follow-link))
   (t
    (unless (t3-shell-string (alist-get 'path (t3-shell-forge--thread-at-point)))
      (user-error "This thread is about the whole change"))
    (t3-shell-pull-request-files))))

(defun t3-shell-forge--more-replies (thread cursor)
  "Add the page of THREAD's comments at CURSOR to those shown."
  (let ((detail t3-shell-forge--detail))
    (t3-shell-dashboard-read
     "pr-thread-comments" `(,@t3-shell-forge--ref (threadId . ,(alist-get 'id thread)) (cursor . ,cursor))
     (lambda (page)
       (setf (alist-get 'comments thread) (append (alist-get 'comments thread) (alist-get 'comments page))
             (alist-get 'nextCommentsCursor thread) (alist-get 'nextCursor page))
       (t3-shell-forge--render detail)))))

(defun t3-shell-forge--render (detail)
  "Show DETAIL, staying on the comment or line being read."
  (setq t3-shell-forge--detail detail)
  (let ((inhibit-read-only t))
    (t3-shell-redraw (lambda () (get-text-property (point) 't3-shell-forge-comment))
      (erase-buffer)
      (t3-shell-forge--insert-detail detail))))

(defun t3-shell-forge--insert-detail (detail)
  "Insert DETAIL with its checks, comments and review threads."
  (insert (propertize (t3-shell--one-line (alist-get 'title detail)) 'face 'bold) "\n"
          (string-join (delq nil (list (t3-shell-forge--state-label detail) (t3-shell-get detail 'author 'login)
                                       (t3-shell-age (alist-get 'createdAt detail)) (alist-get 'url detail)))
                       " · ")
          "\n"
          (propertize (substitute-command-keys
                       (concat "\\<t3-shell-forge-detail-mode-map>"
                               (when (eq t3-shell-forge--kind 'pr)
                                 (concat "\\[t3-shell-pull-request-files] files changed   "
                                         "\\[t3-shell-pull-request-review] submit review   "
                                         "\\[t3-shell-forge-reply] reply   \\[t3-shell-forge-resolve] resolve   "))
                               "\\[t3-shell-pull-request-edit] edit   "
                               "\\[t3-shell-forge-comment] comment   "
                               "\\[t3-shell-forge-change-state] change state   \\[t3-shell-forge-browse] browser   "
                               "\\[t3-shell-actions] more   \\[quit-window] back\n"))
                      'face 'shadow))
  (if (eq t3-shell-forge--kind 'pr)
      (insert (format "%s → %s   +%d −%d   %s" (alist-get 'headBranch detail) (alist-get 'baseBranch detail)
                      (alist-get 'additions detail) (alist-get 'deletions detail) (alist-get 'mergeability detail))
              (if-let* ((behind (alist-get 'behindBy detail)) ((> behind 0))) (format " · %d behind" behind) "")
              (if (t3-shell-truthy (alist-get 'autoMergeEnabled detail)) " · auto-merge on" "")
              "\n"
              (if-let* ((people (alist-get 'reviewers detail)))
                  (concat "Reviewers  " (mapconcat (lambda (a) (alist-get 'login a)) people ", ") "\n")
                ""))
    (when-let* ((people (alist-get 'assignees detail)))
      (insert "Assignees  " (mapconcat (lambda (a) (alist-get 'login a)) people ", ") "\n")))
  (when-let* ((labels (alist-get 'labels detail)))
    (insert "Labels  " (mapconcat (lambda (l) (alist-get 'name l)) labels ", ") "\n"))
  (when-let* ((sha (alist-get 'headSha detail))) (insert "Head  " sha "\n"))
  (if (eq t3-shell-forge--kind 'pr)
      (t3-shell-pull-request-insert-pending t3-shell-dashboard--env t3-shell-forge--ref)
    (t3-shell-issue-insert-links t3-shell-dashboard--env detail))
  (t3-shell-forge--insert-checks (alist-get 'checks detail))
  (insert "\n" (t3-shell-forge--body (alist-get 'body detail)) "\n")
  (when (t3-shell-truthy (alist-get 'commentsUnavailable detail)) (insert "Comments unavailable.\n"))
  (when (alist-get 'commentsCursor detail)
    (t3-shell-forge--insert-more "Load older comments" #'t3-shell-forge-more-comments))
  (dolist (comment (alist-get 'comments detail)) (t3-shell-forge--insert-comment comment))
  (mapc #'t3-shell-forge--insert-thread (alist-get 'reviewThreads detail))
  (when (t3-shell-truthy (alist-get 'commentsTruncated detail)) (insert "Some comments are only available in the browser.\n")))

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

(defun t3-shell-forge-detail (&optional event)
  "Open details and conversation for the item at point or at mouse EVENT.
On the last line, load more items."
  (interactive (list last-nonmenu-event) t3-shell-forge-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (t3-shell-dashboard-ensure "a T3 pull request or issue list" 't3-shell-forge-mode)
  (if-let* ((more (button-at (point)))) (button-activate more) (t3-shell-forge--open-detail)))

(defun t3-shell-forge--open-detail ()
  (t3-shell-forge--open (t3-shell-dashboard-host) t3-shell-forge--kind (t3-shell-forge--row) (current-buffer)))

;;;###autoload
(defun t3-shell-forge-open-pull-request (env project-id pr)
  "Show PR, a pull request link of a thread in PROJECT-ID on ENV, with its talk."
  (t3-shell-forge--open env 'pr `((projectId . ,project-id) ,@pr) nil))

;;;###autoload
(defun t3-shell-forge-open-issue (env issue)
  "Show ISSUE, a row or a link of a thread, on ENV with its talk."
  (t3-shell-forge--open env 'issue issue nil))

(defun t3-shell-forge--open (env kind row source)
  "Show the details of ROW, of KIND, on ENV; SOURCE is the list it is from."
  (let* ((t3-shell-forge--kind kind) (ref (t3-shell-forge--reference row))
         (title (format "%s · %s" (alist-get 'host row) (t3-shell-forge--label row))))
    (t3-shell-dashboard-open env title #'t3-shell-forge-detail-mode #'t3-shell-forge--reload)
    (unless (equal ref t3-shell-forge--ref)
      (setq t3-shell-forge--detail nil t3-shell-forge--unfolded nil)
      (let ((inhibit-read-only t)) (erase-buffer)))
    (setq t3-shell-forge--ref ref t3-shell-forge--kind kind t3-shell-forge--source source)
    (t3-shell-forge--reload)))

(defun t3-shell-forge--ensure-page ()
  "Signal a user error outside the page of a pull request or issue."
  (t3-shell-dashboard-ensure "a T3 pull request or issue view" 't3-shell-forge-detail-mode)
  (unless t3-shell-forge--detail (user-error "This page is still loading")))

(defun t3-shell-forge--confirm (description detail env)
  "Ask whether to do DESCRIPTION to the item DETAIL on ENV.
Another server can answer there by then, which signals a `user-error'."
  (when (yes-or-no-p (format "%s\n%s · %s on %s as %s? " description (alist-get 'title detail) (alist-get 'url detail)
                             (t3-shell-env-display-label env) (or (alist-get 'viewer detail) "the current account")))
    (t3-shell-dashboard-host)))

(defun t3-shell-forge--request (env method params page source done)
  "Send METHOD with PARAMS to ENV, then call DONE with nil or an error message.
Once accepted, reload the item's PAGE and its SOURCE list if they still exist."
  (t3-shell-request env method params
                    (lambda (_ failure)
                      (funcall done failure)
                      (unless failure
                        (message "T3: Change accepted")
                        (dolist (view (list page source))
                          (when (buffer-live-p view)
                            (with-current-buffer view (t3-shell-dashboard-refresh))))))
                    60))

(defun t3-shell-forge--write (method extra description)
  "Confirm DESCRIPTION and submit METHOD with EXTRA once to this host.
Without DESCRIPTION, do not ask."
  (when t3-shell-forge--writing (user-error "A change is still pending"))
  (let* ((detail t3-shell-forge--detail) (ref t3-shell-forge--ref)
         (env (t3-shell-dashboard-host)) (buffer (current-buffer)))
    (unless (or (null description) (t3-shell-forge--confirm description detail env)) (user-error "Cancelled"))
    (unless (and (eq env (t3-shell-dashboard-host)) (eq detail t3-shell-forge--detail) (equal ref t3-shell-forge--ref))
      (user-error "The selected item changed. Review it again"))
    (setq t3-shell-forge--writing t)
    (t3-shell-forge--request env method (append ref extra) buffer t3-shell-forge--source
                             (lambda (failure)
                               (when (buffer-live-p buffer)
                                 (with-current-buffer buffer (setq t3-shell-forge--writing nil)))
                               (when failure (message "T3: %s" failure))))))

(defun t3-shell-forge-comment ()
  "Write a comment on this item in a buffer; sending it asks for confirmation.
The buffer keeps the text until the server accepts it."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue view" 't3-shell-forge-detail-mode)
  (let ((detail t3-shell-forge--detail) (ref t3-shell-forge--ref) (kind t3-shell-forge--kind)
        (env (t3-shell-dashboard-host)) (page (current-buffer)) (source t3-shell-forge--source))
    (unless (if (eq kind 'issue) (t3-shell-truthy (t3-shell-get detail 'can 'comment))
              (and (t3-shell-truthy (t3-shell-get detail 'capabilities 'comment))
                   (t3-shell-truthy (t3-shell-get detail 'viewerPermissions 'comment))))
      (user-error "Comments unavailable for this account"))
    (t3-shell-dashboard-compose
     env (format "Comment · %s · %s" (alist-get 'host ref) (t3-shell-forge--label (append ref detail))) "post"
     (lambda (body done)
       (let ((audience (and (t3-shell-truthy (alist-get 'commentAudiences detail))
                            (t3-shell-read-choice (format-prompt "Audience" "internal") '("internal" "public")
                                                  nil "internal"))))
         (unless (t3-shell-forge--confirm (format "Post this %s comment" (or audience "tracker")) detail env)
           (user-error "Not posted"))
         (t3-shell-forge--request env (format "%s-comment" kind)
                                  `(,@ref (body . ,body) ,@(when audience `((audience . ,audience))))
                                  page source done))))))

(defun t3-shell-forge--compose (title verb question method extra)
  "Write TITLE in a buffer, then VERB it by METHOD with EXTRA and its `body'.
QUESTION is asked first.  The buffer keeps the text until T3 accepts it."
  (let ((detail t3-shell-forge--detail) (ref t3-shell-forge--ref) (env (t3-shell-dashboard-host))
        (page (current-buffer)) (source t3-shell-forge--source))
    (t3-shell-dashboard-compose
     env (format "%s · %s · %s" title (alist-get 'host ref) (t3-shell-forge--label (append ref detail))) verb
     (lambda (body done)
       (unless (t3-shell-forge--confirm question detail env) (user-error "Not sent"))
       (t3-shell-forge--request env method `(,@ref ,@extra (body . ,body)) page source done)))))

(defun t3-shell-forge--thread-at-point ()
  "The review thread at point."
  (or (get-text-property (point) 't3-shell-forge-thread) (user-error "Move to a review thread first")))

(defun t3-shell-forge-reply ()
  "Reply to the review thread at point, in a buffer that asks before sending."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-forge--ensure-page)
  (let* ((thread (t3-shell-forge--thread-at-point)) (place (t3-shell-forge--thread-place thread))
         ;; Several threads can be on one line; each keeps its own draft.
         (twins (seq-filter (lambda (other) (equal place (t3-shell-forge--thread-place other)))
                            (alist-get 'reviewThreads t3-shell-forge--detail)))
         (nth (1+ (or (seq-position twins thread) 0))))
    (unless (t3-shell-truthy (alist-get 'canReply thread)) (user-error "This thread takes no replies"))
    (t3-shell-forge--compose (format "Reply · %s%s" place (if (> nth 1) (format " (%d)" nth) ""))
                             "reply" (format "Reply on %s" place) "pr-reply" `((threadId . ,(alist-get 'id thread))))))

(defun t3-shell-forge-resolve ()
  "Resolve the review thread at point, or open it again."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-forge--ensure-page)
  (let ((thread (t3-shell-forge--thread-at-point)))
    (unless (t3-shell-truthy (alist-get 'canResolve thread))
      (user-error "This account cannot resolve or reopen this thread"))
    (t3-shell-forge--write "pr-resolve" `((threadId . ,(alist-get 'id thread))
                                          (resolved . ,(if (t3-shell-truthy (alist-get 'isResolved thread)) :false t)))
                           nil)))

(defun t3-shell-forge-change-state ()
  "Choose a permitted state change. Merges require a reviewed head commit."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-dashboard-ensure "a T3 pull request or issue view" 't3-shell-forge-detail-mode)
  (if (eq t3-shell-forge--kind 'pr) (t3-shell-forge--pr-state)
    (let* ((detail t3-shell-forge--detail)
           (states (remove (t3-shell-get detail 'state 'name)
                           (mapcar (lambda (s) (alist-get 'name s)) (alist-get 'states detail)))))
      (unless (and states (t3-shell-truthy (t3-shell-get detail 'can 'state)))
        (user-error "No permitted issue state changes"))
      (let ((name (t3-shell-read-choice "New state: " states)))
        (unless (eq detail t3-shell-forge--detail) (user-error "Review the updated issue first"))
        (t3-shell-forge--write "issue-state" `((state . ,name)) (concat "Move to " name))))))

(defconst t3-shell-forge--pr-actions
  '(("merge" . "Merge") ("enable-auto-merge" . "Merge when its checks and reviews allow it")
    ("disable-auto-merge" . "Turn auto-merge off") ("update-branch" . "Update the branch with its base")
    ("ready" . "Mark ready for review") ("draft" . "Convert to draft") ("approve-workflows" . "Approve its workflows to run")
    ("close" . "Close") ("reopen" . "Reopen") ("revert" . "Open a pull request that reverts it") ("delete-branch" . "Delete its branch"))
  "T3's actions on a pull request with their names here, in menu order.")

(defun t3-shell-forge-pr-actions (detail)
  "Those of `t3-shell-forge--pr-actions' the pull request DETAIL allows now."
  (seq-filter (lambda (action)
                (and (member (car action) (t3-shell-get detail 'can 'actions))
                     ;; A merge is pinned to the commit that was read.
                     (or (alist-get 'headSha detail) (not (member (car action) '("merge" "enable-auto-merge"))))))
              t3-shell-forge--pr-actions))

(defun t3-shell-forge--pr-state ()
  "Choose one of the actions this pull request allows."
  (let* ((detail t3-shell-forge--detail) (choices (t3-shell-forge-pr-actions detail)))
    (unless choices (user-error "No permitted state changes"))
    (let* ((label (t3-shell-read-choice "Action: " (mapcar #'cdr choices))) (action (car (rassoc label choices)))
           (method (lambda (prompt key)
                     (let ((methods (t3-shell-get detail 'can key)))
                       (if (cdr methods) (t3-shell-read-choice prompt methods) (car methods)))))
           (merge (and (member action '("merge" "enable-auto-merge")) (funcall method "Merge method: " 'mergeMethods)))
           (update (and (equal action "update-branch") (funcall method "Update method: " 'updateMethods)))
           (branch (alist-get 'headBranch detail)))
      (unless (eq detail t3-shell-forge--detail) (user-error "Review the updated pull request first"))
      (t3-shell-forge--write
       "pr-action" `((action . ,action)
                     ,@(and merge `((mergeMethod . ,merge) (expectedHeadSha . ,(alist-get 'headSha detail))))
                     ,@(and update `((updateMethod . ,update))))
       (pcase action
         ("merge" (format "Merge %s using %s" (alist-get 'headSha detail) merge))
         ("enable-auto-merge" (format "%s, using %s" label merge))
         ("update-branch" (format "Update %s with %s by %s" branch (alist-get 'baseBranch detail) update))
         ("approve-workflows" "Let the workflows run the code of this pull request")
         ("delete-branch" (format "Delete the branch %s on the host.  Local branches and worktrees stay" branch))
         (_ label))))))

(defvar-keymap t3-shell-forge-mode-map
  :parent special-mode-map
  "f" #'t3-shell-forge-filter "/" #'t3-shell-forge-search
  "d" #'t3-shell-pull-request-files "S" #'t3-shell-forge-switch-server
  "RET" #'t3-shell-forge-detail "<mouse-1>" #'t3-shell-forge-detail "b" #'t3-shell-forge-browse "]" #'t3-shell-forge-next-page
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row "C-c ." #'t3-shell-actions)
(define-derived-mode t3-shell-forge-mode special-mode "T3 Tracker"
  "Search and browse a server's project trackers.

\\{t3-shell-forge-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-forge-row))
(t3-shell--evil-panel-keys t3-shell-forge-mode-map "RET" "/" "f" "b" "]" "d" "S")

(defvar-keymap t3-shell-forge-detail-mode-map
  :parent special-mode-map
  "]" #'t3-shell-forge-more-comments
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row
  "RET" #'t3-shell-forge-visit "d" #'t3-shell-pull-request-files "C-c C-c" #'t3-shell-pull-request-review
  "r" #'t3-shell-forge-reply "x" #'t3-shell-forge-resolve
  "c" #'t3-shell-forge-comment "s" #'t3-shell-forge-change-state
  "e" #'t3-shell-pull-request-edit
  "b" #'t3-shell-forge-browse "C-c ." #'t3-shell-actions)
(define-derived-mode t3-shell-forge-detail-mode special-mode "T3 Review"
  "Review an item, post comments and change its state with confirmation.

\\{t3-shell-forge-detail-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-forge-comment)
  (t3-shell-wrap-lines))
(t3-shell--evil-panel-keys t3-shell-forge-detail-mode-map "RET" "c" "s" "b" "]" "r" "x" "d" "e")

;;;###autoload
(defun t3-shell-pull-requests (env)
  "List pull requests from the projects of ENV, the current buffer's server.
With a prefix argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "Pull requests on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Pull requests" #'t3-shell-forge-mode #'t3-shell-forge--fetch)
  (setq header-line-format (append header-line-format '((:eval (t3-shell-forge--filter-line)))))
  (t3-shell-forge--fetch))

;;;###autoload
(defun t3-shell-issues (env)
  "List issues from the trackers configured on ENV, the current buffer's server.
With a prefix argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "Issues on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Issues" #'t3-shell-forge-mode #'t3-shell-forge--fetch)
  (setq t3-shell-forge--kind 'issue
        header-line-format (append header-line-format '((:eval (t3-shell-forge--filter-line)))))
  (t3-shell-forge--fetch))

(provide 't3-shell-forge)
;;; t3-shell-forge.el ends here
