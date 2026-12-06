;;; t3-shell-projects.el --- T3 project index for T3 Shell -*- lexical-binding: t; -*-

;;; Commentary:

;; `t3-shell-projects-index' lists T3 projects on every connected server.  Checkouts of one
;; repository form a logical group across servers, as in the stock sidebar; T3 computes
;; each checkout's group key from the grouping preferences sent with the request.  A row
;; shows its checkouts, live threads and the strongest activity among them (Attention,
;; Failed, Unread, Working).  RET opens the group as a scoped sidebar (older settled threads
;; page in with `]'); C-u RET lists several groups together.  The manual order and the grouping
;; preferences are Customize state.  `S' edits a project's T3 overrides as JSON: on a group row,
;; the overrides all its checkouts share, saved to every server only after each one agreed.  A
;; group change (rename, pin, archive, remove) likewise asks every server before it writes.
;; Clone a repository (`C', progress in `t3-shell-projects-clones'), create a managed project
;; (`+'), browse server folders to add one (`B'), or copy a checkout's path (`w').  `I' imports
;; native Claude Code and Codex history; `i' imports an ACP agent's session (t3-shell-acp.el).

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)
(require 'json)
(require 'url-parse)
(require 't3-shell)
(require 't3-shell-sidebar)

(defgroup t3-shell-projects nil
  "T3 project index."
  :group 't3-shell)

(defcustom t3-shell-project-grouping-mode "repository"
  "How checkouts group into one project.
By repository, by repository and subdirectory, or not."
  :type '(choice (const :tag "Same repository" "repository")
                 (const :tag "Same repository and subdirectory" "repository_path")
                 (const :tag "Each checkout alone" "separate")))

(defcustom t3-shell-project-grouping-overrides nil
  "Per-checkout grouping modes, as an alist of physical project key to mode."
  :type '(alist :key-type string
                :value-type (choice (const "repository") (const "repository_path") (const "separate"))))

(defcustom t3-shell-project-order nil
  "Group keys in the order you arranged them; groups not listed follow by name."
  :type '(repeat string))

(defconst t3-shell-projects--activity-labels ["" "Working" "Unread" "Failed" "Attention"]
  "Labels in ascending priority, matching the helper's ProjectActivity.")

(defconst t3-shell-projects--buffer-name "*T3 Projects*")

(defvar-local t3-shell-projects--data nil "List of (ENV . PROJECT) with group keys, from every server.")
(defvar-local t3-shell-projects--checkouts nil "Non-nil to list checkouts instead of groups.")
(defvar-local t3-shell-projects--filter nil "Regexp rows must match, or nil.")
(defvar-local t3-shell-projects--show-archived nil "Non-nil to list archived projects too.")
(defvar-local t3-shell-projects--loading nil)
(defvar-local t3-shell-projects--last-sig nil)
(defvar-local t3-shell-projects--refetch nil)

(defun t3-shell-projects--signature ()
  "Snapshot of connected environments' current project lists."
  (mapcar (lambda (env) (cons (t3-shell-env-url env) (t3-shell-projects env)))
          (t3-shell-connected-environments)))

;;;; Data

(defun t3-shell-projects--grouping-params ()
  (let ((overrides (make-hash-table :test #'equal)))
    (dolist (entry t3-shell-project-grouping-overrides) (puthash (car entry) (cdr entry) overrides))
    `((grouping . ((sidebarProjectGroupingMode . ,t3-shell-project-grouping-mode)
                   (sidebarProjectGroupingOverrides . ,overrides))))))

(defun t3-shell-projects--collect (callback)
  "Read grouped projects from every connected server.
Call CALLBACK with (ENTRIES FAILURES). ENTRIES are (ENV . PROJECT) in server
order, whichever server answered first."
  (let* ((envs (t3-shell-connected-environments))
         (left (length envs))
         data failures)
    (if (null envs) (funcall callback nil nil)
      (dolist (env envs)
        (t3-shell-request
         env "projects" (t3-shell-projects--grouping-params)
         (lambda (projects failure)
           (if failure (push (format "%s: %s" (t3-shell-env-label env) failure) failures)
             (push (cons env (mapcar (lambda (project) (cons env project)) projects)) data))
           (when (zerop (cl-decf left))
             (funcall callback (mapcan (lambda (env) (copy-sequence (alist-get env data))) envs) failures))))))))

(defun t3-shell-projects--fetch (&optional callback)
  "Reload grouped projects from every connected server, then render; then CALLBACK."
  (if t3-shell-projects--loading
      (when (not callback) (setq t3-shell-projects--refetch t))
    (let ((buffer (current-buffer)))
      (setq t3-shell-projects--loading t
            t3-shell-projects--refetch nil)
      (t3-shell-projects--collect
       (lambda (data failures)
         (dolist (failure failures) (message "T3 projects on %s" failure))
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (setq t3-shell-projects--data data
                   t3-shell-projects--last-sig (t3-shell-projects--signature)
                   t3-shell-projects--loading nil)
             (t3-shell-projects--render)
             (when callback (funcall callback))
             (when t3-shell-projects--refetch
               (setq t3-shell-projects--refetch nil)
               (t3-shell-projects--fetch)))))))))

