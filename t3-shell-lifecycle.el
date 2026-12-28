;;; t3-shell-lifecycle.el --- Thread lifecycle commands for T3 Shell -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is not part of GNU Emacs.

;;; Commentary:

;; What you do to a thread rather than in it: fork a response, open side chats and merge
;; forks back, rename, archive, delete, rewind to an earlier prompt, copy its link, and start
;; drafts in a new worktree or with no project.  Every command acts on the shell's own thread
;; on its own environment, and every new thread opens in its own shell.
;;
;; Keys live under `C-c C-x' in `t3-shell-mode' (see `t3-shell-thread-map').

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell-util)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-compose)
(require 't3-shell-diff)

(autoload 't3-shell-review-work "t3-shell-review" nil t)
(declare-function t3-shell-open-thread "t3-shell")
(declare-function t3-shell-new "t3-shell")
(declare-function t3-shell-rerender "t3-shell")
(declare-function t3-shell--input "t3-shell")
(declare-function t3-shell--settings "t3-shell")
(declare-function t3-shell--json-selection "t3-shell")
(declare-function t3-shell--rename "t3-shell")
(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell-workspace-choose-branch "t3-shell-workspace")
(declare-function t3-shell-workspace-create-branch "t3-shell-workspace")
(declare-function t3-shell-workspace-read-branch "t3-shell-workspace")
(declare-function t3-shell-workspace-check-folder "t3-shell-workspace")
(declare-function t3-shell-workspace-move-to-project "t3-shell-workspace")
(declare-function t3-shell-workspace--row "t3-shell-workspace")
(declare-function t3-shell-retarget-draft "t3-shell")
(declare-function t3-shell-read-checkout "t3-shell")
(declare-function t3-shell-checkouts "t3-shell")
(declare-function t3-shell--session-checkout "t3-shell")
(declare-function t3-shell--destination-place "t3-shell")
(declare-function t3-shell-sidebar--forward-plan "t3-shell-sidebar")
(declare-function t3-shell-sidebar--show-neighbour "t3-shell-sidebar")
(declare-function t3-shell-sidebar--go-forward "t3-shell-sidebar")
(declare-function t3-shell-sidebar-settle "t3-shell-sidebar")
(declare-function t3-shell-sidebar-snooze "t3-shell-sidebar")
(declare-function t3-shell-sidebar-pin "t3-shell-sidebar")
(declare-function t3-shell-sidebar-mark-unread "t3-shell-sidebar")
(declare-function t3-shell-sidebar-auto-settle "t3-shell-sidebar")
(declare-function t3-shell-sidebar-archive "t3-shell-sidebar")
(declare-function t3-shell-sidebar--undo "t3-shell-sidebar")
(declare-function t3-shell-sidebar-group-threads "t3-shell-groups")
(defvar t3-shell-sidebar--menu-entry)
(defvar t3-shell--session)
(defvar t3-shell--input-start)
(defvar t3-shell--launch-options)
(defvar t3-shell-viewport--session)
(defvar t3-shell-viewport--compose-snapshot)

;;;; Helpers

(declare-function t3-shell-links-copy-thread-link "t3-shell-links")
(declare-function t3-shell-links--input-chips "t3-shell-links")
(declare-function t3-shell-viewport-buffer "t3-shell-viewport")
(declare-function t3-shell-viewport--enter-compose "t3-shell-viewport")
(defun t3-shell-lifecycle--session ()
  "This shell's or viewport's session; signal a `user-error' elsewhere."
  (or (and (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
           (bound-and-true-p t3-shell-viewport--session))
      t3-shell--session
      (t3-shell--need-shell)))

(defun t3-shell-lifecycle--live-session ()
  (let ((session (t3-shell-lifecycle--session)))
    (t3-shell--require-thread-id session)
    (t3-shell-session-check-owner session)
    session))

(defvar t3-shell-row-override nil
  "When non-nil, the row `t3-shell-row-at-point' returns.
The viewport binds it while it runs a page's button in the shell buffer,
whose point is not on that row.")

(defun t3-shell-row-at-point ()
  "The visible turn row (sourceThreadId, sourceItemId, item) at or before point."
  (or t3-shell-row-override
      (get-text-property (point) 't3-shell-row)
      (when-let* ((pos (previous-single-property-change (point) 't3-shell-row)))
        (or (get-text-property pos 't3-shell-row)
            (and (> pos (point-min)) (get-text-property (1- pos) 't3-shell-row))))))

(defun t3-shell-lifecycle--open-result (session)
  "A callback that opens the result's thread in its own shell.
The shell is on SESSION's environment."
  (lambda (result failure)
    (if failure (message "T3: %s" failure)
      (when-let* ((id (alist-get 'threadId result)))
        (t3-shell-open-thread (t3-shell-session-env session) id t)))))

(defun t3-shell-lifecycle--completed-response-p (row)
  (let ((item (alist-get 'item row)))
    (and (alist-get 'sourceThreadId row) (alist-get 'sourceItemId row)
         (equal (alist-get 'type item) "assistant_message")
         (equal (alist-get 'status item) "completed")
         (alist-get 'runId item))))

;;;; Fork, side chats, merge back

(defun t3-shell-fork-at-point ()
  "Fork the completed response at point into a new thread and open it."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((session (t3-shell-lifecycle--live-session))
        (row (t3-shell-row-at-point)))
    (unless (t3-shell-lifecycle--completed-response-p row)
      (user-error "Move to a completed response to fork"))
    (t3-shell-lifecycle--fork session row)))

(defun t3-shell-fork ()
  "Fork this thread at its latest completed response and open the fork."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         (rows (append (alist-get 'visibleTurnItems (t3-shell-session-projection session)) nil))
         (row (seq-find #'t3-shell-lifecycle--completed-response-p (reverse rows))))
    (unless row (user-error "No completed response to fork yet"))
    (t3-shell-lifecycle--fork session row)))

(defun t3-shell-lifecycle--fork (session row)
  (t3-shell-session-call session "fork-response"
                         `((sourceThreadId . ,(alist-get 'sourceThreadId row))
                           (sourceItemId . ,(alist-get 'sourceItemId row)))
                         (t3-shell-lifecycle--open-result session)))

(defun t3-shell-lifecycle--take-selection ()
  "Deactivate the region of the selected window and return its text, or nil.
A viewport runs commands in its shell, so the current buffer is not enough.
Selected prompt text does not count."
  (with-current-buffer (window-buffer)
    (when (and (use-region-p)
               (or (null t3-shell--input-start) (< (region-beginning) t3-shell--input-start)))
      (prog1 (string-trim (buffer-substring-no-properties (region-beginning) (region-end)))
        (deactivate-mark)))))

(defun t3-shell-side-chat (&optional text)
  "Ask a side question about this thread in a new side-chat shell.
With TEXT, send it at once; interactively, open an unsent side-chat draft,
which quotes the selected text."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((session (t3-shell-lifecycle--live-session)))
    (when-let* ((reason (t3-shell-lifecycle-side-refusal session))) (user-error "Side chat not started: %s" reason))
    (if text
        (t3-shell-session-call session "side-chat-create" `((text . ,text)) (t3-shell-lifecycle--open-result session))
      (pcase-let* ((`(,model ,runtime ,interaction) (t3-shell--settings session))
                   (selection (t3-shell-lifecycle--take-selection))
                   (shell (t3-shell-new (t3-shell-session-env session) (t3-shell-session-project-id session)
                                        (list :side-parent (t3-shell-session-thread-id session)
                                              :model-selection model :runtime-mode runtime
                                              :interaction-mode interaction))))
        (when (t3-shell-string selection)
          (with-current-buffer shell
            (t3-shell--set-input (concat (replace-regexp-in-string "^" "> " selection) "\n\n"))))
        (t3-shell--display-buffer shell)
        shell))))

(defun t3-shell-lifecycle-side-refusal (session)
  "Why SESSION cannot start a side chat now, or nil.
Stock's `sideChatDisabledReason': a side chat cannot start another, and a
draft has no conversation to ask about until its first message."
  (cond ((or (plist-get (t3-shell-session-draft session) :side-parent)
             (t3-shell-truthy (alist-get 'sideChat (alist-get 'lineage (t3-shell-session-thread session)))))
         "Side chats cannot start side chats.")
        ((not (t3-shell-session-thread-id session)) "Side chats start after the first message.")))

(defun t3-shell-lifecycle-check-side-command (session text)
  "Refuse TEXT when it is /side or /btw and SESSION cannot start a side chat.
Signals a `user-error' naming the reason, as stock's \"Side chat not started\"
toast does; nothing is sent and the prompt stays."
  (when-let* (((t3-shell-compose-side-question text))
              (reason (t3-shell-lifecycle-side-refusal session)))
    (user-error "Side chat not started: %s" reason)))

(defun t3-shell-lifecycle-launch-side-chat (session composition callback)
  "Create SESSION's side chat from COMPOSITION; CALLBACK gets (RESULT FAILURE)."
  (let* ((parent (plist-get (t3-shell-session-draft session) :side-parent))
         (parent-session (t3-shell-find-session (t3-shell-session-env session) parent)))
    (if (not (and parent-session (t3-shell-session-live-p parent-session)))
        (funcall callback nil "Open the parent thread again to start this side chat")
      (t3-shell-request (t3-shell-session-env session) "side-chat-create"
                        `((threadId . ,parent) (text . ,(plist-get composition :text))
                          ,@(t3-shell-lifecycle--changed-settings session parent-session)
                          ,@(t3-shell-compose-params composition))
                        callback))))

(defun t3-shell-lifecycle--changed-settings (session parent)
  "SESSION's settings that differ from PARENT's, which a side chat starts with."
  (cl-loop for key in '(modelSelection runtimeMode interactionMode)
           for value in (t3-shell--settings session)
           for inherited in (t3-shell--settings parent)
           for json = (if (consp value) (t3-shell--json-selection value) value)
           when (and value (not (equal json (if (consp inherited) (t3-shell--json-selection inherited) inherited))))
           collect (cons key json)))

(defun t3-shell-side-chats ()
  "Open one of this thread's side chats."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((session (t3-shell-lifecycle--live-session)))
    (t3-shell-session-call
     session "side-chat-list" nil
     (lambda (rows failure)
       (cond (failure (message "T3: %s" failure))
             ((null rows) (message "No side chats on this thread"))
             (t (t3-shell--continue-later
                 (lambda ()
                   (let* ((choices (mapcar (lambda (row) (cons (format "%s  %s" (alist-get 'title row)
                                                                       (propertize (alist-get 'threadId row) 'face 't3-shell-dim))
                                                               (alist-get 'threadId row)))
                                           rows))
                          (id (cdr (assoc (t3-shell-read-choice "Side chat: " choices) choices))))
                     (t3-shell-open-thread (t3-shell-session-check-server session) id t))))))))))

(defun t3-shell-parent ()
  "Open the thread this side chat, subagent or fork came from.
For a delegated task, open the thread on another server that delegated it."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         (env (t3-shell-session-env session))
         (thread (t3-shell-session-thread session))
         (parent (t3-shell-string (alist-get 'parentThreadId (alist-get 'lineage thread)))))
    (unless parent
      (pcase (t3-shell-row-delegator env thread)
        (`(nil ,_ ,title) (user-error "Delegated from %s, on a server not connected here" (or title "a thread")))
        (`(,delegator ,id ,_) (setq env delegator parent id))))
    (unless parent (user-error "This thread has no parent"))
    (t3-shell-open-thread env parent t)))

(defun t3-shell-merge-back ()
  "Send this fork's latest completed run to its source conversation.
This transfers conversation context, not Git commits or files."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((session (t3-shell-lifecycle--live-session)))
    (t3-shell-session-call session "merge-back" nil (t3-shell-lifecycle--open-result session))))

(defcustom t3-shell-summary-prompt
  "Summarize this conversation for the thread it came from: what was asked, what you found, and \
what that thread should act on. State facts and name files. Leave out any preamble."
  "Prompt with which `t3-shell-summarize-to-parent' asks a side chat for a summary.
A sentence that tells the agent where the side chat starts follows it."
  :type 'string :group 't3-shell)

(defvar-local t3-shell-lifecycle--summary-token nil
  "Subscription that waits for this shell's summary, or nil.")

(defun t3-shell-lifecycle--summary-request (session)
  "The request for a summary of SESSION's own part of its conversation.
The agent also has the history copied from the source, and would report the
source's work as this thread's."
  (let* ((projection (t3-shell-session-projection session))
         (history (t3-shell-session-history session))
         ;; With history still to load, the oldest message here is not the first.
         (first (unless (or (t3-shell-truthy (alist-get 'hasMoreHistory history)) (alist-get 'historyCursor history))
                  (seq-find (lambda (row) (and (member (alist-get 'visibility row) '(nil "local"))
                                               (equal "user_message" (t3-shell-get row 'item 'type))))
                            (alist-get 'visibleTurnItems projection))))
         (text (t3-shell--one-line (t3-shell-get first 'item 'text))))
    (concat t3-shell-summary-prompt "\n\nThis conversation began as a copy of the other thread. "
            (if (string-empty-p text) "Report only what happened after the copy was made"
              (format "Your part of it starts at the message \"%s\"" (truncate-string-to-width text 200 nil nil "…")))
            ". Everything before that is the other thread's own work, which it knows already: do not report it as yours.")))

(defun t3-shell-lifecycle--summary-heading (side title)
  "The line above a summary from the thread TITLE, a side chat if SIDE.
A side chat has the title \"Side chat\" until T3 names it."
  (cond ((not side) (format "From the fork \"%s\":" title))
        ((equal title "Side chat") "From the side chat:")
        (t (format "From the side chat \"%s\":" title))))

(defun t3-shell-summarize-to-parent ()
  "Ask this side chat or fork for a summary and put it in its source's draft.
Only the summary goes there, and you send it; `t3-shell-merge-back' gives the
source the whole latest run at once.  `t3-shell-summary-prompt' is the request."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         (shell (t3-shell-session-buffer session))
         (thread (t3-shell-session-thread session))
         (origin (alist-get 'forkedFrom thread))
         ;; The same source as `t3-shell-merge-back'.
         (parent (and (equal "fork" (t3-shell-get thread 'lineage 'relationshipToParent))
                      (t3-shell-string (if (equal "run" (alist-get 'type origin)) (alist-get 'threadId origin)
                                         (t3-shell-get thread 'lineage 'parentThreadId)))))
         (last (cl-loop for run in (append (alist-get 'runs (t3-shell-session-projection session)) nil)
                        maximize (or (alist-get 'ordinal run) 0))))
    (unless parent (user-error "Only a side chat or a fork has a source to summarize for"))
    (when (memq (t3-shell-session-status session) '(working blocked))
      (user-error "Wait until this thread has finished its turn"))
    (t3-shell-workspace-check-folder session)
    (with-current-buffer shell
      (when t3-shell-lifecycle--summary-token (user-error "A summary is already on its way"))
      (setq t3-shell-lifecycle--summary-token
            (t3-shell-subscribe-to
             :session session
             :on-event (lambda (event)
                         (pcase (plist-get event :event)
                           ((or "projection" "turn-complete")
                            (t3-shell-lifecycle--take-summary session parent (or last 0)))
                           ((or "clean-up" "thread-deleted") (t3-shell-lifecycle--end-summary shell)))))))
    (condition-case err
        (t3-shell-session-call session "send" `((text . ,(t3-shell-lifecycle--summary-request session)))
                               (lambda (_result failure)
                                 (if (not failure) (message "Summarizing for the source thread…")
                                   (t3-shell-lifecycle--end-summary shell)
                                   (message "T3: %s" failure))))
      ;; Refused before it was sent: the next answer here is no summary.
      (error (t3-shell-lifecycle--end-summary shell)
             (signal (car err) (cdr err))))))

(defun t3-shell-lifecycle--end-summary (shell)
  "Stop waiting for the summary of SHELL's thread."
  (when (buffer-live-p shell)
    (with-current-buffer shell
      (t3-shell-unsubscribe t3-shell-lifecycle--summary-token)
      (setq t3-shell-lifecycle--summary-token nil))))

(defun t3-shell-lifecycle--take-summary (session parent last)
  "Put SESSION's summary in the draft of thread PARENT once its run has ended.
The run is the first one after ordinal LAST; loaded history is before it."
  (when-let* ((projection (t3-shell-session-projection session))
              (run (seq-find (lambda (run) (> (or (alist-get 'ordinal run) 0) last))
                             (sort (append (alist-get 'runs projection) nil)
                                   :key (lambda (run) (or (alist-get 'ordinal run) 0)))))
              ((not (member (alist-get 'status run) t3-shell--live-statuses))))
    (t3-shell-lifecycle--end-summary (t3-shell-session-buffer session))
    (let ((text (cl-loop for row in (reverse (append (alist-get 'visibleTurnItems projection) nil))
                         for item = (alist-get 'item row)
                         when (and (equal (alist-get 'type item) "assistant_message")
                                   (equal (alist-get 'runId item) (alist-get 'id run)))
                         return (t3-shell-string (alist-get 'text item)))))
      (if (not (and text (equal "completed" (alist-get 'status run))))
          (message "No summary: the turn ended without one")
        ;; Not from this handler: showing a shell may read from the minibuffer.
        (t3-shell--continue-later #'t3-shell-lifecycle--deliver-summary session parent text)))))

(defun t3-shell-lifecycle--deliver-summary (session parent text)
  "Append summary TEXT of SESSION to the draft of thread PARENT.
Show that draft if the user is still at SESSION's thread or its viewport.
A draft that cannot take it now leaves the summary where it was written."
  (let* ((here (with-current-buffer (window-buffer)
                 (and (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
                      (eq session (t3-shell-current-session)))))
         (shell (t3-shell-open-thread (t3-shell-session-env session) parent)))
    (condition-case err
        (t3-shell--stage-text shell (format "%s\n\n%s\n"
                                            (t3-shell-lifecycle--summary-heading
                                             (t3-shell-truthy (t3-shell-get (t3-shell-session-thread session) 'lineage 'sideChat))
                                             (t3-shell-session-title session))
                                            (string-trim text))
                              nil nil here)
      (user-error (user-error "The summary stays in \"%s\": %s"
                              (t3-shell-session-title session) (error-message-string err))))
    (if (not here) (message "The summary is in the draft of %s" (buffer-name shell))
      (message "The summary is in this draft; nothing was sent"))))

;;;; Title, archive, delete

(defun t3-shell-confirm-delete-threads (titles)
  "Ask whether to delete the threads named TITLES for good; non-nil means yes.
The sidebar and the shell ask with the same words."
  (yes-or-no-p (if (cdr titles)
                   (format "Delete %d threads? This permanently clears conversation history for these threads. "
                           (length titles))
                 (format "Delete thread \"%s\"? This permanently clears conversation history for this thread. "
                         (car titles)))))

(defun t3-shell-confirm-delete-worktree (title path)
  "Ask whether the worktree at PATH, used only by thread TITLE, goes too."
  (yes-or-no-p (format "\"%s\" is the only thread linked to this worktree: %s. Delete the worktree too? "
                       title path)))

(defun t3-shell-rename (title)
  "Rename this thread to TITLE."
  (interactive (list (read-string "Title: " (t3-shell-session-title (t3-shell-lifecycle--live-session))))
               t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (when (string-blank-p title) (user-error "A title cannot be empty"))
  (t3-shell-session-call (t3-shell-lifecycle--live-session) "thread-organize" `((action . "rename") (title . ,title))
                         (lambda (_r failure) (when failure (message "T3: %s" failure)))))

(defun t3-shell-regenerate-title ()
  "Ask T3 to write a new title for this thread."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-session-call (t3-shell-lifecycle--live-session) "thread-organize" '((action . "regenerate-title"))
                         (lambda (_r failure) (if failure (message "T3: %s" failure) (message "T3 is retitling the thread")))))

(defun t3-shell-organize-thread (env id command &rest args)
  "Call sidebar COMMAND with ARGS on thread ID of ENV, whatever is marked there."
  (require 't3-shell-sidebar)
  (let ((t3-shell-sidebar--menu-entry
         (cons env (or (t3-shell-row env id)
                       (let ((session (t3-shell-find-session env id)))
                         `((id . ,id) (shelf . ,(and session (t3-shell-session-shelf session)))
                           (title . ,(and session (t3-shell-session-title session)))
                           (projectId . ,(and session (t3-shell-session-project-id session)))))))))
    (apply command args)))

(defun t3-shell-lifecycle--organize (command)
  "Call sidebar COMMAND on the thread of this shell or viewport."
  (let ((session (t3-shell-lifecycle--live-session)))
    (t3-shell-session-check-server session)
    (t3-shell-organize-thread (t3-shell-session-env session) (t3-shell-session-thread-id session) command)))

;;;###autoload
(defun t3-shell-next-thread ()
  "Show the next open thread in the sidebar's order, in this window.
Settled and snoozed threads are left out.  After the last one comes the first."
  (interactive)
  (require 't3-shell-sidebar)
  (t3-shell-sidebar--show-neighbour nil))

;;;###autoload
(defun t3-shell-previous-thread ()
  "Show the open thread before this one, as `t3-shell-next-thread' does."
  (interactive)
  (require 't3-shell-sidebar)
  (t3-shell-sidebar--show-neighbour t))

(defun t3-shell-settle ()
  "Settle this thread and show the next one, or un-settle it when it is settled."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-lifecycle--organize #'t3-shell-sidebar-settle))

(defun t3-shell-snooze ()
  "Snooze this thread and show the next one, or wake it when it is snoozed."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-lifecycle--organize #'t3-shell-sidebar-snooze))

(defun t3-shell-pin ()
  "Pin this thread, or unpin it when it is pinned."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-lifecycle--organize #'t3-shell-sidebar-pin))

(defun t3-shell-mark-unread ()
  "Mark this thread unread; it stays so until you leave it and come back."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-lifecycle--organize #'t3-shell-sidebar-mark-unread))

(defun t3-shell-set-thread-group ()
  "Add this thread to a named group, or move it to another."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-lifecycle--organize #'t3-shell-sidebar-group-threads))

(defun t3-shell-set-auto-settle ()
  "Choose whether this thread settles by itself."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-lifecycle--organize #'t3-shell-sidebar-auto-settle))

(defun t3-shell-archive ()
  "Archive this thread and show the next one in its project.
\\[t3-shell-undo] brings it back for a few seconds, and from the archived thread
itself at any time."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-lifecycle--organize #'t3-shell-sidebar-archive))

(defun t3-shell-undo ()
  "Unarchive this thread if it is archived; else undo the last thread action.
That is the settle, snooze, unpin or archive you did in the last few seconds,
usually on the thread before this one."
  (interactive)
  (require 't3-shell-sidebar)
  (if (t3-shell-lifecycle-archived-p (ignore-errors (t3-shell-lifecycle--session)))
      (t3-shell-unarchive)
    (t3-shell-sidebar--undo)))

;;;###autoload
(defun t3-shell-undo-last ()
  "Undo the settle, snooze, unpin or archive of the last few seconds.
Unlike \\[t3-shell-undo], do so in an archived thread too."
  (interactive)
  (require 't3-shell-sidebar)
  (t3-shell-sidebar--undo))

(defun t3-shell-lifecycle-archived-p (session)
  "Whether SESSION's thread is archived."
  (and session (t3-shell-string (alist-get 'archivedAt (t3-shell-session-thread session)))))

(defun t3-shell-unarchive ()
  "Unarchive this thread."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((session (t3-shell-lifecycle--live-session)))
    (t3-shell-session-call session "thread-organize" '((action . "restore"))
                           (lambda (_r failure)
                             (if failure (message "T3: %s" failure)
                               (message "Unarchived “%s”" (t3-shell-session-title session)))))))

(defun t3-shell-delete ()
  "Delete this thread after confirmation; offer to remove a worktree only it used.
Then show the next thread in its project."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         (buffer (t3-shell-session-buffer session))
         (entry (cons (t3-shell-session-env session)
                      `((serverId . ,(t3-shell-session-env-id session))
                        (id . ,(t3-shell-session-thread-id session)) (projectId . ,(t3-shell-session-project-id session))))))
    (require 't3-shell-sidebar)
    (unless (t3-shell-confirm-delete-threads (list (t3-shell-session-title session)))
      (user-error "Not deleted"))
    (let* ((plan (t3-shell-sidebar--forward-plan "delete" (list entry)))
           (delete (lambda (path)
                    (t3-shell-session-call
                     session "thread-organize" `((action . "delete") ,@(and path `((worktreePath . ,path))))
                     (lambda (result failure)
                       (if failure (message "T3: %s" failure)
                         (when-let* ((warning (alist-get 'warning result))) (message "T3: %s" warning))
                         (t3-shell-sidebar--go-forward plan (list entry))
                         (when (buffer-live-p buffer)
                           ;; The server already dropped the thread; do not send close for it.
                           (setf (t3-shell-session-thread-id session) nil)
                           (kill-buffer buffer))))))))
      (if (not (alist-get 'worktreePath (t3-shell-session-thread session)))
          (funcall delete nil)
        (t3-shell-session-call
         session "thread-delete-worktree" nil
         (lambda (path failure)
           (if failure (message "T3: %s" failure)
             (t3-shell--continue-later
              (lambda ()
                (funcall delete
                         (and (stringp path)
                              (t3-shell-confirm-delete-worktree (t3-shell-session-title session) path)
                              path)))))))))))

;;;; Rewind

(defvar-local t3-shell-lifecycle--rewind-pending nil
  "Non-nil while the helper is committing a rewind in this shell.")

(defun t3-shell-lifecycle-check-rewind ()
  "Refuse submissions while a rewind is awaiting confirmation."
  (when t3-shell-lifecycle--rewind-pending
    (user-error "Rewind in progress. Your prompt is unsent; wait for confirmation")))

(defun t3-shell-lifecycle-recalled-text (text records &optional workspace)
  "Restore reference properties in rewound TEXT using RECORDS and WORKSPACE.
Mentions become editable @path tokens, as if chosen by completion.  Thread
and response chips retain the original references for permission checks on send."
  (let* ((links (seq-filter (lambda (r) (member (alist-get 'kind r) '("thread" "response"))) records))
         (result (if links (propertize text 't3-shell-links-records links
                                       'rear-nonsticky '(t3-shell-links-records)) text)))
    (if (not workspace) result
      (with-temp-buffer
        (insert result)
        (goto-char (point-min))
        (while (re-search-forward "\\[[^][\n]*\\](t3-context://v1/mention/\\([a-zA-Z0-9_-]+\\))" nil t)
          (let* ((id (match-string-no-properties 1))
                 (start (match-beginning 0))
                 (end (match-end 0))
                 (record (seq-find (lambda (r) (and (equal "mention" (alist-get 'kind r))
                                                    (equal id (alist-get 'contextId r)))) records))
                 (path (alist-get 'path record)))
            (when (stringp path)
              (delete-region start end)
              (insert (propertize (concat "@" path) 't3-shell-mention path 't3-shell-mention-cwd workspace
                                  'face 't3-shell-mention 'rear-nonsticky t)))))
        (buffer-string)))))

(defun t3-shell-rewind-at-point ()
  "Rewind the thread to before the prompt at point.
Put that prompt back in the input, which for a viewport is its compose page.
Asks whether to keep the workspace files or restore the recorded checkpoint."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         ;; The prompt returns to the shell's input first, even from a viewport.
         (buffer (t3-shell-session-buffer session))
         (viewport (cond ((derived-mode-p 't3-shell-viewport-view-mode) (current-buffer))
                         ;; Its keys run this in the shell, with the page's row.
                         (t3-shell-row-override (t3-shell-viewport-buffer buffer t))))
         (row (t3-shell-row-at-point))
         (params `((sourceItemId . ,(alist-get 'sourceItemId row)))))
    (unless (and row (equal (alist-get 'sourceThreadId row) (t3-shell-session-thread-id session))
                 (equal "user_message" (alist-get 'type (alist-get 'item row))))
      (user-error "Move to one of this thread's prompts to rewind"))
    (t3-shell-session-call
     session "rewind-plan" params
     (lambda (plan failure)
       (if failure (message "T3: %s" failure)
         (t3-shell--continue-later
          (lambda ()
            (when (buffer-live-p buffer)
              (with-current-buffer buffer
                (let* ((keep "Rewind and keep files")
                       (restore "Rewind and restore files")
                       (worktree (alist-get 'worktree plan))
                       (excerpt (truncate-string-to-width
                                 (string-trim (replace-regexp-in-string "[[:space:]]+" " "
                                                                        (or (t3-shell-get row 'item 'text) "")))
                                 64 nil nil "…"))
                       (choice (completing-read
                                (format "Rewind to before %s? This prompt and later turns leave this conversation. The prompt returns unsent.%s\nAction: "
                                        (if (string-empty-p excerpt) "this prompt" (format "“%s”" excerpt))
                                        (if worktree (format " Restoring %s also discards edits there." worktree)
                                          " Files stay as they are."))
                                (if worktree (list "Cancel" keep restore) (list "Cancel" keep)) nil t nil nil "Cancel")))
                  (when (member choice (list keep restore))
                    (t3-shell-lifecycle--rewind session params plan (equal choice restore) viewport))))))))))))

(defun t3-shell-lifecycle--rewind (session params plan restore &optional viewport)
  "Rewind SESSION to before the prompt of PARAMS and PLAN, and recover that prompt.
RESTORE also restores its files.  VIEWPORT, when it still shows the transcript
at the end, then shows the prompt on its compose page."
  (let* ((buffer (t3-shell-session-buffer session))
         (directory (t3-shell-compose--temp-dir-for "rewind-")))
    (t3-shell-lifecycle-check-rewind)
    (when t3-shell-compose--editing (user-error "Finish editing the queued prompt before rewinding"))
    (message "Preparing the original prompt before rewinding…")
    ;; A distinct method is intentional. An older helper must refuse before
    ;; performing any rollback; never fall back to its single-phase operation.
    (t3-shell-session-call
     session "rewind-prepare"
     (append params `((plan . ,plan) (restoreFiles . ,(if restore t :false))
                      (attachmentCount . ,(length t3-shell-compose--files)) (directory . ,directory)))
     (lambda (result failure)
       (cond
        (failure (message "T3: %s. Nothing was rewound.%s" (string-remove-suffix "." failure)
                          (if (string-match-p "[Uu]nknown helper method" failure)
                              " Update or rebuild the T3 Shell helper." "")))
        ((not (stringp (alist-get 'nonce result))) (message "T3: no prepared rewind; nothing was changed"))
        (t
         (let ((nonce (alist-get 'nonce result)) sent)
           (unwind-protect
               (when (buffer-live-p buffer)
                 (with-current-buffer buffer
                   (when (or t3-shell-compose--editing t3-shell-lifecycle--rewind-pending)
                     (user-error "The composer is busy. Nothing was rewound"))
                   (let* ((records (alist-get 'records result))
                          (text (t3-shell-lifecycle-recalled-text (or (alist-get 'text result) "") records
                                                                  (alist-get 'mentionWorkspace result)))
                          (inhibit-read-only t))
                     ;; Only request the destructive operation once its source is back
                     ;; in the composer. Append to anything typed while preparing.
                     (when records (require 't3-shell-links))
                     (dolist (file (alist-get 'files result))
                       (t3-shell-compose--stage (alist-get 'path file) t))
                     (unless (string-empty-p text)
                       (goto-char (point-max))
                       (unless (string-empty-p (t3-shell--input)) (insert "\n\n"))
                       (let ((start (point)))
                         (insert text)
                         (when records (t3-shell-links--input-chips start (point) records))))
                     (t3-shell-rerender)
                     ;; The helper may wait for a 30s dispatch acknowledgement, then
                     ;; up to 120s for both the thread and provider projection.
                     (let* ((t3-shell-request-timeout (max 165 t3-shell-request-timeout))
                            (done (lambda (result error)
                                    (when (buffer-live-p buffer)
                                      (with-current-buffer buffer (setq t3-shell-lifecycle--rewind-pending nil))
                                      (when (buffer-live-p viewport)
                                        (with-current-buffer viewport
                                          (when (derived-mode-p 't3-shell-viewport-view-mode)
                                            (t3-shell-viewport--enter-compose)
                                            (dolist (window (get-buffer-window-list nil nil t))
                                              (set-window-point window (point)))))))
                                    (if error
                                        (message "T3: %s. Prompt recovered. Inspect the thread before retrying." (string-remove-suffix "." error))
                                      (message "%s"
                                               (if-let* ((left (append (alist-get 'unrestored result) nil)))
                                                   (propertize
                                                    (format "Rewound, but %s had no snapshot from before these turns and kept the changes. The recovered prompt is unsent"
                                                            (string-join left ", "))
                                                    'face 'warning)
                                                 "Rewound; the recovered prompt is unsent"))))))
                       (setq t3-shell-lifecycle--rewind-pending t)
                       (condition-case err
                           (progn (t3-shell-session-call session "rewind-commit" `((nonce . ,nonce)) done)
                                  (setq sent t))
                         (error (funcall done nil (error-message-string err)) nil))))))
             ;; Staging may signal, the composer may be busy, or this shell may
             ;; have closed. Only abandon our nonce, never a newer prepare/commit.
             (unless sent
               (ignore-errors
                 (t3-shell-session-call session "rewind-cancel" `((nonce . ,nonce)) #'ignore)))))))))))


;;;; New drafts: worktree and scratch

;;;###autoload
(defun t3-shell-new-worktree (env project-id)
  "Open a new draft on ENV in PROJECT-ID that will run in a new worktree.
The worktree branches off a chosen branch.  Interactively, it is in the
project you are in, or in one you choose."
  (interactive (let ((target (or (when-let* (((require 't3-shell))
                                             (here (t3-shell--session-checkout)) ((cdr here))) here)
                                 (t3-shell-read-checkout "New worktree in: " (t3-shell-checkouts)))))
                 (list (car target) (cdr target))))
  (t3-shell-new env project-id
                (list :workspace-strategy (t3-shell-lifecycle--read-worktree-strategy env project-id))
                t))

(defun t3-shell-lifecycle--worktree (base options)
  "A new worktree from BASE with the project's launch OPTIONS."
  `((type . "worktree") (baseRef . ,base)
    (startFromOrigin . ,(or (t3-shell-get options 'defaults 'startFromOrigin) :false))))

(defun t3-shell-lifecycle-draft-strategy (session &optional options)
  "The checkout chosen for SESSION, or its default from launch OPTIONS.
Use the same base as the helper's launch when the project prefers worktrees."
  (let ((draft (t3-shell-session-draft session))
        (shell (t3-shell-session-buffer session)))
    (or (plist-get draft :workspace-strategy)
        (when-let* (((not (or (t3-shell-session-thread-id session) (plist-get draft :side-parent))))
                    (options (or options (and (buffer-live-p shell) (buffer-local-value 't3-shell--launch-options shell))))
                    ((t3-shell-truthy (alist-get 'isRepo options)))
                    ((equal "worktree" (t3-shell-get options 'defaults 'workspaceMode)))
                    (refs (alist-get 'refs options))
                    (base (or (seq-find (lambda (ref) (t3-shell-truthy (alist-get 'current ref))) refs)
                              (seq-find (lambda (ref) (t3-shell-truthy (alist-get 'isDefault ref))) refs)))
                    (name (alist-get 'name base)))
          (t3-shell-lifecycle--worktree name options)))))

(defun t3-shell-lifecycle--read-worktree-strategy (env project-id)
  "Read a base branch of PROJECT-ID on ENV; return a new-worktree strategy."
  (let* ((id (t3-shell-env-id env))
         (options (t3-shell-request-sync env "launch-options" `((projectId . ,project-id)) 20))
         (refs (alist-get 'refs options))
         (branches (seq-remove (lambda (ref) (t3-shell-truthy (alist-get 'isRemote ref))) (append refs nil)))
         (default (alist-get 'name (or (seq-find (lambda (r) (t3-shell-truthy (alist-get 'current r))) branches)
                                       (car branches))))
         (base (progn (unless branches (user-error "T3 lists no local branches for this project"))
                      (completing-read (format-prompt "Base branch" default)
                                       (mapcar (lambda (r) (alist-get 'name r)) branches) nil t nil nil default))))
    (unless (equal id (t3-shell-env-id env))
      (user-error "The selected server changed. Choose the project again"))
    (t3-shell-lifecycle--worktree base options)))

(defun t3-shell-new-scratch (env)
  "Open a new draft on ENV with no project; T3 gives it a scratch workspace."
  (declare (obsolete t3-shell-new-thread "0.4.0"))
  (interactive (list (t3-shell-read-context-environment "Scratch thread on: " current-prefix-arg t)))
  (t3-shell-new env nil nil t))

;;;; Checkpoint patch

(defun t3-shell-lifecycle--row-source (session row)
  "ROW's thread: the shell's own, or the parent a fork shows rows from."
  (or (alist-get 'sourceThreadId row) (t3-shell-session-thread-id session)))

(defun t3-shell-checkpoint-patch (&optional ignore-whitespace callback path)
  "Show the file changes T3 recorded for the run of the response at point.
With a prefix argument (IGNORE-WHITESPACE), hide whitespace changes in it.
CALLBACK, when given, receives (BUFFER FAILURE) instead of the buffer being
shown.  Start at PATH's changes, if given."
  (interactive "P" t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         (row (t3-shell-row-at-point))
         (run (alist-get 'runId (alist-get 'item row))))
    (unless (t3-shell-string run) (user-error "Move to a response of a run with recorded changes"))
    (t3-shell-lifecycle--checkpoint-diff session (t3-shell-lifecycle--row-source session row) run ignore-whitespace callback path)))

(defun t3-shell-lifecycle--checkpoint-diff (session source run &optional ignore-whitespace callback path)
  "Show the recorded diff of RUN from SOURCE in SESSION, at PATH if given."
  (t3-shell-diff-open
   (list 'checkpoint (t3-shell-env-url (t3-shell-session-env session)) (t3-shell-session-thread-id session))
   (format "*T3 Checkpoint · %s*" (t3-shell-session-title session)) session source
   (lambda (show)
     (t3-shell-request
      (t3-shell-session-env session) "checkpoint-diff"
      `((threadId . ,source) (runId . ,run)
        (openThreadId . ,(t3-shell-session-thread-id session))
        ,@(and (t3-shell-diff-ignore-whitespace-p) '((ignoreWhitespace . t))))
      (lambda (result failure)
        (let ((patch (or (alist-get 'diff result) "")))
          (funcall show patch
                   (format "Recorded changes · turn %s · %s" (alist-get 'toTurnCount result)
                           (pcase (t3-shell-diff-count patch)
                             (0 "no changes") (1 "1 changed file") (n (format "%d changed files" n))))
                   failure (alist-get 'folder result) (alist-get 'tests result))))))
   callback path :whitespace t :ignore-whitespace ignore-whitespace))

;;;; Plan export

(defconst t3-shell-plan-actions '("Copy to clipboard" "Download as markdown" "Save to workspace")
  "Stock's proposed-plan card actions.")

(defun t3-shell-export-plan (action &optional callback)
  "Copy, download or save the proposed plan at point as Markdown, by ACTION.
ACTION is one of `t3-shell-plan-actions'.  CALLBACK, when given, receives
\(RESULT FAILURE): the text, the local file or the saved workspace path."
  (interactive (let* ((session (t3-shell-lifecycle--live-session))
                      (row (t3-shell-lifecycle--plan-row))
                      (action (t3-shell-read-choice "Plan: " t3-shell-plan-actions)))
                 (unless (and (eq session (t3-shell-lifecycle--live-session))
                              (equal row (t3-shell-lifecycle--plan-row)))
                   (user-error "The plan changed.  Choose again"))
                 (list action))
               t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         (row (t3-shell-lifecycle--plan-row))
         (buffer (current-buffer))
         (done (lambda (value failure)
                 (cond (callback (funcall callback value failure))
                       (failure (message "T3: %s" failure))))))
    (t3-shell-request
     (t3-shell-session-env session) "plan-export"
     `((threadId . ,(t3-shell-lifecycle--row-source session row))
       (itemId . ,(alist-get 'id (alist-get 'item row)))
       (openThreadId . ,(t3-shell-session-thread-id session)))
     (lambda (result failure)
       (if failure (funcall done nil failure)
         ;; Prompts must not run inside the helper's process filter.
         (t3-shell--continue-later
          (lambda ()
            (condition-case err
                (with-current-buffer (if (buffer-live-p buffer) buffer (current-buffer))
                  (t3-shell-lifecycle--export-plan session action result done))
              (quit (funcall done nil "Cancelled"))
              (error (funcall done nil (error-message-string err)))))))))))

(defun t3-shell-lifecycle--plan-row ()
  (let ((row (t3-shell-row-at-point)))
    (unless (equal "proposed_plan" (alist-get 'type (alist-get 'item row)))
      (user-error "Move to a proposed plan"))
    row))

(defun t3-shell-lifecycle--export-plan (session action result done)
  (let ((contents (alist-get 'contents result))
        (filename (alist-get 'filename result)))
    (pcase action
      ("Copy to clipboard"
       (kill-new contents)
       (message "Copied the plan's Markdown")
       (funcall done contents nil))
      ("Download as markdown"
       (let* ((directory (if (file-remote-p default-directory) "~/" default-directory))
              (file (expand-file-name (read-file-name "Save plan to local file: " directory nil nil filename) directory))
              (coding-system-for-write 'utf-8-unix))
         (when (file-remote-p file) (user-error "Choose a local file"))
         (write-region contents nil file nil 'silent nil 'excl)
         (message "Saved the plan to %s" file)
         (funcall done file nil)))
      ("Save to workspace"
       (let ((path (read-string "Save plan in the thread's workspace (relative path): " filename)))
         (t3-shell-session-call session "save-plan-workspace" `((relativePath . ,path) (contents . ,contents))
                                (lambda (value failure)
                                  (unless failure (message "Saved the plan to the workspace: %s" (alist-get 'relativePath value)))
                                  (funcall done (and value (alist-get 'relativePath value)) failure)))))
      (_ (user-error "Unknown plan action %s" action)))))

;;;; Lineage rows

(defun t3-shell-open-row-thread ()
  "Open the other thread a fork or new-thread row at point names."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         (id (alist-get 'id (alist-get 'item (t3-shell-row-at-point))))
         ;; The row property keeps only ids; the full item is in the projection (paged rows too).
         (item (alist-get 'item (seq-find (lambda (row) (equal id (alist-get 'id (alist-get 'item row))))
                                          (alist-get 'visibleTurnItems (t3-shell-session-projection session))))))
    (unless (member (alist-get 'type item) '("fork" "thread_created"))
      (user-error "Move to a fork or new-thread row"))
    (t3-shell-open-thread (t3-shell-session-env session)
                          (or (t3-shell-lifecycle-row-target item (t3-shell-session-thread-id session))
                              (user-error "This row names no other thread"))
                          t)))

(defun t3-shell-lifecycle-row-target (item here)
  "The thread a fork or thread_created ITEM leads to from thread HERE, or nil.
In a fork its row leads back to the source; elsewhere to the new thread."
  (let* ((source (alist-get 'threadId (alist-get 'source item)))
         (target (alist-get 'targetThreadId item))
         (id (if (and (equal target here) (t3-shell-string source)) source target)))
    (and (t3-shell-string id) (not (equal id here)) id)))

;;;; Branches in drafts

(defun t3-shell-lifecycle-thread-strategy (thread)
  "The workspace strategy that runs a new draft where THREAD runs.
That is its branch, in its worktree."
  (let ((branch (t3-shell-string (alist-get 'branch thread)))
        (path (t3-shell-string (alist-get 'worktreePath thread))))
    (cond (path `((type . "existing_worktree") (worktreePath . ,path) ,@(and branch `((branch . ,branch)))))
          (branch `((type . "root") (branch . ,branch))))))

(defun t3-shell-new-on-branch ()
  "Open an unsent draft that runs on this thread's branch.
It runs in the thread's checkout or worktree."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-lifecycle--live-session))
         (thread (t3-shell-session-thread session))
         (strategy (or (t3-shell-lifecycle-thread-strategy thread) (user-error "This thread is not on a Git branch"))))
    (t3-shell-new (t3-shell-session-env session) (t3-shell-session-project-id session)
                  (list :workspace-strategy strategy) t)))

(defvar-local t3-shell-lifecycle--changing-ref nil
  "Non-nil in the shell while T3 is changing its draft's checkout.")

(defun t3-shell-lifecycle--draft-session (&optional before)
  "The draft whose checkout can change, still at BEFORE if given."
  (let ((session (t3-shell-lifecycle--movable-draft before)))
    (t3-shell-session-check-server session)
    (unless (plist-get (t3-shell-session-draft session) :project-id) (user-error "This draft has no project"))
    session))

(defun t3-shell-lifecycle-ref-label (ref)
  "A completion label for branch REF from draft-list-refs."
  (concat (alist-get 'name ref)
          (if (t3-shell-truthy (alist-get 'current ref)) " (current)" "")
          (if (t3-shell-truthy (alist-get 'isRemote ref)) " (remote)" "")
          (if-let* ((path (t3-shell-string (alist-get 'worktreePath ref)))) (concat " · " path) "")))

(defun t3-shell-lifecycle-strategy-after (strategy ref path)
  "The draft workspace STRATEGY after choosing REF.
It is checked out at PATH when PATH is non-nil. A planned new worktree only
takes REF as its base."
  (if (equal (alist-get 'type strategy) "worktree")
      (cons (cons 'baseRef ref) (assq-delete-all 'baseRef (copy-alist strategy)))
    (append `((type . ,(if path "existing_worktree" "root")) (branch . ,ref)) (and path `((worktreePath . ,path))))))

(defun t3-shell-lifecycle--set-strategy (session strategy)
  "Use STRATEGY for SESSION, clearing references to the previous checkout."
  (t3-shell-retarget-draft session (t3-shell-session-env session) (t3-shell-session-project-id session) strategy))

(defun t3-shell-lifecycle--change-ref (session method params callback)
  "Change SESSION's checkout with METHOD and PARAMS before allowing a launch.
Report a failure to CALLBACK if the draft moved before the reply."
  (let* ((shell (t3-shell-session-buffer session))
         (env (t3-shell-session-env session))
         (before (t3-shell-lifecycle--draft-checkout session)))
    (with-current-buffer shell (setq t3-shell-lifecycle--changing-ref t))
    (condition-case err
        (t3-shell-request
         env method params
         (lambda (result failure)
           (when (buffer-live-p shell)
             (with-current-buffer shell (setq t3-shell-lifecycle--changing-ref nil)))
           (if (and (buffer-live-p shell) (not (t3-shell-session-thread-id session))
                    (equal before (t3-shell-lifecycle--draft-checkout session)))
               (funcall callback result failure)
             (funcall callback nil "The draft's project or checkout changed meanwhile"))))
      ((error quit)
       (when (buffer-live-p shell)
         (with-current-buffer shell (setq t3-shell-lifecycle--changing-ref nil)))
       (signal (car err) (cdr err))))))

(defun t3-shell-lifecycle--switch-ref (session ref strategy done)
  "Have T3 put draft SESSION on REF, an entry of draft-list-refs.
STRATEGY is where it runs: REF is checked out there, or used from the
worktree that has it, or becomes the base of a planned new worktree.
DONE receives (NAME FAILURE)."
  (t3-shell-lifecycle--change-ref
   session "draft-switch-ref"
   `((projectId . ,(plist-get (t3-shell-session-draft session) :project-id)) (refName . ,(alist-get 'name ref))
     ,@(and (t3-shell-truthy (alist-get 'isRemote ref)) '((remote . t)))
     ,@(and (equal (alist-get 'type strategy) "worktree") '((base . t)))
     ,@(when-let* ((path (alist-get 'worktreePath strategy))) `((worktreePath . ,path)))
     ;; Mentions were searched in the current checkout; T3 refuses to move them elsewhere.
     ,@(and (> (t3-shell-lifecycle--mention-count session) 0) '((keepCheckout . t))))
   (lambda (result failure)
     (if failure (funcall done nil failure)
       (let ((name (alist-get 'refName result)))
         (t3-shell-lifecycle--set-strategy
          session (t3-shell-lifecycle-strategy-after strategy name (alist-get 'worktreePath result)))
         (funcall done name nil))))))

(defun t3-shell-set-checkout (&optional callback)
  "Choose where this draft or thread runs, from one list; nothing is sent.
The list holds the project checkout on its current branch, a new worktree,
which asks for its base branch, a new branch, which asks for its name, and
every branch: that one is checked out, or used from the worktree that has
it.  A started thread has only the branches: it changes worktrees between
turns.  CALLBACK, when given, receives (BRANCH FAILURE)."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (if (t3-shell-session-thread-id (t3-shell-current-session)) (t3-shell-workspace-choose-branch callback)
    (t3-shell-lifecycle--set-draft-checkout callback)))

(defun t3-shell-lifecycle--set-draft-checkout (callback)
  "Choose where this unsent draft runs; CALLBACK as in `t3-shell-set-checkout'."
  (let* ((session (t3-shell-lifecycle--draft-session))
         (env (t3-shell-session-env session))
         (project (plist-get (t3-shell-session-draft session) :project-id))
         (before (t3-shell-lifecycle--draft-checkout session))
         (options (t3-shell-request-sync env "launch-options" `((projectId . ,project)) 20))
         (strategy (t3-shell-lifecycle-draft-strategy session options))
         (type (alist-get 'type strategy))
         (refs (or (append (alist-get 'refs options) nil)
                   (user-error "T3 lists no branches for this project")))
         (branches (mapcar (lambda (ref) (cons (t3-shell-lifecycle-ref-label ref) ref)) refs))
         (current (seq-find (lambda (ref) (t3-shell-truthy (alist-get 'current ref))) refs))
         (label-of (lambda (name) (car (seq-find (lambda (c) (equal name (alist-get 'name (cdr c)))) branches))))
         (choices `((,(format "Project checkout%s" (if current (format ", on %s" (alist-get 'name current)) "")) . root)
                    ("New worktree…" . worktree)
                    ;; T3 names the branch of a planned worktree.
                    ,@(unless (equal type "worktree") '(("New branch…" . branch)))
                    ,@branches))
         (default (car (or (pcase type
                             ("worktree" (nth 1 choices))
                             ((guard (alist-get 'branch strategy)) (assoc (funcall label-of (alist-get 'branch strategy)) choices)))
                           (car choices))))
         (choice (cdr (assoc (t3-shell-read-choice (format-prompt "Run in" default)
                                                   (t3-shell-table-in-order choices) nil default)
                             choices)))
         (done (lambda (name failure)
                 (cond (callback (funcall callback name failure))
                       (failure (message "T3: %s" failure))
                       (t (t3-shell-lifecycle--destination-message session before))))))
    (t3-shell-lifecycle--draft-session before)
    (pcase choice
      ('root (t3-shell-retarget-draft session env project '((type . "root")))
             (funcall done (alist-get 'name current) nil))
      ('worktree
       (let* ((default (funcall label-of (or (alist-get 'baseRef strategy) (alist-get 'name current))))
              (base (cdr (assoc (t3-shell-read-choice (format-prompt "New worktree from" default)
                                                      (t3-shell-table-in-order branches) nil default)
                                branches))))
         (t3-shell-lifecycle--draft-session before)
         (t3-shell-lifecycle--switch-ref
          session base (t3-shell-lifecycle--worktree (alist-get 'name base) options) done)))
      ('branch (t3-shell-create-branch (t3-shell-lifecycle--read-branch) callback))
      ;; A draft in a worktree of its own switches branches there; a planned one gives way.
      (ref (t3-shell-lifecycle--switch-ref session ref (unless (equal type "worktree") strategy) done)))))

(define-obsolete-function-alias 't3-shell-choose-branch #'t3-shell-set-checkout "0.4.0")

(defun t3-shell-lifecycle--branchable-draft ()
  "The draft here that can get a new branch, or signal why not."
  (let ((session (t3-shell-lifecycle--draft-session)))
    (when (equal (alist-get 'type (t3-shell-lifecycle-draft-strategy session)) "worktree")
      (user-error "A new worktree gets its branch when it starts"))
    session))

(defun t3-shell-lifecycle--read-branch ()
  "Read a new branch name, refusing once a draft has moved."
  (if (t3-shell-session-thread-id (t3-shell-current-session))
      (t3-shell-workspace-read-branch (t3-shell-current-session))
    (let ((before (t3-shell-lifecycle--draft-checkout (t3-shell-lifecycle--branchable-draft))))
      (prog1 (read-string "New branch: ")
        (t3-shell-lifecycle--draft-session before)))))

(defun t3-shell-create-branch (name &optional callback)
  "Create branch NAME in this checkout and switch to it; nothing is sent.
CALLBACK, when given, receives (REF FAILURE)."
  (interactive (list (t3-shell-lifecycle--read-branch))
               t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (if (t3-shell-session-thread-id (t3-shell-current-session)) (t3-shell-workspace-create-branch name callback)
    (t3-shell-lifecycle--create-draft-branch name callback)))

(defun t3-shell-lifecycle--create-draft-branch (name callback)
  "Give this draft branch NAME; CALLBACK as in `t3-shell-create-branch'."
  (let* ((session (t3-shell-lifecycle--branchable-draft))
         (strategy (plist-get (t3-shell-session-draft session) :workspace-strategy))
         (path (alist-get 'worktreePath strategy)))
    (when (string-blank-p name) (user-error "Enter a branch name"))
    (t3-shell-lifecycle--change-ref
     session "draft-create-ref"
     `((projectId . ,(plist-get (t3-shell-session-draft session) :project-id)) (refName . ,name)
       ,@(and path `((worktreePath . ,path))))
     (lambda (result failure)
       (let ((ref (alist-get 'refName result)))
         (when ref (t3-shell-lifecycle--set-strategy session (t3-shell-lifecycle-strategy-after strategy ref path)))
         (cond (callback (funcall callback ref failure))
               (failure (message "T3: %s" failure))
               (t (message "Created and switched to %s" ref))))))))

(defun t3-shell-lifecycle-draft-workspace-label (session)
  "Where SESSION's unsent draft will run, or nil when it has no chosen checkout.
A branch in the project root shows as its name, a branch in a linked
worktree and a planned new worktree with the worktree glyph."
  (let* ((draft (t3-shell-session-draft session))
         (strategy (t3-shell-lifecycle-draft-strategy session))
         (branch (t3-shell-string (alist-get 'branch strategy))))
    (unless (or (t3-shell-session-thread-id session) (plist-get draft :side-parent))
      (pcase (alist-get 'type strategy)
        ("worktree" (format "⑂ new worktree from %s" (alist-get 'baseRef strategy)))
        ("existing_worktree" (concat "⑂ " (or branch (file-name-nondirectory (directory-file-name (alist-get 'worktreePath strategy))))))
        ("root" branch)))))

;;;; A draft's project and checkout

(defun t3-shell-lifecycle--movable-draft (&optional before)
  "Return the unsent draft here, still at BEFORE if given, or say why not."
  (let* ((session (t3-shell-current-session))
         (shell (t3-shell-session-buffer session)))
    (when (t3-shell-session-thread-id session)
      (user-error "This draft has started"))
    (when (plist-get (t3-shell-session-draft session) :side-parent)
      (user-error "A side chat runs in its parent's checkout"))
    (unless (buffer-live-p shell) (user-error "This draft's shell is closed"))
    (when (and before (not (equal before (t3-shell-lifecycle--draft-checkout session))))
      (user-error "The draft's project or checkout changed meanwhile"))
    (with-current-buffer shell
      (when t3-shell-lifecycle--changing-ref (user-error "Wait for the checkout to change"))
      (when t3-shell-compose--editing (user-error "Finish editing the queued prompt first"))
      (when (> t3-shell-compose--sending 0)
        (user-error "This draft is being sent; it stays in its checkout")))
    session))

(defun t3-shell-lifecycle--draft-checkout (session)
  "What identifies the checkout SESSION's draft runs in."
  (list (t3-shell-session-env session) (t3-shell-env-id (t3-shell-session-env session))
        (plist-get (t3-shell-session-draft session) :project-id)
        (plist-get (t3-shell-session-draft session) :workspace-strategy)))

(defun t3-shell-lifecycle--checkout-directory (checkout)
  "What of CHECKOUT, a `t3-shell-lifecycle--draft-checkout', names its directory.
Switching branches in place changes the checkout but not the directory."
  (pcase-let ((`(,env ,id ,project ,strategy) checkout))
    (list env id project
          (pcase (alist-get 'type strategy)
            ("existing_worktree" (alist-get 'worktreePath strategy))
            ("worktree" 'new)))))

(defun t3-shell-lifecycle--mention-count (session)
  "How many `@' mentions SESSION's drafts hold.
They are in its shell, on its compose page or parked behind its view page."
  (let ((count 0)
        (add (lambda () (length (cdr (ignore-errors (t3-shell-compose-mentions)))))))
    (dolist (buffer (buffer-list) count)
      ;; The viewport may not be loaded.
      (let ((page (and (featurep 't3-shell-viewport)
                       (eq session (buffer-local-value 't3-shell-viewport--session buffer)))))
        (when (and (buffer-local-value 't3-shell--input-start buffer)
                   (or page (eq buffer (t3-shell-session-buffer session))))
          (cl-incf count (with-current-buffer buffer (funcall add))))
        (when-let* ((page)
                    (parked (plist-get (buffer-local-value 't3-shell-viewport--compose-snapshot buffer) :string)))
          (with-temp-buffer
            (insert parked)
            (let ((t3-shell--input-start (point-min))) (cl-incf count (funcall add)))))))))

(defun t3-shell-lifecycle--destination-message (session before)
  "Say where SESSION's draft goes now; BEFORE is its checkout before the change."
  (let ((mentions (if (equal (t3-shell-lifecycle--checkout-directory before)
                             (t3-shell-lifecycle--checkout-directory (t3-shell-lifecycle--draft-checkout session)))
                      0
                    (t3-shell-lifecycle--mention-count session))))
    (message "Draft goes to %s%s" (string-join (t3-shell--destination-place session) " · ")
             (if (> mentions 0)
                 (format "; %d @ mention%s still name%s files of the previous checkout"
                         mentions (if (= mentions 1) "" "s") (if (= mentions 1) "s" ""))
               ""))))

(defun t3-shell-set-destination ()
  "Choose the project this draft or thread belongs to; nothing is sent.
A draft can go to any connected server; a started thread stays on its own.
\"No project\" gives it a scratch workspace.  The typed prompt,
its mentions and staged files stay, and models are reloaded for a new
project.  In a new project a draft uses that project's default checkout;
\\[t3-shell-set-checkout] changes that."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((session (t3-shell-current-session)))
    (if (t3-shell-session-thread-id session)
        (t3-shell-workspace-move-to-project (t3-shell-session-check-server session) (t3-shell-workspace--row session) session)
      (t3-shell-lifecycle--set-draft-destination))))

(defun t3-shell-lifecycle--set-draft-destination ()
  "Choose the project this unsent draft goes to, on any connected server."
  (let* ((session (t3-shell-lifecycle--movable-draft))
         (draft (t3-shell-session-draft session))
         (here (t3-shell--session-checkout t))
         (before (t3-shell-lifecycle--draft-checkout session))
         (target (t3-shell-read-checkout "Send to: " (t3-shell-checkouts t) here)))
    (t3-shell-lifecycle--movable-draft before)
    (with-current-buffer (t3-shell-session-buffer session)
      (t3-shell-retarget-draft session (car target) (cdr target)
                               (and (equal target here) (plist-get draft :workspace-strategy)))
      (t3-shell-lifecycle--destination-message session before))))

;;;; Archived threads

(defun t3-shell-lifecycle-archived-rows (env &optional project-id)
  "ENV's archived thread rows, in PROJECT-ID when given, newest first.
Shell rows leave the archive out, so this reads it from T3."
  (let ((rows (t3-shell--archived-snapshot env project-id)))
    (sort (seq-filter (lambda (row) (and (equal (alist-get 'location row) "archive")
                                         (or (null project-id) (equal (alist-get 'projectId row) project-id))))
                      rows)
          (lambda (a b) (string> (or (alist-get 'archivedAt a) "") (or (alist-get 'archivedAt b) ""))))))

(defun t3-shell-show-archived (env &optional project-id)
  "Pick one of ENV's archived threads (in PROJECT-ID when given) and open it.
\\[t3-shell-unarchive] in its shell unarchives it.  Interactively, ENV is the
current buffer's server when it has one; with a prefix argument, choose it."
  (interactive (list (t3-shell-read-context-environment "Archived threads on: " current-prefix-arg t) nil))
  (let* ((server (t3-shell-env-id env))
         (rows (or (t3-shell-lifecycle-archived-rows env project-id) (user-error "No archived threads")))
         (choices (mapcar (lambda (row) (cons (format "%s  %s" (alist-get 'title row)
                                                      (propertize (alist-get 'id row) 'face 't3-shell-dim))
                                              (alist-get 'id row)))
                          rows))
         (id (cdr (assoc (t3-shell-read-choice "Archived thread: " choices) choices))))
    (unless (and (t3-shell-env-ready-p env) (equal server (t3-shell-env-id env)))
      (user-error "The server changed.  Choose the archived thread again"))
    (t3-shell-open-thread env id t)))

;;;; Keys

(defvar-keymap t3-shell-thread-map
  :doc "Thread commands, under \\`C-c C-x' in T3 Shell buffers."
  "f" #'t3-shell-fork
  "F" #'t3-shell-fork-at-point
  "s" #'t3-shell-side-chat
  "S" #'t3-shell-side-chats
  "p" #'t3-shell-parent
  "m" #'t3-shell-merge-back
  "M" #'t3-shell-summarize-to-parent
  "r" #'t3-shell-rename
  "R" #'t3-shell-regenerate-title
  "e" #'t3-shell-settle
  "z" #'t3-shell-snooze
  "P" #'t3-shell-pin
  "a" #'t3-shell-archive
  "u" #'t3-shell-undo
  "d" #'t3-shell-delete
  "v" #'t3-shell-review-work
  "w" #'t3-shell-rewind-at-point
  "l" #'t3-shell-links-copy-thread-link
  "c" #'t3-shell-checkpoint-patch
  "o" #'t3-shell-open-row-thread
  "t" #'t3-shell-set-destination
  "b" #'t3-shell-set-checkout
  "B" #'t3-shell-create-branch
  "n" #'t3-shell-new-on-branch
  "]" #'t3-shell-next-thread
  "[" #'t3-shell-previous-thread)

(defun t3-shell-thread-key (command)
  "The key of thread COMMAND here, or nil.
A viewport reaches `t3-shell-thread-map' through a command, not a keymap."
  (or (where-is-internal command nil t)
      (when-let* (((derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode))
                  (prefix (where-is-internal 't3-shell-viewport-thread-commands nil t))
                  (key (where-is-internal command t3-shell-thread-map t)))
        (vconcat prefix key))))

(defun t3-shell-lifecycle--command-label (command)
  "What thread COMMAND does to this buffer's thread now, in a word or two."
  (let* ((session (ignore-errors (t3-shell-lifecycle--session)))
         (shelf (and session (t3-shell-session-shelf session))))
    (cond ((and (eq command 't3-shell-settle) (equal shelf "settled")) "un-settle")
          ((and (eq command 't3-shell-snooze) (equal shelf "snoozed")) "wake")
          ((and (eq command 't3-shell-pin) (equal shelf "pinned")) "unpin")
          ((and (eq command 't3-shell-undo) (t3-shell-lifecycle-archived-p session)) "unarchive")
          (t (string-replace "-" " " (string-remove-prefix "t3-shell-" (symbol-name command)))))))

(defun t3-shell-thread-commands-message ()
  "A one-line list of the keys in `t3-shell-thread-map' and what they do."
  (let (parts)
    (map-keymap (lambda (event command)
                  (when (and (symbolp command) (commandp command))
                    (push (format "%s %s" (key-description (vector event)) (t3-shell-lifecycle--command-label command))
                          parts)))
                t3-shell-thread-map)
    (string-replace "%" "%%" (concat "Thread: " (string-join parts ", ")))))

(defun t3-shell-thread-commands ()
  "Read the next key in `t3-shell-thread-map' and run its thread command.
The echo area lists the keys while it waits."
  (interactive nil t3-shell-mode)
  (set-transient-map t3-shell-thread-map nil nil (t3-shell-thread-commands-message)))

(provide 't3-shell-lifecycle)
;;; t3-shell-lifecycle.el ends here
