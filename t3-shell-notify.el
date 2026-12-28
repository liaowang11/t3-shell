;;; t3-shell-notify.el --- Tell the user about threads out of sight -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; When a thread that no focused frame shows asks for an approval or an answer,
;; or its turn finishes or fails, `t3-shell-notify-function' says so in one line.
;; Changes that come close together share that line.  Archived, snoozed and
;; settled threads stay quiet, and so do subagents, side chats and delegated
;; tasks: what they ask is reported for their parent.  A workflow run that
;; begins to wait for the user is told in the same way.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 't3-shell-session)

(declare-function notifications-notify "notifications" (&rest params))
(defvar t3-shell--session)
(defvar t3-shell-viewport--session)

(defcustom t3-shell-notify-function #'t3-shell-notify-echo
  "How to tell the user about threads out of sight, or nil to stay silent.
The function gets (TEXT CHANGES).  TEXT is one line about all of them; each of
CHANGES is a list (ENV ROW OLD NEW) as in `t3-shell-thread-status-functions'.
Workflow runs that wait are in TEXT only."
  :type '(choice (const :tag "Echo area" t3-shell-notify-echo)
                 (const :tag "Desktop notification" t3-shell-notify-desktop)
                 (const :tag "Off" nil)
                 function)
  :group 't3-shell)

(defconst t3-shell-notify--delay 1
  "Seconds to collect changes, and to wait while the echo area is in use.")

(defvar t3-shell-notify--pending nil
  "Changes not reported yet, newest first, at most one for each thread.")
(defvar t3-shell-notify--timer nil)
(defvar t3-shell-notify--workflows nil
  "Servers where a workflow run began to wait since the last report.")

;;;; What to report

