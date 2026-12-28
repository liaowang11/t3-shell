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
  "Note that SESSION's project checkout is on BRANCH now."
  (when (buffer-live-p (t3-shell-session-buffer session))
    (with-current-buffer (t3-shell-session-buffer session)
      ;; An answer to an earlier check is out of date.
      (setq t3-shell--branch branch t3-shell--branch-checked (float-time))))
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

(provide 't3-shell-workspace)
;;; t3-shell-workspace.el ends here
