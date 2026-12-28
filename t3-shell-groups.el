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
    (user-error "Thread groups must be enabled on every target server. Select top-level threads"))
  (let ((changed (seq-remove (lambda (e) (equal (alist-get 'group (cdr e)) group)) targets)))
    (unless changed (user-error "No membership changes"))
    (t3-shell-sidebar--apply
     (if group "Grouped" "Ungrouped") "group" changed
     (lambda (entry) `((group . ,(or group :null))
                       (expectedGroup . ,(or (alist-get 'group (cdr entry)) :null))))
     (seq-difference targets changed #'eq))))

(defun t3-shell-sidebar--group-members (env server rows)
  "The non-archived group members among ROWS of ENV, which was SERVER then."
  (cl-loop for row in rows
           when (and (alist-get 'group row) (not (equal "archive" (alist-get 'shelf row)))
                     (t3-shell-truthy (alist-get 'canGroup row)))
           collect (t3-shell-sidebar--stamp (cons env row) server)))

(defun t3-shell-sidebar--with-group-members (then)
  "Call THEN with all non-archived group members of the connected servers.
A server whose older settled threads are not all here is asked for them.  THEN
then runs once every server answered, in this buffer and about the same thread."
  (let* ((envs (t3-shell-connected-environments))
         (asked (seq-filter (lambda (env) (alist-get 'counts (gethash env t3-shell--older-settled))) envs))
         (left (length asked)) (members (make-hash-table :test #'eq)) (failures nil)
         (buffer (current-buffer)) (entry t3-shell-sidebar--menu-entry)
         (finish (lambda () (funcall then (mapcan (lambda (env) (gethash env members)) envs)))))
    (dolist (env (seq-difference envs asked #'eq))
      (puthash env (t3-shell-sidebar--group-members env (t3-shell-env-id env) (t3-shell-row-list env)) members))
    (if (null asked) (funcall finish)
      (message "Reading the thread groups…")
      (dolist (env asked)
        (let ((server (t3-shell-env-id env)))
          (t3-shell-request
           env "threads" `((archived . :false) (workingShelf . ,(if t3-shell-working-shelf t :false)))
           (lambda (rows failure)
             (if failure (push (format "%s: %s" (t3-shell-env-label env) failure) failures)
               (puthash env (t3-shell-sidebar--group-members env server rows) members))
             (when (zerop (cl-decf left))
               (if failures (message "T3: %s" (string-join (nreverse failures) "; "))
                 (t3-shell--continue-later
                  (lambda ()
                    (when (buffer-live-p buffer)
                      (with-current-buffer buffer
                        (let ((t3-shell-sidebar--menu-entry entry)) (funcall finish)))))))))
           30))))))

(defun t3-shell-sidebar--choose-group (targets members)
  "Ask for the group of TARGETS among those of MEMBERS, or a new one."
  (let ((groups (make-hash-table :test #'equal)) choices)
    (dolist (entry members)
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
On a named group heading with no marks, choose an operation for the group."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (if (and (not t3-shell-sidebar--marks) (get-text-property (point) 't3-shell-sidebar-thread-group))
      (t3-shell-sidebar-group-menu)
    (let ((targets (t3-shell-sidebar--targets)))
      (t3-shell-sidebar--with-group-members
       (lambda (members)
         (t3-shell-sidebar--set-thread-group targets (t3-shell-sidebar--choose-group targets members)))))))

(defun t3-shell-sidebar--new-in-group (targets group)
  (let* ((t3-shell-sidebar--scope
          (delete-dups (mapcar (lambda (e) (cons (t3-shell-env-url (car e)) (alist-get 'projectId (cdr e)))) targets)))
         (checkout (t3-shell-sidebar--read-checkout)))
    (select-window (t3-shell-sidebar--main-window))
    (t3-shell-new (car checkout) (cdr checkout) (list :group group) t)))

(defun t3-shell-sidebar-group-menu ()
  "Choose an operation for the named group under point, across connected servers.
Only ungrouping asks for confirmation; the other operations are undone the
same way they are done."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let ((id (or (cdr (get-text-property (point) 't3-shell-sidebar-thread-group))
                (t3-shell-get (cdr (t3-shell-sidebar--entry-at-point)) 'group 'id)
                (user-error "Move to a named thread group"))))
    (t3-shell-sidebar--with-group-members (lambda (members) (t3-shell-sidebar--change-group id members)))))

(defun t3-shell-sidebar--change-group (id members)
  "Choose an operation for the group ID, whose threads are among MEMBERS."
  (let* ((targets (seq-filter (lambda (e) (equal id (t3-shell-get (cdr e) 'group 'id))) members))
         (group (alist-get 'group (cdar targets)))
         (loose (seq-remove #'t3-shell-sidebar--pinned-p targets))
         (sleeping (seq-filter (lambda (e) (equal "snoozed" (alist-get 'shelf (cdr e)))) targets))
         (settled (seq-filter (lambda (e) (equal "settled" (alist-get 'shelf (cdr e)))) targets)))
    (unless group (user-error "Group disappeared. Refresh the sidebar"))
    (let* ((choices (delq nil (list "New thread in group" "Rename group" "Ungroup threads"
                                    (if loose "Pin group" "Unpin group")
                                    (if (equal targets settled) "Un-settle group" "Settle group")
                                    (cond (sleeping "Wake group")
                                          ((seq-every-p (lambda (e) (t3-shell-truthy (alist-get 'canSnooze (cdr e)))) targets)
                                           "Snooze group")))))
           (name (alist-get 'name group))
           (choice (t3-shell-read-choice "Group action: " choices))
           (rename (and (equal choice "Rename group") (t3-shell-sidebar--group-name name)))
           (until (when (equal choice "Snooze group")
                    (mapc #'t3-shell-sidebar--check-server targets)
                    (t3-shell-sidebar--read-wake (caar targets))))
           (affected (pcase choice
                       ("Pin group" loose) ("Wake group" sleeping)
                       ("Settle group" (seq-difference targets settled #'eq))
                       (_ targets)))
           ;; An explicit group action leaves unrelated marks and their scope alone.
           (t3-shell-sidebar--menu-entry (car targets)))
      (when (and (equal choice "Ungroup threads")
                 (not (y-or-n-p (format "Ungroup the %d threads of “%s”? " (length affected) name))))
        (user-error "Group unchanged"))
      (mapc #'t3-shell-sidebar--check-server targets)
      (pcase choice
        ("New thread in group" (t3-shell-sidebar--new-in-group targets group))
        ("Rename group" (t3-shell-sidebar--set-thread-group targets `((id . ,id) (name . ,rename))))
        ("Ungroup threads" (t3-shell-sidebar--set-thread-group targets nil))
        ("Pin group" (t3-shell-sidebar--apply "Pinned" "pin" affected))
        ("Unpin group" (t3-shell-sidebar--apply "Unpinned" "unpin" affected))
        ("Un-settle group" (t3-shell-sidebar--apply "Un-settled" "unsettle" affected))
        ("Settle group" (t3-shell-sidebar--apply "Settled" "settle" affected))
        ("Wake group" (t3-shell-sidebar--apply "Woke" "wake" affected))
        ("Snooze group" (t3-shell-sidebar--apply "Snoozed" "snooze" affected
                                                 (lambda (_) `((snoozedUntil . ,until)))))))))

(provide 't3-shell-groups)
;;; t3-shell-groups.el ends here
