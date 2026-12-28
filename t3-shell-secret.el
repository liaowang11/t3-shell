;;; t3-shell-secret.el --- Keep a key out of the chat -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `/secret' and `t3-shell-add-secret' read a key without showing it.  T3
;; stores it in a file on the server, and the prompt gets a reference that
;; tells the agent where to read it.  When the text you paste in the prompt
;; looks like a key, T3 Shell says so once; the same command then puts the
;; reference in its place.
;;
;; The value is only ever in the string `read-passwd' returns, which is
;; cleared after the request, and in the request to the helper.

;;; Code:

(require 'subr-x)
(require 't3-shell-util)
(require 't3-shell-client)
(require 't3-shell-session)

(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell--input "t3-shell")
(declare-function t3-shell--in-input-p "t3-shell")
(declare-function t3-shell-compose--require-composer "t3-shell-compose")
(defvar t3-shell--input-start)

(defconst t3-shell-secret--reference-regexp
  "\\b\\([A-Za-z_][A-Za-z0-9_]*\\) (saved in `[^`\n]+[\\/]secrets[\\/]files[\\/][0-9a-f]+`; read it inside commands and never print it)"
  "What a prompt says in place of a stored key.")

(defun t3-shell-secret-chips (text)
  "TEXT with each stored key's reference shown as the key's name."
  (replace-regexp-in-string
   t3-shell-secret--reference-regexp
   (lambda (reference)
     (propertize (concat (match-string 1 reference) " (secret)")
                 'face 't3-shell-mention 'help-echo reference))
   text t t))

(defun t3-shell-secret--pasted ()
  "The region (START END NAME) of a pasted key in this prompt, or nil."
  (save-excursion
    (goto-char t3-shell--input-start)
    (when-let* ((match (text-property-search-forward 't3-shell-pasted-key nil (lambda (_ name) name))))
      (list (prop-match-beginning match) (prop-match-end match) (prop-match-value match)))))

(defun t3-shell-secret--insert (start end text)
  "Put the reference TEXT in place of START to END in this prompt."
  (save-excursion
    (goto-char start)
    (if (= start end)
        (insert (propertize text 'display (t3-shell-secret-chips text) 'rear-nonsticky t))
      ;; Undo must not bring the key back.
      (let ((buffer-undo-list t))
        (delete-region start end)
        (insert (propertize text 'display (t3-shell-secret-chips text) 'rear-nonsticky t)))
      (setq buffer-undo-list nil))
    (unless (memq (char-after) '(?\s ?\n)) (insert " "))))

;;;###autoload
(defun t3-shell-add-secret ()
  "Put a key or password in the prompt without showing it to the chat.
T3 stores the value in a file on its server, and the prompt tells the agent
to read it there.  When the prompt holds a pasted key, store that one; the
prompt then forgets its undo history, which had the key."
  (interactive nil t3-shell-mode t3-shell-viewport-compose-mode)
  (t3-shell-compose--require-composer)
  (let* ((session (t3-shell-current-session))
         (env (t3-shell-session-check-server session))
         (buffer (current-buffer))
         (pasted (t3-shell-secret--pasted)))
    (unless (t3-shell-env-has-p env "secrets.storePasted")
      (user-error "The T3 server %s cannot store secrets from a prompt; it needs T3 Code 0.1.17" (t3-shell-env-label env)))
    (let* ((name (string-trim (read-string (if pasted "Keep the pasted key out of the chat as: " "Name of the secret (such as API_KEY): ")
                                           (nth 2 pasted))))
           (start (copy-marker (cond (pasted (car pasted)) ((t3-shell--in-input-p) (point)) (t (point-max)))))
           (end (if pasted (copy-marker (nth 1 pasted)) start))
           value)
      (when (string-empty-p name) (user-error "A secret needs a name"))
      (setq value (if pasted (buffer-substring-no-properties start end) (read-passwd (format "%s: " name))))
      (unwind-protect
          (progn
            (when (string-blank-p value) (user-error "No secret given"))
            (t3-shell-request
             env "store-secret"
             `((name . ,name) (value . ,value) (prompt . ,(if pasted "" (t3-shell--input)))
               ,@(when-let* ((id (t3-shell-session-thread-id session))) `((threadId . ,id))))
             (lambda (result failure)
               (let ((text (alist-get 'text result)))
                 (cond (failure (message "T3: %s" failure))
                       ((buffer-live-p buffer)
                        (with-current-buffer buffer
                          (save-restriction (widen) (t3-shell-secret--insert start end text)))
                        (message "T3 keeps %s; the prompt names its file" (alist-get 'name result)))
                       (t (kill-new text)
                          (message "T3 keeps %s; its reference is in the kill ring" (alist-get 'name result))))))))
        (clear-string value)))))

(defun t3-shell-secret-notice-yank (start end)
  "Say so when the text just pasted from START to END looks like a key."
  (let ((session (t3-shell-current-session)) (buffer (current-buffer))
        (text (buffer-substring-no-properties start end)))
    (when (and (<= 8 (length text) 512)
               ;; One word, or NAME=value.
               (string-match-p "\\`[ \t\n]*\\(?:export[ \t]+\\)?[^ \t\n]+\\(?:[ \t]*=[ \t]*[^ \t\n]+\\)?[ \t\n]*\\'" text)
               (string-match-p "[0-9_-]" text)
               (not (string-search "://" text))
               (eq 'connected (t3-shell-env-state (t3-shell-session-env session)))
               (t3-shell-env-has-p (t3-shell-session-env session) "secrets.storePasted"))
      (let ((start (copy-marker start)) (end (copy-marker end)))
        (t3-shell-request
         (t3-shell-session-env session) "pasted-secret-name" `((text . ,text))
         (lambda (result _failure)
           (when-let* ((name (t3-shell-string (alist-get 'name result)))
                       ((buffer-live-p buffer)))
             (with-current-buffer buffer
               (when (equal text (buffer-substring-no-properties start end))
                 (with-silent-modifications (put-text-property start end 't3-shell-pasted-key name))
                 (message (substitute-command-keys "This looks like a key.  \\[t3-shell-add-secret] keeps it out of the chat")))))))))))

(provide 't3-shell-secret)
;;; t3-shell-secret.el ends here
