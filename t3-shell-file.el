;;; t3-shell-file.el --- Remote file preview and viewing for T3 Shell -*- lexical-binding: t; -*-

;;; Commentary:
;; Opens remote Markdown file links via T3 Code's signed asset URLs and
;; workspace/host file-read RPCs when local checkout mapping is absent or
;; browser preview fits best.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'url-parse)
(require 't3-shell-client)
(require 't3-shell-markdown)

(defvar t3-shell-remote-file-name-function)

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
  (unless (t3-shell-env-ready-p env) (t3-shell-not-connected env))
  (unless (t3-shell-file--same-host-p env owner-id)
    (user-error "A different T3 server now answers at %s.  Open the file from its thread again" (t3-shell-env-url env))))

(defun t3-shell-file--host-identity (env owner-id)
  "Return host identity string for ENV and OWNER-ID without secrets."
  (let ((origin (and env (t3-shell--url-origin (t3-shell-env-url env)))))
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
                   (env-origin (t3-shell--url-origin (t3-shell-env-url env)))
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

(defun t3-shell-remote-file-refresh ()
  "Reload the current remote T3 file buffer from its server."
  (interactive nil t3-shell-remote-file-mode)
  (let ((ctx t3-shell-file--remote-context))
    (unless ctx (user-error "Not in a remote T3 file buffer"))
    (let ((env (plist-get ctx :env))
          (owner-id (plist-get ctx :owner-id)))
      (t3-shell-file--check-host env owner-id)
      (t3-shell-file--view-remote
       env owner-id (plist-get ctx :source) (plist-get ctx :workspace)
       (plist-get ctx :path) (plist-get ctx :display-path)
       (plist-get ctx :inside-workspace) (or (plist-get ctx :suffix) "")
       (line-number-at-pos nil t) (1+ (current-column)) nil))))

(defun t3-shell-remote-file-preview ()
  "Open the current remote T3 file via a signed asset URL in the browser."
  (interactive nil t3-shell-remote-file-mode)
  (let ((ctx t3-shell-file--remote-context))
    (unless ctx (user-error "Not in a remote T3 file buffer"))
    (let ((env (plist-get ctx :env))
          (owner-id (plist-get ctx :owner-id)))
      (t3-shell-file--check-host env owner-id)
      (t3-shell-file--preview-in-browser
       env owner-id (plist-get ctx :source) (plist-get ctx :workspace)
       (plist-get ctx :path) (plist-get ctx :inside-workspace)))))

(defun t3-shell-remote-file-copy-location ()
  "Copy the host, workspace, thread and path of the current remote file."
  (interactive nil t3-shell-remote-file-mode)
  (let ((ctx t3-shell-file--remote-context))
    (unless ctx (user-error "Not in a remote T3 file buffer"))
    (t3-shell-file--copy-location
     (plist-get ctx :env) (plist-get ctx :owner-id) (plist-get ctx :workspace)
     (plist-get ctx :source) (plist-get ctx :display-path)
     (or (plist-get ctx :suffix) ""))))

(defvar-keymap t3-shell-remote-file-mode-map
  :doc "Keymap for `t3-shell-remote-file-mode'."
  "g" #'t3-shell-remote-file-refresh
  "b" #'t3-shell-remote-file-preview
  "w" #'t3-shell-remote-file-copy-location
  "q" #'quit-window)

(define-minor-mode t3-shell-remote-file-mode
  "Minor mode for read-only remote files fetched from T3 Code."
  :lighter " T3-File"
  :keymap t3-shell-remote-file-mode-map)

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
  (let* ((env (plist-get ctx :env))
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
      (setq t3-shell-file--remote-context ctx)
      (set-buffer-modified-p nil)
      (read-only-mode 1)
      (t3-shell-remote-file-mode 1)
      (setq header-line-format
            (format " T3 [%s] [read-only]%s  %s"
                    (t3-shell-file--escape-header (t3-shell-env-label env))
                    (if truncated " [truncated]" "")
                    (t3-shell-file--escape-header display-path))))
    ;; Move last: a window already showing the buffer has its own point.
    (pop-to-buffer buffer)
    (goto-char (point-min))
    (when line
      (forward-line (1- line))
      (when column (move-to-column (1- column)))
      (when (and end (> end line))
        (message "Lines %d–%d" line end)))
    buffer))

(defun t3-shell-file--handle-binary (env owner-id source workspace path display-path inside-workspace suffix)
  "Offer browser preview or copy when PATH on ENV is reported as binary.
Re-checks OWNER-ID and preserves SOURCE, WORKSPACE, DISPLAY-PATH,
INSIDE-WORKSPACE and SUFFIX across actions."
  (let ((choice (completing-read
                 (format "Binary file on %s: " (t3-shell-env-label env))
                 '("Preview in browser" "Copy location" "Cancel")
                 nil t nil nil "Preview in browser")))
    (cond
     ((equal choice "Preview in browser")
      (t3-shell-file--preview-in-browser env owner-id source workspace path inside-workspace))
     ((equal choice "Copy location")
      (t3-shell-file--copy-location env owner-id workspace source display-path suffix)))))

(defun t3-shell-file--view-remote (env owner-id source workspace path display-path inside-workspace suffix line column end &optional on-binary)
  "Fetch PATH from ENV via `file-read' and open a read-only viewer buffer.
Verify OWNER-ID before showing results; SOURCE and WORKSPACE scope the
RPC, DISPLAY-PATH and INSIDE-WORKSPACE feed buffer metadata, SUFFIX
supports location copy, LINE/COLUMN/END jump to the linked span, and
ON-BINARY overrides the default binary_file handler."
  (let ((params `((path . ,path)
                  ,@(when (t3-shell-string source) `((threadId . ,source)))
                  ,@(when (t3-shell-string workspace) `((cwd . ,workspace))))))
    (t3-shell-request
     env "file-read" params
     (lambda (result failure)
       (if (not (t3-shell-file--same-host-p env owner-id))
           (message "Ignored stale T3 file read reply")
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
                            :line line
                            :column column
                            :end end)))
             (t3-shell-file--populate-buffer
              ctx
              (or (alist-get 'contents result) "")
              (t3-shell-truthy (alist-get 'truncated result))))))))))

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
                              (when remote-access "View from T3 (read-only)")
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
     ((equal choice "View from T3 (read-only)")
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
      (browse-url dest)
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
