;;; t3-shell-issue.el --- Change issues and work on them -*- lexical-binding: t; -*-

;;; Commentary:
;; The page of an issue is t3-shell-forge.el's, and its title, description and
;; labels are edited as a pull request's are.  This file has the rest: who it is
;; assigned to, its pull requests and threads, and a thread that works on it.

;;; Code:

(require 't3-shell-forge)
(require 't3-shell-pull-request)

;;;; Its pull requests and threads

(defun t3-shell-issue--button (label action)
  "Insert LABEL on its own line, running ACTION."
  (insert "  ")
  (insert-text-button (t3-shell--one-line label) 'follow-link t 'action (lambda (_) (t3-shell-dashboard-host) (funcall action)))
  (insert "\n"))

(defun t3-shell-issue-insert-links (env issue)
  "Insert the pull requests and threads that ISSUE of ENV is linked to."
  (when-let* ((pulls (alist-get 'linkedPullRequests issue)))
    (insert "Pull requests\n")
    (dolist (pr pulls)
      (t3-shell-issue--button
       (concat (t3-shell-pull-request-label pr) (if (t3-shell-truthy (alist-get 'closesIssue pr)) " · closes this issue" ""))
       ;; T3 names no host for one it cannot read.
       (lambda () (if (alist-get 'host pr) (t3-shell-forge-open-pull-request env (alist-get 'projectId issue) pr)
                    (browse-url (alist-get 'url pr)))))))
  (when-let* ((threads (alist-get 'threads issue)))
    (insert "Threads\n")
    (dolist (thread threads)
      (t3-shell-issue--button
       (concat (alist-get 'title thread) (cond ((t3-shell-string (alist-get 'archivedAt thread)) " · archived")
                                               ((t3-shell-truthy (alist-get 'settled thread)) " · settled") (t "")))
       (lambda () (t3-shell-open-thread env (alist-get 'id thread) t))))))

(defun t3-shell-issue--key (issue)
  "What names ISSUE in the links of a thread."
  (mapcar (lambda (name) (assq name issue)) '(host tracker scope key)))

(defun t3-shell-issue--linked-p (ref row)
  "Non-nil when the thread of ROW is linked to the issue REF."
  (let ((name (lambda (issue) (mapcar (lambda (pair) (downcase (cdr pair))) (t3-shell-issue--key issue)))))
    (member (funcall name ref) (mapcar name (alist-get 'issues row)))))

(defun t3-shell-issue--rows (env)
  "The rows of ENV that are not archived."
  (seq-remove (lambda (row) (t3-shell-string (alist-get 'archivedAt row))) (t3-shell-row-list env)))

(defun t3-shell-issue--target ()
  "The issue of this page or row: (ENV REF)."
  (t3-shell-dashboard-ensure "a list or page of issues" 't3-shell-forge-mode 't3-shell-forge-detail-mode)
  (unless (eq t3-shell-forge--kind 'issue) (user-error "Not an issue"))
  (list (t3-shell-dashboard-host) (or t3-shell-forge--ref (t3-shell-forge--reference (t3-shell-forge--row)))))

(defun t3-shell-issue--check-target (env ref)
  "Signal a user error unless this is still about the issue REF of ENV."
  (pcase-let ((`(,now ,shown) (t3-shell-issue--target)))
    (unless (and (eq env now) (equal ref shown)) (user-error "This page shows something else now. Choose again"))))

(defun t3-shell-issue-link ()
  "Link this issue to a thread, or unlink one that is linked."
  (interactive nil t3-shell-forge-mode t3-shell-forge-detail-mode)
  (pcase-let* ((`(,env ,ref) (t3-shell-issue--target)) (rows (t3-shell-issue--rows env))
               (choices (t3-shell-distinct-choices
                         (mapcar (lambda (row)
                                   (let ((linked (t3-shell-issue--linked-p ref row)))
                                     (list (concat (if linked "Unlink: " "") (alist-get 'title row)) row linked)))
                                 rows)
                         (lambda (value) (alist-get 'id (car value)))))
               (_ (unless choices (user-error "%s has no threads" (t3-shell-env-display-label env))))
               (`(,_ ,row ,linked) (assoc (t3-shell-read-choice "Thread: " (mapcar #'car choices)) choices))
               (_ (t3-shell-issue--check-target env ref))
               (id `(threadId . ,(alist-get 'id row))))
    (t3-shell-forge--request env (if linked "thread-issue-unlink" "thread-issue-link")
                             (if linked (cons id (t3-shell-issue--key ref)) `(,id (issue . ,ref)))
                             (current-buffer) nil
                             (lambda (failure) (when failure (message "T3: %s" failure))))))

;;;; Who it is assigned to

(defun t3-shell-issue-set-assignees ()
  "Edit who this issue is assigned to."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-issue--target)
  (t3-shell-pull-request--change-names "Assignees" "issue-assignees" "issue-set-assignees"))

;;;; Working on it

(defun t3-shell-issue-work ()
  "Draft a prompt to work on this issue, in a new thread or one linked to it.
A new thread is linked to the issue once you send its prompt."
  (interactive nil t3-shell-forge-mode t3-shell-forge-detail-mode)
  (pcase-let* ((`(,env ,ref) (t3-shell-issue--target))
               (threads (seq-filter (lambda (row) (t3-shell-issue--linked-p ref row)) (t3-shell-issue--rows env)))
               (places (cons '("New thread") (mapcar (lambda (row) (cons (concat "In thread: " (t3-shell-pull-request--thread-name row threads)) row))
                                                     threads)))
               (thread (and (cdr places) (cdr (assoc (t3-shell-read-choice "Where: " places) places))))
               (_ (t3-shell-issue--check-target env ref)) (id (t3-shell-env-id env))
               (window (selected-window)) (origin (current-buffer)))
    (t3-shell-request
     env "issue-work" ref
     (lambda (result failure)
       (if failure (message "T3: %s" failure)
         (t3-shell--continue-later
          (lambda ()
            (t3-shell-pull-request--check-server env id)
            ;; By then the user may be elsewhere.
            (let ((show (and (eq window (selected-window)) (eq origin (window-buffer window))))
                  (shell (if thread (t3-shell-open-thread env (alist-get 'id thread))
                           (t3-shell-new env (alist-get 'projectId ref) (list :issue ref)))))
              (t3-shell--stage-text shell (alist-get 'prompt result) nil nil show)
              (message "%s" (if show "Drafted; nothing is sent yet" (format "The draft for the issue is in %s" (buffer-name shell))))))))))))

;;;; Those of a thread

;;;###autoload
(defun t3-shell-thread-issues ()
  "Choose an issue of this thread to read or unlink, or link one."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session)) (_ (t3-shell--require-thread-id session)) (env (t3-shell-session-env session))
         (choices (t3-shell-distinct-choices (mapcar (lambda (issue) (cons (t3-shell-issue-label issue) issue)) (t3-shell-issues-of session))
                                             (lambda (issue) (concat (alist-get 'host issue) "/" (alist-get 'scope issue)))))
         (choice (and choices (t3-shell-read-choice "Issue: " (append (mapcar #'car choices) '("Link another issue")))))
         (issue (cdr (assoc choice choices))))
    (if (null issue)
        (let ((reference (string-trim (read-string "Link the issue (URL or number): "))))
          (when (string-empty-p reference) (user-error "No issue given"))
          (t3-shell-pull-request--change-link session "thread-issue-link" `((reference . ,reference)) "Issue linked"))
      (let ((actions `(("Read it here" . ,(lambda () (t3-shell-session-check-server session) (t3-shell-forge-open-issue env issue)))
                       ("Open it in the browser" . ,(lambda () (browse-url (alist-get 'url issue))))
                       ("Unlink it from this thread"
                        . ,(lambda () (t3-shell-pull-request--change-link session "thread-issue-unlink" (t3-shell-issue--key issue) "Issue unlinked"))))))
        (funcall (cdr (assoc (t3-shell-read-choice (concat choice ": ") actions) actions)))))))

;;;; Actions

(defun t3-shell-issue-choices ()
  "What `t3-shell-actions' offers for the issue here."
  (let* ((detail t3-shell-forge--detail) (can (lambda (key) (t3-shell-truthy (t3-shell-get detail 'can key)))))
    (when (or detail (get-text-property (point) 't3-shell-forge-row))
      `(("Work on this issue" t3-shell-issue-work)
        ("Link this issue to a thread, or unlink it" t3-shell-issue-link)
        ,@(when (funcall can 'state) '(("Change state" t3-shell-forge-change-state nil issue)))
        ,@(when (funcall can 'comment) '(("Comment on this issue" t3-shell-forge-comment nil issue)))
        ,@(when (funcall can 'edit) '(("Edit the title or description" t3-shell-pull-request-edit nil issue)))
        ,@(when (funcall can 'assignees) '(("Edit the assignees" t3-shell-issue-set-assignees)))
        ,@(when (funcall can 'labels) '(("Edit the labels" t3-shell-pull-request-set-labels nil issue)))))))

(provide 't3-shell-issue)
;;; t3-shell-issue.el ends here
