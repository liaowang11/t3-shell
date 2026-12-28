;;; t3-shell-workspace.el --- Where a started thread runs -*- lexical-binding: t; -*-

;;; Commentary:

;; A started thread runs in a checkout: a project's folder or a worktree, on
;; some branch.  These are the notices for when that place is not what the
;; thread expects, and the commands that put it right.

;;; Code:

(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-ui)

(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell--checkout-branch "t3-shell")
(declare-function t3-shell--context-workspace "t3-shell")
(declare-function t3-shell-lifecycle-ref-label "t3-shell-lifecycle")
(declare-function t3-shell-lifecycle--mention-count "t3-shell-lifecycle")
(defvar t3-shell-lifecycle--changing-ref)
(declare-function t3-shell-checkouts "t3-shell")
(declare-function t3-shell-read-checkout "t3-shell")
(defvar t3-shell--launch-options)
(defvar t3-shell--options-requested)
(defvar t3-shell--branch)
(defvar t3-shell--branch-checked)

(defun t3-shell-workspace--thread-session ()
  "The session of the started thread shown here, or signal a `user-error'."
  (let ((session (t3-shell-current-session)))
    (unless (t3-shell-session-thread-id session) (user-error "This draft has not started yet"))
    session))

;;;; A branch changed under the thread

(defvar t3-shell-workspace--dismissed nil
  "Branch changes whose notice was put away, for this Emacs session.")

