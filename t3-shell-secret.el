;;; t3-shell-secret.el --- Keep a key out of the chat -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `/secret' and `t3-shell-add-secret' read a key without showing it.  T3
;; stores it in a file on the server, and the prompt gets a reference that
;; tells the agent where to read it.  When the text you paste in the prompt
;; looks like a key, T3 Shell says so once; the same command then puts the
;; reference in its place.
;;
;; A typed value is only ever in the string `read-passwd' returns, which is
;; cleared after the request, and in the request to the helper.  Text that is
;; or may be a pasted key carries a `t3-shell-secret-key' as text property,
;; wherever the draft goes.  A prompt with one is not sent until T3 stored the
;; key, you deleted it, or you said to send it as it is.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 't3-shell-util)
(require 't3-shell-client)
(require 't3-shell-session)

(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell--in-input-p "t3-shell")
(declare-function t3-shell-compose--require-composer "t3-shell-compose")
(declare-function t3-shell-compose-same-draft "t3-shell-compose")
(declare-function t3-shell-viewport-buffer "t3-shell-viewport" (shell &optional existing-only))
(defvar t3-shell--input-start)
(defvar t3-shell-compose--history)
(defvar t3-shell-compose--editing)
(defvar t3-shell-viewport--compose-snapshot)

(cl-defstruct (t3-shell-secret-key (:constructor t3-shell-secret-key--make) (:copier nil))
  "What T3 Shell knows of a key in a prompt; never the key itself.
STATE is one of these:
  unchecked  pasted while T3 could not say whether it is a key
  checking   T3 is asked
  failed     T3 gave no answer
  plain      it is no key
  held       it is a key, still in the prompt
  storing    T3 stores it
  stored     REFERENCE takes its place
  dropped    a typed key that was not stored; its place holder goes
TYPED is non-nil when the text is a place holder for a typed key."
  state name typed reference)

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

;;;; Keys in a draft

(defun t3-shell-secret--next (&optional key)
  "The next text of KEY, or of any key, from point as (START END KEY), or nil."
  (when-let* ((match (text-property-search-forward 't3-shell-pasted-key key (lambda (want has) (and has (or (null want) (eq want has)))))))
    (list (prop-match-beginning match) (prop-match-end match) (prop-match-value match))))

(defun t3-shell-secret--texts (&optional key)
  "Where this prompt holds KEY, or any key that matters, as (START END KEY)."
  (save-restriction
    (widen)
    (save-excursion
      (goto-char t3-shell--input-start)
      (let (texts text)
        (while (setq text (t3-shell-secret--next key))
          (unless (eq 'plain (t3-shell-secret-key-state (nth 2 text))) (push text texts)))
        (nreverse texts)))))

(defun t3-shell-secret--mark (start end key)
  "Say that the text from START to END is KEY; with nil KEY, that it is none."
  (with-silent-modifications
    (put-text-property start end 't3-shell-pasted-key key)
    ;; What is typed after it is no part of it.
    (when key (put-text-property start end 'rear-nonsticky t))))

(defun t3-shell-secret--replace (texts reference)
  "Put REFERENCE in place of the first of TEXTS, and nothing for the others.
Without REFERENCE delete them all.  TEXTS are as `t3-shell-secret--texts' has
them in this prompt.  What was right after the first stays right after it."
  (save-restriction
    (widen)
    (let* ((inhibit-read-only t) (first (car texts)) (end (nth 1 first)) (after (eql (point) end))
           (windows (seq-filter (lambda (window) (eql (window-point window) end)) (get-buffer-window-list nil nil t))))
      (save-excursion
        (dolist (text (reverse texts))
          (goto-char (car text))
          (delete-region (car text) (nth 1 text))
          (when (and reference (eq text first))
            (insert (propertize reference 'display (t3-shell-secret-chips reference) 'rear-nonsticky t))
            (unless (memq (char-after) '(?\s ?\n)) (insert " "))
            (setq end (point)))))
      (when (and reference after) (goto-char end))
      (when reference (dolist (window windows) (set-window-point window end))))))

(defun t3-shell-secret--each-draft (session function)
  "Call FUNCTION in each prompt that holds a draft of SESSION.
Parked and hidden drafts count too.  Return whether one call was non-nil."
  (let* ((shell (t3-shell-session-buffer session)) (found nil)
         (in-string (lambda (draft key)
                      ;; The text of a draft that no composer shows, with point if it is kept.
                      (when-let* ((string (plist-get draft key)) ((text-property-not-all 0 (length string) 't3-shell-pasted-key nil string)))
                        (with-temp-buffer
                          (insert string)
                          (goto-char (or (plist-get draft :point) (point-max)))
                          (let ((t3-shell--input-start (point-min)))
                            (when (funcall function) (setq found t))
                            (plist-put draft key (buffer-string))
                            (when (plist-get draft :point) (plist-put draft :point (point)))))))))
    (dolist (buffer (and (buffer-live-p shell)
                         (list shell (and (fboundp 't3-shell-viewport-buffer) (t3-shell-viewport-buffer shell t)))))
      (when buffer
        (with-current-buffer buffer
          (when (and (derived-mode-p 't3-shell-mode 't3-shell-viewport-compose-mode) (funcall function))
            (setq found t))
          (pcase-dolist (`(,plist . ,key) `((t3-shell-compose--history . :draft) (t3-shell-compose--editing . :stash)
                                            (t3-shell-viewport--compose-snapshot . :string)))
            (when-let* ((draft (and (boundp plist) (symbol-value plist))))
              (funcall in-string draft key))))))
    found))

(defun t3-shell-secret-redact (string)
  "STRING without the pasted keys it holds, for a file or the kill ring."
  (if (not (text-property-not-all 0 (length string) 't3-shell-pasted-key nil string)) string
    (with-temp-buffer
      (insert string)
      (let ((t3-shell--input-start (point-min)))
        (pcase-dolist (`(,start ,end ,key) (nreverse (t3-shell-secret--texts)))
          (goto-char start)
          (delete-region start end)
          (insert (or (and (eq 'stored (t3-shell-secret-key-state key)) (t3-shell-secret-key-reference key))
                      (format "[%s, not saved]" (or (t3-shell-secret-key-name key) "pasted key")))))
        (remove-text-properties (point-min) (point-max) '(t3-shell-pasted-key nil))
        (buffer-string)))))

(defun t3-shell-secret-check-prompt (&optional verb)
  "Signal a `user-error' while this prompt holds a pasted key.
You can say to send it to the chat as it is, unless VERB names something else
that is about to happen to the prompt, such as \"stashed\"."
  (let ((session (t3-shell-current-session)) text)
    (while (setq text (car (t3-shell-secret--texts)))
      (pcase-let* ((`(,start ,end ,key) text)
                   (name (t3-shell-secret-key-name key))
                   (not-done (format "not %s" (or verb "sent"))))
        (pcase (t3-shell-secret-key-state key)
          ;; Undo brought these back.
          ('stored (t3-shell-secret--replace (list text) (t3-shell-secret-key-reference key)))
          ('dropped (t3-shell-secret--replace (list text) nil))
          ('storing (user-error "T3 is still storing %s; %s.  Try again in a moment" name not-done))
          ('checking (user-error "T3 is still checking whether the pasted text is a key; %s.  Try again in a moment" not-done))
          ('unchecked
           (t3-shell-secret--check session key (buffer-substring-no-properties start end))
           (user-error "T3 first has to check whether the pasted text is a key; %s.  Try again in a moment" not-done))
          ((guard verb)
           (user-error "%s" (substitute-command-keys
                             (format "The prompt holds a pasted key; %s.  \\[t3-shell-add-secret] keeps it out of the chat" not-done))))
          (state
           (let ((same (t3-shell-compose-same-draft session)))
             (unless (yes-or-no-p (if (eq state 'held) (format "The prompt holds the key %s that you pasted.  Send it to the chat as it is? " name)
                                    "T3 could not check whether the pasted text is a key.  Send it to the chat as it is? "))
               (user-error "%s" (substitute-command-keys
                                 "Not sent.  \\[t3-shell-add-secret] keeps the key out of the chat")))
             (unless (funcall same) (user-error "The draft changed meanwhile; not sent"))
             (save-restriction (widen) (t3-shell-secret--mark start end nil)))))))))

;;;; Storing a key

(defun t3-shell-secret--store-pasted-p (texts)
  "Whether TEXTS of this prompt are one whole key, perhaps more than once."
  (save-restriction
    (widen)
    (let ((values (mapcar (lambda (text) (buffer-substring-no-properties (car text) (nth 1 text))) texts)))
      (prog1 (seq-every-p (lambda (value) (string= value (car values))) values)
        (mapc #'clear-string values)))))

(defun t3-shell-secret--digest (start end)
  "What identifies the text from START to END without showing it."
  (save-restriction (widen) (secure-hash 'sha256 (current-buffer) start end)))

(defun t3-shell-secret--stored (session server key digest result failure)
  "Finish storing KEY of a draft of SESSION with T3's RESULT or FAILURE.
SERVER is where it went.  DIGEST is that of a pasted key.  The reference goes
where the key is now, or to the kill ring when it is not there any more."
  (let* ((typed (t3-shell-secret-key-typed key))
         (reference (and (not failure) (alist-get 'text result)))
         (env (t3-shell-session-env session))
         (here (and reference (equal server (cons (t3-shell-env-url env) (t3-shell-env-id env)))))
         (placed
          (and (or here typed)
               (t3-shell-secret--each-draft
                session
                (lambda ()
                  (when-let* ((texts (t3-shell-secret--texts key))
                              ;; Words typed into a pasted key are not for T3 Shell to delete.
                              ((or typed (seq-every-p (lambda (text) (equal digest (t3-shell-secret--digest (car text) (nth 1 text)))) texts))))
                    (if typed (t3-shell-secret--replace texts (and here reference))
                      ;; Undo must not bring the key back.
                      (let ((buffer-undo-list t))
                        (dolist (text (reverse texts)) (t3-shell-secret--replace (list text) reference))))
                    t))))))
    (setf (t3-shell-secret-key-reference key) (and here reference)
          (t3-shell-secret-key-state key) (cond ((and placed here) 'stored) (typed 'dropped) (t 'held)))
    (when (and placed here (not typed))
      ;; The draft may have been in the other composer when it got the key.
      (t3-shell-secret--each-draft session (lambda () (unless (eq t buffer-undo-list) (setq buffer-undo-list nil)))))
    (cond
     (failure (message "T3: %s%s" failure (if typed "" "  The prompt still holds the key")))
     ((and placed here) (message "T3 keeps %s; the prompt names its file" (alist-get 'name result)))
     (t (kill-new reference)
        (message "T3 keeps %s%s; its reference is in the kill ring" (alist-get 'name result)
                 (if here "" (format " on %s, not on the draft's new server" (car server))))))))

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
         (keys (mapcar (lambda (text) (nth 2 text)) (t3-shell-secret--texts)))
         (busy (seq-find (lambda (key) (eq 'storing (t3-shell-secret-key-state key))) keys))
         (key (seq-find (lambda (key) (memq (t3-shell-secret-key-state key) '(held failed unchecked checking))) keys))
         (same (t3-shell-compose-same-draft session))
         (check (lambda ()
                  (unless (and (funcall same) (eq env (t3-shell-session-check-server session)))
                    (user-error "The draft changed meanwhile; nothing was stored")))))
    (unless (t3-shell-env-has-p env "secrets.storePasted")
      (user-error "The T3 server %s cannot store secrets from a prompt; it needs T3 Code 0.1.17" (t3-shell-env-label env)))
    (when busy (user-error "T3 is still storing %s; try again in a moment" (t3-shell-secret-key-name busy)))
    (when (and key (not (t3-shell-secret--store-pasted-p (t3-shell-secret--texts key))))
      (user-error "The pasted key was changed.  Delete it, then type it with this command"))
    (let* ((name (string-trim (read-string (if key "Keep the pasted key out of the chat as: " "Name of the secret (such as API_KEY): ")
                                           (and key (t3-shell-secret-key-name key)))))
           value digest)
      (when (string-empty-p name) (user-error "A secret needs a name"))
      (funcall check)
      (unwind-protect
          (progn
            (pcase-let ((`(,start ,end . ,_) (car (and key (t3-shell-secret--texts key)))))
              (setq value (if key (save-restriction (widen) (buffer-substring-no-properties start end)) (read-passwd (format "%s: " name)))
                    digest (and key (t3-shell-secret--digest start end))))
            (when (string-blank-p value) (user-error "No secret given"))
            (funcall check)
            ;; T3 gives another name to a second key that the prompt would call the same.
            (let ((prompt (t3-shell-secret-redact (t3-shell-prompt-text))))
              (if key (setf (t3-shell-secret-key-name key) name)
                (setq key (t3-shell-secret-key--make :name name :typed t))
                (unless (t3-shell--in-input-p) (goto-char (point-max)))
                (insert (propertize (format "%s (storing…)" name) 't3-shell-pasted-key key 'rear-nonsticky t
                                    'face 't3-shell-mention 'font-lock-face 't3-shell-mention)))
              (setf (t3-shell-secret-key-state key) 'storing)
              (let ((server (cons (t3-shell-env-url env) (t3-shell-env-id env))))
                (t3-shell-request
                 env "store-secret"
                 `((name . ,name) (value . ,value) (prompt . ,(substring-no-properties prompt))
                   ,@(when-let* ((id (t3-shell-session-thread-id session))) `((threadId . ,id))))
                 (lambda (result failure) (t3-shell-secret--stored session server key digest result failure))))))
        (when value (clear-string value))))))

;;;; Noticing a pasted key

(defun t3-shell-secret--check (session key text)
  "Ask the server of SESSION whether TEXT, pasted as KEY, is a key."
  (if (not (eq 'connected (t3-shell-env-state (t3-shell-session-env session))))
      (setf (t3-shell-secret-key-state key) 'unchecked)
    (setf (t3-shell-secret-key-state key) 'checking)
    (t3-shell-request
     (t3-shell-session-env session) "pasted-secret-name" `((text . ,text))
     (lambda (result failure)
       ;; `t3-shell-add-secret' may have taken it meanwhile.
       (when (eq 'checking (t3-shell-secret-key-state key))
         (let ((name (t3-shell-string (alist-get 'name result))))
           (setf (t3-shell-secret-key-name key) name
                 (t3-shell-secret-key-state key) (cond (failure 'failed) (name 'held) (t 'plain)))
           (when name
             (message (substitute-command-keys "This looks like a key.  \\[t3-shell-add-secret] keeps it out of the chat")))))))))

(defun t3-shell-secret-notice-yank (start end)
  "Keep the text just pasted from START to END out of the chat if it is a key."
  (let ((session (t3-shell-current-session))
        (text (buffer-substring-no-properties start end)))
    (when (and (<= 8 (length text) 512)
               ;; One word, or NAME=value.
               (string-match-p "\\`[ \t\n]*\\(?:export[ \t]+\\)?[^ \t\n]+\\(?:[ \t]*=[ \t]*[^ \t\n]+\\)?[ \t\n]*\\'" text)
               (string-match-p "[0-9_-]" text)
               (not (string-search "://" text))
               (t3-shell-env-has-p (t3-shell-session-env session) "secrets.storePasted"))
      (let ((key (t3-shell-secret-key--make :state 'unchecked)))
        (t3-shell-secret--mark start end key)
        (t3-shell-secret--check session key text)))))

(provide 't3-shell-secret)
;;; t3-shell-secret.el ends here
