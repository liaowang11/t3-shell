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

(defconst t3-shell-sending--patience 10
  "Seconds to wait for the row of a prompt that T3 has accepted.
Some, like a provider's own commands, never get one.")

(defvar t3-shell-sending--prompts nil
  "Prompts on their way, oldest first.
Each is a plist with :id, :session, :composition and, once it shows, :late.")

(defun t3-shell-sending--new-id ()
  "Return a new message id."
  (let ((hash (secure-hash 'sha256 (format "%S" (list (system-name) (emacs-pid) (current-time) (random))))))
    (mapconcat (lambda (part) (substring hash (car part) (cdr part)))
               '((0 . 8) (8 . 12) (12 . 16) (16 . 20) (20 . 32)) "-")))

(defun t3-shell-sending-begin (session composition)
  "Note that COMPOSITION leaves for SESSION's thread; return it with its id."
  (let* ((id (t3-shell-sending--new-id))
         (composition (plist-put composition :message-id id))
         (prompt (list :id id :session session :composition composition :late nil)))
    (setq t3-shell-sending--prompts (append t3-shell-sending--prompts (list prompt)))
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
    (when (plist-get prompt :late)
      (t3-shell--emit "notices-changed" (plist-get prompt :session)))))

(defun t3-shell-sending-end (composition failure)
  "Note that T3 answered for COMPOSITION, with FAILURE or nil.
An accepted prompt stays until its row is here."
  (when-let* ((id (plist-get composition :message-id))
              (prompt (seq-find (lambda (it) (equal id (plist-get it :id))) t3-shell-sending--prompts)))
    (if failure (t3-shell-sending--forget prompt)
      (run-at-time t3-shell-sending--patience nil #'t3-shell-sending--forget prompt))))

(defun t3-shell-sending--arrived-p (prompt projection)
  "Non-nil when PROJECTION has the message of PROMPT."
  (let ((id (plist-get prompt :id)))
    (or (seq-some (lambda (row) (equal id (alist-get 'messageId (alist-get 'item row))))
                  (alist-get 'visibleTurnItems projection))
        (seq-some (lambda (message) (equal id (alist-get 'id message))) (alist-get 'messages projection))
        (seq-some (lambda (run) (equal id (alist-get 'userMessageId run))) (alist-get 'runs projection)))))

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
  (when-let* ((mine (seq-filter (lambda (prompt) (eq session (plist-get prompt :session))) t3-shell-sending--prompts))
              (projection (or (t3-shell-session-projection session) t)))
    ;; Forget what is here: a queued prompt can leave again before the wait is over.
    (when (consp projection)
      (dolist (prompt mine)
        (when (t3-shell-sending--arrived-p prompt projection)
          (setq t3-shell-sending--prompts (delq prompt t3-shell-sending--prompts)))))
    (when-let* ((late (seq-filter (lambda (prompt) (and (plist-get prompt :late) (memq prompt t3-shell-sending--prompts)))
                                  mine)))
      (mapconcat #'t3-shell-sending--prompt-block late ""))))

(provide 't3-shell-sending)
;;; t3-shell-sending.el ends here