(defun t3-shell-workspace-branch-change (session)
  "The branches (LAST . NOW) when SESSION's checkout left the thread's branch.
A worktree of the thread's own does not count: nobody else switches it."
  (let* ((thread (t3-shell-session-thread session))
         (last (t3-shell-string (alist-get 'branch thread)))
         (now (t3-shell--checkout-branch session)))
    (and last now (not (equal last now)) (not (t3-shell-string (alist-get 'worktreePath thread)))
         (cons last now))))

(defun t3-shell-workspace--branch-key (session)
  (list (t3-shell-session-env-id session) (t3-shell-session-thread-id session)
        (t3-shell-workspace-branch-change session)))

(defun t3-shell-workspace--dismiss-branch (session)
  "Put SESSION's notice away until its checkout changes branch again."
  (push (t3-shell-workspace--branch-key session) t3-shell-workspace--dismissed)
  (t3-shell--emit "notices-changed" session))

(defun t3-shell-workspace-branch-block (session)
  "The notice that SESSION's checkout is on another branch, or nil."
  (when-let* ((change (t3-shell-workspace-branch-change session))
              ((not (member (t3-shell-workspace--branch-key session) t3-shell-workspace--dismissed))))
    (concat (propertize (format "  Branch changed from %s to %s; the next prompt runs there" (car change) (cdr change))
                        'face 'warning)
            "  " (t3-shell-ui-button "Restore branch" #'t3-shell-restore-branch
                                     (format "Check out %s again" (car change)))
            " " (t3-shell-ui-button "Dismiss" (lambda () (interactive) (t3-shell-workspace--dismiss-branch session))
                                    "Hide this notice and stay on this branch")
            "\n\n")))

(defun t3-shell-workspace--set-branch (session branch)
  "Note that SESSION's project checkout is on BRANCH now, or nil to ask again."
  (when (buffer-live-p (t3-shell-session-buffer session))
    (with-current-buffer (t3-shell-session-buffer session)
      ;; An answer to an earlier check is out of date.
      (setq t3-shell--branch branch t3-shell--branch-checked (if branch (float-time) 0))))
  (t3-shell--emit "branch-changed" session (list :branch branch)))

;;;###autoload
(defun t3-shell-restore-branch ()
  "Check out this thread's own branch again in its project folder.
Uncommitted changes move along, so T3 Shell asks first when there are any."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let* ((session (t3-shell-workspace--thread-session))
         (change (or (t3-shell-workspace-branch-change session) (user-error "This thread's checkout is on its branch")))
         (checkout (t3-shell--context-workspace session)))
    (t3-shell-session-call
     session "checkout-branch" `((checkout . ,checkout))
     (lambda (result failure)
       (if failure (message "T3: %s" failure)
         (t3-shell--continue-later #'t3-shell-workspace--restore session (car change) checkout
                                   (t3-shell-string (alist-get 'refName result))
                                   (t3-shell-truthy (alist-get 'dirty result))))))))

(defun t3-shell-workspace--restore (session branch checkout current dirty)
  "Put SESSION's CHECKOUT, now on branch CURRENT, back on BRANCH.
DIRTY says that it has uncommitted changes."
  (if (equal current branch) (progn (t3-shell-workspace--set-branch session branch) (message "Already on %s" branch))
    (when (or (not dirty)
              (yes-or-no-p (format "You have uncommitted changes.  They move to %s, or stop the switch if they conflict.  Switch? "
                                   branch)))
      (t3-shell-session-call
       session "restore-branch" `((checkout . ,checkout) (current . ,current) ,@(and dirty '((dirty . t))))
       (lambda (result failure)
         (if failure (message "T3: %s" failure)
           (t3-shell-workspace--set-branch session (alist-get 'refName result))
           (message "Back on %s" (alist-get 'refName result))))))))

;;;; Another branch or checkout

(defun t3-shell-workspace--check-still (session)
  "Signal a `user-error' while SESSION's checkout is being changed."
  (let ((shell (t3-shell-session-buffer session)))
    (when (and (buffer-live-p shell) (buffer-local-value 't3-shell-lifecycle--changing-ref shell))
      (user-error "Wait for the checkout to change"))))

(defun t3-shell-workspace--change (session method params callback)
  "Change SESSION's checkout with METHOD and PARAMS; hold prompts meanwhile.
When another thread works there, ask first.  CALLBACK receives (RESULT
FAILURE), and is not called when you decline."
  (let* ((shell (t3-shell-session-buffer session))
         (hold (lambda (on)
                 (when (buffer-live-p shell) (with-current-buffer shell (setq t3-shell-lifecycle--changing-ref on))))))
    (t3-shell-workspace--check-still session)
    (funcall hold t)
    (condition-case err
        (t3-shell-session-call
         session method params
         (lambda (result failure)
           (funcall hold nil)
           (if-let* ((title (t3-shell-string (alist-get 'working result))))
               (t3-shell--continue-later
                (lambda ()
                  (when (yes-or-no-p (format "\"%s\" is working in this checkout.  Change its branch anyway? " title))
                    (t3-shell-workspace--change session method (append params '((busy . t))) callback))))
             (funcall callback result failure))))
      ((error quit) (funcall hold nil) (signal (car err) (cdr err))))))

(defun t3-shell-workspace--changed (session callback)
  "A callback that shows where SESSION runs now, or passes it to CALLBACK."
  (lambda (result failure)
    (let ((branch (alist-get 'refName result)) (path (t3-shell-string (alist-get 'worktreePath result))))
      (unless failure (t3-shell-workspace--set-branch session nil))
      (cond (callback (funcall callback branch failure))
            (failure (message "T3: %s" failure))
            (t (message "This thread now runs on %s%s" branch (if path (concat " in " (abbreviate-file-name path)) "")))))))

(defun t3-shell-workspace-choose-branch (&optional callback)
  "Put this started thread on another branch, or in the worktree that has it.
CALLBACK, when given, receives (BRANCH FAILURE)."
  (let* ((session (t3-shell-workspace--thread-session))
         (checkout (t3-shell--context-workspace session)))
    (t3-shell-workspace--check-still session)
    (t3-shell-session-call
     session "thread-list-refs" `((checkout . ,checkout))
     (lambda (refs failure)
       (cond
        (failure (if callback (funcall callback nil failure) (message "T3: %s" failure)))
        ((null refs) (message "T3 lists no branches for this checkout"))
        (t (t3-shell--continue-later #'t3-shell-workspace--pick-branch session checkout (append refs nil) callback)))))))

(defun t3-shell-workspace--pick-branch (session checkout refs callback)
  "Ask which of REFS SESSION, in CHECKOUT, continues on.
CALLBACK as in `t3-shell-workspace-choose-branch'."
  (let* ((branches (mapcar (lambda (ref) (cons (t3-shell-lifecycle-ref-label ref) ref)) refs))
         (choices `(("New branch…" . new) ,@branches))
         (default (car (seq-find (lambda (choice) (t3-shell-truthy (alist-get 'current (cdr choice)))) branches)))
         (choice (cdr (assoc (t3-shell-read-choice (format-prompt "Continue this thread on" default)
                                                   (t3-shell-table-in-order choices) nil default)
                             choices))))
    (if (eq choice 'new) (t3-shell-workspace--new-branch session checkout (read-string "New branch: ") callback)
      (t3-shell-workspace--change
       session "thread-switch-ref"
       `((checkout . ,checkout) (refName . ,(alist-get 'name choice))
         ,@(and (t3-shell-truthy (alist-get 'isRemote choice)) '((remote . t)))
         ;; Mentions were searched in the current checkout; T3 refuses to move them elsewhere.
         ,@(and (> (t3-shell-lifecycle--mention-count session) 0) '((keepCheckout . t))))
       (t3-shell-workspace--changed session callback)))))

(defun t3-shell-workspace-create-branch (name &optional callback)
  "Create branch NAME for this started thread and switch its checkout to it.
CALLBACK, when given, receives (BRANCH FAILURE)."
  (let ((session (t3-shell-workspace--thread-session)))
    (t3-shell-workspace--new-branch session (t3-shell--context-workspace session) name callback)))

(defun t3-shell-workspace--new-branch (session checkout name callback)
  "Create branch NAME in SESSION's CHECKOUT; CALLBACK as in the command."
  (when (string-blank-p name) (user-error "Enter a branch name"))
  (t3-shell-workspace--change session "thread-create-ref" `((checkout . ,checkout) (refName . ,name))
                              (t3-shell-workspace--changed session callback)))

;;;; Another project

(defun t3-shell-workspace--able-p (env capability)
  (t3-shell-truthy (alist-get capability (t3-shell-env-capabilities env))))

(defun t3-shell-workspace-movable-p (env row)
  "Non-nil when the server ENV can move the thread ROW to another project."
  (let ((lineage (alist-get 'lineage row)))
    (and (t3-shell-workspace--able-p env 'workspaceMoves)
         (not (t3-shell-truthy (alist-get 'sideChat lineage)))
         (not (equal "subagent" (alist-get 'relationshipToParent lineage)))
         (not (t3-shell-string (alist-get 'archivedAt row)))
         (member (alist-get 'state (alist-get 'handoff row)) '(nil "failed")))))

(defun t3-shell-workspace-promotable-p (env row)
  "Non-nil when the thread ROW of ENV is in no project and can become one."
  (and (t3-shell-workspace--able-p env 'projectFromScratch)
       (t3-shell-string (alist-get 'worktreePath row))
       (not (t3-shell-truthy (alist-get 'sideChat (alist-get 'lineage row))))
       (t3-shell-truthy (alist-get 'scratch (t3-shell-project env (alist-get 'projectId row))))))

(defun t3-shell-workspace--check-idle (row)
  "Signal a `user-error' while the thread ROW works."
  (when (memq (car (t3-shell-row-status row)) '(working blocked))
    (user-error "Finish or stop the thread's current work before moving it")))

(defun t3-shell-workspace--moved (env id)
  "Forget what an open shell of thread ID on ENV knew of its old place."
  (when-let* ((session (t3-shell-find-session env id)))
    (when (buffer-live-p (t3-shell-session-buffer session))
      (with-current-buffer (t3-shell-session-buffer session)
        (setq t3-shell--launch-options nil t3-shell--options-requested nil)))
    (t3-shell-workspace--set-branch session nil)))

(defun t3-shell-workspace--move (env id target)
  "Move thread ID on ENV to TARGET, a destination of T3's threads.moveWorkspace."
  (t3-shell-thread-call
   env id "thread-move-workspace" `((target . ,target))
   (lambda (result failure)
     (if failure (message "T3: %s" failure)
       (t3-shell-workspace--moved env id)
       (message "This thread now runs %s, in %s"
                (if (equal "scratch" (alist-get 'type target)) "without a project"
                  (concat "in " (t3-shell-project-name env (alist-get 'projectId result))))
                (abbreviate-file-name (alist-get 'cwd result)))))))

(defun t3-shell-workspace-move-to-project (env row)
  "Choose the project that the thread ROW of ENV belongs to, or none.
The conversation goes along; files stay in their folder."
  (unless (t3-shell-workspace-movable-p env row)
    (user-error (if (t3-shell-workspace--able-p env 'workspaceMoves) "This thread cannot change projects"
                  "This T3 server cannot move threads between projects")))
  (t3-shell-workspace--check-idle row)
  (let* ((project (alist-get 'projectId row))
         (in-root (not (t3-shell-string (alist-get 'worktreePath row))))
         (none (t3-shell-truthy (alist-get 'scratch (t3-shell-project env project))))
         (places (seq-filter (lambda (place)
                               (and (eq env (car place))
                                    (if (cdr place) (not (and in-root (equal project (cdr place)))) (not none))))
                             (t3-shell-checkouts t)))
         (target (t3-shell-read-checkout "Move thread to project: " places)))
    ;; A single choice is not asked for.
    (when (or (cdr places) (yes-or-no-p (format "Move this thread to %s? "
                                                (if (cdr target) (t3-shell-project-name env (cdr target)) "no project"))))
      (t3-shell-workspace--move env (alist-get 'id row)
                                (if (cdr target) `((type . "project") (projectId . ,(cdr target))) '((type . "scratch")))))))

(defun t3-shell-workspace-promote (env row)
  "Make the folder of the thread ROW of ENV, which has no project, a project."
  (unless (t3-shell-workspace-promotable-p env row)
    (user-error "Only a thread without a project, in its own folder, can become one"))
  (t3-shell-workspace--check-idle row)
  (t3-shell-thread-call
   env (alist-get 'id row) "project-promote" nil
   (lambda (_result failure)
     (if failure (message "T3: %s" failure)
       (t3-shell-workspace--moved env (alist-get 'id row))
       (message "\"%s\" is a project now" (alist-get 'title row))))))

(defun t3-shell-workspace--row (session)
  "SESSION's row, which says more than the open thread, or its thread."
  (or (t3-shell-session-row session) (t3-shell-session-thread session)))

;;;###autoload
(defun t3-shell-turn-into-project ()
  "Make the folder of this thread, which has no project, a project of its own.
The other threads in that folder go along."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let ((session (t3-shell-workspace--thread-session)))
    (t3-shell-workspace-promote (t3-shell-session-check-server session) (t3-shell-workspace--row session))))

(provide 't3-shell-workspace)
;;; t3-shell-workspace.el ends here