(defun t3-shell-projects--scratch-p (project) (t3-shell-truthy (alist-get 'scratch project)))
(defun t3-shell-projects--archived-p (project) (t3-shell-truthy (alist-get 'archived project)))
(defun t3-shell-projects--pinned-p (project) (t3-shell-string (alist-get 'pinnedAt project)))

(defun t3-shell-projects--visible ()
  (seq-filter (lambda (entry) (or t3-shell-projects--show-archived (not (t3-shell-projects--archived-p (cdr entry)))))
              t3-shell-projects--data))

(defun t3-shell-projects--key (entry)
  "The group key of checkout ENTRY; a scratch project stands alone per server."
  (let ((project (cdr entry)))
    (if (t3-shell-projects--scratch-p project)
        (format "scratch:%s" (t3-shell-env-url (car entry)))
      (or (t3-shell-string (alist-get 'groupKey project))
          (format "%s:%s" (t3-shell-env-url (car entry)) (alist-get 'id project))))))

(defun t3-shell-projects--title (entry)
  (let ((project (cdr entry)))
    (if (t3-shell-projects--scratch-p project) "No project"
      (or (t3-shell-string (alist-get 'title project))
          (file-name-nondirectory (directory-file-name (or (alist-get 'workspaceRoot project) "")))
          "project"))))

(defun t3-shell-projects--display-name (identity)
  "The repository display name of IDENTITY.
This is stock's `repositoryGroupingDisplayNameOf'."
  (if-let* ((origin (alist-get 'origin identity)))
      (or (t3-shell-string (alist-get 'displayName origin)) (t3-shell-string (alist-get 'canonicalKey origin)))
    (t3-shell-string (alist-get 'displayName identity))))

(defun t3-shell-projects--group-title (key entries)
  "The name of group KEY with checkouts ENTRIES.
This is stock's `deriveProjectGroupLabel'. One checkout keeps its title;
several share a title they all have, unless it is just the repository's name,
else take the repository's display name."
  (if (null (cdr entries)) (t3-shell-projects--title (car entries))
    (let* ((projects (mapcar #'cdr entries))
           (unique (lambda (values) (delete-dups (delq nil (mapcar (lambda (v) (and (stringp v) (t3-shell-string (string-trim v)))) values)))))
           (titles (funcall unique (mapcar (lambda (p) (alist-get 'title p)) projects)))
           (identities (mapcar (lambda (p) (alist-get 'repositoryIdentity p)) projects))
           (names (funcall unique (mapcar #'t3-shell-projects--display-name identities)))
           (repository-names (funcall unique (mapcar (lambda (i) (alist-get 'name i)) identities)))
           (first (car identities)))
      (cond ((and (= 1 (length titles))
                  (or (seq-some (lambda (p) (t3-shell-truthy (alist-get 'hasCustomTitle p))) projects)
                      (not (or (member (car titles) names) (member (car titles) repository-names)))))
             (car titles))
            ((= 1 (length names)) (car names))
            ((= 1 (length repository-names)) (car repository-names))
            ((and first (equal key (or (t3-shell-string (alist-get 'canonicalKey (alist-get 'origin first)))
                                       (alist-get 'canonicalKey first))))
             (or (t3-shell-projects--display-name first) (t3-shell-string (alist-get 'name first))
                 (t3-shell-projects--title (car entries))))
            (t (t3-shell-projects--title (car entries)))))))

(defun t3-shell-projects--groups ()
  "Visible checkouts grouped: a list of (KEY . ENTRIES) in display order."
  (let (groups)
    (dolist (entry (t3-shell-projects--visible))
      (let* ((key (t3-shell-projects--key entry))
             (cell (assoc key groups)))
        (if cell (setcdr cell (append (cdr cell) (list entry))) (push (list key entry) groups))))
    (t3-shell-projects--sort (nreverse groups))))

(defun t3-shell-projects--sort (groups)
  "GROUPS ordered for display.
Saved manual order first, then pinned, then by name, scratch last."
  (let ((rank (lambda (group)
                (let ((pos (seq-position t3-shell-project-order (car group))))
                  (list (if pos 0 1) (or pos 0)
                        (if (seq-some (lambda (e) (t3-shell-projects--pinned-p (cdr e))) (cdr group)) 0 1)
                        (if (string-prefix-p "scratch:" (car group)) 1 0)
                        (downcase (t3-shell-projects--group-title (car group) (cdr group))))))))
    (sort groups (lambda (a b)
                   (let ((ra (funcall rank a)) (rb (funcall rank b)))
                     (catch 'done
                       (cl-loop for x in ra for y in rb
                                do (cond ((and (numberp x) (< x y)) (throw 'done t))
                                         ((and (numberp x) (> x y)) (throw 'done nil))
                                         ((and (stringp x) (string< x y)) (throw 'done t))
                                         ((and (stringp x) (string< y x)) (throw 'done nil))))
                       nil))))))

(defun t3-shell-projects--scope (entries)
  (mapcar (lambda (e) (cons (t3-shell-env-url (car e)) (alist-get 'id (cdr e)))) entries))

(defun t3-shell-projects--thread-stats (entries)
  "(COUNT . ACTIVITY) over the live, listed threads of checkout ENTRIES."
  (let ((scope (t3-shell-projects--scope entries)) (count 0) (activity 0))
    (dolist (row (t3-shell-all-rows))
      (when (and (member (cons (t3-shell-env-url (car row)) (alist-get 'projectId (cdr row))) scope)
                 (not (equal (alist-get 'shelf (cdr row)) "archive")))
        (cl-incf count)
        (setq activity (max activity (or (alist-get 'projectActivity (cdr row)) 0)))))
    (cons count activity)))

;;;; Rendering

(defun t3-shell-projects--servers (entries)
  (string-join (sort (delete-dups (mapcar (lambda (e) (t3-shell-env-label (car e))) entries)) #'string<) ", "))

(defun t3-shell-projects--entry (id entries)
  (pcase-let* ((`(,count . ,activity) (t3-shell-projects--thread-stats entries))
               (first (car entries))
               (title (t3-shell-projects--group-title (t3-shell-projects--key first) entries))
               (flags (concat (if (seq-some (lambda (e) (t3-shell-projects--pinned-p (cdr e))) entries) " ⚲" "")
                              (if (seq-every-p (lambda (e) (t3-shell-projects--archived-p (cdr e))) entries) " (archived)" ""))))
    (list id
          (vector (concat title flags)
                  (format "%d" count)
                  (if (cdr entries) (format "%d checkouts" (length entries))
                    (abbreviate-file-name (or (alist-get 'workspaceRoot (cdr first)) "")))
                  (let ((label (aref t3-shell-projects--activity-labels (min 4 activity))))
                    (propertize label 'face (pcase activity (4 'warning) (3 't3-shell-failed) (2 'bold) (1 't3-shell-running) (_ 'default))))
                  (t3-shell-projects--servers entries)))))

(defun t3-shell-projects--rows ()
  "Tabulated entries for the current view and filter.
The filter matches a row's name or the name of any checkout in it, followed by
a space."
  (let ((rows (if t3-shell-projects--checkouts
                  (mapcan (lambda (group)
                            (mapcar (lambda (e) (cons (t3-shell-projects--entry
                                                       (list 'checkout (t3-shell-env-url (car e)) (alist-get 'id (cdr e))) (list e))
                                                      (list e)))
                                    (cdr group)))
                          (t3-shell-projects--groups))
                (mapcar (lambda (group) (cons (t3-shell-projects--entry (list 'group (car group)) (cdr group)) (cdr group)))
                        (t3-shell-projects--groups)))))
    (mapcar #'car
            (if (not t3-shell-projects--filter) rows
              (seq-filter (lambda (row)
                            (seq-some (lambda (name) (string-match-p t3-shell-projects--filter (concat name " ")))
                                      (cons (aref (cadr (car row)) 0) (mapcar #'t3-shell-projects--title (cdr row)))))
                          rows)))))

(defun t3-shell-projects--render ()
  (let ((id (tabulated-list-get-id)))
    (setq tabulated-list-entries (t3-shell-projects--rows))
    (tabulated-list-print t)
    (when id
      (goto-char (point-min))
      (while (and (not (eobp)) (not (equal id (tabulated-list-get-id)))) (forward-line 1))
      (when (eobp) (goto-char (point-min))))))

(defun t3-shell-projects--on-rows-changed ()
  (when-let* ((buffer (get-buffer t3-shell-projects--buffer-name)))
    (with-current-buffer buffer
      (cond ((and t3-shell-projects--data
                  (equal t3-shell-projects--last-sig (t3-shell-projects--signature)))
             (t3-shell-projects--render))
            ((not t3-shell-projects--loading)
             (t3-shell-projects--fetch))))))

;;;; Mode

(autoload 't3-shell-acp-sessions "t3-shell-acp" nil t)

(defvar t3-shell-projects-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'t3-shell-projects-open)
    (define-key map (kbd "TAB") #'t3-shell-projects-toggle-checkouts)
    (define-key map (kbd "<tab>") #'t3-shell-projects-toggle-checkouts)
    (define-key map (kbd "n") #'t3-shell-projects-new-thread)
    (define-key map (kbd "s") #'t3-shell-projects-search)
    (define-key map (kbd "/") #'t3-shell-projects-filter)
    (define-key map (kbd "g") #'t3-shell-projects-refresh)
    (define-key map (kbd "U") #'t3-shell-projects-set-grouping)
    (define-key map (kbd "M-<up>") #'t3-shell-projects-move-up)
    (define-key map (kbd "M-<down>") #'t3-shell-projects-move-down)
    (define-key map (kbd "a") #'t3-shell-projects-add)
    (define-key map (kbd "r") #'t3-shell-projects-rename)
    (define-key map (kbd "P") #'t3-shell-projects-toggle-pin)
    (define-key map (kbd "A") #'t3-shell-projects-toggle-archive)
    (define-key map (kbd "D") #'t3-shell-projects-remove)
    (define-key map (kbd "I") #'t3-shell-projects-import-sessions)
    (define-key map (kbd "i") #'t3-shell-acp-sessions)
    (define-key map (kbd "T") #'t3-shell-projects-toggle-archived)
    (define-key map (kbd "S") #'t3-shell-projects-settings)
    (define-key map (kbd "w") #'t3-shell-projects-copy-path)
    (define-key map (kbd "C") #'t3-shell-projects-clone)
    (define-key map (kbd "H") #'t3-shell-projects-clone-hosted)
    (define-key map (kbd "L") #'t3-shell-projects-clones)
    (define-key map (kbd "+") #'t3-shell-projects-create)
    (define-key map (kbd "B") #'t3-shell-projects-browse)
    map)
  "Keymap for `t3-shell-projects-mode'.")

(define-derived-mode t3-shell-projects-mode tabulated-list-mode "T3 Projects"
  "T3 projects on every connected server, grouped by repository.
\\{t3-shell-projects-mode-map}"
  (setq tabulated-list-format [("Project" 34 nil) ("Threads" 8 nil :right-align t) ("Checkouts" 40 nil)
                               ("Activity" 10 nil) ("Server" 24 nil)]
        tabulated-list-padding 2
        tabulated-list-sort-key nil)
  (setq-local truncate-lines t)
  (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-projects-refresh)))
  (setq mode-line-process '(:eval (if t3-shell-projects--loading " loading" "")))
  (add-hook 'kill-buffer-hook
            (lambda ()
              (unless (seq-some (lambda (b) (and (not (eq b (current-buffer)))
                                                 (equal (buffer-name b) t3-shell-projects--buffer-name)))
                                (buffer-list))
                (remove-hook 't3-shell-rows-changed-hook #'t3-shell-projects--on-rows-changed)))
            nil t)
  (tabulated-list-init-header))

;;;###autoload
(defun t3-shell-projects-index ()
  "List T3 projects on every connected server."
  (interactive)
  (let ((buffer (get-buffer-create t3-shell-projects--buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-projects-mode) (t3-shell-projects-mode))
      (add-hook 't3-shell-rows-changed-hook #'t3-shell-projects--on-rows-changed)
      (t3-shell-projects--fetch))
    (pop-to-buffer buffer)
    buffer))

;;;; Targets

(defun t3-shell-projects--members ()
  "Checkout entries of the row at point."
  (pcase (or (tabulated-list-get-id) (user-error "No project on this line"))
    (`(group ,key) (cdr (assoc key (t3-shell-projects--groups))))
    (`(checkout ,url ,id) (seq-filter (lambda (e) (and (equal url (t3-shell-env-url (car e))) (equal id (alist-get 'id (cdr e)))))
                                      t3-shell-projects--data))))

(defun t3-shell-projects--label (entries)
  (t3-shell-projects--group-title (t3-shell-projects--key (car entries)) entries))

(defun t3-shell-projects--read-checkout (entries)
  (if (null (cdr entries)) (car entries)
    (let ((choices (mapcar (lambda (e) (cons (format "%s — %s @ %s" (t3-shell-projects--title e)
                                                     (abbreviate-file-name (or (alist-get 'workspaceRoot (cdr e)) ""))
                                                     (t3-shell-env-label (car e)))
                                             e))
                           entries)))
      (cdr (assoc (completing-read "Checkout: " choices nil t) choices)))))

;;;; Commands

(defun t3-shell-projects--read-groups ()
  "Read several groups; return their checkout lists."
  (let* ((groups (t3-shell-projects--groups))
         (choices (mapcar (lambda (group)
                            (cons (format "%s (%s)" (t3-shell-projects--label (cdr group)) (t3-shell-projects--servers (cdr group)))
                                  (cdr group)))
                          groups))
         (choices (cl-loop for (label . entries) in choices for group in groups
                           collect (cons (if (> (cl-count label choices :key #'car :test #'equal) 1) (format "%s %s" label (car group)) label)
                                         entries)))
         (picked (completing-read-multiple "Projects: " choices nil t)))
    (or (delq nil (mapcar (lambda (label) (cdr (assoc label choices))) picked))
        (user-error "No project chosen"))))

(defun t3-shell-projects-open (&optional several)
  "Open the project at point as a scoped thread list.
With SEVERAL (a prefix), choose several groups and list their threads together."
  (interactive "P")
  (let* ((groups (if several (t3-shell-projects--read-groups) (list (t3-shell-projects--members))))
         (buffer (t3-shell-sidebar-scoped (mapconcat #'t3-shell-projects--label groups " + ")
                                          (mapcan #'t3-shell-projects--scope groups))))
    (switch-to-buffer buffer)))

(defun t3-shell-projects-toggle-checkouts ()
  "List checkouts instead of groups, or back."
  (interactive)
  (setq t3-shell-projects--checkouts (not t3-shell-projects--checkouts))
  (t3-shell-projects--render))

(defun t3-shell-projects-toggle-archived ()
  "Show or hide archived projects."
  (interactive)
  (setq t3-shell-projects--show-archived (not t3-shell-projects--show-archived))
  (t3-shell-projects--render))

(defun t3-shell-projects-filter (regexp)
  "Show rows whose project name (followed by a space) matches REGEXP; empty clears."
  (interactive (list (read-string "Filter projects (regexp): " t3-shell-projects--filter)))
  (setq t3-shell-projects--filter (and (not (string-empty-p regexp)) regexp))
  (t3-shell-projects--render))

(defun t3-shell-projects-refresh ()
  "Reload projects from every server."
  (interactive)
  (t3-shell-projects--fetch))

(defun t3-shell-projects-new-thread ()
  "Start a new thread shell in the project at point.
Choose a checkout when it has several."
  (interactive)
  (let ((entry (t3-shell-projects--read-checkout (t3-shell-projects--members))))
    (t3-shell-new (car entry) (alist-get 'id (cdr entry)) nil t)))

(defun t3-shell-projects-search ()
  "Search the threads of the project at point."
  (interactive)
  (let ((entries (t3-shell-projects--members)))
    (with-temp-buffer
      (t3-shell-sidebar-mode)
      (setq t3-shell-sidebar--scope (t3-shell-projects--scope entries))
      (call-interactively #'t3-shell-sidebar-search))))

(defun t3-shell-projects--save-order (keys)
  (customize-save-variable 't3-shell-project-order keys))

(defun t3-shell-projects--move (step)
  (unless (eq 'group (car-safe (tabulated-list-get-id))) (user-error "Move groups in the grouped view"))
  (let* ((keys (mapcar #'car (t3-shell-projects--groups)))
         (key (cadr (tabulated-list-get-id)))
         (pos (seq-position keys key))
         (target (+ pos step)))
    (unless (and (>= target 0) (< target (length keys))) (user-error "Already at the edge"))
    (setq keys (copy-sequence keys))
    (setf (nth pos keys) (nth target keys) (nth target keys) key)
    (t3-shell-projects--save-order keys)
    (t3-shell-projects--render)))

(defun t3-shell-projects-move-up ()
  "Move the project at point up; the order is saved with Customize."
  (interactive)
  (t3-shell-projects--move -1))

(defun t3-shell-projects-move-down ()
  "Move the project at point down; the order is saved with Customize."
  (interactive)
  (t3-shell-projects--move 1))

(defun t3-shell-projects-set-grouping (default)
  "Change how the checkout at point groups.
With DEFAULT (a prefix), change the default for all."
  (interactive "P")
  (let ((modes '("repository" "repository_path" "separate")))
    (if default
        (customize-save-variable 't3-shell-project-grouping-mode
                                 (completing-read "Group T3 checkouts by: " modes nil t nil nil t3-shell-project-grouping-mode))
      (let* ((entries (t3-shell-projects--members))
             (entry (t3-shell-projects--read-checkout entries))
             (key (or (alist-get 'physicalKey (cdr entry)) (user-error "This checkout has no physical key")))
             (current (cdr (assoc key t3-shell-project-grouping-overrides)))
             (mode (completing-read (format "Group %s by: " (t3-shell-projects--title entry))
                                    (cons "inherit" modes) nil t nil nil (or current "inherit")))
             (overrides (assoc-delete-all key (copy-sequence t3-shell-project-grouping-overrides))))
        (when (t3-shell-projects--scratch-p (cdr entry)) (user-error "The scratch project does not group"))
        (unless (equal mode "inherit") (push (cons key mode) overrides))
        (customize-save-variable 't3-shell-project-grouping-overrides overrides))))
  (t3-shell-projects--fetch))

(defun t3-shell-projects--all (envs method params-fn callback)
  "Call METHOD on every ENV in ENVS at once with PARAMS-FN's params for it.
When all answered, call CALLBACK with the failures, each prefixed with its
server."
  (let ((left (length envs)) failures)
    (if (null envs) (funcall callback nil)
      (dolist (env envs)
        (t3-shell-request env method (funcall params-fn env)
                          (lambda (_r failure)
                            (when failure (push (format "%s: %s" (t3-shell-env-label env) failure) failures))
                            (when (zerop (cl-decf left)) (funcall callback (nreverse failures)))))))))

(defun t3-shell-projects--each (entries method params-fn verb &optional preflight callback)
  "Call METHOD on every checkout of ENTRIES with PARAMS-FN's params; report VERB.
With PREFLIGHT (params for `project-group-preflight'), first ask every server
of ENTRIES whether this token may make the change; one refusal changes no
checkout anywhere. CALLBACK, if given, receives (CHANGED FAILURE)."
  (let ((buffer (current-buffer)))
    (cl-labels ((finish (changed failure)
                  (message "T3: %s" (or failure verb))
                  (when (and (> changed 0) (buffer-live-p buffer))
                    (with-current-buffer buffer (t3-shell-projects--fetch)))
                  (when callback (funcall callback changed failure)))
                (write ()
                  (let ((left (length entries)) (changed 0) failures)
                    (dolist (entry entries)
                      (t3-shell-request (car entry) method (funcall params-fn entry)
                                        (lambda (_r failure)
                                          (if failure (push (format "%s: %s" (t3-shell-env-label (car entry)) failure) failures)
                                            (cl-incf changed))
                                          (when (zerop (cl-decf left))
                                            (finish changed (and failures (format "%s (%d of %d checkouts changed)"
                                                                                  (car failures) changed (length entries)))))))))))
      (if (not preflight) (write)
        (t3-shell-projects--all (delete-dups (mapcar #'car entries)) "project-group-preflight" (lambda (_env) preflight)
                                (lambda (failures)
                                  (if failures (finish 0 (format "%s (no checkout changed)" (string-join failures "; ")))
                                    (write))))))))

(defun t3-shell-projects-rename (title)
  "Rename every checkout of the project at point to TITLE."
  (interactive (list (read-string "Project title: " (t3-shell-projects--label (t3-shell-projects--members)))))
  (when (string-blank-p title) (user-error "A title cannot be empty"))
  (t3-shell-projects--each (t3-shell-projects--members) "project-update"
                           (lambda (e) `((id . ,(alist-get 'id (cdr e))) (title . ,title)))
                           (format "Renamed to %s" title) '((organize . :false))))

(defun t3-shell-projects-toggle-pin ()
  "Pin the project at point on every server, or unpin it."
  (interactive)
  (let* ((entries (t3-shell-projects--members))
         (pinned (seq-every-p (lambda (e) (t3-shell-projects--pinned-p (cdr e))) entries)))
    (t3-shell-projects--each entries "project-update"
                             (lambda (e) `((id . ,(alist-get 'id (cdr e))) (pinned . ,(if pinned :false t))))
                             (if pinned "Unpinned" "Pinned") '((organize . t)))))

(defun t3-shell-projects-toggle-archive ()
  "Archive the project at point on every server, or restore it."
  (interactive)
  (let* ((entries (t3-shell-projects--members))
         (archived (seq-every-p (lambda (e) (t3-shell-projects--archived-p (cdr e))) entries)))
    (t3-shell-projects--each entries "project-update"
                             (lambda (e) `((id . ,(alist-get 'id (cdr e))) (archived . ,(if archived :false t))))
                             (if archived "Restored" "Archived") '((organize . t)))))

(defun t3-shell-projects-remove ()
  "Remove the project at point from T3 on every server.
Its threads go too.  Files stay."
  (interactive)
  (let ((entries (t3-shell-projects--members)))
    (unless (yes-or-no-p (format "Remove %s (%d checkout%s) and its threads from T3? Files stay. "
                                 (t3-shell-projects--label entries) (length entries) (if (cdr entries) "s" "")))
      (user-error "Not removed"))
    (t3-shell-projects--each entries "project-remove" (lambda (e) `((id . ,(alist-get 'id (cdr e)))))
                             "Removed" '((organize . :false)))))

(defun t3-shell-projects--local-env-p (env)
  "Non-nil when ENV connects to a local loopback T3 server."
  (t3-shell-env-local-p env))

(defun t3-shell-projects-add (env directory title)
  "Add DIRECTORY on server ENV as a T3 project named TITLE."
  (interactive
   (let* ((env (t3-shell-read-environment "T3 server: " t))
          (directory (if (t3-shell-projects--local-env-p env)
                         (expand-file-name (read-directory-name "Project directory (on the T3 server): "))
                       (read-string "Project directory (on the T3 server): "))))
     (list env (directory-file-name directory)
           (read-string "Title: " (file-name-nondirectory (directory-file-name directory))))))
  (t3-shell-request env "project-add" `((workspaceRoot . ,directory) (title . ,title))
                    (lambda (_r failure)
                      (if failure (message "T3: %s" failure)
                        (message "T3: Added %s" title)
                        (t3-shell-refresh-rows env)
                        (when-let* ((buffer (get-buffer t3-shell-projects--buffer-name)))
                          (with-current-buffer buffer (t3-shell-projects--fetch)))))))

(defun t3-shell-projects-import-sessions (env)
  "Scan ENV for native provider sessions and import one project's history.
The providers are Claude Code and Codex."
  (interactive (list (t3-shell-read-environment "T3 server: " t)))
  (let* ((scan (or (t3-shell-request-sync env "session-scan" nil 60) (user-error "T3 found no session history")))
         (candidates (append (alist-get 'candidates scan) nil))
         (choices (mapcar (lambda (c) (cons (format "%s  %s · %d thread%s" (alist-get 'path c)
                                                    (string-join (append (alist-get 'sources c) nil) ", ")
                                                    (or (alist-get 'threadCount c) 0)
                                                    (if (eql 1 (alist-get 'threadCount c)) "" "s"))
                                            c))
                          candidates)))
    (unless choices (user-error "T3 found no session history"))
    (let* ((candidate (cdr (assoc (completing-read "Import history of: " choices nil t) choices)))
           (path (alist-get 'path candidate)))
      (t3-shell-request env "session-import"
                        `((path . ,path) (title . ,(file-name-nondirectory (directory-file-name path)))
                          ,@(and (alist-get 'projectId candidate) `((projectId . ,(alist-get 'projectId candidate)))))
                        (lambda (result failure)
                          (if failure (message "T3: %s" failure)
                            (message "T3: imported %d thread%s into %s" (or (alist-get 'importedCount result) 0)
                                     (if (eql 1 (alist-get 'importedCount result)) "" "s") path)
                            (t3-shell-refresh-rows env)
                            (when-let* ((buffer (get-buffer t3-shell-projects--buffer-name)))
                              (with-current-buffer buffer (t3-shell-projects--fetch)))))))))

;;;; Copy path

(defun t3-shell-projects-copy-path ()
  "Copy the directory of the checkout at point.
Choose one when the group has several."
  (interactive)
  (let* ((entry (t3-shell-projects--read-checkout (t3-shell-projects--members)))
         (path (or (t3-shell-string (alist-get 'workspaceRoot (cdr entry))) (user-error "This checkout has no directory"))))
    (kill-new path)
    (message "Copied %s" path)))

;;;; Project settings

(defvar-local t3-shell-projects--settings nil
  "The editor's target: (KEY TARGETS BASELINE).
KEY is the group key for a group editor, else nil; TARGETS a list of (ENV IDS
REVISION); BASELINE the JSON text of the overrides every checkout shares.")
(defvar-local t3-shell-projects--settings-saving nil)

(defvar t3-shell-projects-settings-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'t3-shell-projects-settings-save)
    (define-key map (kbd "C-c C-k") #'kill-current-buffer)
    map)
  "Keymap for `t3-shell-projects-settings-mode'.")

(define-derived-mode t3-shell-projects-settings-mode text-mode "T3 Settings"
  "Edit T3 project overrides as a JSON object.
Delete a key to inherit the server's default.
\\{t3-shell-projects-settings-mode-map}"
  (setq header-line-format "C-c C-c saves project overrides · delete a key to inherit the server default"))

(defun t3-shell-projects--json-equal (left right)
  "Non-nil when JSON values LEFT and RIGHT are equal, ignoring object key order."
  (cond ((hash-table-p left)
         (and (hash-table-p right) (= (hash-table-count left) (hash-table-count right))
              (cl-loop for key being the hash-keys of left using (hash-values value)
                       always (t3-shell-projects--json-equal value (gethash key right 'missing)))))
        ((vectorp left)
         (and (vectorp right) (= (length left) (length right))
              (cl-loop for l across left for r across right always (t3-shell-projects--json-equal l r))))
        (t (equal left right))))

(defun t3-shell-projects--settings-targets (entries)
  "ENTRIES as (ENV IDS nil), one per server, in first-seen order."
  (let (targets)
    (dolist (entry entries)
      (if-let* ((target (assq (car entry) targets)))
          (setf (nth 1 target) (append (nth 1 target) (list (alist-get 'id (cdr entry)))))
        (push (list (car entry) (list (alist-get 'id (cdr entry))) nil) targets)))
    (nreverse targets)))

(defun t3-shell-projects--settings-run (targets method params callback)
  "Call METHOD on each of TARGETS in turn; CALLBACK gets (SNAPSHOTS FAILURE).
Each call names the target's checkouts and the revision its editor read."
  (let (results)
    (cl-labels ((next (remaining)
                  (if (null remaining) (funcall callback (nreverse results) nil)
                    (pcase-let ((`(,env ,ids ,revision) (car remaining)))
                      (t3-shell-request
                       env method `((projectIds . ,(vconcat ids)) ,@(and revision `((revision . ,revision))) ,@params)
                       (lambda (result failure)
                         (if failure
                             (funcall callback nil
                                      (if (equal method "project-settings-save")
                                          (format "Saving stopped after %d of %d servers, at %s: %s"
                                                  (length results) (length targets) (t3-shell-env-label env) failure)
                                        (format "%s: %s" (t3-shell-env-label env) failure)))
                           (push result results)
                           (next (cdr remaining)))))))))
      (next targets))))

(defun t3-shell-projects--settings-common (targets snapshots)
  "TARGETS with the revisions of SNAPSHOTS.
Also the JSON text of the overrides all share."
  (let* ((objects (mapcar (lambda (snapshot) (json-parse-string (alist-get 'baseline snapshot))) snapshots))
         (common (car objects)))
    (maphash (lambda (key value)
               (unless (seq-every-p (lambda (object) (t3-shell-projects--json-equal value (gethash key object 'missing)))
                                    (cdr objects))
                 (remhash key common)))
             common)
    (list (cl-mapcar (lambda (target snapshot) (list (car target) (cadr target) (alist-get 'revision snapshot)))
                     targets snapshots)
          (json-serialize common))))

(defun t3-shell-projects--settings-show (text)
  (erase-buffer)
  (insert text "\n")
  (json-pretty-print-buffer)
  (set-buffer-modified-p nil)
  (goto-char (point-min)))

(defun t3-shell-projects-settings-for (entries key title &optional callback)
  "Open an editor for the overrides that checkouts ENTRIES share.
KEY names their group.  TITLE names the buffer.  CALLBACK, if given, receives
the editor instead of it being shown."
  (when (seq-some (lambda (e) (t3-shell-projects--scratch-p (cdr e))) entries)
    (user-error "The scratch project has no project settings"))
  (let ((targets (t3-shell-projects--settings-targets entries)))
    (t3-shell-projects--settings-run
     targets "project-settings" nil
     (lambda (snapshots failure)
       (if failure (message "T3: %s" failure)
         (pcase-let ((`(,targets ,baseline) (t3-shell-projects--settings-common targets snapshots))
                     (buffer (generate-new-buffer (format "*T3 Settings: %s*" title))))
           (with-current-buffer buffer
             (t3-shell-projects-settings-mode)
             (setq t3-shell-projects--settings (list key targets baseline))
             (when (and key (cdr entries))
               (setq header-line-format
                     (format "%d linked checkouts · C-c C-c saves changes to common overrides" (length entries))))
             (t3-shell-projects--settings-show baseline))
           (if callback (funcall callback buffer) (pop-to-buffer buffer))))))))

(defun t3-shell-projects-settings (&optional callback)
  "Edit the T3 overrides of the project at point as JSON.
On a group row, the editor shows the overrides all its checkouts share and
saves a change to every checkout on every server.  CALLBACK, if given, receives
the editor instead."
  (interactive)
  (let* ((id (or (tabulated-list-get-id) (user-error "No project on this line")))
         (entries (t3-shell-projects--members)))
    (t3-shell-projects-settings-for entries (and (eq 'group (car id)) (cadr id)) (t3-shell-projects--label entries) callback)))

(defun t3-shell-projects-settings-save (&optional callback)
  "Save the editor's overrides.
A group editor first checks that the group still has the same checkouts, then
asks every server whether the change is allowed and current; only then does it
write, server by server. CALLBACK, if given, receives (SNAPSHOTS FAILURE)."
  (interactive)
  (unless t3-shell-projects--settings (user-error "Reopen the project settings"))
  (when t3-shell-projects--settings-saving (user-error "Already saving"))
  (pcase-let* ((`(,key ,targets ,baseline) t3-shell-projects--settings)
               (overrides (condition-case nil (json-parse-string (buffer-string))
                            (json-error (user-error "The overrides are not valid JSON"))))
               (buffer (current-buffer))
               (tick (buffer-chars-modified-tick))
               (params `((baseline . ,baseline) (overrides . ,overrides))))
    (unless (hash-table-p overrides) (user-error "Project overrides must be a JSON object"))
    (setq t3-shell-projects--settings-saving t)
    (cl-labels
        ((finish (snapshots failure)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (setq t3-shell-projects--settings-saving nil)
               (unless failure
                 (setq t3-shell-projects--settings (cons key (t3-shell-projects--settings-common targets snapshots)))
                 (when (= tick (buffer-chars-modified-tick))
                   (let ((saved (nth 2 t3-shell-projects--settings)))
                     (unless (t3-shell-projects--json-equal overrides (json-parse-string saved))
                       (t3-shell-projects--settings-show saved))
                     (set-buffer-modified-p nil))))))
           (message "T3: %s" (or failure "Saved project overrides"))
           (when callback (funcall callback snapshots failure)))
         (write ()
           (t3-shell-projects--settings-run targets "project-settings-save" params #'finish))
         (preflight ()
           (t3-shell-projects--settings-run targets "project-settings-preflight" params
                                            (lambda (_ failure) (if failure (finish nil failure) (write))))))
      (if (not key) (preflight)
        (t3-shell-projects--collect
         (lambda (data failures)
           (let* ((order (lambda (a b) (string< (format "%S" a) (format "%S" b))))
                  (ref (lambda (e) (cons (t3-shell-env-url (car e)) (alist-get 'id (cdr e)))))
                  (then (sort (cl-loop for (env ids) in targets append (mapcar (lambda (id) (cons (t3-shell-env-url env) id)) ids))
                              order))
                  ;; An archived checkout the editor left out (the index hid it) does not count.
                  (now (sort (mapcar ref (seq-filter (lambda (e) (and (equal key (t3-shell-projects--key e))
                                                                      (or (not (t3-shell-projects--archived-p (cdr e)))
                                                                          (member (funcall ref e) then))))
                                                     data))
                             order)))
             (cond (failures (finish nil (car failures)))
                   ((not (equal now then)) (finish nil "The group's checkouts changed; reopen the project settings"))
                   (t (preflight))))))))))

;;;; Create, browse, clone

(defun t3-shell-projects--refresh-index ()
  (when-let* ((buffer (get-buffer t3-shell-projects--buffer-name)))
    (with-current-buffer buffer (t3-shell-projects--fetch))))

(defun t3-shell-projects-create (env title)
  "Create a project named TITLE that server ENV manages (stock's New project)."
  (interactive (list (t3-shell-read-environment "T3 server: " t) (read-string "New project name: ")))
  (when (string-blank-p title) (user-error "A project name cannot be empty"))
  (t3-shell-request env "project-create" `((title . ,title))
                    (lambda (result failure)
                      (if failure (message "T3: %s" failure)
                        (message "T3: %s" (or (alist-get 'commitError result) (format "Created %s" title)))
                        (t3-shell-projects--refresh-index)))))

(defun t3-shell-projects-browse (env path)
  "Browse server ENV's folders from PATH and add the chosen folder as a project."
  (interactive (list (t3-shell-read-environment "T3 server: " t) (read-string "Browse server folders from: " "~/")))
  (let ((listing (t3-shell-request-sync env "project-browse" `((path . ,path)) 20)))
    (let* ((directory (alist-get 'parentPath listing))
           (entries (mapcar (lambda (entry) (cons (concat (alist-get 'name entry) "/") (alist-get 'fullPath entry)))
                            (alist-get 'entries listing)))
           (choice (completing-read (format "T3 folder %s: " directory)
                                    (append '("Add this folder" "Go to another path") entries) nil t)))
      (pcase choice
        ("Add this folder"
         (let ((directory (directory-file-name directory)))
           (t3-shell-projects-add env directory (read-string "Title: " (file-name-nondirectory directory)))))
        ("Go to another path" (t3-shell-projects-browse env (read-string "Browse server folders from: " directory)))
        (_ (t3-shell-projects-browse env (file-name-as-directory (cdr (assoc choice entries)))))))))

(defconst t3-shell-projects--clones-buffer-name "*T3 Clones*")

(defvar t3-shell-projects--clones (make-hash-table :test #'equal)
  "Server URL → the clone list T3 last sent.")

(defvar t3-shell-projects-clones-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "g") #'t3-shell-projects-clones)
    (define-key map (kbd "c") #'t3-shell-projects-clone-cancel)
    (define-key map (kbd "r") #'t3-shell-projects-clone-retry)
    map)
  "Keymap for `t3-shell-projects-clones-mode'.")

(define-derived-mode t3-shell-projects-clones-mode tabulated-list-mode "T3 Clones"
  "Repository clones the T3 servers run.
\\{t3-shell-projects-clones-mode-map}"
  (setq tabulated-list-format [("Destination" 44 t) ("Phase" 10 t) ("Stage" 16 t) ("Progress" 9 nil) ("Server" 16 t)]
        tabulated-list-padding 2)
  (tabulated-list-init-header))

(defun t3-shell-projects--clones-buffer ()
  (let ((buffer (get-buffer-create t3-shell-projects--clones-buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-projects-clones-mode) (t3-shell-projects-clones-mode))
      (t3-shell-projects--clones-render))
    buffer))

(defun t3-shell-projects--clones-render ()
  (setq tabulated-list-entries
        (cl-loop for env in (t3-shell-environments)
                 append (mapcar (lambda (clone)
                                  (list (list (t3-shell-env-url env) (alist-get 'projectId clone))
                                        (vector (abbreviate-file-name (or (alist-get 'destinationPath clone) ""))
                                                (or (alist-get 'phase clone) "") (or (alist-get 'stage clone) "")
                                                (cond ((t3-shell-truthy (alist-get 'stalled clone)) "waiting")
                                                      ((numberp (alist-get 'percent clone)) (format "%d%%" (alist-get 'percent clone)))
                                                      (t ""))
                                                (t3-shell-env-label env))))
                                (gethash (t3-shell-env-url env) t3-shell-projects--clones))))
  (tabulated-list-print t))

(defun t3-shell-projects--clone-event (env frame)
  "Keep ENV's clone list from a `project-clones' FRAME.
Refresh the index when one finishes."
  (when (equal "project-clones" (alist-get 'event frame))
    (if-let* ((problem (alist-get 'error frame)))
        (message "T3 clones on %s: %s" (t3-shell-env-label env) problem)
      (let* ((url (t3-shell-env-url env))
             (done (lambda (clones) (seq-filter (lambda (c) (equal "done" (alist-get 'phase c))) clones)))
             (old (gethash url t3-shell-projects--clones))
             (before (length (funcall done old)))
             (clones (append (alist-get 'clones frame) nil)))
        (puthash url clones t3-shell-projects--clones)
        (when-let* ((buffer (get-buffer t3-shell-projects--clones-buffer-name)))
          (with-current-buffer buffer (t3-shell-projects--clones-render)))
        (when (> (length (funcall done clones)) before)
          (dolist (clone (funcall done clones))
            (unless (seq-find (lambda (c) (and (equal (alist-get 'projectId c) (alist-get 'projectId clone))
                                               (equal "done" (alist-get 'phase c))))
                              old)
              (let ((path (alist-get 'destinationPath clone)))
                (message "T3: Cloned %s (%s)" (file-name-nondirectory (directory-file-name path)) path))))
          (t3-shell-refresh-rows env)
          (t3-shell-projects--refresh-index))))))

(add-hook 't3-shell-client-event-functions #'t3-shell-projects--clone-event)

(defun t3-shell-projects-clones ()
  "Show the clones every connected T3 server runs, with live progress."
  (interactive)
  (dolist (env (t3-shell-connected-environments))
    (t3-shell-request env "clone-watch" nil (lambda (_r failure) (when failure (message "T3: %s" failure)))))
  (pop-to-buffer (t3-shell-projects--clones-buffer)))

(defun t3-shell-projects-clone (env remote destination title)
  "Have server ENV clone REMOTE into its DESTINATION directory.
Add it as project TITLE."
  (interactive
   (let* ((env (t3-shell-read-environment "T3 server: " t))
          (remote (string-trim (read-string "Git clone URL: ")))
          (name (file-name-sans-extension (file-name-nondirectory (directory-file-name remote)))))
     (list env remote (string-trim (read-string "New checkout directory on the T3 server: "))
           (read-string "Project title: " name))))
  (when (or (string-empty-p remote) (string-empty-p destination)) (user-error "A clone needs a URL and a directory"))
  (save-window-excursion (t3-shell-projects-clones))
  (display-buffer t3-shell-projects--clones-buffer-name)
  (t3-shell-request env "clone-start" `((remote . ,remote) (destination . ,destination) (title . ,title))
                    (lambda (_r failure)
                      (message "T3: %s" (or failure (format "Cloning %s into %s" remote destination))))))

(defun t3-shell-projects-clone-hosted (env)
  "Look up a repository on a source-control host, then clone it.
The host is one that server ENV knows. Like stock, only an installed host that
is not signed out is offered."
  (interactive (list (t3-shell-read-environment "T3 server: " t)))
  (let* ((hosts (seq-filter (lambda (host) (and (equal "available" (alist-get 'status host))
                                                 (not (equal "unauthenticated" (alist-get 'auth host)))))
                            (append (t3-shell-request-sync env "clone-hosts" nil 30) nil)))
         (choices (mapcar (lambda (host) (cons (format "%s (%s, %s)" (alist-get 'label host) (alist-get 'kind host) (alist-get 'auth host))
                                               (alist-get 'kind host)))
                          hosts)))
    (unless choices (user-error "No source-control host is available on %s; clone by URL with `C'" (t3-shell-env-label env)))
    (let* ((provider (cdr (assoc (completing-read "Source-control host: " choices nil t) choices)))
           (repository (string-trim (read-string "Repository (owner/name): ")))
           (found (t3-shell-request-sync env "clone-lookup" `((provider . ,provider) (repository . ,repository)) 30))
           (name (alist-get 'name found)))
      (t3-shell-projects-clone env (alist-get 'remote found)
                               (string-trim (read-string (format "New checkout directory for %s: " name)))
                               (read-string "Project title: " (file-name-nondirectory name))))))

(defun t3-shell-projects--clone-action (method)
  (pcase-let ((`(,url ,id) (or (tabulated-list-get-id) (user-error "No clone on this line"))))
    (t3-shell-request (or (t3-shell-env-by-url url) (user-error "That server is gone")) method `((projectId . ,id))
                      (lambda (result failure)
                        (cond (failure (message "T3: %s" failure))
                              ((not (t3-shell-truthy (alist-get 'applied result))) (message "T3 applied nothing to this clone")))))))

(defun t3-shell-projects-clone-cancel ()
  "Cancel the clone at point."
  (interactive)
  (when (yes-or-no-p "Cancel this clone? ") (t3-shell-projects--clone-action "clone-cancel")))

(defun t3-shell-projects-clone-retry ()
  "Retry the failed or cancelled clone at point."
  (interactive)
  (t3-shell-projects--clone-action "clone-retry"))

(defun t3-shell-projects-first (env)
  "ENV's first checkout in the saved project order.
The value is nil when no saved group is on ENV."
  (when t3-shell-project-order
    (let* ((raw (if (and (t3-shell-projects-loaded-p env)
                         (eq t3-shell-project-grouping-mode 'repository)
                         (null t3-shell-project-grouping-overrides))
                    (t3-shell-projects env)
                  (t3-shell-request-sync env "projects" (t3-shell-projects--grouping-params) 10)))
           (projects (seq-remove (lambda (p) (or (t3-shell-truthy (alist-get 'archived p)) (t3-shell-truthy (alist-get 'scratch p))))
                                 (append raw nil))))
      (seq-some (lambda (key) (seq-find (lambda (p) (equal key (alist-get 'groupKey p))) projects))
                t3-shell-project-order))))

(setq t3-shell-default-project-function #'t3-shell-projects-first)

(provide 't3-shell-projects)
;;; t3-shell-projects.el ends here
