;;; t3-shell-agent.el --- The goal and session of a thread's agent -*- lexical-binding: t; -*-

;;; Commentary:

;; What T3 lets you do with a thread's agent besides sending it prompts.  Its
;; goal, which /goal sets in the providers that have one, shows as a notice with
;; the changes the provider takes.  A turn that was stopped shows one too, and the
;; empty prompt then resumes it, as the web client's composer does.  Restarting
;; the agent makes it read new skills, plugins and MCP servers.

;;; Code:

(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-ui)
(require 't3-shell-sending)

(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell-rerender "t3-shell" (&optional interactive))
(declare-function t3-shell--context-viewport-draft-p "t3-shell" (shell))
(declare-function t3-shell-compose-forget-commands "t3-shell-compose" (session))
(declare-function t3-shell-lifecycle-check-rewind "t3-shell-lifecycle")
(declare-function t3-shell-limit--state "t3-shell-limit" (session))
(defvar t3-shell--input-start)
(defvar t3-shell-compose--files)
(defvar t3-shell-compose--editing)
(defvar t3-shell-compose--fresh)
(defvar t3-shell-compose--opening-edit)
(defvar t3-shell-compose--history)
(defvar t3-shell-compose--sending)
(declare-function t3-shell-workspace-missing "t3-shell-workspace")
(declare-function t3-shell-workspace-changing-p "t3-shell-workspace")
(declare-function t3-shell-workspace-check-folder "t3-shell-workspace")
(declare-function t3-shell-workspace-branch-change "t3-shell-workspace")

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
    (t3-shell-workspace-check-folder session)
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

;;;; Resuming a stopped turn

(defvar t3-shell-agent--resuming (make-hash-table :test #'eq :weakness 'key)
  "Maps a session to the stopped run that a request of ours resumes.
The run stays the resumable one until T3 reports the turn that continues it.")

(defun t3-shell-agent-resumable-run (session)
  "The id of the stopped run that T3 would continue in SESSION now, or nil.
There is none while a prompt is on its way: that starts the next turn."
  (when-let* ((run (t3-shell-string (alist-get 'resumableRunId (t3-shell-session-projection session)))))
    (and (not (equal run (gethash session t3-shell-agent--resuming)))
         (not (t3-shell-sending-p session))
         (eq (t3-shell-env-state (t3-shell-session-env session)) 'connected)
         run)))

(defun t3-shell-agent-resume-shown-p (session)
  "Non-nil while SESSION shows the notice of a stopped turn.
A usage limit that resets has a notice with its own way to resume."
  (and (t3-shell-agent-resumable-run session)
       ;; A missing folder has its own notice.
       (not (t3-shell-workspace-missing session))
       (not (plist-get (t3-shell-limit--state session) :schedule))))

(defun t3-shell-agent-resume-block (session)
  "The notice of a stopped turn in SESSION, or nil."
  (when (t3-shell-agent-resume-shown-p session)
    (concat (t3-shell-ui--indent
             (concat (propertize "⏹ This turn stopped before it was done" 'face 't3-shell-dim) "  "
                     (t3-shell-ui-button "Resume turn" #'t3-shell-resume-turn "Let the agent go on where it stopped")))
            "\n\n")))

(defun t3-shell-agent--nothing-to-send-p (shell)
  "Non-nil when neither SHELL nor its viewport holds or sends a prompt."
  (and (buffer-live-p shell)
       (with-current-buffer shell
         (and (save-restriction (widen) (= t3-shell--input-start (point-max)))
              (not (or t3-shell-compose--files t3-shell-compose--history t3-shell-compose--editing
                       t3-shell-compose--opening-edit t3-shell-compose--fresh))
              (zerop t3-shell-compose--sending)
              (not (t3-shell--context-viewport-draft-p shell))))))

(defun t3-shell-agent-empty-prompt-resumes-p (session)
  "Non-nil when submitting the empty prompt here resumes SESSION's turn.
The shell and its viewport share one prompt, so neither may hold any."
  (and session (t3-shell-agent-resume-shown-p session)
       (not (t3-shell-workspace-changing-p session))
       ;; The thread itself says so: its row can be a moment behind after a stop.
       (not (t3-shell-agent--running-p session))
       (t3-shell-agent--nothing-to-send-p (t3-shell-session-buffer session))))

(defun t3-shell-agent--resume-failed (session run)
  "Offer to resume RUN of SESSION again; a later run has its own request."
  (when (equal run (gethash session t3-shell-agent--resuming))
    (remhash session t3-shell-agent--resuming)
    (t3-shell--emit "notices-changed" session)))

;;;###autoload
(defun t3-shell-resume-turn ()
  "Let this thread's agent go on with the turn that was stopped.
Prompts held in the queue behind it follow."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let* ((session (or (t3-shell-current-session) (user-error "Not in a T3 thread")))
         (run (or (t3-shell-agent-resumable-run session) (user-error "This thread has no stopped turn to resume"))))
    ;; The shell knows of the rewind, also when a viewport asks.
    (when (buffer-live-p (t3-shell-session-buffer session))
      (with-current-buffer (t3-shell-session-buffer session) (t3-shell-lifecycle-check-rewind)))
    (t3-shell-workspace-check-folder session)
    (puthash session run t3-shell-agent--resuming)
    (condition-case err
        (t3-shell-session-call
         session "resume-turn"
         ;; It goes on in the checkout and with the model that show now, like a prompt.
         `((runId . ,run)
           ,@(let ((stored (alist-get 'modelSelection (t3-shell-session-thread session)))
                   (shown (car (t3-shell--settings session))))
               (and stored (not (equal stored shown)) `((modelSelection . ,(t3-shell--json-selection shown)))))
           ,@(when-let* ((change (t3-shell-workspace-branch-change session))) `((branch . ,(cdr change)))))
         (lambda (_result failure)
           (when failure
             (message "T3: %s" failure)
             (t3-shell-agent--resume-failed session run))))
      ((error quit) (t3-shell-agent--resume-failed session run) (signal (car err) (cdr err))))
    (t3-shell--emit "notices-changed" session)))

;;;; Restarting the agent

(defun t3-shell-agent--running-p (session)
  "The ids of the runs at work in SESSION's open thread, or nil."
  (seq-keep (lambda (run) (and (member (alist-get 'status run) '("preparing" "starting" "running" "waiting"))
                               (alist-get 'id run)))
            (alist-get 'runs (t3-shell-session-projection session))))

(defun t3-shell-agent--working-p (session)
  "Non-nil when SESSION's agent has work that a restart would stop."
  (or (memq (t3-shell-session-status session) '(working blocked background))
      ;; The thread can say so before its row does.
      (t3-shell-agent--running-p session)))

;;;###autoload
(defun t3-shell-restart-agent ()
  "Restart this thread's agent with your next prompt; the conversation stays.
A new agent session reads new skills, plugins and MCP servers.  Ask first
when the agent is at work: that would stop."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let* ((session (or (t3-shell-current-session) (user-error "Not in a T3 thread")))
         (busy (progn (t3-shell--require-thread-id session) (t3-shell-agent--working-p session)))
         (runs (t3-shell-agent--running-p session)))
    (when (and busy (not (y-or-n-p "The agent is at work; restarting stops that.  Restart it? ")))
      (user-error "Cancelled"))
    (t3-shell-session-call
     session "restart-agent" (and runs `((runs . ,(vconcat runs))))
     (lambda (result failure)
       (if failure (message "T3: %s" failure)
         (t3-shell-compose-forget-commands session)
         (message (if (t3-shell-truthy (alist-get 'refreshed result))
                      "The agent restarts with your next prompt; this conversation stays"
                    "The agent restarts with your next prompt, but T3 could not read its skills again")))))))

(provide 't3-shell-agent)
;;; t3-shell-agent.el ends here
