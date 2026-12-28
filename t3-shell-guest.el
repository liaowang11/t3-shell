;;; t3-shell-guest.el --- What the guest of a shared thread asks -*- lexical-binding: t; -*-

;;; Commentary:

;; The owner of a thread can share it with a guest through a link made in the
;; web client.  What the guest writes reaches the agent only when the owner sends
;; it.  Until then each message shows as a notice with Send and Dismiss, in the
;; shell and its viewport.  It does not hold up the agent, so the thread's own
;; status and the prompt stay as they are; only lists of threads say that the
;; thread needs you.

;;; Code:

(require 'subr-x)
(require 't3-shell-util)
(require 't3-shell-session)
(require 't3-shell-ui)

(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell--context-workspace "t3-shell")
(declare-function t3-shell-workspace-check-folder "t3-shell-workspace")

(defvar t3-shell-guest--answering (make-hash-table :test #'eq :weakness 'key)
  "Maps a session to the ids of guest messages with an answer on its way.
An answered message stays here: T3 stops listing it a moment later.")

(defun t3-shell-guest-messages (session)
  "The messages of a guest that wait for an answer in SESSION's thread."
  (seq-filter (lambda (message) (equal "pending" (alist-get 'status message)))
              (append (t3-shell-get (t3-shell-session-projection session) 'thread 'guestShare 'messages) nil)))

(defun t3-shell-guest--name (session)
  "The name the guest of SESSION's thread gave, on one line."
  (t3-shell--one-line (or (t3-shell-string (t3-shell-get (t3-shell-session-projection session)
                                                         'thread 'guestShare 'guestName))
                          "a guest")))

(defun t3-shell-guest--answering-p (session message)
  (member (alist-get 'id message) (gethash session t3-shell-guest--answering)))

(defun t3-shell-guest--unanswered (session)
  "The guest messages in SESSION's thread that you can still answer."
  (seq-remove (lambda (message) (t3-shell-guest--answering-p session message)) (t3-shell-guest-messages session)))

(defun t3-shell-guest--answer (session message decision)
  "Send guest MESSAGE of SESSION's thread to its agent, or dismiss it.
DECISION is \"send\" or \"dismiss\".  The helper refuses if MESSAGE is not
what waits now."
  (let ((id (alist-get 'id message)))
    (when (t3-shell-guest--answering-p session message)
      (user-error "Your answer to this message is on its way"))
    ;; Sent, it is a turn as any other prompt.
    (when (equal decision "send") (t3-shell-workspace-check-folder session))
    (let ((failed (lambda ()
                    (puthash session (remove id (gethash session t3-shell-guest--answering)) t3-shell-guest--answering)
                    (t3-shell--emit "notices-changed" session))))
      ;; Those that T3 no longer lists are done.
      (puthash session (cons id (seq-intersection (gethash session t3-shell-guest--answering)
                                                  (mapcar (lambda (message) (alist-get 'id message)) (t3-shell-guest-messages session))))
               t3-shell-guest--answering)
      (condition-case err
          (t3-shell-session-call
           session "answer-guest-message"
           `((guestMessageId . ,id) (decision . ,decision) (text . ,(alist-get 'text message))
             (attachmentIds . ,(vconcat (mapcar (lambda (file) (alist-get 'id file)) (alist-get 'attachments message)))))
           (lambda (_result failure)
             (when failure
               (funcall failed)
               (message "T3: %s" failure))))
        ((error quit) (funcall failed) (signal (car err) (cdr err))))
      (t3-shell--emit "notices-changed" session))))

(defun t3-shell-guest-block (session)
  "The notices of the guest messages that wait in SESSION's thread, or nil."
  (when-let* ((messages (t3-shell-guest-messages session)))
    (mapconcat
     (lambda (message)
       (let ((text (string-trim-right (or (alist-get 'text message) "")))
             (files (mapcar #'t3-shell-ui--attachment (alist-get 'attachments message)))
             (head (propertize (format "✉ Message from %s" (t3-shell-guest--name session)) 'face 'warning)))
         (concat
          (t3-shell-ui--indent
           (concat (t3-shell-ui--with-time head "Received" (alist-get 'submittedAt message)) "  "
                   (if (t3-shell-guest--answering-p session message) (propertize "Answering…" 'face 't3-shell-dim)
                     (concat (t3-shell-ui-button "Send to agent" (lambda () (t3-shell-guest--answer session message "send"))
                                                 "Let the agent read this message as your next prompt")
                             "  "
                             (t3-shell-ui-button "Dismiss" (lambda () (t3-shell-guest--answer session message "dismiss"))
                                                 "Drop this message; the guest sees that you did")))))
          "\n"
          (unless (string-empty-p text) (concat (t3-shell-ui-prefix-lines (copy-sequence text) "    ") "\n"))
          (when files (concat (propertize "    ◈ " 'face 't3-shell-dim) (string-join files ", ") "\n"))
          "\n")))
     messages "")))

(defun t3-shell-guest--label (message)
  "One line that tells MESSAGE from the others: its text, or its files."
  (or (t3-shell-string (t3-shell-ui--first-line (t3-shell--one-line (or (alist-get 'text message) "")) 70))
      (string-join (mapcar (lambda (file) (alist-get 'name file)) (alist-get 'attachments message)) ", ")))

(defun t3-shell-guest--choose (decision prompt)
  "Answer the waiting guest message of this thread with DECISION.
Read which one with PROMPT when there are several."
  (let* ((session (or (t3-shell-current-session) (user-error "Not in a T3 thread")))
         (messages (or (t3-shell-guest--unanswered session) (user-error "No guest message waits in this thread")))
         (place (lambda ()
                  (cons (t3-shell-session-thread-id session)
                        ;; Only a message that is sent runs something there.
                        (when (equal decision "send")
                          (list (t3-shell-session-project-id session) (t3-shell--context-workspace session)
                                (alist-get 'branch (t3-shell-session-thread session))
                                (t3-shell--checkout-branch session))))))
         (before (funcall place))
         (index 0)
         (choices (mapcar (lambda (message) (cons (format "%d. %s" (cl-incf index) (t3-shell-guest--label message)) message))
                          messages)))
    (let ((message (if (cdr messages) (cdr (assoc (t3-shell-read-choice prompt choices) choices)) (car messages))))
      (unless (equal before (funcall place)) (user-error "This thread or its checkout changed meanwhile.  Look at it, then try again"))
      (t3-shell-guest--answer session message decision))))

;;;###autoload
(defun t3-shell-guest-send ()
  "Send the message a guest left on this shared thread to its agent.
Ask which one when several wait."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (t3-shell-guest--choose "send" "Send guest message to the agent: "))

;;;###autoload
(defun t3-shell-guest-dismiss ()
  "Dismiss the message a guest left on this shared thread.
Ask which one when several wait.  The guest sees that you dismissed it."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (t3-shell-guest--choose "dismiss" "Dismiss guest message: "))

(defun t3-shell-guest-choices (session)
  "What Actions offers for the guest messages of SESSION's thread.
The last element names the messages, so a choice is not used for a later one."
  (when-let* ((messages (t3-shell-guest--unanswered session)))
    (let ((ids (mapcar (lambda (message) (alist-get 'id message)) messages))
          (whose (if (cdr messages) "a guest's message" (format "%s's message" (t3-shell-guest--name session)))))
      `((,(format "Send %s to the agent" whose) t3-shell-guest-send nil nil ,ids)
        (,(format "Dismiss %s" whose) t3-shell-guest-dismiss nil nil ,ids)))))

(provide 't3-shell-guest)
;;; t3-shell-guest.el ends here
