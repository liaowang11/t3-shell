;;; t3-shell-suggest.el --- T3 Shell: the agent's guess at your next prompt -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; After a turn, Claude and Codex may predict the next prompt.  While the prompt
;; is empty it shows as dim text, which is never part of the buffer; the "next
;; prompt" key (M-n) puts it in the prompt to edit or send.  TAB does not take it,
;; unlike in T3's web app.  The server setting "Prompt suggestions" turns it off.

;;; Code:

(require 'subr-x)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-compose)

(defvar t3-shell--input-start)
(defvar t3-shell--session)
(defvar t3-shell-viewport--session)
(declare-function t3-shell-viewport-buffer "t3-shell-viewport" (shell &optional existing-only))

(defface t3-shell-suggestion '((t :inherit (italic shadow)))
  "A suggested next prompt, shown while the prompt is empty." :group 't3-shell)

(defvar-local t3-shell-suggest--overlay nil "Display-only overlay at the empty prompt.")

(defun t3-shell-suggest-text ()
  "The suggestion this composer may show or take now, or nil."
  (when-let* ((session (cond ((derived-mode-p 't3-shell-mode) t3-shell--session)
                             ((derived-mode-p 't3-shell-viewport-compose-mode) t3-shell-viewport--session)))
              (text (t3-shell-session-suggestion session)))
    (and (= t3-shell--input-start (point-max))
         (not (or t3-shell-compose--files t3-shell-compose--editing t3-shell-compose--fresh
                  t3-shell-compose--history))
         (not (memq (t3-shell-session-status session) '(working blocked)))
         (not (member (t3-shell-get (t3-shell-session-row session) 'handoff 'state) '("departing" "departed")))
         (eq (t3-shell-env-state (t3-shell-session-env session)) 'connected)
         text)))

(defun t3-shell-suggest--remove ()
  (when t3-shell-suggest--overlay
    (remove-hook 'after-change-functions #'t3-shell-suggest--after-change t)
    (delete-overlay t3-shell-suggest--overlay)
    (setq t3-shell-suggest--overlay nil)))

(defun t3-shell-suggest--after-change (beg &rest _)
  "Take the suggestion away when text reaches the prompt at BEG.
A command of another buffer writes there too, and only its own
`post-command-hook' runs."
  (when (>= beg t3-shell--input-start) (t3-shell-suggest-update)))

(defun t3-shell-suggest-update ()
  "Show or remove the suggestion at the end of this composer."
  (let ((text (t3-shell-suggest-text)))
    (cond
     ((null text) (t3-shell-suggest--remove))
     ((not (and t3-shell-suggest--overlay
                (= (point-max) (overlay-start t3-shell-suggest--overlay))
                (equal text (overlay-get t3-shell-suggest--overlay 't3-shell-suggestion))))
      (t3-shell-suggest--remove)
      ;; The viewport turns its compose page into a reading page in the same buffer.
      (add-hook 'change-major-mode-hook #'t3-shell-suggest--remove nil t)
      (add-hook 'after-change-functions #'t3-shell-suggest--after-change nil t)
      (setq t3-shell-suggest--overlay (make-overlay (point-max) (point-max)))
      (overlay-put t3-shell-suggest--overlay 't3-shell-suggestion text)
      (overlay-put t3-shell-suggest--overlay 'after-string
                   (concat
                    ;; The cursor stays on the first character, where typing starts.
                    (propertize (substring text 0 1) 'face 't3-shell-suggestion 'cursor t)
                    (propertize (substring text 1) 'face 't3-shell-suggestion)
                    (propertize
                     (substitute-command-keys
                      (if (derived-mode-p 't3-shell-mode)
                          "  \\<t3-shell-mode-map>\\[t3-shell-next-input]"
                        "  \\<t3-shell-viewport-compose-mode-map>\\[t3-shell-viewport-compose-next-input]"))
                     'face 't3-shell-dim)))))))

(defun t3-shell-suggest-accept ()
  "Put the suggestion shown in the prompt; return non-nil when there was one."
  (when-let* ((text (t3-shell-suggest-text)))
    (goto-char (point-max))
    (insert text)
    (t3-shell-suggest-update)
    t))

(defun t3-shell-suggest--set (session text)
  "Make TEXT, or nil, SESSION's suggestion and show it in its buffers."
  (unless (equal text (t3-shell-session-suggestion session))
    (setf (t3-shell-session-suggestion session) text)
    (when-let* ((shell (t3-shell-session-buffer session)) ((buffer-live-p shell)))
      (with-current-buffer shell (t3-shell-suggest-update))
      (when-let* (((fboundp 't3-shell-viewport-buffer))
                  (viewport (t3-shell-viewport-buffer shell t)))
        (with-current-buffer viewport (t3-shell-suggest-update))))))

(defun t3-shell-suggest--on-event (env frame)
  (when (equal (alist-get 'event frame) "prompt-suggestion")
    (when-let* ((session (t3-shell-find-session env (alist-get 'threadId frame))))
      (let ((text (t3-shell-string (alist-get 'text frame))))
        (t3-shell-suggest--set session (and text (not (string-blank-p text)) (string-trim text)))))))

(defun t3-shell-suggest--on-state (env)
  "Forget what ENV suggested before it went away; it repeats what still holds."
  (unless (eq (t3-shell-env-state env) 'connected)
    (dolist (session t3-shell--sessions)
      (when (eq env (t3-shell-session-env session)) (t3-shell-suggest--set session nil)))))

(add-hook 't3-shell-client-event-functions #'t3-shell-suggest--on-event)
(add-hook 't3-shell-client-state-functions #'t3-shell-suggest--on-state)

(provide 't3-shell-suggest)
;;; t3-shell-suggest.el ends here