(defun t3-shell-notify--shown-p (env thread-id)
  "Whether a focused frame shows ENV's THREAD-ID, as a shell or a viewport."
  (seq-some
   (lambda (frame)
     ;; A terminal that does not report focus leaves it `unknown'.
     (and (pcase (frame-focus-state frame) ('unknown (eq frame (selected-frame))) (state state))
          (seq-some
           (lambda (window)
             (with-current-buffer (window-buffer window)
               (when-let* ((session (or (bound-and-true-p t3-shell--session)
                                        (bound-and-true-p t3-shell-viewport--session))))
                 (and (eq env (t3-shell-session-env session))
                      (equal thread-id (t3-shell-session-thread-id session))))))
           (window-list frame 'no-minibuffer))))
   (frame-list)))

(defun t3-shell-notify--notable-p (env row old new)
  "Whether ROW of ENV going from status OLD to NEW is worth telling the user."
  (and (pcase new
         ((or 'blocked 'guest) t)
         ;; The turn was reported when it ended; its background work has now ended too.
         ('done (not (eq old 'background)))
         ;; A monitor's progress wakes the agent again and again.
         ('background (not (t3-shell-truthy (alist-get 'latestRunBackgroundWake row))))
         ((or 'failed 'limited) t))
       (or (memq new '(blocked guest)) (not (t3-shell-truthy (alist-get 'latestRunQuiet row))))
       (not (member (alist-get 'shelf row) '("snoozed" "settled" "archive")))
       (not (t3-shell-row-parent env row))
       (not (t3-shell-notify--shown-p env (alist-get 'id row)))))

(defun t3-shell-notify--on-status (env row old new)
  "Queue ROW of ENV, which went from status OLD to NEW, if the user should know.
What a guest wrote and what the turn does are told apart."
  (setq t3-shell-notify--pending
        (cl-delete-if (lambda (change)
                        (and (eq env (car change)) (equal (alist-get 'id row) (alist-get 'id (cadr change)))
                             (eq (eq new 'guest) (eq (nth 3 change) 'guest))))
                      t3-shell-notify--pending))
  (when (and t3-shell-notify-function (t3-shell-notify--notable-p env row old new))
    (push (list env row old new) t3-shell-notify--pending)
    (t3-shell-notify--schedule)))

(defun t3-shell-notify--schedule ()
  (unless (timerp t3-shell-notify--timer)
    (setq t3-shell-notify--timer (run-at-time t3-shell-notify--delay nil #'t3-shell-notify--flush))))

(defun t3-shell-notify--on-workflow-needs (env old new)
  "Queue ENV when more of its workflow runs wait, NEW after OLD, than before."
  (when (and t3-shell-notify-function old (> new old)
             ;; Its page, when shown, follows by itself.
             (not (seq-some (lambda (window)
                              (with-current-buffer (window-buffer window)
                                (and (derived-mode-p 't3-shell-workflows-mode) (eq env (t3-shell-context-environment)))))
                            (window-list nil 'no-minibuffer))))
    (cl-pushnew env t3-shell-notify--workflows)
    (t3-shell-notify--schedule)))

;;;; Saying it

(defun t3-shell-notify--describe (change)
  "One phrase for CHANGE, a list (ENV ROW OLD NEW)."
  (pcase-let ((`(,env ,row ,_ ,new) change))
    (format "%s%s %s"
            (truncate-string-to-width
             (t3-shell--one-line (or (t3-shell-string (alist-get 'title row)) "Untitled")) 40 nil nil "…")
            (if (cdr (t3-shell-connected-environments)) (concat " @ " (t3-shell-env-display-label env)) "")
            (pcase new
              ('blocked (pcase (nth 1 (t3-shell--thread-status row))
                          ('permission "needs approval") (_ "needs an answer")))
              ('guest "has a message from a guest")
              ('failed "failed")
              ('limited "hit its usage limit")
              ('background (if (seq-some (lambda (task) (t3-shell-truthy (alist-get 'needsUserAction task)))
                                         (alist-get 'pendingBackgroundTasks row))
                               "waits for you to finish something"
                             "finished; background work goes on"))
              (_ "finished")))))

(defun t3-shell-notify--text (changes &optional workflows)
  "One line for CHANGES, those that need the user first.
WORKFLOWS are servers where a workflow run waits, too."
  (let* ((blocked (lambda (change) (memq (nth 3 change) '(blocked guest))))
         (changes (append (seq-filter blocked changes) (seq-remove blocked changes)))
         (more (- (length changes) 3)))
    (concat "T3: " (string-join (append (mapcar (lambda (env) (format "a workflow run on %s needs you" (t3-shell-env-display-label env))) workflows)
                                        (mapcar #'t3-shell-notify--describe (take 3 changes)))
                                " · ")
            (if (> more 0) (format " · %d more" more) ""))))

(defun t3-shell-notify--echo-busy-p ()
  "Whether a message now would hide a prompt or an incremental search."
  (or (active-minibuffer-window) isearch-mode cursor-in-echo-area))

(defun t3-shell-notify--flush ()
  "Report the queued changes the user has not seen since."
  (setq t3-shell-notify--timer nil)
  (if (and (eq t3-shell-notify-function #'t3-shell-notify-echo) (t3-shell-notify--echo-busy-p))
      (t3-shell-notify--schedule)
    (let ((changes (seq-remove (lambda (change)
                                 (pcase-let ((`(,env ,row ,_ ,new) change))
                                   (or (t3-shell-notify--shown-p env (alist-get 'id row))
                                       ;; Another client answered the guest meanwhile.
                                       (and (eq new 'guest)
                                            (not (t3-shell-row-guest-p (t3-shell-row env (alist-get 'id row))))))))
                               (nreverse t3-shell-notify--pending)))
          (workflows (seq-filter (lambda (env) (> (t3-shell-workflow-needs env) 0)) t3-shell-notify--workflows)))
      (setq t3-shell-notify--pending nil t3-shell-notify--workflows nil)
      (when (and (or changes workflows) t3-shell-notify-function)
        (funcall t3-shell-notify-function (t3-shell-notify--text changes workflows) changes)))))

(defun t3-shell-notify-echo (text &optional _changes)
  "Show TEXT in the echo area."
  (message "%s" text))

(defun t3-shell-notify-desktop (text &optional changes)
  "Show TEXT about CHANGES as a desktop notification.
Use D-Bus, or osascript on macOS.  Where neither works, use the echo area."
  (unless (condition-case nil
              (cond ((and (featurep 'dbusbind) (require 'notifications nil t))
                     ;; Servers may read the body as markup.
                     (notifications-notify :app-name "T3 Shell" :title "T3 Shell"
                                           :body (replace-regexp-in-string
                                                  "[&<>]" (lambda (c) (pcase c ("&" "&amp;") ("<" "&lt;") (_ "&gt;")))
                                                  text t t)))
                    ((and (eq system-type 'darwin) (executable-find "osascript"))
                     ;; TEXT is an argument of the script, never part of it.
                     (let ((default-directory temporary-file-directory))
                       (call-process "osascript" nil 0 nil
                                     "-e" "on run argv"
                                     "-e" "display notification (item 1 of argv) with title \"T3 Shell\""
                                     "-e" "end run" "--" text)
                       t)))
            (error nil))
    (t3-shell-notify-echo text changes)))

(add-hook 't3-shell-thread-status-functions #'t3-shell-notify--on-status)
(add-hook 't3-shell-workflow-needs-functions #'t3-shell-notify--on-workflow-needs)

(provide 't3-shell-notify)
;;; t3-shell-notify.el ends here
