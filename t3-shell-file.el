;;; t3-shell-file.el --- Remote file preview and viewing for T3 Shell -*- lexical-binding: t; -*-

;;; Commentary:
;; Opens remote Markdown file links via T3 Code's signed asset URLs and
;; workspace/host file-read RPCs when local checkout mapping is absent or
;; browser preview fits best.  A file opens for reading; `e' edits it, and a
;; save goes to the server only while the file there is still the one that was
;; read.  No reply ever replaces text that is not saved yet.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'url-parse)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-util)
(require 't3-shell-context)
(require 't3-shell-markdown)
(require 't3-shell-ssh)

(defvar t3-shell-remote-file-name-function)
(defvar t3-shell-remote-file-edit-mode)
(autoload 't3-shell-actions "t3-shell-actions" nil t)
(declare-function t3-shell--stage-text "t3-shell" (shell text &optional send prompt show))
(declare-function t3-shell--context-workspace "t3-shell" (session))

(defcustom t3-shell-remote-browser-preview-extensions
  '(".html" ".htm" ".pdf" ".png" ".jpg" ".jpeg" ".gif" ".webp" ".svg" ".avif"
    ".mp4" ".webm" ".mov" ".mp3" ".wav" ".ogg" ".m4a")
  "File extensions opened in the system browser via signed T3 asset URLs."
  :type '(repeat string)
  :group 't3-shell)

(defvar-local t3-shell-file--remote-context nil
  "Plist describing the remote T3 file shown in the current viewer buffer.")
(put 't3-shell-file--remote-context 'permanent-local t)

(defun t3-shell-file--remote-access-p (env)
  "Non-nil when ENV's helper advertises remote file read and preview access."
  (let ((caps (alist-get 'helperCapabilities (t3-shell-env-helper-info env))))
    (t3-shell-truthy (alist-get 'remoteFileAccess caps))))

(defun t3-shell-file--browser-preview-p (path)
  "Non-nil when PATH has an extension configured for browser preview."
  (let ((case-fold-search t))
    (and (stringp path)
         (seq-some (lambda (ext) (string-suffix-p ext path t))
                   t3-shell-remote-browser-preview-extensions))))

(defun t3-shell-file--same-host-p (env owner-id)
  "Non-nil when ENV still matches OWNER-ID after handshake completion."
  (and env
       (t3-shell-string owner-id)
       (not (t3-shell-env-handshake-in-flight env))
       (equal owner-id (t3-shell-env-id env))))

(defun t3-shell-file--check-host (env owner-id)
  "Signal, saying what to do, unless ENV is ready and still server OWNER-ID."
  (t3-shell-check-server env owner-id "Open the file from its thread again"))

(defun t3-shell-file--host-identity (env owner-id)
  "Return host identity string for ENV and OWNER-ID without secrets."
  (let ((origin (and env (or (t3-shell--ssh-address (t3-shell-env-url env)) (t3-shell--url-origin (t3-shell-env-url env))))))
    ;; Never copy credentials, query strings or display names as a host identity.
    (cond ((and origin owner-id) (format "%s [%s]" origin owner-id))
          (owner-id)
          (origin)
          (t (user-error "This link does not say which T3 server its file is on")))))

(defun t3-shell-file--copy-location (env owner-id workspace source path suffix)
  "Copy formatted remote file location for ENV and OWNER-ID to the kill ring.
Includes optional WORKSPACE, SOURCE thread id, PATH and SUFFIX."
  (let ((host (t3-shell-file--host-identity env owner-id)))
    (kill-new (concat "Host: " host
                      (if workspace (concat "\nWorkspace: " workspace) "")
                      (if source (concat "\nThread: " source) "")
                      "\nFile: " path suffix))
    (message "Copied file location")))

(defun t3-shell-file--valid-asset-url-p (env url)
  "Non-nil if URL is a same-origin T3 asset URL on ENV without credentials."
  (and (stringp url)
       (not (string-match-p "[[:space:][:cntrl:]]" url))
       (when-let* ((origin (t3-shell--url-origin url))
                   (env-origin (or (t3-shell-env-web-origin env) (t3-shell--url-origin (t3-shell-env-url env))))
                   ((equal origin env-origin))
                   (parsed (url-generic-parse-url url))
                   (path (car (url-path-and-query parsed))))
         (and (not (url-user parsed))
              (string-prefix-p "/api/assets/" path)))))

(defun t3-shell-file--open-mapped (file line column end)
  "Open local or TRAMP FILE and jump to LINE, COLUMN and END range."
  (unless (file-exists-p file)
    (user-error "No such file: %s" file))
  (find-file-other-window file)
  (when line
    (widen)
    (goto-char (point-min))
    (forward-line (1- line))
    (when column (move-to-column (1- column)))
    (when (and end (> end line))
      (message "Lines %d–%d" line end))))

(defun t3-shell-file--preview-in-browser (env owner-id source workspace path inside-workspace &optional on-fallback download)
  "Mint an asset URL on ENV for PATH and open it in the system browser.
Re-verifies OWNER-ID on reply; SOURCE and WORKSPACE scope the T3 lookup
and INSIDE-WORKSPACE selects workspace-file lookup first.  Call
ON-FALLBACK on error if provided; pass DOWNLOAD when downloading."
  ;; ON-FALLBACK can do without the server.
  (unless on-fallback (t3-shell-file--check-host env owner-id))
  (let ((params `((path . ,path)
                  (insideWorkspace . ,(if inside-workspace t :false))
                  ,@(when (t3-shell-string source) `((threadId . ,source)))
                  ,@(when (t3-shell-string workspace) `((cwd . ,workspace)))
                  ,@(when download '((download . t))))))
    (t3-shell-request
     env "file-asset-url" params
     (lambda (result failure)
       (if (not (t3-shell-file--same-host-p env owner-id))
           (message "Ignored stale T3 file preview reply")
         (if failure
             (if on-fallback (funcall on-fallback failure) (message "T3: %s" failure))
           (let ((url (t3-shell-string (alist-get 'url result))))
             (if (t3-shell-file--valid-asset-url-p env url)
                 (browse-url url)
               (if on-fallback
                   (funcall on-fallback "T3 returned an invalid asset URL")
                 (message "T3 returned an invalid asset URL"))))))))))

(defun t3-shell-file--escape-header (text)
  "Escape percent signs in TEXT for safe header-line display."
  (replace-regexp-in-string "%" "%%" (or text "") nil t))

(defun t3-shell-file--context ()
  "What this buffer shows; signal a `user-error' if that is no server file."
  (or t3-shell-file--remote-context (user-error "Not in a remote T3 file buffer")))

(defun t3-shell-remote-file-refresh (&rest _)
  "Reload the current remote T3 file buffer from its server.
Ask before that drops changes you did not save."
  (interactive nil t3-shell-remote-file-mode t3-shell-remote-file-edit-mode)
  (let ((ctx (t3-shell-file--context)))
    (t3-shell-file--check-host (plist-get ctx :env) (plist-get ctx :owner-id))
    (when (or (not (and t3-shell-remote-file-edit-mode (buffer-modified-p)))
              (yes-or-no-p (format "Drop your unsaved changes to %s? " (plist-get ctx :display-path))))
      (t3-shell-file--read-again))))

(defun t3-shell-file--read-again ()
  "Read this buffer's file from its server, in place of the text here.
That text goes only when the server's has come, and not if it changed again."
  (let ((ctx (t3-shell-file--context)))
    (t3-shell-file--view-remote
     (plist-get ctx :env) (plist-get ctx :owner-id) (plist-get ctx :source) (plist-get ctx :workspace)
     (plist-get ctx :path) (plist-get ctx :display-path)
     (plist-get ctx :inside-workspace) (or (plist-get ctx :suffix) "")
     (line-number-at-pos nil t) (1+ (current-column)) nil nil (buffer-chars-modified-tick))))

(defun t3-shell-remote-file-preview ()
  "Open the current remote T3 file via a signed asset URL in the browser."
  (interactive nil t3-shell-remote-file-mode t3-shell-remote-file-edit-mode)
  (let ((ctx (t3-shell-file--context)))
    (let ((env (plist-get ctx :env))
          (owner-id (plist-get ctx :owner-id)))
      (t3-shell-file--check-host env owner-id)
      (t3-shell-file--preview-in-browser
       env owner-id (plist-get ctx :source) (plist-get ctx :workspace)
       (plist-get ctx :path) (plist-get ctx :inside-workspace)))))

(defun t3-shell-remote-file-copy-location ()
  "Copy the host, workspace, thread and path of the current remote file."
  (interactive nil t3-shell-remote-file-mode t3-shell-remote-file-edit-mode)
  (let ((ctx (t3-shell-file--context)))
    (t3-shell-file--copy-location
     (plist-get ctx :env) (plist-get ctx :owner-id) (plist-get ctx :workspace)
     (plist-get ctx :source) (plist-get ctx :display-path)
     (or (plist-get ctx :suffix) ""))))

;;;; Editing

(defun t3-shell-remote-file-edit ()
  "Edit the server file this buffer shows.
\\<t3-shell-remote-file-edit-mode-map>\\[save-buffer] then saves it to the server, and
\\[t3-shell-remote-file-finish] returns to reading.
A file that T3 does not let you write stays read-only, with the reason."
  (interactive nil t3-shell-remote-file-mode)
  (when-let* ((refusal (t3-shell-string (plist-get (t3-shell-file--context) :refusal))))
    (user-error "%s" refusal))
  (t3-shell-remote-file-mode -1)
  (t3-shell-remote-file-edit-mode 1)
  (read-only-mode -1)
  ;; Undo must not go back to before the file was read.
  (setq buffer-undo-list nil)
  (setq-local write-contents-functions '(t3-shell-file--save)
              buffer-offer-save 'always)
  (add-hook 'kill-buffer-query-functions #'t3-shell-file--may-kill-p nil t)
  (add-hook 'kill-emacs-query-functions #'t3-shell-file--may-exit-p)
  (t3-shell-file--set-header))

(defun t3-shell-remote-file-finish ()
  "Return from editing this server file to reading it.
Changes must be saved or dropped first."
  (interactive nil t3-shell-remote-file-edit-mode)
  (t3-shell-file--context)
  (when (buffer-modified-p)
    (user-error "Save your changes first, or drop them with M-x revert-buffer"))
  (t3-shell-file--read-only)
  (t3-shell-file--set-header))

(defun t3-shell-file--read-only ()
  "Show this server file for reading."
  (t3-shell-remote-file-edit-mode -1)
  (read-only-mode 1)
  (t3-shell-remote-file-mode 1))

(defun t3-shell-file--may-kill-p ()
  "Ask before this buffer is killed with changes that are not on the server."
  (or (not t3-shell-remote-file-edit-mode) (not (buffer-modified-p))
      (yes-or-no-p (format "%s has changes that are not saved on its server; kill it anyway? " (buffer-name)))))

(defun t3-shell-file--may-exit-p ()
  "Ask before Emacs exits with changes that are not on their server.
Emacs itself asks only about buffers that visit a file of its own."
  (let ((names (cl-loop for buffer in (buffer-list)
                        when (and (buffer-local-value 't3-shell-remote-file-edit-mode buffer) (buffer-modified-p buffer))
                        collect (buffer-name buffer))))
    (or (null names) (yes-or-no-p (format "Not saved on the server: %s; exit anyway? " (string-join names ", "))))))

(defun t3-shell-file--save (&optional replace)
  "Send this buffer's text to its server, for `write-contents-functions'.
With REPLACE, also when the file changed there.  Return t; the buffer
counts as saved once the server says so."
  (let* ((ctx (t3-shell-file--context)) (env (plist-get ctx :env)) (buffer (current-buffer))
         (name (plist-get ctx :display-path)))
    (condition-case err (t3-shell-file--check-host env (plist-get ctx :owner-id))
      (user-error (user-error "%s is not saved.  %s.  Your changes stay in this buffer" name (cadr err))))
    (if (plist-get ctx :saving)
        (message "Still saving %s; save again when that is done" name)
      (let* ((text (save-restriction (widen) (buffer-substring-no-properties (point-min) (point-max))))
             (tick (buffer-chars-modified-tick)))
        (plist-put ctx :saving t)
        (message "Saving %s on %s…" name (t3-shell-env-label env))
        (t3-shell-request
         env "file-write"
         `((cwd . ,(plist-get ctx :workspace)) (path . ,(plist-get ctx :path))
           (contents . ,(if (plist-get ctx :crlf) (string-replace "\n" "\r\n" text) text))
           ,@(unless replace `((revision . ,(plist-get ctx :revision)))))
         (lambda (result failure)
           (plist-put ctx :saving nil)
           (cond
            ((not failure)
             (plist-put ctx :revision (alist-get 'revision result))
             (if (and (buffer-live-p buffer) (/= tick (with-current-buffer buffer (buffer-chars-modified-tick))))
                 (message "Saved %s on %s, but not what you typed since" name (t3-shell-env-label env))
               (when (buffer-live-p buffer) (with-current-buffer buffer (set-buffer-modified-p nil)))
               (message "Saved %s on %s" name (t3-shell-env-label env))))
            ((and (equal "changed_on_disk" (t3-shell-env-last-error-code env)) (buffer-live-p buffer))
             ;; Prompts must not run inside the helper's process filter.
             (t3-shell--continue-later #'t3-shell-file--resolve-change buffer))
            (t (message "%s is not saved.  %s  Your changes stay in its buffer" name failure)))))))
    t))

(defun t3-shell-file--resolve-change (buffer)
  "Ask what to do with BUFFER, whose file changed on the server meanwhile."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((ctx (t3-shell-file--context)))
        (pcase (completing-read (format "%s changed on %s after you opened it: "
                                        (plist-get ctx :display-path) (t3-shell-env-label (plist-get ctx :env)))
                                '("Show the difference" "Save my text over it" "Read the server's text and drop mine" "Decide later")
                                nil t nil nil "Show the difference")
          ("Show the difference" (t3-shell-file--diff-with-server))
          ("Save my text over it" (t3-shell-file--save t))
          ("Read the server's text and drop mine" (t3-shell-file--read-again))
          (_ (message "Not saved.  Save again to choose")))))))

(defun t3-shell-file--diff-with-server ()
  "Show how this buffer's text differs from the server's file."
  (let* ((ctx (t3-shell-file--context)) (mine (current-buffer)) (env (plist-get ctx :env)) (owner-id (plist-get ctx :owner-id)))
    (t3-shell-file--check-host env owner-id)
    (t3-shell-request
     env "file-read" `((path . ,(plist-get ctx :path)) (cwd . ,(plist-get ctx :workspace)))
     (lambda (result failure)
       (cond (failure (message "T3: %s" failure))
             ((not (t3-shell-file--same-host-p env owner-id)) (message "Ignored stale T3 file read reply"))
             ((buffer-live-p mine)
              (let ((theirs (generate-new-buffer (format "%s on the server" (buffer-name mine)))))
                (with-current-buffer theirs
                  (insert (string-replace "\r\n" "\n" (or (alist-get 'contents result) "")))
                  (set-buffer-modified-p nil))
                (unwind-protect (diff-buffers theirs mine nil t) (kill-buffer theirs))
                (message "Save %s again to choose which text to keep" (plist-get ctx :display-path)))))))))

;;;; Comments and copies

(defun t3-shell-file--comment-shell (ctx)
  "The shell whose draft takes comments on the file CTX describes."
  (let* ((env (plist-get ctx :env)) (source (t3-shell-string (plist-get ctx :source)))
         ;; Another server may have had this address before, or have it now.
         (own-p (lambda (session) (and (equal (plist-get ctx :owner-id) (t3-shell-session-env-id session)) (t3-shell-session-live-p session)))))
    (if source
        (if-let* ((session (t3-shell-find-session env source)) ((funcall own-p session))) (t3-shell-session-buffer session)
          (user-error "Reopen the thread of this file first"))
      (let* ((sessions (seq-filter (lambda (session)
                                     (and (eq env (t3-shell-session-env session)) (funcall own-p session)
                                          (equal (plist-get ctx :workspace) (t3-shell--context-workspace session))))
                                   t3-shell--sessions))
             (choices (mapcar (lambda (session) (cons (buffer-name (t3-shell-session-buffer session)) session)) sessions)))
        (unless sessions (user-error "Open a thread or a draft of this checkout first"))
        (t3-shell-session-buffer (if (cdr choices) (cdr (assoc (t3-shell-read-choice "Comment in thread: " choices) choices))
                                   (car sessions)))))))

(defun t3-shell-remote-file-comment (beg end)
  "Add a comment on the lines from BEG to END to the thread's draft.
Interactively, use the region or the line at point.  The draft gets the
file, its lines, their text and the comment; nothing is sent, so several
comments can go to the agent as one message."
  (interactive (if (use-region-p) (list (region-beginning) (region-end)) (list (point) (point)))
               t3-shell-remote-file-mode t3-shell-remote-file-edit-mode)
  (let* ((ctx (t3-shell-file--context)) (shell (t3-shell-file--comment-shell ctx))
         (beg (save-excursion (goto-char beg) (pos-bol)))
         ;; A region that ends at the start of a line does not include it.
         (end (save-excursion (goto-char (if (> end beg) (max beg (1- end)) end)) (pos-eol)))
         (first (line-number-at-pos beg t)) (last (line-number-at-pos end t))
         (place (format "@%s:L%d%s" (plist-get ctx :display-path) first (if (> last first) (format "-L%d" last) "")))
         (code (buffer-substring-no-properties beg end))
         (comment (string-trim (read-string (format "Comment on %s: " (substring place 1)))))
         (text (concat place "\n" (t3-shell-context--fence code) "\n" comment "\n")))
    (when (string-empty-p comment) (user-error "Write a comment; nothing was added"))
    (unless (buffer-live-p shell)
      (kill-new text)
      (user-error "The thread was closed meanwhile.  Your comment is in the kill ring"))
    (t3-shell--stage-text shell text)
    (deactivate-mark)
    (message "Added to the draft of %s; send it from there" (t3-shell-session-title (t3-shell-buffer-session shell)))))

(defun t3-shell-file--download (env owner-id source workspace path inside-workspace)
  "Copy PATH of ENV to a file on this machine that the user names.
OWNER-ID, SOURCE, WORKSPACE and INSIDE-WORKSPACE are as for
`t3-shell-file--view-remote'."
  (let* ((name (file-name-nondirectory (subst-char-in-string ?\\ ?/ path)))
         (directory (if (file-directory-p "~/Downloads/") "~/Downloads/" "~/"))
         (target (expand-file-name (read-file-name "Download to: " directory (expand-file-name name directory) nil name)))
         (target (if (file-directory-p target) (expand-file-name name target) target)))
    (when (file-remote-p target) (user-error "Choose a file on this machine"))
    (when (or (not (file-exists-p target)) (yes-or-no-p (format "Replace %s? " (abbreviate-file-name target))))
      (t3-shell-file--check-host env owner-id)
      (message "Downloading %s…" name)
      (t3-shell-request
       env "file-download"
       `((path . ,path) (destination . ,target) (insideWorkspace . ,(if inside-workspace t :false))
         ,@(when (t3-shell-string source) `((threadId . ,source)))
         ,@(when (t3-shell-string workspace) `((cwd . ,workspace))))
       (lambda (result failure)
         (if failure (message "T3: %s" failure)
           (message "Downloaded %s" (abbreviate-file-name (alist-get 'path result)))))
       ;; As long as the connection holds: a large file takes its time.
       86400))))

(defun t3-shell-remote-file-download ()
  "Copy the server file this buffer shows to this machine.
That is the file as it is on the server, whole even where this buffer
shows only its start."
  (interactive nil t3-shell-remote-file-mode t3-shell-remote-file-edit-mode)
  (let* ((ctx (t3-shell-file--context)) (env (plist-get ctx :env)))
    (t3-shell-file--check-host env (plist-get ctx :owner-id))
    (t3-shell-file--download env (plist-get ctx :owner-id) (plist-get ctx :source) (plist-get ctx :workspace)
                             (plist-get ctx :path) (plist-get ctx :inside-workspace))))

;;;; Buffers

(defvar-keymap t3-shell-remote-file-mode-map
  :doc "Keymap for `t3-shell-remote-file-mode'."
  "e" #'t3-shell-remote-file-edit
  "<remap> <read-only-mode>" #'t3-shell-remote-file-edit
  "c" #'t3-shell-remote-file-comment
  "d" #'t3-shell-remote-file-download
  "g" #'t3-shell-remote-file-refresh
  "b" #'t3-shell-remote-file-preview
  "w" #'t3-shell-remote-file-copy-location
  "C-c ." #'t3-shell-actions
  "q" #'quit-window)
;; Evil's own e, c, d, b and w keep reading and moving; \\`C-x C-q' edits there too.
(t3-shell--evil-panel-keys t3-shell-remote-file-mode-map)

(define-minor-mode t3-shell-remote-file-mode
  "Minor mode for reading files fetched from T3 Code."
  :lighter " T3-File"
  :keymap t3-shell-remote-file-mode-map
  ;; Evil reads the keys of a minor mode only when it enters a state.
  (when (and (bound-and-true-p evil-local-mode) (fboundp 'evil-normalize-keymaps)) (evil-normalize-keymaps)))

(defvar-keymap t3-shell-remote-file-edit-mode-map
  :doc "Keymap for `t3-shell-remote-file-edit-mode'."
  "<remap> <read-only-mode>" #'t3-shell-remote-file-finish)

(define-minor-mode t3-shell-remote-file-edit-mode
  "Minor mode for editing a file on a T3 server.
Saving the buffer writes the file there."
  :lighter " T3-Edit"
  :keymap t3-shell-remote-file-edit-mode-map)

(defun t3-shell-file--set-header ()
  "Say in the header what this buffer shows and what can be done with it."
  (let ((ctx t3-shell-file--remote-context))
    (setq header-line-format
          (format " T3 [%s]%s%s  %s   %s"
                  (t3-shell-file--escape-header (t3-shell-env-label (plist-get ctx :env)))
                  (cond (t3-shell-remote-file-edit-mode " [editing]")
                        ((plist-get ctx :refusal) " [read-only]")
                        (t ""))
                  (if (plist-get ctx :truncated) " [truncated]" "")
                  (t3-shell-file--escape-header (or (plist-get ctx :display-path) (plist-get ctx :path)))
                  (cond (t3-shell-remote-file-edit-mode (substitute-command-keys "\\[save-buffer] save  C-x C-q done"))
                        ((bound-and-true-p evil-local-mode) (if (plist-get ctx :refusal) "" "C-x C-q edit"))
                        (t (concat (if (plist-get ctx :refusal) "" "e edit  ") "c comment  d download  g refresh")))))))

(defun t3-shell-file--find-buffer (owner-id url workspace path)
  "Find an existing viewer buffer matching OWNER-ID, URL, WORKSPACE and PATH."
  (seq-find
   (lambda (buffer)
     (with-current-buffer buffer
       (and (local-variable-p 't3-shell-file--remote-context)
            t3-shell-file--remote-context
            (equal (plist-get t3-shell-file--remote-context :owner-id) owner-id)
            (equal (plist-get t3-shell-file--remote-context :url) url)
            (equal (plist-get t3-shell-file--remote-context :workspace) workspace)
            (equal (plist-get t3-shell-file--remote-context :path) path))))
   (buffer-list)))

(defun t3-shell-file--populate-buffer (ctx contents truncated)
  "Display remote CONTENTS described by CTX in a read-only viewer buffer.
Mark header when TRUNCATED is non-nil and jump to target position."
  (let* ((crlf (and (string-search "\r\n" contents)
                    (not (string-match-p "\\(?:\\`\\|[^\r]\\)\n" contents))))
         (contents (if crlf (string-replace "\r\n" "\n" contents) contents))
         (env (plist-get ctx :env))
         (owner-id (plist-get ctx :owner-id))
         (url (plist-get ctx :url))
         (workspace (plist-get ctx :workspace))
         (path (plist-get ctx :path))
         (display-path (or (plist-get ctx :display-path) path))
         (base (file-name-nondirectory (subst-char-in-string ?\\ ?/ display-path)))
         (synthetic (concat "/t3-remote/" (if (string-empty-p base) "file" base)))
         (buffer (or (t3-shell-file--find-buffer owner-id url workspace path)
                     (generate-new-buffer
                      (format "*T3 File · %s · %s*"
                              (t3-shell-env-label env)
                              (if (string-empty-p base) "file" base)))))
         (line (plist-get ctx :line))
         (column (plist-get ctx :column))
         (end (plist-get ctx :end)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert contents))
      ;; Never run file-local variables or associate a local save path.
      (let ((enable-local-variables nil)
            (enable-dir-local-variables nil))
        (unwind-protect
            (progn
              (setq buffer-file-name synthetic)
              (condition-case nil
                  (set-auto-mode t)
                (error (fundamental-mode))))
          (setq buffer-file-name nil)))
      (setq t3-shell-file--remote-context (append ctx (list :crlf crlf :truncated truncated)))
      (setq-local revert-buffer-function #'t3-shell-remote-file-refresh)
      (set-buffer-modified-p nil)
      (t3-shell-file--read-only)
      (t3-shell-file--set-header))
    (t3-shell-file--show buffer line column end)))

(defun t3-shell-file--show (buffer line column end)
  "Show BUFFER at LINE and COLUMN, and name the lines up to END; return it."
  ;; Move last: a window already showing the buffer has its own point.
  (pop-to-buffer buffer)
  (widen)
  (goto-char (point-min))
  (when line
    (forward-line (1- line))
    (when column (move-to-column (1- column)))
    (when (and end (> end line))
      (message "Lines %d–%d" line end)))
  buffer)

(defun t3-shell-file--handle-binary (env owner-id source workspace path display-path inside-workspace suffix)
  "Offer browser preview or copy when PATH on ENV is reported as binary.
Re-checks OWNER-ID and preserves SOURCE, WORKSPACE, DISPLAY-PATH,
INSIDE-WORKSPACE and SUFFIX across actions."
  (let ((choice (completing-read
                 (format "Binary file on %s: " (t3-shell-env-label env))
                 '("Preview in browser" "Download" "Copy location" "Cancel")
                 nil t nil nil "Preview in browser")))
    (cond
     ((equal choice "Preview in browser")
      (t3-shell-file--preview-in-browser env owner-id source workspace path inside-workspace))
     ((equal choice "Download")
      (t3-shell-file--download env owner-id source workspace path inside-workspace))
     ((equal choice "Copy location")
      (t3-shell-file--copy-location env owner-id workspace source display-path suffix)))))

(defun t3-shell-file--view-remote (env owner-id source workspace path display-path inside-workspace suffix line column end &optional on-binary discard)
  "Fetch PATH from ENV via `file-read' and open a read-only viewer buffer.
Verify OWNER-ID before showing results; SOURCE and WORKSPACE scope the
RPC, DISPLAY-PATH and INSIDE-WORKSPACE feed buffer metadata, SUFFIX
supports location copy, LINE/COLUMN/END jump to the linked span, and
ON-BINARY overrides the default binary_file handler.
A buffer with unsaved changes to PATH is shown as it is, unless the user
gave them up: DISCARD is the modification tick it had then."
  (if-let* ((edited (t3-shell-file--edited-buffer owner-id (t3-shell-env-url env) workspace path discard)))
      (progn (t3-shell-file--show edited line column end)
             (message "%s has changes that are not saved yet" display-path))
    (t3-shell-file--read-remote env owner-id source workspace path display-path inside-workspace suffix line column end on-binary discard)))

(defun t3-shell-file--edited-buffer (owner-id url workspace path &optional discard)
  "The buffer with unsaved changes to PATH, or nil.
Changes that the user gave up at modification tick DISCARD do not count.
The other arguments are those of `t3-shell-file--find-buffer'."
  (when-let* ((buffer (t3-shell-file--find-buffer owner-id url workspace path))
              ((buffer-modified-p buffer))
              ((not (eql discard (buffer-chars-modified-tick buffer)))))
    buffer))

(defun t3-shell-file--read-remote (env owner-id source workspace path display-path inside-workspace suffix line column end on-binary discard)
  "Do the work of `t3-shell-file--view-remote', whose arguments these are."
  (t3-shell-file--check-host env owner-id)
  (let ((params `((path . ,path)
                  ,@(when (t3-shell-string source) `((threadId . ,source)))
                  ,@(when (t3-shell-string workspace) `((cwd . ,workspace))))))
    (t3-shell-request
     env "file-read" params
     (lambda (result failure)
       (cond
        ((not (t3-shell-file--same-host-p env owner-id))
         (message "Ignored stale T3 file read reply"))
        ;; Editing may have begun while the reply was on its way.
        ((and (not failure) (t3-shell-file--edited-buffer owner-id (t3-shell-env-url env) workspace path discard))
         (message "%s has changes that are not saved yet" display-path))
        (t
         (if failure
             (if (equal (t3-shell-env-last-error-code env) "binary_file")
                 (if on-binary
                     (funcall on-binary failure)
                   ;; Prompts must not run inside the helper's process filter.
                   (t3-shell--continue-later
                    #'t3-shell-file--handle-binary
                    env owner-id source workspace path display-path inside-workspace suffix))
               (message "T3: %s" failure))
           (let ((ctx (list :env env
                            :owner-id owner-id
                            :url (t3-shell-env-url env)
                            :source source
                            :workspace workspace
                            :path path
                            :display-path display-path
                            :inside-workspace inside-workspace
                            :suffix suffix
                            :revision (t3-shell-string (alist-get 'revision result))
                            :refusal (if (assq 'revision result) (alist-get 'refusal result)
                                       "This T3 helper cannot save files; update it with M-x t3-shell-install-helper")
                            :line line
                            :column column
                            :end end)))
             (t3-shell-file--populate-buffer
              ctx
              (or (alist-get 'contents result) "")
              (t3-shell-truthy (alist-get 'truncated result)))))))))))

(defun t3-shell-file--normalize-remote-path (dest path)
  "Normalize decoded PATH for DEST when targeting a remote T3 server."
  (if (and (stringp dest)
           (string-match-p "\\`file:///[a-zA-Z]:" dest)
           (string-prefix-p "/" path))
      (substring path 1)
    path))

(defun t3-shell-file--prompt-action (env owner-id source workspace remote-path display-path inside-workspace suffix line column end mapped)
  "Prompt for how to handle remote file link and execute the chosen action.
Uses ENV, OWNER-ID, SOURCE, WORKSPACE, REMOTE-PATH, DISPLAY-PATH,
INSIDE-WORKSPACE, SUFFIX, LINE, COLUMN, END and optional MAPPED path."
  (let* ((remote-access (and (t3-shell-file--same-host-p env owner-id)
                             (not (t3-shell-env-local-p env))
                             (t3-shell-file--remote-access-p env)
                             (or (t3-shell-string source) (t3-shell-string workspace))))
         (choices (delq nil
                        (list (when remote-access "Preview in browser")
                              (when mapped "Open mapped file in Emacs")
                              (when remote-access "View from T3")
                              "Copy location"
                              "Cancel")))
         (default (if (member (car choices) '("Copy location" "Cancel"))
                      "Cancel"
                    (car choices)))
         (choice (completing-read
                  (format "Remote file on %s: " (t3-shell-file--host-identity env owner-id))
                  choices nil t nil nil default)))
    (cond
     ((equal choice "Preview in browser")
      (t3-shell-file--preview-in-browser env owner-id source workspace remote-path inside-workspace))
     ((equal choice "Open mapped file in Emacs")
      (t3-shell-file--open-mapped mapped line column end))
     ((equal choice "View from T3")
      (t3-shell-file--view-remote
       env owner-id source workspace remote-path display-path inside-workspace suffix line column end))
     ((equal choice "Copy location")
      (t3-shell-file--copy-location env owner-id workspace source display-path suffix)))))

;;;###autoload
(defun t3-shell-file-follow-remote (dest env owner-id source workspace &optional own-session prompt-choice)
  "Follow link DEST on remote ENV for OWNER-ID, SOURCE thread and WORKSPACE.
Relativizes strict in-workspace absolute paths before consulting
`t3-shell-remote-file-name-function', supports browser asset previews and
read-only remote viewing via the helper when OWN-SESSION or SOURCE
provides scope, and prompts when PROMPT-CHOICE is non-nil."
  (if (string-match-p "\\`\\(https?\\|mailto\\):" dest)
      (if (and (t3-shell-env-p env) (t3-shell-ssh-page-p env dest)) (t3-shell-ssh-browse env dest) (browse-url dest))
    (pcase-let* ((pos (t3-shell-markdown-file-position dest t))
                 (`(,path ,line ,column ,end ,suffix)
                  (or pos (user-error "Remote file links must be relative to the T3 workspace")))
                 (same-host (t3-shell-file--same-host-p env owner-id))
                 (remote-access (and same-host
                                     (not (t3-shell-env-local-p env))
                                     (t3-shell-file--remote-access-p env)
                                     (or (t3-shell-string source) (t3-shell-string workspace))))
                 (rel (cond
                       ((t3-shell-markdown--workspace-file-link-p dest path) path)
                       (workspace (t3-shell-markdown--workspace-relative-path path workspace dest))))
                 (inside-workspace (and rel t))
                 (remote-path (cond
                               (inside-workspace rel)
                               ((and remote-access
                                     (t3-shell-markdown--remote-host-path-p dest path))
                                (t3-shell-file--normalize-remote-path dest path))))
                 (display-path (or rel remote-path))
                 (mapped (and inside-workspace
                              same-host
                              (not (t3-shell-env-local-p env))
                              t3-shell-remote-file-name-function
                              ;; A shell's own mapping may identify its checkout without
                              ;; a root. Never pass another thread through a guessed root.
                              (or workspace own-session)
                              (let ((file (funcall t3-shell-remote-file-name-function
                                                   env workspace rel)))
                                (and (stringp file) (file-name-absolute-p file) file)))))
      (unless remote-path
        (user-error "Remote file links must be relative to the T3 workspace"))
      (cond
       (prompt-choice
        (t3-shell-file--prompt-action
         env owner-id source workspace remote-path display-path inside-workspace suffix
         line column end mapped))
       ((not remote-access)
        (if mapped
            (t3-shell-file--open-mapped mapped line column end)
          (let ((host (t3-shell-file--host-identity env owner-id)))
            (when (equal "Copy location"
                         (completing-read (format "No file mapping on %s: " host)
                                          '("Copy location" "Cancel") nil t nil nil "Cancel"))
              (t3-shell-file--copy-location env owner-id workspace source display-path suffix)))))
       ((t3-shell-file--browser-preview-p remote-path)
        (t3-shell-file--preview-in-browser
         env owner-id source workspace remote-path inside-workspace
         (lambda (failure)
           (if (and mapped (file-exists-p mapped))
               (t3-shell-file--open-mapped mapped line column end)
             (message "T3: %s" failure)))))
       (mapped
        (t3-shell-file--open-mapped mapped line column end))
       (t
        (t3-shell-file--view-remote
         env owner-id source workspace remote-path display-path inside-workspace suffix
         line column end))))))

(defun t3-shell-file-image-location (dest env owner-id source workspace own-session callback)
  "Locate image link DEST on remote ENV and call CALLBACK with its location.
The location is (:file FILE) for a mapped local file or (:url URL) for
a T3 asset URL, else nil.  OWNER-ID, SOURCE, WORKSPACE and OWN-SESSION
scope DEST as for `t3-shell-file-follow-remote'.  TRAMP mappings are
never read: they would block, and the asset URL serves the same file."
  (pcase-let* ((`(,path . ,_) (t3-shell-markdown-file-position dest))
               (same-host (t3-shell-file--same-host-p env owner-id))
               (remote-access (and same-host
                                   (not (t3-shell-env-local-p env))
                                   (t3-shell-file--remote-access-p env)
                                   (or (t3-shell-string source) (t3-shell-string workspace))))
               (rel (and path
                         (cond ((t3-shell-markdown--workspace-file-link-p dest path) path)
                               (workspace (t3-shell-markdown--workspace-relative-path path workspace dest)))))
               (remote-path (cond (rel)
                                  ((and path remote-access (t3-shell-markdown--remote-host-path-p dest path))
                                   (t3-shell-file--normalize-remote-path dest path))))
               (mapped (and rel same-host (not (t3-shell-env-local-p env))
                            t3-shell-remote-file-name-function (or workspace own-session)
                            (let ((file (funcall t3-shell-remote-file-name-function env workspace rel)))
                              (and (stringp file) (file-name-absolute-p file)
                                   (not (file-remote-p file)) (file-regular-p file) file)))))
    (cond
     (mapped (funcall callback (list :file mapped)))
     ((and remote-access remote-path)
      (t3-shell-request
       env "file-asset-url"
       `((path . ,remote-path)
         (insideWorkspace . ,(if rel t :false))
         ,@(when (t3-shell-string source) `((threadId . ,source)))
         ,@(when (t3-shell-string workspace) `((cwd . ,workspace))))
       (lambda (result failure)
         (let ((url (and (not failure) (t3-shell-file--same-host-p env owner-id)
                         (t3-shell-string (alist-get 'url result)))))
           (funcall callback (and (t3-shell-file--valid-asset-url-p env url) (list :url url)))))))
     (t (funcall callback nil)))))

(provide 't3-shell-file)
;;; t3-shell-file.el ends here
