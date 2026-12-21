;;; t3-shell-acp.el --- Import ACP agent sessions into T3 Shell -*- lexical-binding: t; -*-

;;; Commentary:

;; `t3-shell-acp-sessions' ports stock's ACP session management (provider settings, "Native
;; sessions"): for a project, list the sessions an ACP registry agent keeps, import one as a
;; T3 thread with its history, and open it.  A session already imported opens directly; one
;; whose history is still missing imports again, as stock.  With a prefix argument it deletes a
;; native session instead, offered only when the agent supports deletion and the session was
;; never imported.  In the project index it acts on the checkout at point (`i').

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell)
(require 't3-shell-projects)

(declare-function t3-shell-recall--current-project "t3-shell-recall")

(defconst t3-shell-acp--more "Load more sessions..." "Completion candidate that fetches the next page.")

(defun t3-shell-acp--usable-instances (instances)
  "INSTANCES (from the helper's acp-instances) that are enabled and list sessions."
  (seq-filter (lambda (i) (and (eq t (alist-get 'enabled i)) (eq t (t3-shell-get i 'nativeSessions 'canList))))
              instances))

(defun t3-shell-acp--needs-import (session)
  "Non-nil when SESSION's thread lacks the native history.
That is, SESSION was never imported, or its imported thread lacks the history."
  (or (null (alist-get 'importedThreadId session)) (eq t (alist-get 'nativeHistoryPending session))))

(defun t3-shell-acp--choices (sessions &optional deletable)
  "Completion alist of (LABEL . SESSION) for SESSIONS.
With DELETABLE, only sessions never imported, which stock lets you delete."
  (mapcar (lambda (s) (cons (format "%s  %s" (or (t3-shell-string (alist-get 'title s)) (alist-get 'sessionId s))
                                    (alist-get 'sessionId s))
                            s))
          (if deletable (seq-remove (lambda (s) (alist-get 'importedThreadId s)) sessions) sessions)))

(defun t3-shell-acp--annotate (choice)
  "Annotation for CHOICE: update time, directory and import state."
  (let* ((s (cdr choice))
         (updated (t3-shell-string (alist-get 'updatedAt s))))
    (concat "  "
            (string-join
             (delq nil (list (and updated (if (string-match "\\`\\([0-9-]+\\)T\\([0-9]+:[0-9]+\\)" updated)
                                              (format "%s %s" (match-string 1 updated) (match-string 2 updated))
                                            updated))
                             (abbreviate-file-name (or (alist-get 'cwd s) ""))
                             (cond ((not (alist-get 'importedThreadId s)) "Import")
                                   ((t3-shell-acp--needs-import s) "History pending")
                                   (t "Imported"))))
             " · "))))

(defun t3-shell-acp--read-target ()
  "Return (ENV . PROJECT) for the target checkout.
That is the checkout at point in the project index, else the project of the
shell or viewport, else read both, offering the current buffer's server."
  (require 't3-shell-recall)
  (cond
   ((derived-mode-p 't3-shell-projects-mode)
    (t3-shell-projects--read-checkout (t3-shell-projects--members)))
   ((when-let* ((current (t3-shell-recall--current-project)))
      (cons (car current)
            (or (seq-find (lambda (p) (equal (cdr current) (alist-get 'id p))) (t3-shell-projects (car current)))
                `((id . ,(cdr current)))))))
   (t
    (let ((env (t3-shell-read-environment "ACP sessions on: " t nil (t3-shell-context-environment))))
      (cons env (t3-shell-read-project env))))))

(defun t3-shell-acp--read-instance (env)
  "Read one of ENV's ACP instances that list sessions; return it."
  (let* ((instances (t3-shell-acp--usable-instances (append (t3-shell-request-sync env "acp-instances" nil 30) nil)))
         (choices (mapcar (lambda (i) (cons (format "%s (%s)" (or (alist-get 'displayName i) (alist-get 'instanceId i))
                                                    (alist-get 'instanceId i))
                                            i))
                          instances)))
    (cond ((null choices) (user-error "No ready ACP agent on %s lists sessions" (t3-shell-env-label env)))
          ((null (cdr choices)) (cdar choices))
          (t (cdr (assoc (completing-read "ACP agent: " choices nil t) choices))))))

(defun t3-shell-acp--read-session (env params deletable)
  "List ENV's ACP sessions for PARAMS page by page and read one; return it.
DELETABLE restricts the choice as `t3-shell-acp--choices' does."
  (let ((sessions nil) (cursor nil) (first t) choice)
    (while (or first (equal choice t3-shell-acp--more))
      (let ((page (t3-shell-request-sync env "acp-sessions" (append params (and cursor `((cursor . ,cursor)))) 90)))
        (setq first nil
              sessions (append sessions (alist-get 'sessions page) nil)
              cursor (t3-shell-string (alist-get 'nextCursor page))))
      (let ((choices (t3-shell-acp--choices sessions deletable)))
        (unless (or choices cursor)
          (user-error (if deletable "No native ACP session can be deleted" "The ACP agent lists no session here")))
        (let ((completion-extra-properties
               (list :annotation-function (lambda (label) (when-let* ((c (assoc label choices))) (t3-shell-acp--annotate c))))))
          (setq choice (completing-read (if deletable "Delete ACP session: " "Import ACP session: ")
                                        (append (mapcar #'car choices) (and cursor (list t3-shell-acp--more)))
                                        nil t)))
        (unless (equal choice t3-shell-acp--more)
          (setq choice (cdr (assoc choice choices))))))
    choice))

;;;###autoload
(defun t3-shell-acp-sessions (&optional delete)
  "Import a session an ACP agent keeps for a project as a T3 thread and open it.
In the project index the project is the checkout at point; in a shell or
viewport, its project.  Elsewhere read the server, offering the current
buffer's, and the project.  With a prefix argument (DELETE), permanently
delete a native session that was never imported instead."
  (interactive "P")
  (let* ((target (t3-shell-acp--read-target))
         (env (car target))
         (project (cdr target))
         (instance (t3-shell-acp--read-instance env))
         (params `((instanceId . ,(alist-get 'instanceId instance)) (projectId . ,(alist-get 'id project))))
         (_ (when (and delete (not (eq t (t3-shell-get instance 'nativeSessions 'canDelete))))
              (user-error "This ACP agent does not support deleting sessions")))
         (session (t3-shell-acp--read-session env params delete))
         (id (alist-get 'sessionId session))
         (name (or (t3-shell-string (alist-get 'title session)) id)))
    (cond
     (delete
      (unless (yes-or-no-p (format "Permanently delete native ACP session \"%s\"? " name))
        (user-error "Cancelled"))
      (t3-shell-request env "acp-session-delete" `(,@params (sessionId . ,id))
                        (lambda (_result failure)
                          (message "T3: %s" (or failure (format "Deleted ACP session %s" name))))
                        90))
     ((not (t3-shell-acp--needs-import session))
      (message "T3: ACP session already imported")
      (t3-shell-open-thread env (alist-get 'importedThreadId session) t))
     (t
      (message "T3: Importing ACP session %s..." name)
      (t3-shell-request env "acp-session-import"
                        `(,@params (sessionId . ,id) (title . ,(alist-get 'title session))
                                   (updatedAt . ,(alist-get 'updatedAt session)))
                        (lambda (result failure)
                          (if failure (message "T3: %s" failure)
                            (message (if (eq t (alist-get 'imported result)) "T3: ACP session imported"
                                       "T3: ACP session already imported"))
                            (t3-shell-refresh-rows env)
                            (t3-shell-open-thread env (alist-get 'threadId result) t)))
                        160)))))

(provide 't3-shell-acp)
;;; t3-shell-acp.el ends here
