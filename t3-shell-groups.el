;;; t3-shell-groups.el --- Named T3 thread groups -*- lexical-binding: t; -*-

;;; Commentary:
;; A group is a shared ID on its members. T3 checks the previous membership
;; on each change so another client's move cannot silently be overwritten.

;;; Code:

(require 't3-shell-sidebar)

(defun t3-shell-sidebar--group-name (&optional initial)
  (let ((name (string-trim (read-string "Group name: " initial))))
    (when (or (string-empty-p name) (> (length name) 80) (string-match-p "[[:cntrl:]]" name))
      (user-error "Use 1–80 characters without control characters"))
    name))

(defun t3-shell-sidebar--set-thread-group (targets group)
  "Change TARGETS to GROUP, or remove them from their groups if nil."
  (unless (seq-every-p (lambda (e) (t3-shell-truthy (alist-get 'canGroup (cdr e)))) targets)
    (user-error "Thread groups must be enabled on every target host. Select top-level threads"))
  (let ((changed (seq-remove (lambda (e) (equal (alist-get 'group (cdr e)) group)) targets)))
    (unless changed (user-error "No membership changes"))
    (t3-shell-sidebar--apply
     (if group "Grouped" "Ungrouped") "group" changed
     (lambda (entry) `((group . ,(or group :null))
                       (expectedGroup . ,(or (alist-get 'group (cdr entry)) :null))))
     (seq-difference targets changed #'eq))))

(defun t3-shell-sidebar--group-rows ()
  "Read all non-archived group members, even outside this sidebar's page."
  (cl-loop for env in (t3-shell-connected-environments)
           for rows = (if (alist-get 'counts (gethash env t3-shell--older-settled))
                          (t3-shell-request-sync env "threads" `((archived . :false)
                                                                (workingShelf . ,(if t3-shell-working-shelf t :false))) 30)
                        (t3-shell-row-list env))
           nconc (cl-loop for row in rows
                          when (and (alist-get 'group row) (not (equal "archive" (alist-get 'shelf row)))
                                    (t3-shell-truthy (alist-get 'canGroup row)))
                          collect (cons env row))))

(defun t3-shell-sidebar--choose-group (targets)
  (let ((groups (make-hash-table :test #'equal)) choices)
    (dolist (entry (t3-shell-sidebar--group-rows))
      (let* ((group (alist-get 'group (cdr entry))) (id (alist-get 'id group)))
        (unless (gethash id groups)
          (puthash id group groups)
          (push (cons (format "%s  [%s]" (alist-get 'name group) id) group) choices))))
    (setq choices (append '(("New group…" . new))
                          (when (seq-some (lambda (e) (alist-get 'group (cdr e))) targets)
                            '(("Remove from group" . remove)))
                          (sort choices :key #'car)))
    (pcase (cdr (assoc (t3-shell-read-choice "Group: " choices) choices))
      ('new `((id . ,(secure-hash 'sha256 (format "%s-%s-%s" (system-name) (current-time) (random))))
              (name . ,(t3-shell-sidebar--group-name))))
      ('remove nil)
      (group group))))

(defun t3-shell-sidebar-group-threads ()
  "Assign the marked threads or this thread to a new or existing T3 group.
On a named group heading, choose an operation for the group instead."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (if (get-text-property (point) 't3-shell-sidebar-thread-group)
      (t3-shell-sidebar-group-menu)
    (let* ((targets (t3-shell-sidebar--targets))
           (hosts (mapcar (lambda (e) (t3-shell-env-id (car e))) targets))
           (group (t3-shell-sidebar--choose-group targets)))
      (unless (equal hosts (mapcar (lambda (e) (t3-shell-env-id (car e))) targets))
        (user-error "A target server changed. Select the threads again"))
      (t3-shell-sidebar--set-thread-group targets group))))

(defun t3-shell-sidebar--new-in-group (targets group)
  (let* ((t3-shell-sidebar--scope
          (delete-dups (mapcar (lambda (e) (cons (t3-shell-env-url (car e)) (alist-get 'projectId (cdr e)))) targets)))
         (checkout (t3-shell-sidebar--read-checkout)))
    (select-window (t3-shell-sidebar--main-window))
    (t3-shell-new (car checkout) (cdr checkout) (list :group group) t)))

(defun t3-shell-sidebar-group-menu ()
  "Choose an operation for the named group under point, across connected hosts.
Only ungrouping asks for confirmation; the other operations are undone the
same way they are done."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let* ((id (or (cdr (get-text-property (point) 't3-shell-sidebar-thread-group))
                 (t3-shell-get (cdr (t3-shell-sidebar--entry-at-point)) 'group 'id)
                 (user-error "Move to a named thread group")))
         (targets (seq-filter (lambda (e) (equal id (t3-shell-get (cdr e) 'group 'id)))
                              (t3-shell-sidebar--group-rows)))
         (group (alist-get 'group (cdar targets)))
         (hosts (mapcar (lambda (e) (t3-shell-env-id (car e))) targets))
         (loose (seq-remove #'t3-shell-sidebar--pinned-p targets))
         (sleeping (seq-filter (lambda (e) (equal "snoozed" (alist-get 'shelf (cdr e)))) targets))
         (settled (seq-filter (lambda (e) (equal "settled" (alist-get 'shelf (cdr e)))) targets)))
    (unless group (user-error "Group disappeared. Refresh the sidebar"))
    (let* ((choices (delq nil (list "New thread in group" "Rename group" "Ungroup threads"
                                    (if loose "Pin group" "Unpin group")
                                    (if (equal targets settled) "Reopen group" "Settle group")
                                    (cond (sleeping "Wake group")
                                          ((seq-every-p (lambda (e) (t3-shell-truthy (alist-get 'canSnooze (cdr e)))) targets)
                                           "Snooze group")))))
           (name (alist-get 'name group))
           (choice (t3-shell-read-choice (format "%s (%d threads): " name (length targets)) choices))
           (rename (and (equal choice "Rename group") (t3-shell-sidebar--group-name name)))
           (until (and (equal choice "Snooze group") (t3-shell-sidebar--read-wake (caar targets))))
           (affected (pcase choice
                       ("Pin group" loose) ("Wake group" sleeping)
                       ("Settle group" (seq-difference targets settled #'eq))
                       (_ targets)))
           ;; An explicit group action leaves unrelated marks and their scope alone.
           (t3-shell-sidebar--menu-entry (car targets)))
      (when (and (equal choice "Ungroup threads")
                 (not (y-or-n-p (format "Ungroup the %d threads of “%s” across connected servers? "
                                        (length affected) name))))
        (user-error "Group unchanged"))
      (unless (equal hosts (mapcar (lambda (e) (t3-shell-env-id (car e))) targets))
        (user-error "A target server changed. Reopen the group"))
      (pcase choice
        ("New thread in group" (t3-shell-sidebar--new-in-group targets group))
        ("Rename group" (t3-shell-sidebar--set-thread-group targets `((id . ,id) (name . ,rename))))
        ("Ungroup threads" (t3-shell-sidebar--set-thread-group targets nil))
        ("Pin group" (t3-shell-sidebar--apply "Pinned" "pin" affected))
        ("Unpin group" (t3-shell-sidebar--apply "Unpinned" "unpin" affected))
        ("Reopen group" (t3-shell-sidebar--apply "Reopened" "unsettle" affected))
        ("Settle group" (t3-shell-sidebar--apply "Settled" "settle" affected))
        ("Wake group" (t3-shell-sidebar--apply "Woke" "wake" affected))
        ("Snooze group" (t3-shell-sidebar--apply "Snoozed" "snooze" affected
                                                 (lambda (_) `((snoozedUntil . ,until)))))))))

(provide 't3-shell-groups)
;;; t3-shell-groups.el ends here
