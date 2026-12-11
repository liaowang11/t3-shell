;;; t3-shell-client.el --- T3 Code helper transport for T3 Shell -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; One Node helper process per T3 environment (server origin).  The helper speaks
;; T3's pinned Effect RPC/WebSocket protocol; this file only frames JSON lines,
;; matches replies to requests, and hands events to `t3-shell-client-event-functions'.
;; Tokens never appear in process arguments: they travel on the helper's stdin.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'seq)
(require 'url-parse)

(declare-function auth-source-search "auth-source" (&rest spec &key &allow-other-keys))
(declare-function url-retrieve "url" (url callback &optional cbargs silent inhibit-cookies))
(declare-function url-retrieve-synchronously "url" (url &optional silent inhibit-cookies timeout))
(defvar url-http-response-status)
(defvar url-http-end-of-headers)

(defgroup t3-shell nil
  "An agent-shell style frontend for T3 Code."
  :group 'applications
  :prefix "t3-shell-")

(defconst t3-shell-version "0.1.3"
  "Version of T3 Shell.")

(defconst t3-shell--directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory holding T3 Shell when loaded.")

(defcustom t3-shell-release-base-url
  "https://github.com/liaowang11/t3-shell/releases/download"
  "Base URL for downloading prebuilt T3 helper assets."
  :type 'string)

(defcustom t3-shell-helper-directory
  (locate-user-emacs-file "t3-shell/")
  "Directory holding downloaded T3 helper assets."
  :type 'directory)

(defcustom t3-shell-auth-directory
  (expand-file-name "auth/" t3-shell-helper-directory)
  "Directory holding per-environment T3 pairing keys and session credentials."
  :type 'directory)

(defcustom t3-shell-auto-install-helper 'ask
  "Whether to download the T3 helper when no local helper is available.
`ask' prompts before downloading, t downloads automatically, and nil
requires running `t3-shell-install-helper' or building from source."
  :type '(choice (const :tag "Ask" ask)
                 (const :tag "Automatically" t)
                 (const :tag "Never" nil)))

(defcustom t3-shell-helper-command nil
  "Command that starts the T3 helper, or nil to locate it automatically.
Never put credentials here."
  :type '(choice (const :tag "Auto-detect" nil)
                 (repeat string)))

(defcustom t3-shell-servers nil
  "T3 servers to connect to, as a list of plists.
Each entry has :url (an HTTP(S) origin).  Authentication defaults to
bearer tokens (:auth nil or :auth bearer), using one of :token-file (a
file holding a session token), :token (a function returning one), or
`auth-source'.  Set :auth to pairing to use a renewable one-time pairing
link and persisted per-environment proof key (via `t3-shell-pair'), with
optional :client-label.  Optional :name labels the environment in lists.
Set :allow-http to t to allow HTTP for that origin over a trusted
encrypted route, such as Tailscale.  Remote origins require HTTPS by
default."
  :type '(repeat (plist :options ((:url string)
                                  (:name string)
                                  (:auth (choice (const :tag "Bearer token" bearer)
                                                 (const :tag "Renewable pairing" pairing)))
                                  (:token-file file)
                                  (:token function)
                                  (:auth-source boolean)
                                  (:client-label string)
                                  (:allow-http boolean)))))

(defcustom t3-shell-request-timeout 60
  "Seconds to wait for a helper reply before giving up on the request.
A timed-out send or approval may still have reached the server."
  :type 'number)

(defcustom t3-shell-reconnect-delays '(1 2 5 10 30)
  "Seconds between reconnect attempts after a dropped connection.
The last value repeats."
  :type '(repeat number))

(defcustom t3-shell-use-auth-source nil
  "When non-nil, look up missing T3 server tokens via `auth-source'."
  :type 'boolean)

(defvar t3-shell-client-event-functions nil
  "Abnormal hook run with (ENV FRAME) for each helper event.
FRAME is the decoded event object; its `event' key names the event.")

(defvar t3-shell-client-state-functions nil
  "Abnormal hook run with (ENV) when an environment's connection state changes.")

(defvar t3-shell--tokens (make-hash-table :test #'equal)
  "Environment URL -> session token.  Kept out of `t3-shell-env' so printed
structures (backtraces, inspectors) never show a token.")

(cl-defstruct (t3-shell-env (:constructor t3-shell-env--make) (:copier nil))
  url name process (pending (make-hash-table :test #'eql)) (next-id 0)
  ;; Fragments of a not-yet-complete NDJSON line, newest first.
  fragments (state 'disconnected) message id
  ;; Whether the user wants this environment connected (drives reconnect).
  wanted (attempt 0) reconnect-timer stderr (stderr-tail "")
  ;; Connect handshake coordination and auth-failure suppression.
  handshake-in-flight (connect-generation 0) auth-failed
  ;; Authentication method (`bearer' or `pairing') and optional client label.
  (auth-mode 'bearer) client-label
  ;; Error code carried by the most recent failed helper RPC reply.
  last-error-code
  ;; Plist (:token-file ... :token ...) used to refresh short-lived tokens on reconnect.
  token-source
  ;; What the server supports, from the connect reply: alist such as ((freshContext . t)).
  capabilities
  ;; The address another T3 server can pair with, or nil on loopback.
  peer-address
  ;; Helper build metadata from connect/helper-info reply.
  helper-info)

(defvar t3-shell--environments (make-hash-table :test #'equal)
  "Environments keyed by server URL.")

(defvar t3-shell-ui-t3-tool-labels)

(defvar t3-shell--empty-object (make-hash-table :test #'equal :size 1)
  "An empty JSON object for requests without parameters.")

(defvar t3-shell--pair-history nil
  "Transient history list cleared immediately so pairing secrets are not saved.")

(defun t3-shell--loopback-url-p (url)
  "Non-nil when URL targets a local loopback host."
  (let ((host (downcase (or (url-host (url-generic-parse-url url)) ""))))
    (member host '("127.0.0.1" "localhost" "::1" "[::1]"))))

(defun t3-shell--http-allowed-p (url &optional allow-http)
  "Return non-nil when URL uses HTTPS, loopback HTTP, or opted-in ALLOW-HTTP."
  (let* ((parsed (url-generic-parse-url url))
         (scheme (downcase (or (url-type parsed) ""))))
    (or (equal scheme "https")
        (and (equal scheme "http")
             (or (eq allow-http t)
                 (t3-shell--loopback-url-p url))))))

(defun t3-shell--url-origin (raw)
  "Extract normalized HTTP(S) origin from RAW URL string, or nil."
  (when (and (stringp raw) (string-match-p "\\`[a-zA-Z][a-zA-Z0-9+.-]*://" raw))
    (let* ((parsed (url-generic-parse-url (string-trim raw)))
           (scheme (downcase (or (url-type parsed) "")))
           (host (url-host parsed))
           (port (url-port parsed)))
      (when (and (member scheme '("http" "https")) (t3-shell-string host))
        (let* ((clean-host (downcase host))
               (bracketed (if (and (string-match-p ":" clean-host)
                                   (not (string-prefix-p "[" clean-host)))
                              (format "[%s]" clean-host)
                            clean-host))
               (default-port (or (null port)
                                 (and (equal scheme "http") (eql port 80))
                                 (and (equal scheme "https") (eql port 443)))))
          (format "%s://%s%s" scheme bracketed (if default-port "" (format ":%d" port))))))))

(defun t3-shell--query-param (query key)
  "Return decoded value of KEY in URL QUERY string, or nil."
  (when (t3-shell-string query)
    (let ((needle (concat key "="))
          found)
      (dolist (pair (split-string query "&" t))
        (when (and (null found) (string-prefix-p needle pair))
          (setq found (url-unhex-string (replace-regexp-in-string "\\+" " " (substring pair (length needle)))))))
      (t3-shell-string found))))

(defun t3-shell--extract-pairing-origin (input)
  "Best-effort backend HTTP(S) origin extracted from pairing INPUT, or nil."
  (let ((trimmed (string-trim (or input ""))))
    (unless (string-empty-p trimmed)
      (let* ((parsed (url-generic-parse-url trimmed))
             (scheme (downcase (or (url-type parsed) ""))))
        (cond
         ((string-match-p "\\`t3code\\(?:-[a-z]+\\)?\\'" scheme)
          (let* ((path-and-query (or (url-filename parsed) ""))
                 (q (and (string-match "\\?\\([^#]*\\)" path-and-query) (match-string 1 path-and-query)))
                 (inner (t3-shell--query-param q "pairingUrl")))
            (when inner (t3-shell--extract-pairing-origin inner))))
         ((member scheme '("http" "https"))
          (let* ((path-and-query (or (url-filename parsed) ""))
                 (q (and (string-match "\\?\\([^#]*\\)" path-and-query) (match-string 1 path-and-query)))
                 (host-param (t3-shell--query-param q "host")))
            (if host-param
                (t3-shell--url-origin (if (string-match-p "\\`[a-zA-Z][a-zA-Z0-9+.-]*://" host-param)
                                          host-param
                                        (concat "https://" (string-trim-left host-param "/"))))
              (t3-shell--url-origin trimmed))))
         (t nil))))))

(defun t3-shell--pairing-url-has-credential-p (input)
  "Non-nil when INPUT already looks like a self-contained pairing link."
  (let ((trimmed (string-trim (or input ""))))
    (or (string-match-p "\\`t3code\\(?:-[a-z]+\\)?://pair\\(?:\\?\\|/\\)" trimmed)
        (string-match-p "[#?&]token=[^&#]+" trimmed))))

(defun t3-shell-env-local-p (env)
  "Non-nil when ENV connects to a local loopback T3 server."
  (t3-shell--loopback-url-p (t3-shell-env-url env)))

(defun t3-shell-environments ()
  "Return every known environment, connected or not, in the order first connected."
  (let (envs)
    (maphash (lambda (_url env) (push env envs)) t3-shell--environments)
    (nreverse envs)))

(defun t3-shell-connected-environments ()
  "Return the connected environments."
  (seq-filter (lambda (env) (eq (t3-shell-env-state env) 'connected)) (t3-shell-environments)))

(defun t3-shell-env-ready-p (env)
  "Non-nil after ENV's connection handshake has finished."
  (and (eq (t3-shell-env-state env) 'connected)
       (not (t3-shell-env-handshake-in-flight env))))

(defun t3-shell-env-by-url (url)
  "Return the environment for server URL, or nil."
  (gethash (t3-shell--environment-key url) t3-shell--environments))

(defun t3-shell-env-by-id (id)
  "Return the environment whose T3 environment id is ID."
  (seq-find (lambda (env) (equal (t3-shell-env-id env) id)) (t3-shell-environments)))

(defun t3-shell-env-label (env)
  "A short human label for ENV."
  (or (t3-shell-env-name env)
      (replace-regexp-in-string "\\`https?://" "" (t3-shell-env-url env))))

(defun t3-shell-env-display-label (env &optional detail)
  "Label ENV, including its origin on an alias collision or when DETAIL is set."
  (let ((label (t3-shell-env-label env)))
    (if (and (t3-shell-env-name env)
             (or detail (seq-some (lambda (other) (and (not (eq env other))
                                                       (equal label (t3-shell-env-label other))))
                                  (t3-shell-environments))))
        (format "%s (%s)" label (t3-shell-env-url env))
      label)))

;;;; JSON helpers

(defun t3-shell-truthy (value)
  "Non-nil when JSON VALUE is neither null nor false."
  (and value (not (eq value :false))))

(defun t3-shell-string (value)
  "VALUE when it is a non-empty string."
  (and (stringp value) (not (string-empty-p value)) value))

(defun t3-shell-get (object &rest keys)
  "Follow KEYS (symbols) through nested alist OBJECT."
  (while (and keys object)
    (setq object (and (listp object) (alist-get (pop keys) object))))
  object)

(defun t3-shell--one-line (text)
  "Normalize runs of whitespace in TEXT for a one-line label."
  (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " (or text ""))))

(defun t3-shell--completion-table (candidates category annotate)
  "Keep CANDIDATES in order, annotated by ANNOTATE under CATEGORY."
  (lambda (string predicate action)
    (if (eq action 'metadata)
        `(metadata (category . ,category) (annotation-function . ,annotate)
                   (display-sort-function . identity) (cycle-sort-function . identity))
      (complete-with-action action candidates string predicate))))

;;;; Helper resolution and installation

(defun t3-shell--source-directory ()
  "Return the directory holding `t3-shell-client.el', resolving symlinks."
  (let ((source (or (locate-library "t3-shell-client.el")
                    load-file-name
                    buffer-file-name)))
    (if source
        (file-name-directory (file-truename source))
      t3-shell--directory)))

(defun t3-shell--source-helper-pin ()
  "Return the checkout's expected T3 revision and tag, or nil when unavailable."
  (let ((lock (expand-file-name "t3code.lock.json" (t3-shell--source-directory))))
    (condition-case nil
        (with-temp-buffer
          (insert-file-contents lock)
          (let* ((entry (json-parse-buffer :object-type 'alist))
                 (rev (alist-get 'rev entry))
                 (tag (alist-get 'tag entry)))
            (when (and (stringp rev) (string-match-p "\\`[[:xdigit:]]\\{40\\}\\'" rev)
                       (t3-shell-string tag))
              (cons rev tag))))
      (error nil))))

(defun t3-shell--helper-pin-warning (info)
  "Describe INFO's T3 source mismatch without rejecting explicit helper overrides."
  (when-let* ((expected (t3-shell--source-helper-pin))
              (actual (t3-shell-string (alist-get 't3CodeRev info)))
              ((not (string-equal (downcase actual) (downcase (car expected))))))
    (format "helper uses T3 %s (%s); this checkout expects %s (%s). Build the helper from this checkout, or use its matching release tag"
            (or (t3-shell-string (alist-get 't3CodeTag info)) "unknown")
            (substring actual 0 (min 8 (length actual)))
            (cdr expected) (substring (car expected) 0 8))))

(defun t3-shell--cached-helper-path (&optional version)
  "Return the cached helper script path for VERSION."
  (expand-file-name (format "v%s/helper.mjs" (or version t3-shell-version))
                    t3-shell-helper-directory))

(defun t3-shell--parse-sha256sums (content filename)
  "Return the expected SHA-256 hex digest for FILENAME from CONTENT, or nil."
  (let ((case-fold-search t)
        found)
    (dolist (line (split-string (or content "") "\n" t))
      (when (string-match "\\`\\([0-9a-f]\\{64\\}\\)[ \t]+\\*?\\(?:\\./\\)?\\(.+\\)\\'"
                          (string-trim line))
        (when (equal (match-string 2 (string-trim line)) filename)
          (setq found (downcase (match-string 1 (string-trim line)))))))
    found))

(defun t3-shell--download-body (url &optional transport-error)
  "Return the raw body of URL in the current URL buffer."
  (let ((status (and (boundp 'url-http-response-status) url-http-response-status)))
    (cond
     ((eql status 404)
      (user-error "No matching release asset at %s; build dist/helper.mjs from the same T3 Shell checkout" url))
     (transport-error (error "Download failed for %s: %s" url (error-message-string transport-error)))
     ((not (eql status 200))
      (error "Download failed for %s (HTTP %s)" url (or status "unknown")))))
  (goto-char (point-min))
  ;; `url-http' leaves its marker on the blank line ending the headers.
  (let* ((start (cond
                 ((and (boundp 'url-http-end-of-headers)
                       url-http-end-of-headers
                       (> url-http-end-of-headers (point-min)))
                  (goto-char url-http-end-of-headers)
                  (if (looking-at "\r?\n") (match-end 0) (point)))
                 ((re-search-forward "\r?\n\r?\n" nil t) (point))
                 (t (point-min))))
         (body (buffer-substring-no-properties start (point-max))))
    (if (multibyte-string-p body) (encode-coding-string body 'raw-text) body)))

(defun t3-shell--download-bytes (url callback)
  "Call CALLBACK with URL's raw body and error, fetching synchronously."
  (let ((result
         (condition-case err
             (progn
               (unless (fboundp 'url-retrieve-synchronously) (require 'url))
               (let ((buffer (url-retrieve-synchronously url t t 60)))
                 (unless (buffer-live-p buffer) (error "Failed to download %s" url))
                 (unwind-protect
                     (cons (with-current-buffer buffer (t3-shell--download-body url)) nil)
                   (kill-buffer buffer))))
           (error (cons nil err)))))
    (funcall callback (car result) (cdr result))))

(defun t3-shell--download-bytes-async (url callback)
  "Call CALLBACK with URL's raw body and error when the download finishes."
  (let (buffer timer done)
    (cl-labels ((finish (bytes err)
                  (unless done
                    (setq done t)
                    (when timer (cancel-timer timer))
                    (funcall callback bytes err))))
      (condition-case err
          (progn
            (unless (fboundp 'url-retrieve) (require 'url))
            (setq buffer
                  (url-retrieve
                   url
                   (lambda (status)
                     (let ((response (current-buffer)))
                       ;; Let url-http finish processing the current response
                       ;; before starting the next request.
                       (run-at-time
                        0 nil
                        (lambda ()
                          (let ((result
                                 (unwind-protect
                                     (unless done
                                       (condition-case err
                                           (cons (with-current-buffer response
                                                   (t3-shell--download-body url (plist-get status :error))) nil)
                                         (error (cons nil err))))
                                   (when (buffer-live-p response) (kill-buffer response))
                                   (when (buffer-live-p buffer) (kill-buffer buffer)))))
                            (unless done (finish (car result) (cdr result))))))))
                   nil t t))
            (unless done
              (setq timer
                    (run-at-time 60 nil
                                 (lambda ()
                                   (finish nil (list 'error (format "Timed out downloading %s" url)))
                                   (when (buffer-live-p buffer) (kill-buffer buffer)))))))
        (error (finish nil err))))))

(defun t3-shell--write-binary-file (file bytes)
  "Atomically write unibyte BYTES to FILE."
  (let* ((dir (file-name-directory file))
         (_ (make-directory dir t))
         (tmp (make-temp-file (expand-file-name ".helper-" dir))))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'binary)
                (write-region-annotate-functions nil)
                (write-region-post-annotation-function nil))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert bytes)
              (write-region (point-min) (point-max) tmp nil 'silent)))
          (rename-file tmp file t))
      (when (file-exists-p tmp)
        (delete-file tmp)))))

(defun t3-shell--install-helper (version target download finish)
  "Verify and install VERSION to TARGET using DOWNLOAD, then call FINISH."
  (let ((base (format "%s/v%s/" (string-remove-suffix "/" t3-shell-release-base-url) version)))
    (cl-labels ((fetch (name use)
                  (funcall download (concat base name)
                           (lambda (bytes err)
                             (if err
                                 (funcall finish nil err)
                               (condition-case err
                                   (funcall use bytes)
                                 (error (funcall finish nil err))))))))
      (fetch "SHA256SUMS"
             (lambda (raw)
               (let* ((sums (decode-coding-string raw 'utf-8))
                      (expected (or (t3-shell--parse-sha256sums sums "helper.mjs")
                                    (error "SHA256SUMS for v%s does not list helper.mjs" version))))
                 (fetch "helper.mjs"
                        (lambda (bytes)
                          (let ((actual (secure-hash 'sha256 bytes)))
                            (unless (equal actual expected)
                              (error "Checksum mismatch for helper.mjs v%s (expected %s, got %s)"
                                     version expected actual)))
                          (t3-shell--write-binary-file target bytes)
                          (funcall download (concat base "T3-LICENSE")
                                   (lambda (license err)
                                     (unless err
                                       (ignore-errors
                                         (let ((digest (t3-shell--parse-sha256sums sums "T3-LICENSE")))
                                           (when (or (null digest) (equal (secure-hash 'sha256 license) digest))
                                             (t3-shell--write-binary-file
                                              (expand-file-name "T3-LICENSE" (file-name-directory target))
                                              license)))))
                                     (funcall finish target nil)))))))))))

;;;###autoload
(defun t3-shell-install-helper (&optional version force callback)
  "Download and verify the prebuilt T3 helper for VERSION from GitHub Releases.
Interactively, reinstall in the background and report the result.  From
Lisp, reuse the cache unless FORCE is non-nil.  With CALLBACK, download
in the background and call it with (PATH ERROR); otherwise return the
installed path synchronously or signal an error."
  (interactive
   (list nil t (lambda (_path err)
                 (when err
                   (message "T3 Shell: helper installation failed: %s" (error-message-string err))))))
  (let* ((ver (or version t3-shell-version))
         (target (t3-shell--cached-helper-path ver))
         result failure)
    (if (and (not force) (file-exists-p target))
        (if callback (funcall callback target nil) target)
      (when callback (message "T3 Shell: downloading helper v%s…" ver))
      (t3-shell--install-helper
       ver target (if callback #'t3-shell--download-bytes-async #'t3-shell--download-bytes)
       (lambda (path err)
         (when path (message "T3 Shell: installed helper v%s to %s" ver path))
         (if callback (funcall callback path err)
           (setq result path failure err))))
      (when failure (signal (car failure) (cdr failure)))
      result)))

(defun t3-shell--resolve-helper-command (&optional allow-install)
  "Return the command list to start the T3 helper.
When ALLOW-INSTALL is non-nil, obey `t3-shell-auto-install-helper' if no
local or cached helper exists."
  (or t3-shell-helper-command
      (when-let* ((exe (executable-find "t3-shell-helper")))
        (list exe))
      (let ((candidates (delete-dups
                         (delq nil
                               (list (expand-file-name "dist/helper.mjs" (t3-shell--source-directory))
                                     (and t3-shell--directory
                                          (expand-file-name "dist/helper.mjs" t3-shell--directory)))))))
        (when-let* ((local (seq-find #'file-exists-p candidates)))
          (list "node" local)))
      (let ((cached (t3-shell--cached-helper-path)))
        (cond
         ((file-exists-p cached) (list "node" cached))
         ((and allow-install
               (or (eq t3-shell-auto-install-helper t)
                   (and (eq t3-shell-auto-install-helper 'ask)
                        (y-or-n-p (format "T3 Shell helper v%s is not installed.  Download from GitHub Releases? "
                                          t3-shell-version)))))
          (list "node" (t3-shell-install-helper t3-shell-version)))
         (t (user-error "No T3 helper found; run M-x t3-shell-install-helper or build dist/helper.mjs"))))))

;;;; Process plumbing

(defun t3-shell-env-token (env)
  "ENV's session token."
  (gethash (t3-shell-env-url env) t3-shell--tokens))

(defun t3-shell--redact (env text)
  (let ((token (t3-shell-env-token env)))
    (if (and (stringp text) (t3-shell-string token))
        (replace-regexp-in-string (regexp-quote token) "[redacted]" text t t)
      text)))

(defun t3-shell--stderr-filter (process chunk)
  "Record redacted stderr CHUNK on PROCESS's environment, keeping the tail."
  (when-let* ((env (process-get process 't3-shell-env)))
    (let* ((combined (concat (or (t3-shell-env-stderr-tail env) "")
                             (t3-shell--redact env chunk)))
           (len (length combined)))
      (setf (t3-shell-env-stderr-tail env)
            (if (> len 2000) (substring combined (- len 2000)) combined)))))

(defun t3-shell--format-stderr-tail (env)
  "Return a compact summary of ENV's captured stderr tail, or nil."
  (let ((tail (string-trim (or (t3-shell-env-stderr-tail env) ""))))
    (unless (string-empty-p tail)
      (let* ((lines (last (split-string tail "\n" t) 3))
             (joined (string-join lines " | ")))
        (if (> (length joined) 300)
            (substring joined (- (length joined) 300))
          joined)))))

(defun t3-shell--auth-failure-symbol (code)
  "Map helper error CODE to a `t3-shell-env-auth-failed' value."
  (pcase code
    ("unpaired" 'unpaired)
    ("re-pair" 're-pair)
    ("env_mismatch" 'env-mismatch)
    ("clock_skew" 'clock-skew)
    ("unsupported_server" 'unsupported-server)
    ("unsupported_helper" 'unsupported-helper)
    (_ t)))

(defun t3-shell--auth-failure-p (message &optional code)
  "Non-nil when disconnect MESSAGE or CODE indicates an authentication failure."
  (or (member code '("auth" "re-pair" "unpaired" "env_mismatch" "clock_skew" "unsupported_server" "unsupported_helper"))
      (and (stringp message)
           (string-match-p
            "rejected the session credential\\|lacks the orchestration:read"
            message))))

(defun t3-shell--cancel-reconnect (env)
  "Cancel any scheduled reconnect for ENV."
  (when (timerp (t3-shell-env-reconnect-timer env))
    (cancel-timer (t3-shell-env-reconnect-timer env))
    (setf (t3-shell-env-reconnect-timer env) nil)))

(defun t3-shell--stop-helper (env)
  "Stop ENV's helper process and clear its reconnect timer."
  (t3-shell--cancel-reconnect env)
  (when (process-live-p (t3-shell-env-process env))
    (delete-process (t3-shell-env-process env))))

(defun t3-shell--set-state (env state &optional message code)
  (let ((changed (not (eq state (t3-shell-env-state env))))
        (stop-helper nil)
        (schedule-reconnect nil)
        (notify-msg nil))
    (setf (t3-shell-env-state env) state
          (t3-shell-env-message env) (t3-shell--redact env message))
    (when (eq state 'connected)
      (setf (t3-shell-env-attempt env) 0
            (t3-shell-env-auth-failed env) nil))
    (when (and (eq state 'disconnected) (t3-shell-env-wanted env))
      (cond
       ((equal code "incompatible_descriptor")
        (setf (t3-shell-env-wanted env) nil
              stop-helper t
              notify-msg (format "T3 Shell (%s): %s" (t3-shell-env-label env) (t3-shell-env-message env))))
       ((t3-shell--auth-failure-p message code)
          (if (or (eq (t3-shell-env-auth-mode env) 'pairing)
                  (member code '("re-pair" "unpaired" "env_mismatch" "clock_skew" "unsupported_server" "unsupported_helper")))
              (let ((reason-sym (t3-shell--auth-failure-symbol code)))
                (setf (t3-shell-env-auth-failed env) reason-sym
                      (t3-shell-env-wanted env) nil
                      stop-helper t
                      notify-msg (pcase reason-sym
                                   ('unpaired (format "T3 Shell: %s is not paired yet; run M-x t3-shell-pair" (t3-shell-env-label env)))
                                   ('env-mismatch (format "T3 Shell: %s identity changed; re-pair with M-x t3-shell-pair" (t3-shell-env-label env)))
                                   ('clock-skew (format "T3 Shell: DPoP clock skew on %s; check local and server clocks" (t3-shell-env-label env)))
                                   ('unsupported-helper message)
                                   ('unsupported-server (format "T3 Shell: %s does not support renewable pairing; use :auth bearer" (t3-shell-env-label env)))
                                   (_ (format "T3 Shell: pairing expired or revoked for %s; re-pair with M-x t3-shell-pair" (t3-shell-env-label env))))))
            (let ((old (t3-shell-env-token env)))
              (t3-shell--refresh-token env)
              (let ((new (t3-shell-env-token env)))
                (if (and (not (t3-shell-env-auth-failed env))
                         (t3-shell-string new)
                         (not (equal old new)))
                    (setf (t3-shell-env-auth-failed env) 'retried
                          schedule-reconnect t)
                  (setf (t3-shell-env-auth-failed env) t
                        (t3-shell-env-wanted env) nil
                        stop-helper t
                        notify-msg (format "T3 Shell: authentication failed for %s; update the token before reconnecting"
                                           (t3-shell-env-label env))))))))
       (t (setq schedule-reconnect t))))
    (when (or changed stop-helper)
      (run-hook-with-args 't3-shell-client-state-functions env))
    (when stop-helper (t3-shell--stop-helper env))
    (when notify-msg (message "%s" notify-msg))
    (when schedule-reconnect (t3-shell--schedule-reconnect env))))

(defun t3-shell--finish (env entry result failure)
  (cancel-timer (car entry))
  (when-let* ((callback (cdr entry)))
    (condition-case err
        (funcall callback result (t3-shell--redact env failure))
      (error (message "T3 Shell callback error: %s" (error-message-string err))))))

(defun t3-shell--fail-pending (env failure)
  (let ((pending (t3-shell-env-pending env)) entries)
    (maphash (lambda (_id entry) (push entry entries)) pending)
    (clrhash pending)
    (dolist (entry entries) (t3-shell--finish env entry nil failure))))

(defun t3-shell--dispatch (env frame)
  (let ((event (alist-get 'event frame)))
    (cond
     ((equal event "connection")
      (let ((state (pcase (alist-get 'state frame)
                     ("connected" 'connected) ("connecting" 'connecting) (_ 'disconnected))))
        (t3-shell--set-state env state (alist-get 'message frame) (alist-get 'code frame))))
     ((equal event "provider-status-error")
      (message "T3 Shell (%s): %s" (t3-shell-env-label env) (alist-get 'message frame)))
     (event (run-hook-with-args 't3-shell-client-event-functions env frame))
     (t
      (let* ((id (alist-get 'id frame))
             (entry (gethash id (t3-shell-env-pending env))))
        (when entry
          (remhash id (t3-shell-env-pending env))
          (setf (t3-shell-env-last-error-code env)
                (when (alist-get 'error frame) (alist-get 'errorCode frame)))
          (t3-shell--finish env entry (alist-get 'result frame) (alist-get 'error frame))))))))

(defun t3-shell--filter (process chunk)
  "Decode newline-delimited helper output without rescanning partial lines.
PROCESS's utf-8-unix decoder handles multibyte characters across CHUNKs."
  (when-let* ((env (process-get process 't3-shell-env)))
    (let ((parts (t3-shell-env-fragments env)) (start 0) newline lines)
      (while (setq newline (string-search "\n" chunk start))
        (let ((tail (substring chunk start newline)))
          (push (if parts (mapconcat #'identity (nreverse (cons tail parts)) "") tail) lines))
        (setq parts nil start (1+ newline)))
      (when (< start (length chunk)) (push (substring chunk start) parts))
      ;; Save the trailing partial line before calling potentially reentrant handlers.
      (setf (t3-shell-env-fragments env) parts)
      (dolist (line (nreverse lines))
        (let ((frame (condition-case nil
                         (json-parse-string line :object-type 'alist :array-type 'list
                                            :null-object nil :false-object :false)
                       (json-error nil))))
          (if (consp frame)
              (t3-shell--dispatch env frame)
            (message "T3 Shell: ignored an invalid helper frame")))))))

(defun t3-shell--sentinel (process _event)
  (unless (process-live-p process)
    (when-let* ((env (process-get process 't3-shell-env)))
      (when (eq (t3-shell-env-process env) process)
        (setf (t3-shell-env-process env) nil (t3-shell-env-fragments env) nil)
        (when (process-live-p (t3-shell-env-stderr env)) (delete-process (t3-shell-env-stderr env)))
        (let* ((tail (t3-shell--format-stderr-tail env))
               (suffix (if tail (format ": %s" tail) ""))
               (preserved (and (eq (t3-shell-env-state env) 'disconnected)
                               ;; A terminal handshake stops its helper; retain the reason.
                               (or (not (t3-shell-env-wanted env)) (t3-shell-env-auth-failed env))
                               (t3-shell-env-message env))))
          (t3-shell--fail-pending env (or preserved
                                         (format "The T3 helper stopped (%s); an unacknowledged request may have run%s"
                                                 (process-exit-status process) suffix)))
          (unless preserved
            (t3-shell--set-state env 'disconnected (format "The T3 helper stopped%s" suffix))))))))

(defun t3-shell--start-helper (env)
  (or (and (process-live-p (t3-shell-env-process env)) (t3-shell-env-process env))
      (let* ((command (t3-shell--resolve-helper-command t))
             (script-dir (and (cdr command) (file-name-directory (car (last command)))))
             (default-directory (cond ((and script-dir (file-directory-p script-dir)) script-dir)
                                      ((and t3-shell--directory (file-directory-p t3-shell--directory))
                                       t3-shell--directory)
                                      (t temporary-file-directory)))
             (_ (setf (t3-shell-env-stderr-tail env) ""))
             (stderr (make-pipe-process :name "t3-shell-helper-stderr" :noquery t
                                        :filter #'t3-shell--stderr-filter))
             (_ (process-put stderr 't3-shell-env env))
             (process (condition-case err
                          (make-process :name "t3-shell-helper" :command command
                                        :connection-type 'pipe :coding 'utf-8-unix :noquery t
                                        :stderr stderr :filter #'t3-shell--filter
                                        :sentinel #'t3-shell--sentinel)
                        (error (delete-process stderr) (signal (car err) (cdr err))))))
        (process-put process 't3-shell-env env)
        (setf (t3-shell-env-process env) process (t3-shell-env-stderr env) stderr
              (t3-shell-env-fragments env) nil)
        process)))

(defun t3-shell-request (env method params &optional callback timeout)
  "Send METHOD with PARAMS to ENV's helper; call CALLBACK with (RESULT ERROR).
PARAMS is an alist (or nil).  Returns the request id."
  (let* ((process (t3-shell-env-process env))
         (id (cl-incf (t3-shell-env-next-id env))))
    (unless (process-live-p process)
      (if callback (funcall callback nil "The T3 helper is not running")
        (user-error "T3 environment %s is not connected" (t3-shell-env-label env))))
    (when (process-live-p process)
      (let ((timer (run-at-time (or timeout t3-shell-request-timeout) nil
                                (lambda ()
                                  (when-let* ((entry (gethash id (t3-shell-env-pending env))))
                                    (remhash id (t3-shell-env-pending env))
                                    (t3-shell--finish env entry nil
                                                      (format "T3 did not answer %s in time; it may still have run" method)))))))
        (puthash id (cons timer callback) (t3-shell-env-pending env))
        (condition-case nil
            (process-send-string process (concat (json-serialize `((id . ,id) (method . ,method)
                                                                    (params . ,(or params t3-shell--empty-object))))
                                                 "\n"))
          (error (remhash id (t3-shell-env-pending env))
                 (t3-shell--finish env (cons timer callback) nil "Could not write to the T3 helper")))))
    id))

(defun t3-shell-request-sync (env method &optional params timeout)
  "Call METHOD on ENV and wait for its result; signal an error on failure."
  (let (done result failure)
    (t3-shell-request env method params (lambda (value err) (setq result value failure err done t)) timeout)
    (let ((deadline (+ (float-time) (or timeout t3-shell-request-timeout))))
      (while (and (not done) (< (float-time) deadline))
        (accept-process-output nil 0.05)))
    (cond ((not done) (error "T3 did not answer %s" method))
          (failure (error "%s" failure))
          (t result))))

;;;; Connecting

(defun t3-shell--auth-source-token (url)
  "Look up a secret for T3 server URL via `auth-source', or nil."
  (when url
    (let* ((parsed (url-generic-parse-url url))
           (host (url-host parsed))
           (port (url-port parsed)))
      (when (t3-shell-string host)
        (unless (fboundp 'auth-source-search) (require 'auth-source))
        (when-let* ((found (car (apply #'auth-source-search
                                       `(:host ,host
                                               ,@(and port `(:port ,port))
                                               :require (:secret)
                                               :max 1))))
                    (secret (plist-get found :secret))
                    (value (if (functionp secret) (funcall secret) secret)))
          (t3-shell-string (string-trim value)))))))

(defun t3-shell--server-token (server &optional no-prompt)
  (let ((file (plist-get server :token-file))
        (fn (plist-get server :token)))
    (cond (fn (funcall fn))
          (file (with-temp-buffer (insert-file-contents (expand-file-name file))
                                  (string-trim (buffer-string))))
          ((and (or t3-shell-use-auth-source (plist-get server :auth-source))
                (t3-shell--auth-source-token (plist-get server :url))))
          (no-prompt nil)
          (t (read-passwd (format "T3 token for %s: " (plist-get server :url)))))))

(defun t3-shell--bare-origin (url)
  "Normalize a bare HTTP(S) URL, never a path, credential or pairing link."
  (let ((case-fold-search t))
    (when (and (stringp url)
               (string-match-p (rx bos "http" (? "s") "://"
                                   (or (seq "[" (+ (any "0-9a-fA-F:.")) "]")
                                       (+ (or alnum (any "._-"))))
                                   (? (seq ":" (+ digit))) (? "/") eos)
                               url))
      (t3-shell--url-origin url))))

(defun t3-shell--environment-key (url)
  "Canonical registry key for a bare origin; retain all other URLs verbatim."
  (or (t3-shell--bare-origin url) url))

(defun t3-shell--configured-server (url)
  "Find URL's configured server, accepting equivalent spellings of a bare origin."
  (let ((origin (t3-shell--bare-origin url)))
    (or (seq-find (lambda (server) (equal (plist-get server :url) url)) t3-shell-servers)
        (and origin (seq-find (lambda (server) (equal (t3-shell--bare-origin (plist-get server :url)) origin))
                              t3-shell-servers)))))

(defun t3-shell--server-auth-mode (server)
  "Validate and return SERVER's authentication mode symbol (`bearer' or `pairing')."
  (let ((mode (or (plist-get server :auth) 'bearer)))
    (unless (memq mode '(bearer pairing))
      (user-error "Invalid :auth mode %S for T3 server %s (expected `bearer' or `pairing')"
                  mode (or (plist-get server :url) server)))
    (when (and (eq mode 'pairing)
               (or (plist-get server :token-file)
                   (plist-get server :token)
                   (plist-get server :auth-source)))
      (user-error "T3 server %s uses :auth pairing and cannot set :token-file, :token, or :auth-source"
                  (or (plist-get server :url) server)))
    mode))

(defun t3-shell--switch-auth-mode (env new-mode)
  "Transition ENV to NEW-MODE (`bearer' or `pairing'), stopping any running helper."
  (unless (eq (t3-shell-env-auth-mode env) new-mode)
    (t3-shell--stop-helper env)
    (setf (t3-shell-env-state env) 'disconnected
          (t3-shell-env-attempt env) 0
          (t3-shell-env-auth-failed env) nil
          (t3-shell-env-auth-mode env) new-mode)
    (when (eq new-mode 'pairing)
      (remhash (t3-shell-env-url env) t3-shell--tokens)
      (setf (t3-shell-env-token-source env) nil))))

(defun t3-shell--schedule-reconnect (env)
  (unless (timerp (t3-shell-env-reconnect-timer env))
    (let* ((attempt (t3-shell-env-attempt env))
           (delay (nth (min attempt (1- (length t3-shell-reconnect-delays))) t3-shell-reconnect-delays)))
      (setf (t3-shell-env-attempt env) (1+ attempt)
            (t3-shell-env-reconnect-timer env)
            (run-at-time delay nil
                         (lambda ()
                           (setf (t3-shell-env-reconnect-timer env) nil)
                           (when (and (t3-shell-env-wanted env)
                                      (eq (t3-shell-env-state env) 'disconnected))
                             (t3-shell--connect env nil))))))))

(defvar t3-shell--supplied-token-env nil
  "Environment whose immediate bearer handshake already has its explicit token.")

(defun t3-shell--refresh-token (env)
  "Refresh ENV's cached token from its configured source when available."
  (let* ((url (t3-shell-env-url env))
         (source (or (t3-shell-env-token-source env)
                     (t3-shell--configured-server url)
                     (list :url url))))
    ;; A rejected credential already sampled its replacement.  Use that value
    ;; for the one permitted retry rather than advancing the source again.
    (when (and (not (eq (t3-shell-env-auth-failed env) 'retried))
               (or (plist-get source :token) (plist-get source :token-file)
                   t3-shell-use-auth-source (plist-get source :auth-source)))
      (when-let* ((fresh (condition-case nil
                             (cond ((plist-get source :token) (funcall (plist-get source :token)))
                                   ((plist-get source :token-file)
                                    (with-temp-buffer
                                      (insert-file-contents (expand-file-name (plist-get source :token-file)))
                                      (string-trim (buffer-string))))
                                   ((or t3-shell-use-auth-source (plist-get source :auth-source))
                                    (t3-shell--auth-source-token url)))
                           (error nil)))
                  ((t3-shell-string fresh)))
        (puthash url fresh t3-shell--tokens)))))

(defun t3-shell--pairing-request (env method params callback)
  "Check the running helper before passing pairing METHOD and PARAMS to it.
Old release bundles may report the same version as development Elisp."
  (let ((process (t3-shell-env-process env)))
    (t3-shell-request
     env "helper-info" nil
     (lambda (info failure)
       (cond
        (failure (funcall callback nil failure))
        ((not (eq process (t3-shell-env-process env)))
         (funcall callback nil "T3 helper changed during pairing. Retry the operation."))
        ((not (eq t (alist-get 'renewablePairing (alist-get 'helperCapabilities info))))
         (setf (t3-shell-env-last-error-code env) "unsupported_helper")
         (funcall callback nil
                  "This T3 helper lacks renewable pairing. Build the helper from the same checkout as the Emacs package and select it with t3-shell-helper-command."))
        (t (t3-shell-request env method params callback)))))))

(defun t3-shell--connect (env callback)
  (when (and (eq (t3-shell-env-auth-mode env) 'bearer)
             (not (eq env t3-shell--supplied-token-env)))
    (t3-shell--refresh-token env))
  (t3-shell--start-helper env)
  (cl-incf (t3-shell-env-connect-generation env))
  ;; Only an established connection or an explicit user reconnect resets the
  ;; one-shot authentication retry budget, not the start of its handshake.
  (setf (t3-shell-env-handshake-in-flight env) t
        (t3-shell-env-last-error-code env) nil)
  (t3-shell--set-state env 'connecting)
  (funcall (if (eq (t3-shell-env-auth-mode env) 'pairing) #'t3-shell--pairing-request #'t3-shell-request)
   env "connect"
   (let* ((url (t3-shell-env-url env))
          (pairing (eq (t3-shell-env-auth-mode env) 'pairing))
          (configured (t3-shell--configured-server url)))
     `((url . ,url)
       ,@(if pairing
             `((authMode . "pairing")
               (authDir . ,(expand-file-name t3-shell-auth-directory)))
           `((token . ,(t3-shell-env-token env))))
       ,@(when (eq t (plist-get configured :allow-http))
           '((allowHttp . t)))))
   (lambda (result failure)
     (setf (t3-shell-env-handshake-in-flight env) nil)
     (if failure
         (when (memq (t3-shell-env-state env) '(connecting connected))
           (t3-shell--set-state env 'disconnected failure (t3-shell-env-last-error-code env)))
       (setf (t3-shell-env-id env) (alist-get 'environmentId result))
       (setf (t3-shell-env-capabilities env) (alist-get 'capabilities result))
       (setf (t3-shell-env-peer-address env) (t3-shell-string (alist-get 'peerPairingAddress result)))
       (let ((info (cl-loop for k in '(helperVersion t3CodeTag t3CodeRev helperCapabilities)
                            when (assq k result) collect (cons k (alist-get k result)))))
         (when info
           (let ((old (t3-shell-env-helper-info env)))
             (setf (t3-shell-env-helper-info env) info)
             (unless (equal old info)
               (when-let* ((warning (t3-shell--helper-pin-warning info)))
                 (message "T3 Shell (%s): %s" (t3-shell-env-label env) warning)))))
         (when-let* ((hv (alist-get 'helperVersion result))
                     ((and (t3-shell-string hv) (not (equal hv t3-shell-version)))))
           (message "T3 Shell: helper v%s differs from Elisp v%s on %s"
                    hv t3-shell-version (t3-shell-env-label env))))
       (t3-shell-request env "watch-rows" '((enabled . t)))
       (unless (bound-and-true-p t3-shell-ui-t3-tool-labels)
         (t3-shell-request env "t3-tool-labels" t3-shell--empty-object
                           (lambda (labels failure) (unless failure (setq t3-shell-ui-t3-tool-labels labels)))))
       ;; The helper reports `connected' before this reply; announce the id now that it is known.
       (run-hook-with-args 't3-shell-client-state-functions env))
     (when callback (funcall callback (and (not failure) env) failure)))))

;;;###autoload
(defun t3-shell-update-token (env token &optional callback)
  "Update ENV's session credential to TOKEN without dropping an open connection.
When ENV is disconnected, reconnect with TOKEN.  CALLBACK gets (ENV ERROR)."
  (interactive
   (let ((env (t3-shell-read-environment "Update token for T3 server: ")))
     (when (eq (t3-shell-env-auth-mode env) 'pairing)
       (user-error "Server %s uses pairing authentication; run M-x t3-shell-pair to re-pair"
                   (t3-shell-env-label env)))
     (list env (read-passwd (format "New T3 token for %s: " (t3-shell-env-label env))))))
  (when (eq (t3-shell-env-auth-mode env) 'pairing)
    (user-error "Server %s uses pairing authentication; run M-x t3-shell-pair to re-pair"
                (t3-shell-env-label env)))
  (let ((url (t3-shell-env-url env))
        (trimmed (string-trim (or token ""))))
    (when (string-empty-p trimmed) (user-error "Enter a session token"))
    (puthash url trimmed t3-shell--tokens)
    (setf (t3-shell-env-auth-failed env) nil
          (t3-shell-env-wanted env) t)
    (if (eq (t3-shell-env-state env) 'connected)
        (t3-shell-request env "set-token" `((token . ,trimmed))
                          (lambda (_r failure)
                            (when callback (funcall callback (and (not failure) env) failure))
                            (unless callback
                              (if failure (message "T3: %s" failure)
                                (message "T3: updated session token for %s" (t3-shell-env-label env))))))
      (t3-shell-connect (t3-shell-env-url env) trimmed nil callback))))

;;;###autoload
(defun t3-shell-helper-info (env)
  "Report the helper version and pinned t3code revision for ENV."
  (interactive (list (t3-shell-read-environment "Helper info for T3 server: ")))
  (let ((report (lambda (info)
                  (message "T3 helper on %s: version=%s t3code=%s rev=%s%s"
                           (t3-shell-env-label env)
                           (or (alist-get 'helperVersion info) "unknown")
                           (or (alist-get 't3CodeTag info) "unknown")
                           (or (alist-get 't3CodeRev info) "unknown")
                           (if-let* ((warning (t3-shell--helper-pin-warning info)))
                               (concat "\n" warning)
                             "")))))
    (if (t3-shell-env-helper-info env)
        (funcall report (t3-shell-env-helper-info env))
      (t3-shell-request env "helper-info" nil
                        (lambda (info failure)
                          (if failure (message "T3: %s" failure)
                            (setf (t3-shell-env-helper-info env) info)
                            (funcall report info)))))))

(defun t3-shell--probe-descriptor-p ()
  "Whether the HTTP buffer contains a plausible T3 environment descriptor.
The selected helper remains authoritative for the full schema and protocol."
  (save-excursion
    (goto-char (point-min))
    (and (re-search-forward "\r?\n\r?\n" nil t)
         (condition-case nil
             (let ((body (json-parse-buffer :object-type 'alist)))
               (and (t3-shell-string (alist-get 'environmentId body))
                    (t3-shell-string (alist-get 'serverVersion body))
                    (integerp (alist-get 'orchestrationProtocolVersion body))))
           (error nil)))))

(defun t3-shell--probe-server (url &optional timeout allow-http)
  "Return nil when URL answers as a T3 server, else an error string.
Checks `/.well-known/t3/environment' with a short timeout so a bad URL
fails before starting a helper or scheduling reconnects."
  (let* ((configured (t3-shell--configured-server url))
         (permitted (or (eq allow-http t) (eq t (plist-get configured :allow-http)))))
    (if (not (t3-shell--http-allowed-p url permitted))
        "Use HTTPS for a non-loopback T3 server; add :allow-http t in `t3-shell-servers' for a trusted route."
      (unless (fboundp 'url-retrieve-synchronously) (require 'url))
      (let* ((origin (string-trim-right (or url "") "/"))
             (probe (concat origin "/.well-known/t3/environment"))
             (buffer (condition-case nil
                         (url-retrieve-synchronously probe t t (or timeout 3))
                       (error nil))))
        (cond
         ((not (buffer-live-p buffer))
          (format "Could not reach T3 server at %s" origin))
         (t
          (unwind-protect
              (with-current-buffer buffer
                (let ((status (and (boundp 'url-http-response-status) url-http-response-status)))
                  (cond ((eql status 200)
                         (unless (t3-shell--probe-descriptor-p)
                           (format "The endpoint at %s did not return a T3 environment descriptor" origin)))
                        (status (format "T3 server at %s returned HTTP %s" origin status))
                        (t (format "Could not reach T3 server at %s" origin)))))
            (kill-buffer buffer))))))))

(defun t3-shell--connect-paired (url &optional name callback client-label)
  "Connect to already-paired T3 server at URL using persisted DPoP auth.
Calls CALLBACK with (ENV ERROR) when settled.  Returns ENV."
  (setq url (t3-shell--environment-key url))
  (let* ((configured (t3-shell--configured-server url))
         (allow-http (eq t (plist-get configured :allow-http))))
    (if (not (t3-shell--http-allowed-p url allow-http))
        (let ((err "Use HTTPS for a non-loopback T3 server; add :allow-http t in `t3-shell-servers' for a trusted route."))
          (when callback (funcall callback nil err))
          (unless callback (user-error "%s" err))
          (gethash url t3-shell--environments))
      (let ((env (or (gethash url t3-shell--environments)
                     (puthash url (t3-shell-env--make :url url :auth-mode 'pairing)
                              t3-shell--environments))))
        (t3-shell--switch-auth-mode env 'pairing)
        (setf (t3-shell-env-wanted env) t
              (t3-shell-env-auth-failed env) nil)
        (when name (setf (t3-shell-env-name env) name))
        (when client-label (setf (t3-shell-env-client-label env) client-label))
        (t3-shell--cancel-reconnect env)
        (if (eq (t3-shell-env-state env) 'connected)
            (progn (when callback (funcall callback env nil)) env)
          (t3-shell--connect env callback)
          env)))))

(defun t3-shell--read-pair-interactive ()
  "Interactively read pairing link or (SERVER CODE) arguments for `t3-shell-pair'."
  (let* ((pairing-choices
          (delq nil
                (mapcar (lambda (server)
                          (when (eq (or (plist-get server :auth) 'bearer) 'pairing)
                            (let ((url (plist-get server :url))
                                  (name (plist-get server :name)))
                              (cons (if name (format "%s (%s)" name url) url) server))))
                        t3-shell-servers)))
         (raw (unwind-protect
                  (if pairing-choices
                      (completing-read "Pairing link or T3 server URL: " pairing-choices nil nil nil 't3-shell--pair-history)
                    (read-string "Pairing link or T3 server URL: " nil 't3-shell--pair-history))
                (setq t3-shell--pair-history nil)))
         (matched (cdr (assoc raw pairing-choices)))
         (target (if matched (plist-get matched :url) (string-trim (or raw ""))))
         (code (unless (t3-shell--pairing-url-has-credential-p target)
                 (read-passwd "One-time pairing code: "))))
    (list target code (plist-get matched :name) nil (plist-get matched :client-label))))

;;;###autoload
(defun t3-shell-pair (input &optional code name callback client-label)
  "Pair with a T3 server using a pairing link or URL and one-time CODE.
INPUT may be a full pairing link (direct, hosted, or `t3code://pair') or a
server URL (or configured server :name when CODE is supplied).  Persists a
per-environment proof key and connects on success.  CALLBACK gets (ENV ERROR)."
  (interactive (t3-shell--read-pair-interactive))
  (let* ((raw-input (string-trim (or input "")))
         (named-server (seq-find (lambda (server) (equal (plist-get server :name) raw-input))
                                 t3-shell-servers))
         (effective-input (if named-server (plist-get named-server :url) raw-input))
         (trimmed-code (and code (string-trim code)))
         (is-link (and (t3-shell--pairing-url-has-credential-p effective-input)
                       (null (t3-shell-string trimmed-code)))))
    (cond
     ((string-empty-p effective-input)
      (let ((err "Enter a T3 pairing link or server URL"))
        (when callback (funcall callback nil err))
        (unless callback (user-error "%s" err))))
     ((and (not is-link) (not (t3-shell-string trimmed-code)))
      (let ((err "Enter a one-time pairing code"))
        (when callback (funcall callback nil err))
        (unless callback (user-error "%s" err))))
     (t
      (let* ((guessed-origin (t3-shell--extract-pairing-origin effective-input))
             (configured (or named-server
                             (when guessed-origin (t3-shell--configured-server guessed-origin))))
             (allow-http (eq t (plist-get configured :allow-http)))
             (resolved-name (or name (plist-get configured :name)))
             (resolved-label (or client-label (plist-get configured :client-label))))
        (if (and guessed-origin (not (t3-shell--http-allowed-p guessed-origin allow-http)))
            (let ((err "Use HTTPS for a non-loopback T3 server; add :allow-http t in `t3-shell-servers' for a trusted route."))
              (when callback (funcall callback nil err))
              (unless callback (user-error "%s" err)))
          (let* ((existing (or (when configured (t3-shell-env-by-url (plist-get configured :url)))
                               (when guessed-origin (gethash guessed-origin t3-shell--environments))))
                 (rpc-env (or existing (t3-shell-env--make :url (or guessed-origin effective-input))))
                 (ephemeral (null existing)))
            (t3-shell--start-helper rpc-env)
            (t3-shell--pairing-request
             rpc-env "pair"
             `(,@(if is-link `((pairingUrl . ,effective-input))
                   `((url . ,effective-input) (code . ,trimmed-code)))
               (authDir . ,(expand-file-name t3-shell-auth-directory))
               ,@(when allow-http '((allowHttp . t)))
               ,@(when (t3-shell-string resolved-label) `((clientLabel . ,resolved-label))))
             (lambda (result failure)
               (if failure
                   (progn
                     (when ephemeral (t3-shell--stop-helper rpc-env))
                     (if callback (funcall callback nil failure)
                       (message "T3 pairing failed: %s" failure)))
                 (let* ((origin (or (alist-get 'origin result) guessed-origin))
                        (env-key (t3-shell--environment-key (or (plist-get configured :url) origin)))
                        (env (or (gethash env-key t3-shell--environments)
                                 (gethash origin t3-shell--environments)
                                 (progn
                                   (setf (t3-shell-env-url rpc-env) env-key
                                         (t3-shell-env-auth-mode rpc-env) 'pairing)
                                   (puthash env-key rpc-env t3-shell--environments)))))
                   (when (and ephemeral (not (eq env rpc-env)))
                     (t3-shell--stop-helper rpc-env))
                   (t3-shell--switch-auth-mode env 'pairing)
                   (setf (t3-shell-env-wanted env) t
                         (t3-shell-env-auth-failed env) nil)
                   (when resolved-name (setf (t3-shell-env-name env) resolved-name))
                   (when resolved-label (setf (t3-shell-env-client-label env) resolved-label))
                   (t3-shell--connect
                    env
                    (or callback
                        (lambda (connected err)
                          (if err (message "T3: paired %s, but connect failed: %s"
                                           (t3-shell-env-label env) err)
                            (message "T3: paired and connected %s" (t3-shell-env-label connected)))))))))))))))))

;;;###autoload
(defun t3-shell-unpair (env &optional callback)
  "Disconnect ENV and delete its persisted pairing key and session credentials.
CALLBACK gets (REMOVED ERROR)."
  (interactive (list (t3-shell-read-environment "Unpair T3 server: ")))
  (let ((url (t3-shell-env-url env)))
    (setf (t3-shell-env-wanted env) nil)
    (t3-shell--cancel-reconnect env)
    (t3-shell--start-helper env)
    (t3-shell--pairing-request
     env "unpair" `((url . ,url) (authDir . ,(expand-file-name t3-shell-auth-directory)))
     (lambda (result failure)
       (t3-shell--stop-helper env)
       (when (and (not failure) (eq (t3-shell-env-auth-mode env) 'pairing))
         (setf (t3-shell-env-auth-failed env) 'unpaired))
       (let ((removed (t3-shell-truthy (alist-get 'removed result))))
         (if callback
             (funcall callback removed failure)
           (if failure (message "T3 unpair failed: %s" failure)
             (message (if removed "T3: removed pairing credentials for %s"
                        "T3: no pairing credentials found for %s")
                      (t3-shell-env-label env)))))))))

(defun t3-shell--read-connect-target ()
  (if (null t3-shell-servers) 'unlisted
    (let* ((all "All configured servers")
           (choices (append
                     (list (cons all 'all))
                     (mapcar (lambda (server)
                               (let ((url (plist-get server :url))
                                     (name (plist-get server :name)))
                                 (cons (if name (format "%s (%s)" name url) url) server)))
                             t3-shell-servers)
                     '(("Other server…" . unlisted)))))
      (cdr (assoc (completing-read "Connect to T3: " choices nil t nil nil all) choices)))))

(defun t3-shell--connect-unlisted ()
  (if (equal (completing-read "T3 authentication method: " '("pairing" "bearer") nil t nil nil "pairing")
             "pairing")
      (call-interactively #'t3-shell-pair)
    (t3-shell-connect (read-string "T3 server URL: " "http://127.0.0.1:3773")
                      (read-passwd "T3 token: "))))

;;;###autoload
(defun t3-shell-connect (url token &optional name callback token-source)
  "Connect to the T3 server at URL with TOKEN, labelled NAME.
Interactively, choose configured servers or enter details for another server.
Configured servers use the authentication specified in `t3-shell-servers'.
CALLBACK gets (ENV ERROR) when the connection settles.  Optional
TOKEN-SOURCE is a plist (:token-file ... :token ...) used to refresh
short-lived tokens on reconnect.  Returns ENV for a single server."
  (interactive (list 'choose nil))
  (if (eq url 'choose)
      (pcase (t3-shell--read-connect-target)
        ('all (call-interactively #'t3-shell-connect-configured))
        ('unlisted (t3-shell--connect-unlisted))
        (server (t3-shell--connect-configured-server server)))
    (setq url (t3-shell--environment-key url))
    (let ((trimmed (string-trim (or token ""))))
      (when (string-empty-p trimmed) (user-error "Enter a session token"))
      (if-let* ((probe-error (t3-shell--probe-server url)))
          (progn
            (when callback (funcall callback nil probe-error))
            (unless callback (user-error "%s" probe-error))
            (gethash url t3-shell--environments))
        (t3-shell--connect-bearer url trimmed name callback token-source)))))

(defun t3-shell--connect-bearer (url token name callback token-source)
  (let* ((env (or (t3-shell-env-by-url url)
                  (puthash url (t3-shell-env--make :url url) t3-shell--environments)))
         (previous (t3-shell-env-token env)))
    (t3-shell--switch-auth-mode env 'bearer)
    (puthash url token t3-shell--tokens)
    (setf (t3-shell-env-wanted env) t
          (t3-shell-env-auth-failed env) nil)
    (when token-source (setf (t3-shell-env-token-source env) token-source))
    (when name (setf (t3-shell-env-name env) name))
    (t3-shell--cancel-reconnect env)
    (if (eq (t3-shell-env-state env) 'connected)
        (if (not (equal token previous))
            (t3-shell-request env "set-token" `((token . ,token))
                              (lambda (_r failure)
                                (when callback (funcall callback (and (not failure) env) failure))))
          (when callback (funcall callback env nil)))
      (let ((t3-shell--supplied-token-env env))
        (t3-shell--connect env callback)))
    env))

(defun t3-shell--connect-configured-server (server &optional callback no-prompt)
  (let* ((url (plist-get server :url))
         (name (plist-get server :name))
         (env (t3-shell-env-by-url url)))
    (cond
     ((and env (eq (t3-shell-env-state env) 'connecting))
      (if callback (funcall callback nil nil)
        (message "T3 Shell: already connecting to %s" (t3-shell-env-label env)))
      env)
     ((eq (t3-shell--server-auth-mode server) 'pairing)
      (t3-shell--connect-paired url name callback (plist-get server :client-label)))
     (t
      (let* ((origin (t3-shell--bare-origin url))
             (allowed (and origin (t3-shell--http-allowed-p origin (eq t (plist-get server :allow-http)))))
             (token (and allowed (t3-shell-string (string-trim (or (t3-shell--server-token server no-prompt) ""))))))
        (if token
            ;; The helper validates the descriptor before authenticating.
            (t3-shell--connect-bearer origin token name callback server)
          (let ((failure (if allowed
                             "No saved token; configure a token source or run M-x t3-shell-connect"
                           "Configure a bare HTTPS origin or opt in to HTTP on a trusted route")))
            (if callback (funcall callback nil failure)
              (user-error "%s" failure)))))))))

;;;###autoload
(defun t3-shell-connect-configured (&optional callback)
  "Start background connections to every server in `t3-shell-servers'.
Skip servers already connected or connecting.  Use saved credentials.
CALLBACK receives the connected environments when this batch settles."
  (interactive)
  (when (and (called-interactively-p 'interactive) (null t3-shell-servers))
    (user-error "No T3 servers configured; set `t3-shell-servers'"))
  (let ((servers (seq-remove
                  (lambda (server)
                    (when-let* ((env (t3-shell-env-by-url (plist-get server :url))))
                      (memq (t3-shell-env-state env) '(connected connecting))))
                  (cl-remove-duplicates t3-shell-servers :test #'equal :from-end t
                                        :key (lambda (server)
                                               (t3-shell--environment-key (plist-get server :url))))))
        (left 0))
    (if (null servers)
        (when callback (funcall callback (t3-shell-connected-environments)))
      (setq left (length servers))
      (dolist (server servers)
        (let* ((url (plist-get server :url))
               (name (plist-get server :name))
               (settled nil)
               (done (lambda (env failure)
                       (unless settled
                         (setq settled t)
                         (let ((e (or env (t3-shell-env-by-url url))))
                           (when (and failure
                                      (not (and e (or (t3-shell-env-auth-failed e)
                                                      (and (not (t3-shell-env-wanted e))
                                                           (equal failure (t3-shell-env-message e)))))))
                             (message "T3 Shell: %s: %s" (or name url) failure)))
                         (when (and (zerop (cl-decf left)) callback)
                           (funcall callback (t3-shell-connected-environments)))))))
          ;; A bad entry or a failing token source belongs to this host alone.
          ;; Do not print an arbitrary credential source's exception contents.
          (condition-case err
              (t3-shell--connect-configured-server server done t)
            (error (if settled (signal (car err) (cdr err))
                     (funcall done nil "Could not start connection; check this server's configuration and credential source")))))))))

;;;###autoload
(defun t3-shell-disconnect (env)
  "Disconnect ENV and stop its helper."
  (interactive (list (t3-shell-read-environment "Disconnect: ")))
  (setf (t3-shell-env-wanted env) nil)
  (t3-shell--stop-helper env))

;;;###autoload
(defun t3-shell-reconnect-now (env)
  "Retry ENV's connection now instead of waiting for its next scheduled attempt.
Stock's \"Retry now\" on its reconnecting banner."
  (interactive (list (t3-shell-read-environment "Reconnect: ")))
  (pcase (t3-shell-env-state env)
    ('connected (user-error "T3 environment %s is connected" (t3-shell-env-label env)))
    ('connecting (user-error "T3 environment %s is already connecting" (t3-shell-env-label env))))
  (let* ((url (t3-shell-env-url env))
         (configured (t3-shell--configured-server url))
         (mode (if configured
                   (t3-shell--server-auth-mode configured)
                 (t3-shell-env-auth-mode env))))
    (if (eq mode 'pairing)
        (t3-shell--connect-paired url
                                  (or (plist-get configured :name) (t3-shell-env-name env))
                                  nil
                                  (or (plist-get configured :client-label) (t3-shell-env-client-label env)))
      (when (and configured (not (eq (t3-shell-env-auth-mode env) 'bearer)))
        (t3-shell--switch-auth-mode env 'bearer))
      ;; Unlike an explicit token update, Retry now requests a fresh credential.
      (t3-shell--refresh-token env)
      (let ((token (or (t3-shell-env-token env)
                       (when configured (t3-shell--server-token configured)))))
        (t3-shell-connect url token (plist-get configured :name) nil
                          (when configured
                            (append (when-let* ((f (plist-get configured :token-file))) (list :token-file f))
                                    (when-let* ((fn (plist-get configured :token))) (list :token fn))
                                    (when-let* ((as (plist-get configured :auth-source))) (list :auth-source as)))))))))

(defun t3-shell-read-environment (prompt &optional connected-only environments)
  "Read an environment with PROMPT; return it.
A single candidate is returned directly.  Use ENVIRONMENTS if supplied."
  (let* ((envs (or environments (if connected-only (t3-shell-connected-environments) (t3-shell-environments))))
         (labels (mapcar (lambda (env) (format "%s (%s)" (t3-shell-env-label env) (t3-shell-env-state env)))
                         envs))
         (choices (cl-mapcar (lambda (env label)
                               ;; Nicknames need not be unique across machines.
                               (cons (if (member label (cdr (member label labels)))
                                         (format "%s [%s]" label (t3-shell-env-url env))
                                       label)
                                     env))
                             envs labels)))
    (cond ((null choices) (user-error "No T3 environment; run `t3-shell-connect' or set `t3-shell-servers'"))
          ((null (cdr choices)) (cdar choices))
          (t (cdr (assoc (completing-read prompt choices nil t) choices))))))

(provide 't3-shell-client)
;;; t3-shell-client.el ends here
