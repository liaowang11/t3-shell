;;; t3-shell-agent.el --- The goal and session of a thread's agent -*- lexical-binding: t; -*-

;;; Commentary:

;; What T3 lets you do with a thread's agent besides sending it prompts.  Its
;; goal, which /goal sets in the providers that have one, shows as a notice with
;; the changes the provider takes.

;;; Code:

(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-ui)

(declare-function t3-shell-current-session "t3-shell")

;;;; Goal

(defun t3-shell-agent-goal (session)
  "The goal SESSION's agent pursues, as the helper describes it, or nil."
  (t3-shell--present (alist-get 'goal (t3-shell-session-projection session))))

(defun t3-shell-agent-goal-can-p (session change)
  "Non-nil when SESSION's goal takes CHANGE, `canResume' or `canClear', now."
  (t3-shell-truthy (alist-get change (t3-shell-agent-goal session))))

(defun t3-shell-agent-goal-block (session)
  "The notice of SESSION's goal, or nil."
  (when-let* ((goal (t3-shell-agent-goal session)))
    (let ((usage (t3-shell-string (alist-get 'usage goal))) (objective (alist-get 'objective goal)))
      (concat (t3-shell-ui--indent
               (concat (propertize (concat "◎ " (alist-get 'title goal) (and usage (concat " · " usage)))
                                   'face 't3-shell-fragment-label)
                       (when (t3-shell-agent-goal-can-p session 'canResume)
                         (concat "  " (t3-shell-ui-button "Resume goal" #'t3-shell-goal-resume "Let the agent work on its goal again")))
                       (when (t3-shell-agent-goal-can-p session 'canClear)
                         (concat "  " (t3-shell-ui-button "Clear goal" #'t3-shell-goal-clear "Drop the goal; the thread stays")))))
              "\n"
              (t3-shell-ui--indent
               (propertize (concat "  " (t3-shell-ui--first-line (t3-shell--one-line objective) 200))
                           'face 't3-shell-dim 'help-echo objective))
              "\n\n"))))

(defun t3-shell-agent--change-goal (change command)
  "Send COMMAND for the goal of the current thread if it takes CHANGE."
  (let ((session (or (t3-shell-current-session) (user-error "Not in a T3 thread"))))
    (unless (t3-shell-agent-goal session) (user-error "This thread's agent has no goal"))
    (unless (t3-shell-agent-goal-can-p session change)
      (user-error (if (eq change 'canClear) "This provider cannot clear its goal" "This goal cannot be resumed now")))
    (t3-shell-session-call session "send" `((text . ,command)))))

;;;###autoload
(defun t3-shell-goal-resume ()
  "Let this thread's agent work on its goal again."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (t3-shell-agent--change-goal 'canResume "/goal resume"))

;;;###autoload
(defun t3-shell-goal-clear ()
  "Drop the goal of this thread's agent."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (t3-shell-agent--change-goal 'canClear "/goal clear"))

(provide 't3-shell-agent)
;;; t3-shell-agent.el ends here
