;;; t3-shell-sending.el --- Prompts on their way to T3 -*- lexical-binding: t; -*-

;;; Commentary:

;; A prompt leaves the composer when it is sent, and its row comes from T3 a
;; moment later.  When that takes a while, the transcript shows the prompt with
;; "Sending…" in between.  Emacs chooses the id of the message, so the row that
;; arrives is known to be this prompt and takes its place.

;;; Code:

(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-ui)

(defconst t3-shell-sending--delay 0.5
  "Seconds before a prompt on its way shows; most arrive sooner.")

(defconst t3-shell-sending--doubt 300
  "Seconds in which a prompt whose request failed can still turn up.")

(defconst t3-shell-sending--patience 10
  "Seconds to wait for the row of a prompt that T3 has accepted.
Some, like a provider's own commands, never get one.")

(defvar t3-shell-sending--prompts nil
  "Prompts on their way, oldest first.
Each is a plist with :id, :session and :composition.  :late says that it
shows, :arrived that T3 has it and :failed that the request for it failed.")

(defun t3-shell-sending--new-id ()
  "Return a new message id."
  (let ((hash (secure-hash 'sha256 (format "%S" (list (system-name) (emacs-pid) (current-time) (random))))))
    (mapconcat (lambda (part) (substring hash (car part) (cdr part)))
               '((0 . 8) (8 . 12) (12 . 16) (16 . 20) (20 . 32)) "-")))

(defun t3-shell-sending--changed (prompt)
  "Redraw the notices that depend on whether PROMPT is on its way."
  (let ((session (plist-get prompt :session)))
    ;; The notice of a stopped turn goes while a prompt is on its way.
    (when (or (plist-get prompt :late) (t3-shell-string (alist-get 'resumableRunId (t3-shell-session-projection session))))
      (t3-shell--emit "notices-changed" session))))

(defun t3-shell-sending-begin (session composition)
  "Note that COMPOSITION leaves for SESSION's thread; return it with its id."
  (let* ((id (t3-shell-sending--new-id))
         (composition (plist-put composition :message-id id))
         (prompt (list :id id :session session :composition composition :late nil :arrived nil :failed nil)))
    (setq t3-shell-sending--prompts (append t3-shell-sending--prompts (list prompt)))
    (t3-shell-sending--changed prompt)
    (run-at-time t3-shell-sending--delay nil
                 (lambda ()
                   (when (memq prompt t3-shell-sending--prompts)
                     (plist-put prompt :late t)
                     (t3-shell--emit "notices-changed" session))))
    composition))

(defun t3-shell-sending--forget (prompt)
  "Stop showing PROMPT."
  (when (memq prompt t3-shell-sending--prompts)
    (setq t3-shell-sending--prompts (delq prompt t3-shell-sending--prompts))
    (t3-shell-sending--changed prompt)))

(defun t3-shell-sending--prompt (composition)
  "The prompt on its way that is COMPOSITION, or nil."
  (when-let* ((id (plist-get composition :message-id)))
    (seq-find (lambda (prompt) (equal id (plist-get prompt :id))) t3-shell-sending--prompts)))

(defun t3-shell-sending-verdict (composition failure)
  "FAILURE of the request for COMPOSITION, or nil when T3 has the prompt.
A request can time out or lose its connection after T3 took the prompt."
  (let ((prompt (t3-shell-sending--prompt composition)))
    (when (and failure prompt) (t3-shell-sending--note-arrivals (plist-get prompt :session)))
    (unless (plist-get prompt :arrived) failure)))

(defun t3-shell-sending-end (composition failure)
  "Note that the request for COMPOSITION ended, with FAILURE or nil.
An accepted prompt stays until its row is here."
  (when-let* ((prompt (t3-shell-sending--prompt composition)))
    (cond ((plist-get prompt :arrived) (t3-shell-sending--forget prompt))
          (failure
           (plist-put prompt :failed t)
           (t3-shell-sending--changed prompt)
           (run-at-time t3-shell-sending--doubt nil #'t3-shell-sending--forget prompt))
          (t (run-at-time t3-shell-sending--patience nil #'t3-shell-sending--forget prompt)))))

(defun t3-shell-sending-p (session)
  "Non-nil while a prompt for SESSION is on its way and T3 does not show it."
  (seq-some (lambda (prompt) (and (eq session (plist-get prompt :session))
                                  (not (plist-get prompt :arrived)) (not (plist-get prompt :failed))))
            t3-shell-sending--prompts))

(defun t3-shell-sending--arrived-p (prompt projection)
  "Non-nil when PROJECTION has the message of PROMPT."
  (let ((id (plist-get prompt :id)))
    (or (seq-some (lambda (row) (equal id (alist-get 'messageId (alist-get 'item row))))
                  (alist-get 'visibleTurnItems projection))
        (seq-some (lambda (message) (equal id (alist-get 'id message))) (alist-get 'messages projection))
        (seq-some (lambda (run) (equal id (alist-get 'userMessageId run))) (alist-get 'runs projection)))))

(defun t3-shell-sending--note-arrivals (session)
  "Note which prompts of SESSION its thread has now."
  (when-let* ((projection (t3-shell-session-projection session)))
    (dolist (prompt t3-shell-sending--prompts)
      (when (and (eq session (plist-get prompt :session)) (not (plist-get prompt :arrived))
                 (t3-shell-sending--arrived-p prompt projection))
        (plist-put prompt :arrived t)
        (when (plist-get prompt :failed)
          (setq t3-shell-sending--prompts (delq prompt t3-shell-sending--prompts))
          (message "T3 did get this prompt; do not send its copy in your draft again: %s"
                   (truncate-string-to-width (t3-shell--one-line (plist-get (plist-get prompt :composition) :text)) 60 nil nil t)))))))

(defun t3-shell-sending--prompt-block (prompt)
  "PROMPT as its row will show it, with what it waits for."
  (let* ((composition (plist-get prompt :composition))
         (text (plist-get composition :text))
         (pad (if t3-shell-ui-show-prompt-prefix "     " "  ")))
    (concat (if t3-shell-ui-show-prompt-prefix (propertize "T3> " 'face 't3-shell-prompt) "")
            (if (string-blank-p text) "" (concat (propertize text 'face 't3-shell-user-input) "\n" pad))
            (mapconcat (lambda (file)
                         (concat (propertize "◈ " 'face 't3-shell-dim)
                                 (file-name-nondirectory (plist-get file :path)) "\n" pad))
                       (plist-get composition :files) "")
            (propertize "Sending…" 'face 't3-shell-dim) "\n\n")))

(defun t3-shell-sending-block (session)
  "The prompts of SESSION that take a while to arrive, or nil."
  (when t3-shell-sending--prompts
    (t3-shell-sending--note-arrivals session)
    (when-let* ((late (seq-filter (lambda (prompt)
                                    (and (eq session (plist-get prompt :session)) (plist-get prompt :late)
                                         (not (plist-get prompt :arrived)) (not (plist-get prompt :failed))))
                                  t3-shell-sending--prompts)))
      (mapconcat #'t3-shell-sending--prompt-block late ""))))

(provide 't3-shell-sending)
;;; t3-shell-sending.el ends here
