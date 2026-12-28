;;; t3-shell-projects.el --- T3 project index for T3 Shell -*- lexical-binding: t; -*-

;;; Commentary:

;; `t3-shell-projects-index' lists T3 projects on every connected server.  Checkouts of one
;; repository form a logical group across servers, as in the stock sidebar; T3 computes
;; each checkout's group key from the grouping preferences sent with the request.  A row
;; shows its checkouts, thread count and the strongest activity among them (Attention,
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
(defvar-local t3-shell-projects--filter nil
  "The filter string rows must match (`t3-shell-sidebar-filter-parse'), or nil.")
(defvar-local t3-shell-projects--show-archived nil "Non-nil to list archived projects too.")
(defvar-local t3-shell-projects--loading nil)
(cl-defstruct (t3-shell-projects--host (:constructor t3-shell-projects--host-create))
  env signature (state 'loading) error entries
  known) ; whether ENTRIES are the server's last answer, also while it is asked again

(defvar-local t3-shell-projects--hosts nil
  "Current project requests in host order.  Object identity guards late replies.")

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

(defun t3-shell-projects--publish ()
  "Publish every host that has answered without waiting for the others."
  (setq t3-shell-projects--data
        (cl-loop for host in t3-shell-projects--hosts append (copy-sequence (t3-shell-projects--host-entries host)))
        t3-shell-projects--loading
        (seq-some (lambda (h) (eq (t3-shell-projects--host-state h) 'loading)) t3-shell-projects--hosts))
  (t3-shell-projects--render))

(defun t3-shell-projects--sync (&optional force)
  "Refresh changed hosts independently.  FORCE refreshes one ENV, or all with t."
  (let ((buffer (current-buffer)) hosts fresh)
    (dolist (env (t3-shell-connected-environments))
      (unless (t3-shell-env-handshake-in-flight env)
        (let* ((signature (cons (t3-shell-env-connect-generation env) (t3-shell-projects env)))
               (old (cl-find env t3-shell-projects--hosts :key #'t3-shell-projects--host-env))
               (host (if (and (not (eq force t)) (not (eq force env)) old (equal signature (t3-shell-projects--host-signature old)))
                         old
                       ;; Keep showing the known projects until the new list arrives.
                       (car (push (t3-shell-projects--host-create
                                   :env env :signature signature
                                   :entries (and old (t3-shell-projects--host-entries old))
                                   :known (and old (t3-shell-projects--host-known old)))
                                  fresh)))))
          (push host hosts))))
    ;; Register ALL targets before the first (possibly synchronous) callback.
    (setq t3-shell-projects--hosts (nreverse hosts))
    (t3-shell-projects--publish)
    (dolist (host (nreverse fresh))
      (let ((env (t3-shell-projects--host-env host)))
        (t3-shell-request
         env "projects" (t3-shell-projects--grouping-params)
         (lambda (projects failure)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (when (memq host t3-shell-projects--hosts)
                 (setf (t3-shell-projects--host-state host) (if failure 'failed 'ready)
                       (t3-shell-projects--host-known host) (not failure)
                       (t3-shell-projects--host-error host) (t3-shell--redact env failure)
                       (t3-shell-projects--host-entries host)
                       (unless failure (mapcar (lambda (project) (cons env project)) projects)))
                 (t3-shell-projects--publish))))))))))

(defun t3-shell-projects--fetch ()
  "Reload projects from every connected server; display each result immediately."
  (t3-shell-projects--sync t))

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

(defun t3-shell-projects--group-title (key entries)
  "Label for grouped checkout ENTRIES under KEY; single checkouts keep their title."
  (let* ((first (cdar entries))
         (identity (alist-get 'repositoryIdentity first)))
    (or (and (cdr entries)
             (or (t3-shell--group-title (mapcar #'cdr entries))
                 (and identity (equal key (or (t3-shell-string (t3-shell-get identity 'origin 'canonicalKey))
                                              (alist-get 'canonicalKey identity)))
                      (or (t3-shell--repository-display-name identity) (t3-shell-string (alist-get 'name identity))))))
        (t3-shell-projects--title (car entries)))))

(defun t3-shell-projects--groups ()
  "Visible checkouts grouped: a list of (KEY . ENTRIES) in display order."
  (t3-shell-projects--sort (seq-group-by #'t3-shell-projects--key (t3-shell-projects--visible))))

(defun t3-shell-projects--sort (groups)
  "GROUPS ordered for display.
Saved manual order first, then pinned, then by name, scratch last."
  (let ((rank (lambda (group)
                (let ((pos (seq-position t3-shell-project-order (car group))))
                  (list (if pos 0 1) (or pos 0)
                        (if (seq-some (lambda (e) (t3-shell-projects--pinned-p (cdr e))) (cdr group)) 0 1)
                        (if (string-prefix-p "scratch:" (car group)) 1 0)
                        (downcase (t3-shell-projects--group-title (car group) (cdr group))))))))
    (sort groups :key rank)))

(defun t3-shell-projects--scope (entries)
  (mapcar (lambda (e) (cons (t3-shell-env-url (car e)) (alist-get 'id (cdr e)))) entries))

(defun t3-shell-projects--thread-stats (entries)
  "Count the families listed by ENTRIES' scoped sidebar and their peak activity.
Older Settled counts exclude live rows, so no page fetch is needed."
  (let* ((t3-shell-sidebar--scope (t3-shell-projects--scope entries))
         (t3-shell-sidebar--filter nil) (t3-shell-sidebar--older nil)
         (count (t3-shell-sidebar--unloaded)) (activity 0))
    (pcase-dolist (`((,_env . ,row) . ,depth) (t3-shell-sidebar--nest (t3-shell-sidebar--entries)))
      (when (zerop depth)
        (cl-incf count)
        (setq activity (max activity (or (alist-get 'projectActivity row) 0)))))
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
                  (let ((label (aref t3-shell-projects--activity-labels (min 4 activity))))
                    (propertize label 'face (pcase activity (4 'warning) (3 't3-shell-failed) (2 'bold) (1 't3-shell-running) (_ 'default))))
                  (t3-shell-projects--servers entries)
                  (if (cdr entries) (format "%d checkouts" (length entries))
                    (abbreviate-file-name (or (alist-get 'workspaceRoot (cdr first)) "")))))))

(defun t3-shell-projects--filter-match-p (filter row)
  "Whether ROW, (TABULATED-ENTRY . CHECKOUTS), satisfies every part of FILTER.
The parts are the sidebar's (`t3-shell-sidebar--filter-match-p').
`:name' and `:project' are in the row's or a checkout's name, `:state' starts
the activity, Pinned or Archived, and each `:text' word is in a name, folder or
server.  A project has no `:output' or `:agent'."
  (pcase-let* (((map :state :name :output :agent :project :text) filter)
               (`((,_id ,cells) . ,entries) row)
               (names (cons (t3-shell-projects--label entries) (mapcar #'t3-shell-projects--title entries)))
               (has (lambda (value &rest more) (apply #'t3-shell-sidebar--has-p value (append more names)))))
    (and (not output) (not agent)
         (or (null name) (funcall has name))
         (or (null project) (funcall has project))
         (or (null state)
             (seq-some (lambda (label) (and label (string-prefix-p state (downcase label))))
                       (list (aref cells 2)
                             (and (seq-some (lambda (e) (t3-shell-projects--pinned-p (cdr e))) entries) "Pinned")
                             (and (seq-every-p (lambda (e) (t3-shell-projects--archived-p (cdr e))) entries) "Archived"))))
         (seq-every-p (lambda (word)
                        (apply has word (aref cells 3)
                               (mapcar (lambda (e) (alist-get 'workspaceRoot (cdr e))) entries)))
                      text))))

(defun t3-shell-projects--rows ()
  "Tabulated entries for the current view and filter."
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
            (if-let* ((filter (t3-shell-sidebar-filter-parse t3-shell-projects--filter)))
                (seq-filter (lambda (row) (t3-shell-projects--filter-match-p filter row)) rows)
              rows))))

(defun t3-shell-projects--connecting-p ()
  (seq-some (lambda (env) (or (eq (t3-shell-env-state env) 'connecting)
                               (t3-shell-env-handshake-in-flight env)))
            (t3-shell-environments)))

(defun t3-shell-projects--connection-rows (empty)
  "Status rows for unavailable hosts, or every host if the project list is EMPTY."
  (let ((urls (t3-shell-connections--urls)))
    (append
     (cl-loop for url in urls
              for env = (t3-shell-env-by-url url)
              for host = (cl-find env t3-shell-projects--hosts :key #'t3-shell-projects--host-env)
              for state = (t3-shell-connections--state url)
              for error = (and host (t3-shell-projects--host-error host))
              for status = (cond (error "Error") ((and host (not (t3-shell-projects--host-known host))) "Loading")
                                 (t state))
              when (or empty (not (equal status "Ready")))
              collect (list (list 'connection url)
                            (vector (t3-shell-connections--name url) "" status ""
                                    (if error (replace-regexp-in-string "[[:cntrl:]]+" " " error) "RET: server actions"))))
     (when empty (list (list '(connection nil) ["Connect or pair…" "" "" "" "RET: choose server"])
                       (list '(connection ssh) ["Connect over SSH…" "" "" "" "RET: choose host"]))))))

(defun t3-shell-projects--render ()
  (let* ((rows (t3-shell-projects--rows))
         (empty (null rows)))
    (setq tabulated-list-entries
          (append rows
                  (when (and empty (t3-shell-connected-environments)
                             (seq-every-p #'t3-shell-projects--host-known t3-shell-projects--hosts)
                             (not (t3-shell-projects--connecting-p)))
                    (list (list nil (vector (if t3-shell-projects--filter "No matching projects." "No projects yet.") "" "" "" ""))))
                  (t3-shell-projects--connection-rows empty)))
    (t3-shell-redraw #'tabulated-list-get-id (tabulated-list-print))))

(defun t3-shell-projects--on-rows-changed (&rest _)
  (when-let* ((buffer (get-buffer t3-shell-projects--buffer-name)))
    (t3-shell-sidebar--changed (list buffer))))

;;;; Mode

(autoload 't3-shell-acp-sessions "t3-shell-acp" nil t)

(defvar-keymap t3-shell-projects-mode-map
  :doc "Keymap for `t3-shell-projects-mode'."
  :parent tabulated-list-mode-map
  "@" #'t3-shell-connections
  "C-c ." #'t3-shell-actions
  "RET" #'t3-shell-projects-open
  "TAB" #'t3-shell-projects-toggle-checkouts
  "<tab>" #'t3-shell-projects-toggle-checkouts
  "c" #'t3-shell-projects-new-thread
  "s" #'t3-shell-projects-search
  "f" #'t3-shell-projects-filter
  "/" #'t3-shell-projects-filter
  "g" #'t3-shell-projects-refresh
  "U" #'t3-shell-projects-set-grouping
  "M-<up>" #'t3-shell-projects-move-up
  "M-<down>" #'t3-shell-projects-move-down
  "a" #'t3-shell-projects-add
  "r" #'t3-shell-projects-rename
  "P" #'t3-shell-projects-toggle-pin
  "A" #'t3-shell-projects-toggle-archive
  "D" #'t3-shell-projects-remove
  "I" #'t3-shell-projects-import-sessions
  "i" #'t3-shell-acp-sessions
  "T" #'t3-shell-projects-toggle-archived
  "S" #'t3-shell-projects-settings
  "w" #'t3-shell-projects-copy-path
  "C" #'t3-shell-projects-clone
  "H" #'t3-shell-projects-clone-hosted
  "L" #'t3-shell-projects-clones
  "+" #'t3-shell-projects-create
  "B" #'t3-shell-projects-browse)

(t3-shell--evil-panel-keys t3-shell-projects-mode-map
                           "RET" "TAB" "<tab>" "@" "c" "s" "f" "U" "a" "r" "P" "A" "D" "I" "i" "T" "S" "C" "H" "L" "+" "B")

(define-derived-mode t3-shell-projects-mode tabulated-list-mode "T3 Projects"
  "T3 projects on every connected server, grouped by repository.
\\{t3-shell-projects-mode-map}"
  (setq tabulated-list-format [("Project" 30 nil) ("Threads" 7 nil :right-align t :pad-right 2) ("Activity" 12 nil)
                               ("Server" 16 nil) ("Checkouts" 0 nil)]
        tabulated-list-padding 2
        tabulated-list-sort-key nil)
  (setq-local truncate-lines t)
  (t3-shell-sidebar--track #'t3-shell-projects--sync)
  (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-projects-refresh)))
  (setq-local t3-shell-context-environment-function #'t3-shell-projects--context-environment)
  (setq-local mode-line-process
              `((:eval (if t3-shell-projects--loading " loading" ""))
                ,(substitute-command-keys "  \\<t3-shell-projects-mode-map>\\[t3-shell-actions] Actions")))
  (add-hook 'kill-buffer-hook
            (lambda ()
              (unless (seq-some (lambda (b) (and (not (eq b (current-buffer)))
                                                 (equal (buffer-name b) t3-shell-projects--buffer-name)))
                                (buffer-list))
                (remove-hook 't3-shell-rows-changed-hook #'t3-shell-projects--on-rows-changed)
                (remove-hook 't3-shell-client-state-functions #'t3-shell-projects--on-rows-changed)))
            nil t)
  (tabulated-list-init-header))

(defun t3-shell-projects--context-environment ()
  "The server of the row at point, or nil off a row or on a group across servers."
  (pcase (tabulated-list-get-id)
    (`(connection ,url) (and url (t3-shell-env-by-url url)))
    (`(checkout ,url ,_) (t3-shell-env-by-url url))
    (`(group ,key) (let ((envs (delete-dups (mapcar #'car (cdr (assoc key (t3-shell-projects--groups)))))))
                     (and (null (cdr envs)) (car envs))))))

(defun t3-shell-projects--check (&optional mode)
  "Signal a `user-error' unless this buffer is in MODE.
MODE defaults to the project index's."
  (let ((mode (or mode 't3-shell-projects-mode)))
    (unless (derived-mode-p mode)
      (user-error (pcase mode
                    ('t3-shell-projects-clones-mode "Not in the T3 clone list")
                    ('t3-shell-projects-settings-mode "Not in a T3 project settings editor")
                    (_ "Not in the T3 project index"))))))

;;;###autoload
(defun t3-shell-projects-index ()
  "List T3 projects on every connected server."
  (interactive)
  (let ((buffer (get-buffer-create t3-shell-projects--buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-projects-mode) (t3-shell-projects-mode))
      (add-hook 't3-shell-rows-changed-hook #'t3-shell-projects--on-rows-changed)
      (add-hook 't3-shell-client-state-functions #'t3-shell-projects--on-rows-changed)
      (t3-shell-projects--fetch))
    (pop-to-buffer buffer)
    buffer))

;;;; Targets

(defun t3-shell-projects--members (&optional row)
  "Checkout entries of the row with the id ROW, or of the row at point."
  (pcase (or row (tabulated-list-get-id) (user-error "No project on this line"))
    (`(group ,key) (cdr (assoc key (t3-shell-projects--groups))))
    (`(checkout ,url ,id) (seq-filter (lambda (e) (and (equal url (t3-shell-env-url (car e))) (equal id (alist-get 'id (cdr e)))))
                                      t3-shell-projects--data))
    (_ (user-error "Choose a project row"))))

(defun t3-shell-projects--label (entries)
  (t3-shell-projects--group-title (t3-shell-projects--key (car entries)) entries))

(defun t3-shell-projects--read-checkout (entries)
  (if (null (cdr entries)) (car entries)
    (let* ((labels (mapcar (lambda (e) (format "%s — %s @ %s" (t3-shell-projects--title e)
                                               (abbreviate-file-name (or (alist-get 'workspaceRoot (cdr e)) ""))
                                               (t3-shell-env-label (car e))))
                           entries))
           (choices (cl-loop for label in labels for e in entries
                             collect (cons (if (> (cl-count label labels :test #'equal) 1)
                                               (format "%s [%s, %s]" label (t3-shell-env-url (car e)) (alist-get 'id (cdr e)))
                                             label)
                                           e))))
      (cdr (assoc (t3-shell-read-choice "Checkout: " choices) choices)))))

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
  (interactive "P" t3-shell-projects-mode)
  (t3-shell-projects--check)
  (let ((id (tabulated-list-get-id)))
    (if (and (not several) (eq (car-safe id) 'connection))
        (let* ((url (cadr id))
               (env (and (stringp url) (t3-shell-env-by-url url)))
               (host (cl-find env t3-shell-projects--hosts :key #'t3-shell-projects--host-env))
               (error (and host (t3-shell-projects--host-error host))))
          (t3-shell-connections--act url error (when error (lambda () (t3-shell-projects--sync env)))))
      (let* ((groups (if several (t3-shell-projects--read-groups) (list (t3-shell-projects--members))))
             (buffer (t3-shell-sidebar-scoped (mapconcat #'t3-shell-projects--label groups " + ")
                                              (mapcan #'t3-shell-projects--scope groups))))
        (switch-to-buffer buffer)))))

(defun t3-shell-projects-toggle-checkouts ()
  "List checkouts instead of groups, or back."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (let ((checkout (and (memq (car-safe (tabulated-list-get-id)) '(group checkout))
                       (car (t3-shell-projects--members)))))
    (setq t3-shell-projects--checkouts (not t3-shell-projects--checkouts))
    (t3-shell-projects--render)
    (when checkout
      (let ((id (if t3-shell-projects--checkouts
                    (list 'checkout (t3-shell-env-url (car checkout)) (alist-get 'id (cdr checkout)))
                  (list 'group (t3-shell-projects--key checkout))))
            (start (point)))
        (goto-char (point-min))
        (while (not (or (eobp) (equal id (tabulated-list-get-id)))) (forward-line 1))
        (when (eobp) (goto-char start))))))

(defun t3-shell-projects-toggle-archived ()
  "Show or hide archived projects."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (setq t3-shell-projects--show-archived (not t3-shell-projects--show-archived))
  (t3-shell-projects--render))

(defun t3-shell-projects-filter (text)
  "Show only the projects matching TEXT; empty clears the filter.
Words are as in `t3-shell-sidebar-filter': `name:' (or `project:'), `status:'
\(an activity, pinned or archived), and free words, each of which must be in a
name, folder or server."
  (interactive (progn (t3-shell-projects--check)
                      (list (read-string "Filter projects (name: status:): "
                                         t3-shell-projects--filter 't3-shell-sidebar-filter-history)))
               t3-shell-projects-mode)
  (t3-shell-projects--check)
  (setq t3-shell-projects--filter (and (t3-shell-sidebar-filter-parse text) (string-trim text)))
  (t3-shell-projects--render))

(defun t3-shell-projects-refresh ()
  "Reload projects from every server."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (t3-shell-projects--fetch))

(defun t3-shell-projects-new-thread ()
  "Start a new thread shell in the project at point.
Choose a checkout when it has several."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (let ((entry (t3-shell-projects--read-checkout (t3-shell-projects--members))))
    (t3-shell-new (car entry) (alist-get 'id (cdr entry)) nil t)))

(defun t3-shell-projects-search ()
  "Search the threads of the project at point."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (let ((entries (t3-shell-projects--members)))
    (with-temp-buffer
      (t3-shell-sidebar-mode)
      (setq t3-shell-sidebar--scope (t3-shell-projects--scope entries))
      (call-interactively #'t3-shell-sidebar-search))))

(defun t3-shell-projects--save-order (keys)
  (customize-save-variable 't3-shell-project-order keys))

(defun t3-shell-projects--move (step)
  (unless (eq 'group (car-safe (tabulated-list-get-id))) (user-error "Move groups in the grouped view"))
  (let* ((key (cadr (tabulated-list-get-id)))
         (shown (cl-loop for (id) in tabulated-list-entries
                         when (eq 'group (car-safe id)) collect (cadr id)))
         (target (+ (seq-position shown key) step))
         (_ (unless (< -1 target (length shown)) (user-error "Already at the edge")))
         (neighbor (nth target shown))
         ;; The groups of servers that are not connected, and those a filter hides, keep their places.
         (order (remove key (seq-union t3-shell-project-order (mapcar #'car (t3-shell-projects--groups)))))
         (at (+ (seq-position order neighbor) (if (> step 0) 1 0))))
    (t3-shell-projects--save-order (append (seq-take order at) (list key) (seq-drop order at)))
    (t3-shell-projects--render)))

(defun t3-shell-projects-move-up ()
  "Move the project at point up; the order is saved with Customize."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (t3-shell-projects--move -1))

(defun t3-shell-projects-move-down ()
  "Move the project at point down; the order is saved with Customize."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (t3-shell-projects--move 1))

(defun t3-shell-projects-set-grouping (default)
  "Change how the checkout at point groups.
With DEFAULT (a prefix), change the default for all."
  (interactive "P" t3-shell-projects-mode)
  (t3-shell-projects--check)
  (let ((modes '("repository" "repository_path" "separate")))
    (if default
        (customize-save-variable 't3-shell-project-grouping-mode
                                 (completing-read "Group T3 checkouts by: " modes nil t nil nil t3-shell-project-grouping-mode))
      (let* ((entries (t3-shell-projects--members))
             (entry (t3-shell-projects--read-checkout entries))
             (key (or (alist-get 'physicalKey (cdr entry)) (user-error "T3 did not say where this checkout is; refresh the list and try again")))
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

(defun t3-shell-projects--check-group-complete ()
  "Do not mutate an incomplete group while host membership is still unknown."
  (when (and (eq (car-safe (tabulated-list-get-id)) 'group)
             (or (not (seq-every-p #'t3-shell-projects--host-known t3-shell-projects--hosts))
                 (t3-shell-projects--connecting-p)))
    (user-error (substitute-command-keys
                 "\\<t3-shell-projects-mode-map>Incomplete group: wait for all project lists or press \\[revert-buffer] to retry; \\[t3-shell-projects-toggle-checkouts] selects individual checkouts"))))

(defun t3-shell-projects--each (entries method params-fn verb &optional preflight callback)
  "Call METHOD on every checkout of ENTRIES with PARAMS-FN's params; report VERB.
With PREFLIGHT (params for `project-group-preflight'), first ask every server
of ENTRIES whether this token may make the change; one refusal changes no
checkout anywhere. CALLBACK, if given, receives (CHANGED FAILURE)."
  (t3-shell-projects--check-group-complete)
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

(defun t3-shell-projects-rename (title &optional entries)
  "Rename every checkout of the project at point, or ENTRIES, to TITLE."
  ;; The row can move or go while the minibuffer is open: keep the one asked about.
  (interactive (progn (t3-shell-projects--check)
                      (let ((entries (t3-shell-projects--members)))
                        (list (read-string "Project title: " (t3-shell-projects--label entries)) entries)))
               t3-shell-projects-mode)
  (t3-shell-projects--check)
  (when (string-blank-p title) (user-error "A title cannot be empty"))
  (t3-shell-projects--each (or entries (t3-shell-projects--members)) "project-update"
                           (lambda (e) `((id . ,(alist-get 'id (cdr e))) (title . ,title)))
                           (format "Renamed to %s" title) '((organize . :false))))

(defun t3-shell-projects-toggle-pin ()
  "Pin the project at point on every server, or unpin it."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (let* ((entries (t3-shell-projects--members))
         (pinned (seq-every-p (lambda (e) (t3-shell-projects--pinned-p (cdr e))) entries)))
    (t3-shell-projects--each entries "project-update"
                             (lambda (e) `((id . ,(alist-get 'id (cdr e))) (pinned . ,(if pinned :false t))))
                             (if pinned "Unpinned" "Pinned") '((organize . t)))))

(defun t3-shell-projects-toggle-archive ()
  "Archive the project at point on every server, or restore it."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (let* ((entries (t3-shell-projects--members))
         (archived (seq-every-p (lambda (e) (t3-shell-projects--archived-p (cdr e))) entries)))
    (t3-shell-projects--each entries "project-update"
                             (lambda (e) `((id . ,(alist-get 'id (cdr e))) (archived . ,(if archived :false t))))
                             (if archived "Unarchived" "Archived") '((organize . t)))))

(defun t3-shell-projects-remove ()
  "Remove the project at point from T3 on every server.
Its threads go too.  Files stay."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (let* ((entries (t3-shell-projects--members))
         (row (tabulated-list-get-id)))
    (unless (yes-or-no-p (format "Remove %s (%d checkout%s) and its threads from T3? Files stay. "
                                 (t3-shell-projects--label entries) (length entries) (if (cdr entries) "s" "")))
      (user-error "Not removed"))
    ;; The list goes on changing while the question is open.
    (unless (seq-set-equal-p (t3-shell-projects--scope entries) (t3-shell-projects--scope (t3-shell-projects--members row)))
      (user-error "The checkouts of this project changed.  Nothing was removed; look again, then retry"))
    (t3-shell-projects--each entries "project-remove" (lambda (e) `((id . ,(alist-get 'id (cdr e)))))
                             "Removed" '((organize . :false)))))

(defun t3-shell-projects--local-env-p (env)
  "Non-nil when ENV connects to a local loopback T3 server."
  (t3-shell-env-local-p env))

(defun t3-shell-projects-add (env directory title)
  "Add DIRECTORY on server ENV as a T3 project named TITLE.
With a prefix argument, choose the server; otherwise the server of the
project index row at point is used, when there is one."
  (interactive
   (let* ((env (t3-shell-read-context-environment "Add a project on: " current-prefix-arg t))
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
The providers are Claude Code and Codex.
With a prefix argument, choose the server; otherwise the server of the
project index row at point is used, when there is one."
  (interactive (list (t3-shell-read-context-environment "Import sessions on: " current-prefix-arg t)))
  (let* ((scan (or (t3-shell-request-sync env "session-scan" nil 60) (user-error "T3 found no session history")))
         (candidates (append (alist-get 'candidates scan) nil))
         (choices (mapcar (lambda (c) (cons (format "%s  %s · %d thread%s" (alist-get 'path c)
                                                    (string-join (append (alist-get 'sources c) nil) ", ")
                                                    (or (alist-get 'threadCount c) 0)
                                                    (if (eql 1 (alist-get 'threadCount c)) "" "s"))
                                            c))
                          candidates)))
    (unless choices (user-error "T3 found no session history"))
    (let* ((candidate (cdr (assoc (t3-shell-read-choice "Import history of: " choices) choices)))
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
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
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

(defvar-keymap t3-shell-projects-settings-mode-map
  :doc "Keymap for `t3-shell-projects-settings-mode'."
  "C-c C-c" #'t3-shell-projects-settings-save
  "C-c C-k" #'t3-shell-projects-settings-cancel)

(define-derived-mode t3-shell-projects-settings-mode text-mode "T3 Settings"
  "Edit T3 project overrides as a JSON object.
Delete a key to inherit the server's default.
\\{t3-shell-projects-settings-mode-map}"
  (setq header-line-format
        (substitute-command-keys
         "\\<t3-shell-projects-settings-mode-map>\\[t3-shell-projects-settings-save] saves project overrides · \\[t3-shell-projects-settings-cancel] discards · delete a key to inherit the server default")))

(defun t3-shell-projects-settings-cancel ()
  "Close this project settings editor without saving.
Ask first when it has unsaved changes."
  (interactive nil t3-shell-projects-settings-mode)
  (t3-shell-projects--check 't3-shell-projects-settings-mode)
  (when (or (not (buffer-modified-p)) (y-or-n-p "Discard the changes to these project overrides? "))
    (kill-buffer)))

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
          (t3-shell-json-text common))))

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
                     (format (substitute-command-keys
                              "%d linked checkouts · \\<t3-shell-projects-settings-mode-map>\\[t3-shell-projects-settings-save] saves changes to common overrides")
                             (length entries))))
             (t3-shell-projects--settings-show baseline))
           (if callback (funcall callback buffer) (pop-to-buffer buffer))))))))

(defun t3-shell-projects-settings (&optional callback)
  "Edit the T3 overrides of the project at point as JSON.
On a group row, the editor shows the overrides all its checkouts share and
saves a change to every checkout on every server.  CALLBACK, if given, receives
the editor instead."
  (interactive nil t3-shell-projects-mode)
  (t3-shell-projects--check)
  (t3-shell-projects--check-group-complete)
  (let* ((id (or (tabulated-list-get-id) (user-error "No project on this line")))
         (entries (t3-shell-projects--members)))
    (t3-shell-projects-settings-for entries (and (eq 'group (car id)) (cadr id)) (t3-shell-projects--label entries) callback)))

(defun t3-shell-projects-settings-save (&optional callback)
  "Save the editor's overrides.
A group editor first checks that the group still has the same checkouts, then
asks every server whether the change is allowed and current; only then does it
write, server by server. CALLBACK, if given, receives (SNAPSHOTS FAILURE)."
  (interactive nil t3-shell-projects-settings-mode)
  (t3-shell-projects--check 't3-shell-projects-settings-mode)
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
  "Create a project named TITLE that server ENV manages (stock's New project).
With a prefix argument, choose the server; otherwise the server of the
project index row at point is used, when there is one."
  (interactive (list (t3-shell-read-context-environment "New project on: " current-prefix-arg t)
                     (read-string "New project name: ")))
  (when (string-blank-p title) (user-error "A project name cannot be empty"))
  (t3-shell-request env "project-create" `((title . ,title))
                    (lambda (result failure)
                      (if failure (message "T3: %s" failure)
                        (message "T3: %s" (or (alist-get 'commitError result) (format "Created %s" title)))
                        (t3-shell-projects--refresh-index)))))

(defun t3-shell-projects-browse (env path)
  "Browse server ENV's folders from PATH and add the chosen folder as a project.
With a prefix argument, choose the server; otherwise the server of the
project index row at point is used, when there is one."
  (interactive (list (t3-shell-read-context-environment "Browse folders on: " current-prefix-arg t)
                     (read-string (format-prompt "Browse server folders from" "~/") nil nil "~/")))
  (let ((listing (t3-shell-request-sync env "project-browse" `((path . ,path)) 20)))
    (let* ((directory (alist-get 'parentPath listing))
           (entries (mapcar (lambda (entry) (cons (concat (alist-get 'name entry) "/") (alist-get 'fullPath entry)))
                            (alist-get 'entries listing)))
           (choice (t3-shell-read-choice (format "T3 folder %s: " directory)
                                         (append '("Add this folder" "Go to another path") entries))))
      (pcase choice
        ("Add this folder"
         (let ((directory (directory-file-name directory)))
           (t3-shell-projects-add env directory (read-string "Title: " (file-name-nondirectory directory)))))
        ("Go to another path" (t3-shell-projects-browse env (read-string "Browse server folders from: " directory)))
        (_ (t3-shell-projects-browse env (file-name-as-directory (cdr (assoc choice entries)))))))))

(defconst t3-shell-projects--clones-buffer-name "*T3 Clones*")

(defvar t3-shell-projects--clones (make-hash-table :test #'equal)
  "Server URL → the clone list T3 last sent.")

(defvar-keymap t3-shell-projects-clones-mode-map
  :doc "Keymap for `t3-shell-projects-clones-mode'."
  :parent tabulated-list-mode-map
  "c" #'t3-shell-projects-clone-cancel
  "r" #'t3-shell-projects-clone-retry)

(t3-shell--evil-panel-keys t3-shell-projects-clones-mode-map "c" "r")

(define-derived-mode t3-shell-projects-clones-mode tabulated-list-mode "T3 Clones"
  "Repository clones the T3 servers run.
\\{t3-shell-projects-clones-mode-map}"
  (setq tabulated-list-format [("Destination" 44 t) ("Phase" 10 t) ("Stage" 16 t) ("Progress" 9 nil) ("Server" 16 t)]
        tabulated-list-padding 2)
  (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-projects--clones-watch) (t3-shell-projects--clones-render)))
  (tabulated-list-init-header))

(defun t3-shell-projects--clones-watch ()
  "Ask every connected server for its clone list and live progress."
  (dolist (env (t3-shell-connected-environments))
    (t3-shell-request env "clone-watch" nil (lambda (_r failure) (when failure (message "T3: %s" failure))))))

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
  (t3-shell-redraw #'tabulated-list-get-id (tabulated-list-print)))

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
  (t3-shell-projects--clones-watch)
  (pop-to-buffer (t3-shell-projects--clones-buffer)))

(defun t3-shell-projects-clone (env remote destination title)
  "Have server ENV clone REMOTE into its DESTINATION directory.
Add it as project TITLE.
With a prefix argument, choose the server; otherwise the server of the
project index row at point is used, when there is one."
  (interactive
   (let* ((env (t3-shell-read-context-environment "Clone a repository on: " current-prefix-arg t))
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
is not signed out is offered.
With a prefix argument, choose the server; otherwise the server of the
project index row at point is used, when there is one."
  (interactive (list (t3-shell-read-context-environment "Clone a hosted repository on: " current-prefix-arg t)))
  (let* ((hosts (seq-filter (lambda (host) (and (equal "available" (alist-get 'status host))
                                                 (not (equal "unauthenticated" (alist-get 'auth host)))))
                            (append (t3-shell-request-sync env "clone-hosts" nil 30) nil)))
         (choices (mapcar (lambda (host) (cons (format "%s (%s, %s)" (alist-get 'label host) (alist-get 'kind host) (alist-get 'auth host))
                                               (alist-get 'kind host)))
                          hosts)))
    (unless choices
      (user-error (substitute-command-keys
                   "No source-control host is available on %s; clone by URL with \\<t3-shell-projects-mode-map>\\[t3-shell-projects-clone]")
                  (t3-shell-env-label env)))
    (let* ((provider (cdr (assoc (t3-shell-read-choice "Source-control host: " choices) choices)))
           (repository (string-trim (read-string "Repository (owner/name): ")))
           (found (t3-shell-request-sync env "clone-lookup" `((provider . ,provider) (repository . ,repository)) 30))
           (name (alist-get 'name found)))
      (t3-shell-projects-clone env (alist-get 'remote found)
                               (string-trim (read-string (format "New checkout directory for %s: " name)))
                               (read-string "Project title: " (file-name-nondirectory name))))))

(defun t3-shell-projects--clone-id ()
  (or (tabulated-list-get-id) (user-error "No clone on this line")))

(defun t3-shell-projects--clone-action (method clone)
  "Call METHOD for CLONE, a (URL PROJECT-ID)."
  (pcase-let ((`(,url ,id) clone))
    (t3-shell-request (or (t3-shell-env-by-url url) (user-error "That server is gone")) method `((projectId . ,id))
                      (lambda (result failure)
                        (cond (failure (message "T3: %s" failure))
                              ((not (t3-shell-truthy (alist-get 'applied result))) (message "T3 applied nothing to this clone")))))))

(defun t3-shell-projects-clone-cancel ()
  "Cancel the clone at point after confirmation."
  (interactive nil t3-shell-projects-clones-mode)
  (t3-shell-projects--check 't3-shell-projects-clones-mode)
  ;; The list can redraw while the question waits.
  (let ((clone (t3-shell-projects--clone-id)))
    (when (y-or-n-p (format "Cancel cloning into %s? " (aref (tabulated-list-get-entry) 0)))
      (t3-shell-projects--clone-action "clone-cancel" clone))))

(defun t3-shell-projects-clone-retry ()
  "Retry the failed or cancelled clone at point."
  (interactive nil t3-shell-projects-clones-mode)
  (t3-shell-projects--check 't3-shell-projects-clones-mode)
  (t3-shell-projects--clone-action "clone-retry" (t3-shell-projects--clone-id)))

(defun t3-shell-projects-first (env)
  "ENV's first checkout in the saved project order.
The value is nil when no saved group is on ENV."
  (when t3-shell-project-order
    (let* ((raw (if (and (t3-shell-projects-loaded-p env)
                         (equal t3-shell-project-grouping-mode "repository")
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
