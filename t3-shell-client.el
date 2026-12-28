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
(defvar url-proxy-services)
(declare-function url-scheme-get-property "url-methods" (scheme property))
(declare-function url-do-setup "url" ())
(declare-function url-retrieve-synchronously "url" (url &optional silent inhibit-cookies timeout))
(defvar url-http-response-status)
(defvar url-http-end-of-headers)
(autoload 't3-shell-connect-ssh "t3-shell-ssh" nil t)
(autoload 't3-shell-ssh--settled "t3-shell-ssh")

(defgroup t3-shell nil
  "An agent-shell style frontend for T3 Code."
  :group 'applications
  :prefix "t3-shell-")

(defconst t3-shell-version "0.3.2"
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
  "How T3 Shell provisions or updates the helper when missing or stale.
`ask' prompts with choices to download, build from source, or keep/skip.
`download' (or t) downloads a verified prebuilt helper automatically.
`build' (or `compile') builds from source via `scripts/build-helper'.
`auto' downloads a compatible prebuilt helper and falls back to building.
nil requires running `t3-shell-install-helper' or `t3-shell-build-helper'
manually."
  :type '(choice (const :tag "Ask" ask)
                 (const :tag "Download prebuilt helper" download)
                 (const :tag "Build from source" build)
                 (const :tag "Auto (download, then build)" auto)
                 (const :tag "Automatically (download)" t)
                 (const :tag "Never" nil)))

(defconst t3-shell--minimum-helper-protocol 6
  "Minimum helper protocol version required by this version of T3 Shell.")

(defconst t3-shell--rolling-helper-tag "helper-latest"
  "Rolling GitHub prerelease tag carrying the latest main helper build.")

(defconst t3-shell--helper-source-files
  '("browser-watch.ts"
    "build.mjs"
    "composer-items.ts"
    "diff-files.ts"
    "dpop-auth.ts"
    "helper.ts"
    "idle-compaction.ts"
    "inbox-order.ts"
    "issues.ts"
    "model-preferences.ts"
    "package-lock.json"
    "package.json"
    "pasted-secret.ts"
    "prompt-links.ts"
    "protocol-state.ts"
    "publish.ts"
    "pull-requests.ts"
    "server-admin.ts"
    "mcp-servers.ts"
    "server-access.ts"
    "preferences.ts"
    "usage-limits.ts"
    "server-voice.ts"
    "t3-connect.ts"
    "server-methods.ts"
    "source-aliases.mjs"
    "ssh-host.ts"
    "t3code.lock.json"
    "terminal-attach.ts"
    "thread-history.ts"
    "thread-notices.ts"
    "thread-workspace.ts"
    "workflow-runs.ts"
    "workspace-files.ts")
  "Sorted list of helper build input files hashed into `helperSourceHash'.")

(defvar t3-shell--install-require-compatible nil
  "Non-nil when `t3-shell--install-helper' must verify `helper.meta.json'.")

(defvar t3-shell--helper-update-in-flight nil
  "Non-nil while an async managed helper update is running.")

(defvar t3-shell--helper-update-waiters nil
  "Waiters queued behind `t3-shell--helper-update-in-flight' as (ENV . FN).")

(defvar t3-shell--helper-update-declined nil
  "Non-nil after the user kept an existing stale helper during this session.")

(defvar t3-shell--helper-answer nil
  "Nil, or a list that holds the answer to the missing or stale helper prompt.
Bound around connects that must share one prompt, or show none.")

(defvar t3-shell--helper-stale-warned nil
  "Non-nil once a stale-helper warning was shown during this session.")

(defcustom t3-shell-helper-command nil
  "Command that starts the T3 helper, or nil to locate it automatically.
Never put credentials here."
  :type '(choice (const :tag "Auto-detect" nil)
                 (repeat string)))

(defcustom t3-shell-servers nil
  "T3 servers to connect to, as a list of plists.
Each entry has :url (an HTTP(S) origin).  A host that you reach with ssh
is \"ssh://HOST\", where HOST may be an alias of ~/.ssh/config; it needs
nothing else.  Authentication defaults to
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
  ;; While a request's callback runs, the error code of its failure, or nil.
  last-error-code
  ;; Plist (:token-file ... :token ...) used to refresh short-lived tokens on reconnect.
  token-source
  ;; What the server supports, from the connect reply: alist such as ((freshContext . t)).
  capabilities
  ;; The server's T3 Code version, and the T3 methods it lacks, as the helper names them.
  server-version missing-methods
  ;; The address another T3 server can pair with, or nil on loopback.
  peer-address
  ;; For an SSH host: the origin of its forwarded port, and what the next connect may do there.
  web-origin connect-params
  ;; Helper build metadata from connect/helper-info reply.
  helper-info)

(defun t3-shell-env-has-p (env method)
  "Non-nil when the server of ENV has the T3 METHOD, by its version.
METHOD is a WebSocket method such as \"threads.moveWorkspace\", or a thread
command such as \"command:thread.group.set\".  See `server-methods.ts'."
  (not (member method (t3-shell-env-missing-methods env))))

(defvar t3-shell--environments (make-hash-table :test #'equal)
  "Environments keyed by server URL.")

(defvar t3-shell-ui-t3-tool-labels)

(defvar t3-shell--empty-object (make-hash-table :test #'equal :size 1)
  "An empty JSON object for requests without parameters.")

(defvar t3-shell--pair-history nil
  "Transient history list cleared immediately so pairing secrets are not saved.")

(defun t3-shell--ssh-address (url)
  "URL as the address of an SSH host, \"ssh://[USER@]HOST[:PORT]\", or nil.
Case counts: an alias of ~/.ssh/config is written as it is there."
  (when (and (stringp url)
             (string-match (rx bos "ssh://" (? (any "a-zA-Z0-9_.+") (* (any "a-zA-Z0-9_.+-")) "@")
                               (or (seq "[" (+ (any "0-9a-fA-F:.")) "]") (seq (any "a-zA-Z0-9_") (* (any "a-zA-Z0-9_.-"))))
                               (? ":" (+ digit)) (? "/") eos)
                           (string-trim url)))
    (string-remove-suffix "/" (string-trim url))))

(defun t3-shell-env-ssh-p (env)
  "Non-nil when T3 Shell reaches ENV over SSH."
  (and (t3-shell--ssh-address (t3-shell-env-url env)) t))

(defun t3-shell--loopback-url-p (url)
  "Non-nil when URL targets a local loopback host."
  (let ((host (downcase (or (url-host (url-generic-parse-url url)) ""))))
    (member host '("127.0.0.1" "localhost" "::1" "[::1]"))))

(defun t3-shell--http-allowed-p (url &optional allow-http)
  "Return non-nil when URL uses HTTPS, SSH, loopback HTTP, or opted-in ALLOW-HTTP."
  (let* ((parsed (url-generic-parse-url url))
         (scheme (downcase (or (url-type parsed) ""))))
    (or (equal scheme "https")
        (t3-shell--ssh-address url)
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
  "Non-nil when ENV connects to a local loopback T3 server.
\"ssh://localhost\" does not count: its port may lead to a virtual machine."
  (and (t3-shell--loopback-url-p (t3-shell-env-url env)) (not (t3-shell-env-ssh-p env))))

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
      (replace-regexp-in-string "\\`\\(?:https?\\|ssh\\)://" "" (t3-shell-env-url env))))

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

(defun t3-shell--managed-helper-path ()
  "Return the managed rolling or source-built helper script path."
  (expand-file-name "current/helper.mjs" t3-shell-helper-directory))

(defun t3-shell--helper-meta-path (helper-path)
  "Return sibling `helper.meta.json' path for HELPER-PATH."
  (expand-file-name "helper.meta.json" (file-name-directory (expand-file-name helper-path))))

(defun t3-shell--read-helper-meta (helper-path)
  "Read sibling `helper.meta.json' for HELPER-PATH, or return nil."
  (when-let* ((helper-path)
              (meta-path (t3-shell--helper-meta-path helper-path))
              ((file-readable-p meta-path)))
    (condition-case nil
        (with-temp-buffer
          (insert-file-contents meta-path)
          (let ((parsed (json-parse-buffer :object-type 'alist :null-object nil :false-object :false)))
            (and (consp parsed) parsed)))
      (error nil))))

(defun t3-shell--checkout-helper-source-hash (&optional dir)
  "Return SHA-256 digest of helper build inputs in DIR, or nil when incomplete."
  (let ((root (or dir (t3-shell--source-directory))))
    (when (and root
               (cl-every (lambda (file) (file-readable-p (expand-file-name file root)))
                         t3-shell--helper-source-files))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (dolist (file t3-shell--helper-source-files)
          (insert (encode-coding-string file 'utf-8) "\0")
          (insert-file-contents-literally (expand-file-name file root))
          (goto-char (point-max))
          (insert "\0"))
        (downcase (secure-hash 'sha256 (buffer-string)))))))

(defun t3-shell--meta-staleness (meta &optional check-source)
  "Return nil if helper metadata META is fresh, else a staleness symbol.
Returns `source-changed' or `incompatible'."
  (if (not (consp meta))
      'incompatible
    (let* ((expected-pin (t3-shell--source-helper-pin))
           (expected-hash (when check-source (t3-shell--checkout-helper-source-hash)))
           (proto (or (alist-get 'helperProtocol meta) 1))
           (rev (t3-shell-string (alist-get 't3CodeRev meta)))
           (source-hash (t3-shell-string (alist-get 'helperSourceHash meta))))
      (cond
       ((not (and (integerp proto) (>= proto t3-shell--minimum-helper-protocol)))
        'incompatible)
       ((and expected-pin
             (or (null rev)
                 (not (string-equal (downcase rev) (downcase (car expected-pin))))))
        'incompatible)
       ((and expected-hash (not (equal source-hash expected-hash)))
        'source-changed)
       (t nil)))))

(defun t3-shell--helper-staleness (helper-path &optional check-source)
  "Return nil if HELPER-PATH is fresh, else `source-changed' or `incompatible'."
  (t3-shell--meta-staleness (t3-shell--read-helper-meta helper-path) check-source))

(defun t3-shell--build-helper-script ()
  "Return path to `scripts/build-helper' in the source directory, or nil."
  (seq-find #'file-readable-p
            (delete-dups
             (delq nil
                   (list (when-let* ((src (t3-shell--source-directory)))
                           (expand-file-name "scripts/build-helper" src))
                         (when t3-shell--directory
                           (expand-file-name "scripts/build-helper" t3-shell--directory)))))))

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

(defun t3-shell--release-tag-base (version)
  "Return base GitHub release URL directory for VERSION or rolling tag."
  (let ((tag (if (string-prefix-p "helper-" version) version (format "v%s" version))))
    (format "%s/%s/" (string-remove-suffix "/" t3-shell-release-base-url) tag)))

(defun t3-shell--install-helper (version target download finish)
  "Verify and install VERSION to TARGET using DOWNLOAD, then call FINISH."
  (let ((base (t3-shell--release-tag-base version))
        (require-compatible t3-shell--install-require-compatible))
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
                                    (error "SHA256SUMS for %s does not list helper.mjs" version)))
                      (meta-digest (t3-shell--parse-sha256sums sums "helper.meta.json")))
                 (when (and require-compatible (null meta-digest))
                   (error "Helper release %s lacks helper.meta.json" version))
                 (cl-labels
                     ((install-bundle (meta-bytes)
                        (fetch "helper.mjs"
                               (lambda (bytes)
                                 (let ((actual (secure-hash 'sha256 bytes)))
                                   (unless (equal actual expected)
                                     (error "Checksum mismatch for helper.mjs %s (expected %s, got %s)"
                                            version expected actual)))
                                 (let ((meta-path (t3-shell--helper-meta-path target)))
                                   (when (file-exists-p meta-path)
                                     (delete-file meta-path))
                                   (t3-shell--write-binary-file target bytes)
                                   (when meta-bytes
                                     (t3-shell--write-binary-file meta-path meta-bytes)))
                                 (funcall download (concat base "T3-LICENSE")
                                          (lambda (license err)
                                            (unless err
                                              (ignore-errors
                                                (let ((digest (t3-shell--parse-sha256sums sums "T3-LICENSE")))
                                                  (when (or (null digest) (equal (secure-hash 'sha256 license) digest))
                                                    (t3-shell--write-binary-file
                                                     (expand-file-name "T3-LICENSE" (file-name-directory target))
                                                     license)))))
                                            (funcall finish target nil)))))))
                   (if meta-digest
                       (fetch "helper.meta.json"
                              (lambda (meta-bytes)
                                (unless (equal (secure-hash 'sha256 meta-bytes) meta-digest)
                                  (error "Checksum mismatch for helper.meta.json %s" version))
                                (let ((meta (condition-case nil
                                                (json-parse-string (decode-coding-string meta-bytes 'utf-8)
                                                                   :object-type 'alist
                                                                   :null-object nil :false-object :false)
                                              (error nil))))
                                  (when (and require-compatible
                                             (eq (t3-shell--meta-staleness meta) 'incompatible))
                                    (error "Helper release %s is incompatible with this checkout" version)))
                                (install-bundle meta-bytes)))
                     (install-bundle nil)))))))))

(defun t3-shell--helper-fallback-eligible-p (err)
  "Return non-nil when ERR warrants falling back to `helper-latest'."
  (let ((msg (cond ((stringp err) err)
                   ((consp err) (error-message-string err)))))
    (and (stringp msg)
         (string-match-p
          "No matching release asset\\|HTTP 404\\|lacks helper\\.meta\\.json\\|is incompatible with this checkout"
          msg))))

(defun t3-shell--install-managed-helper (download finish)
  "Download a compatible helper into `t3-shell--managed-helper-path'.
Tries `t3-shell-version' first and falls back to `t3-shell--rolling-helper-tag'."
  (let ((target (t3-shell--managed-helper-path)))
    (let ((t3-shell--install-require-compatible t))
      (t3-shell--install-helper
       t3-shell-version target download
       (lambda (path err)
         (if path
             (funcall finish path nil)
           (if (t3-shell--helper-fallback-eligible-p err)
               (let ((t3-shell--install-require-compatible t))
                 (t3-shell--install-helper
                  t3-shell--rolling-helper-tag target download finish))
             (funcall finish nil err))))))))

;;;###autoload
(defun t3-shell-install-helper (&optional version force callback)
  "Download and verify the prebuilt T3 helper for VERSION from GitHub Releases.
Interactively, reinstall in the background and report the result; with prefix
arg FORCE, download the rolling `helper-latest' build directly.  Without
VERSION, that build also stands in for a release that is missing or too old
for this checkout.  From Lisp, reuse the cache unless FORCE is non-nil.  With
CALLBACK, download in the background and call it with (PATH ERROR); otherwise
return the installed path synchronously or signal an error."
  (interactive
   (let ((rolling current-prefix-arg))
     (list (and rolling t3-shell--rolling-helper-tag)
           t
           (lambda (path err)
             (if err
                 (message "T3 Shell: helper installation failed: %s" (error-message-string err))
               (when path (t3-shell--after-helper-updated t)))))))
  (let* ((ver (or version t3-shell-version))
         (rolling (equal ver t3-shell--rolling-helper-tag))
         (target (if rolling (t3-shell--managed-helper-path) (t3-shell--cached-helper-path ver)))
         (download (if callback #'t3-shell--download-bytes-async #'t3-shell--download-bytes))
         ;; The release of this version may be older than what this checkout needs.
         (t3-shell--install-require-compatible (or (null version) t3-shell--install-require-compatible))
         result failure)
    (if (and (not force) (file-exists-p target)
             (not (and (null version) (eq 'incompatible (t3-shell--helper-staleness target)))))
        (if callback (funcall callback target nil) target)
      (when callback
        (message "T3 Shell: downloading helper %s…" (if rolling ver (concat "v" ver))))
      (t3-shell--install-helper
       ver target download
       (lambda (path err)
         (if (and err (null version) (not rolling) (t3-shell--helper-fallback-eligible-p err))
             (let ((t3-shell--install-require-compatible t))
               (t3-shell--install-helper
                t3-shell--rolling-helper-tag (t3-shell--managed-helper-path) download
                (lambda (fallback-path fallback-err)
                  (when fallback-path
                    (message "T3 Shell: installed rolling helper to %s" fallback-path))
                  (if callback (funcall callback fallback-path fallback-err)
                    (setq result fallback-path failure fallback-err)))))
           (when path (message "T3 Shell: installed helper %s to %s" (if rolling ver (concat "v" ver)) path))
           (if callback (funcall callback path err)
             (setq result path failure err)))))
      (when failure (signal (car failure) (cdr failure)))
      result)))

(defun t3-shell--run-build-helper-command (out-dir)
  "Return (SCRIPT ARGS) to build helper into OUT-DIR, or signal if missing."
  (let ((script (or (t3-shell--build-helper-script)
                    (user-error "Helper build script scripts/build-helper not found"))))
    (list script "--out-dir" (directory-file-name (expand-file-name out-dir)))))

(defun t3-shell--build-helper-sync (out-dir)
  "Synchronously build helper into OUT-DIR via `scripts/build-helper'."
  (pcase-let* ((`(,script . ,args) (t3-shell--run-build-helper-command out-dir))
               (buf (get-buffer-create "*t3-shell-helper-build*"))
               (default-directory (file-name-directory (directory-file-name (file-name-directory script)))))
    (with-current-buffer buf
      (let ((inhibit-read-only t)) (erase-buffer)))
    (message "T3 Shell: building Node helper from source…")
    (let ((status (apply #'process-file script nil buf nil args))
          (helper (expand-file-name "helper.mjs" out-dir)))
      (unless (and (eql status 0) (file-exists-p helper))
        (user-error "Helper build failed (exit %s); inspect *t3-shell-helper-build*" status))
      (message "T3 Shell: built helper at %s" helper)
      helper)))

(defun t3-shell--build-helper-async (out-dir callback)
  "Asynchronously build helper into OUT-DIR and call CALLBACK with (PATH ERR)."
  (condition-case err
      (pcase-let* ((`(,script . ,args) (t3-shell--run-build-helper-command out-dir))
                   (buf (get-buffer-create "*t3-shell-helper-build*"))
                   (default-directory (file-name-directory (directory-file-name (file-name-directory script))))
                   (helper (expand-file-name "helper.mjs" out-dir)))
        (with-current-buffer buf
          (let ((inhibit-read-only t)) (erase-buffer)))
        (message "T3 Shell: building Node helper from source…")
        (make-process
         :name "t3-shell-build-helper"
         :buffer buf
         :command (cons script args)
         :noquery t
         :sentinel (lambda (proc _event)
                     (unless (process-live-p proc)
                       (if (and (eql (process-exit-status proc) 0) (file-exists-p helper))
                           (progn
                             (message "T3 Shell: built helper at %s" helper)
                             (funcall callback helper nil))
                         (funcall callback nil
                                  (list 'error (format "Helper build failed (exit %s); see *t3-shell-helper-build*"
                                                       (process-exit-status proc)))))))))
    (error (funcall callback nil err))))

;;;###autoload
(defun t3-shell-build-helper (&optional out-dir)
  "Build the T3 Node helper from source in a compilation buffer.
With prefix arg or OUT-DIR, choose the output directory; defaults to the
managed helper directory inside `t3-shell-helper-directory'."
  (interactive
   (let ((default (file-name-directory (t3-shell--managed-helper-path))))
     (list (if current-prefix-arg
               (read-directory-name "Helper output directory: " default default nil)
             default))))
  (require 'compile)
  (let* ((dest (expand-file-name (or out-dir (file-name-directory (t3-shell--managed-helper-path)))))
         (cmd (t3-shell--run-build-helper-command dest))
         (default-directory (file-name-directory (directory-file-name (file-name-directory (car cmd)))))
         (buf (compilation-start (mapconcat #'shell-quote-argument cmd " ")
                                 nil (lambda (_) "*t3-shell-helper-build*"))))
    (with-current-buffer buf
      (add-hook 'compilation-finish-functions
                (lambda (_b status)
                  (when (string-match-p "finished" status)
                    (t3-shell--after-helper-updated t)))
                nil t))
    buf))

(defun t3-shell--helper-candidates ()
  "Return ordered list of managed helper candidate paths."
  (delete-dups
   (mapcar #'expand-file-name
           (delq nil
                 (list (when-let* ((src (t3-shell--source-directory)))
                         (expand-file-name "dist/helper.mjs" src))
                       (when t3-shell--directory
                         (expand-file-name "dist/helper.mjs" t3-shell--directory))
                       (t3-shell--managed-helper-path)
                       (t3-shell--cached-helper-path))))))

(defun t3-shell--pick-helper-candidate ()
  "Return plist (:external CMD :fresh PATH :fallback PATH :fallback-staleness S)."
  (if t3-shell-helper-command
      (list :external t3-shell-helper-command)
    (if-let* ((exe (executable-find "t3-shell-helper")))
        (list :external (list exe))
      (let ((existing (seq-filter #'file-exists-p (t3-shell--helper-candidates)))
            fresh fallback fallback-staleness)
        (dolist (path existing)
          (let ((stale (t3-shell--helper-staleness path t)))
            (cond
             ((and (null fresh) (null stale))
              (setq fresh path))
             ((null fallback)
              (setq fallback path
                    fallback-staleness stale)))))
        (list :fresh fresh :fallback fallback :fallback-staleness fallback-staleness)))))

(defun t3-shell--normalize-auto-install-mode ()
  "Return normalized symbol: `ask', `download', `build', `auto', or nil."
  (cond
   ((memq t3-shell-auto-install-helper '(download t)) 'download)
   ((memq t3-shell-auto-install-helper '(build compile)) 'build)
   ((memq t3-shell-auto-install-helper '(auto ask)) t3-shell-auto-install-helper)
   (t nil)))

(defun t3-shell--ask-helper-action (fallback staleness)
  "Prompt user how to handle a missing or stale helper.
FALLBACK is an existing path if any; STALENESS is its staleness symbol."
  (let* ((can-build (and (t3-shell--build-helper-script) t))
         (choices (append '(?d) (when can-build '(?b)) (if fallback '(?k) '(?s))))
         (prompt (concat
                  (if fallback
                      (format "T3 Node helper is %s.\n\n"
                              (if (eq staleness 'source-changed) "out of date with local sources" "incompatible with this checkout"))
                    "T3 Node helper not found.\n\n")
                  "  [d] Download prebuilt helper\n"
                  (when can-build "  [b] Build from source via scripts/build-helper\n")
                  (if fallback "  [k] Keep existing helper for this session\n" "  [s] Skip\n")
                  "\nChoice: "))
         (key (read-char-choice prompt choices)))
    (pcase key
      (?d 'download)
      (?b 'build)
      (?k 'keep)
      (?s 'skip))))

(defun t3-shell--ensure-managed-helper-sync (action fallback)
  "Provision or update managed helper synchronously using ACTION."
  (let ((out-dir (file-name-directory (t3-shell--managed-helper-path))))
    (pcase action
      ('download
       (let (result failure)
         (t3-shell--install-managed-helper
          #'t3-shell--download-bytes
          (lambda (path err) (setq result path failure err)))
         (if result result
           (if fallback
               (progn
                 (message "T3 Shell: helper update failed (%s); using existing helper"
                          (if (stringp failure) failure (error-message-string failure)))
                 fallback)
             (if (consp failure) (signal (car failure) (cdr failure))
               (error "%s" (or failure "Helper download failed")))))))
      ('build
       (t3-shell--build-helper-sync out-dir))
      ('auto
       (let (downloaded)
         (t3-shell--install-managed-helper
          #'t3-shell--download-bytes
          (lambda (path _err) (setq downloaded path)))
         (cond
          ((and downloaded (null (t3-shell--helper-staleness downloaded t)))
           downloaded)
          ((t3-shell--build-helper-script)
           (condition-case err
               (t3-shell--build-helper-sync out-dir)
             (error
              (or downloaded fallback (signal (car err) (cdr err))))))
          (downloaded downloaded)
          (fallback fallback)
          (t (user-error "No T3 helper found; run M-x t3-shell-install-helper or M-x t3-shell-build-helper"))))))))

(defun t3-shell--ensure-managed-helper-async (action callback)
  "Provision or update managed helper asynchronously using ACTION.
Calls CALLBACK with (PATH ERROR)."
  (let ((out-dir (file-name-directory (t3-shell--managed-helper-path))))
    (pcase action
      ('download
       (t3-shell--install-managed-helper #'t3-shell--download-bytes-async callback))
      ('build
       (t3-shell--build-helper-async out-dir callback))
      ('auto
       (t3-shell--install-managed-helper
        #'t3-shell--download-bytes-async
        (lambda (downloaded err)
          (cond
           ((and downloaded (null (t3-shell--helper-staleness downloaded t)))
            (funcall callback downloaded nil))
           ((t3-shell--build-helper-script)
            (t3-shell--build-helper-async
             out-dir
             (lambda (built build-err)
               (cond
                (built (funcall callback built nil))
                (downloaded (funcall callback downloaded nil))
                (t (funcall callback nil (or build-err err)))))))
           (downloaded (funcall callback downloaded nil))
           (t (funcall callback nil err)))))))))

(defun t3-shell--resolve-helper-command (&optional allow-install)
  "Return the command list to start the T3 helper.
When ALLOW-INSTALL is non-nil, obey `t3-shell-auto-install-helper' when no
up-to-date local or cached helper exists."
  (let* ((info (t3-shell--pick-helper-candidate))
         (external (plist-get info :external))
         (fresh (plist-get info :fresh))
         (fallback (plist-get info :fallback))
         (staleness (plist-get info :fallback-staleness)))
    (cond
     (external external)
     (fresh (list "node" fresh))
     ((not allow-install)
      (if fallback (list "node" fallback)
        (user-error "No T3 helper found; run M-x t3-shell-install-helper or build dist/helper.mjs")))
     ((and t3-shell--helper-update-declined fallback)
      (list "node" fallback))
     (t
      (let ((mode (t3-shell--normalize-auto-install-mode)))
        (when (eq mode 'ask)
          (setq mode (t3-shell--ask-helper-action fallback staleness)))
        (pcase mode
          ((or 'download 'build 'auto)
           (list "node" (t3-shell--ensure-managed-helper-sync mode fallback)))
          ('keep
           (setq t3-shell--helper-update-declined t)
           (list "node" fallback))
          ((or 'skip 'nil)
           (if fallback
               (progn
                 (unless t3-shell--helper-stale-warned
                   (setq t3-shell--helper-stale-warned t)
                   (message "T3 Shell: existing helper is %s; run M-x t3-shell-install-helper or M-x t3-shell-build-helper"
                            (if (eq staleness 'source-changed) "out of date" "incompatible")))
                 (list "node" fallback))
             (user-error "No T3 helper found; run M-x t3-shell-install-helper or M-x t3-shell-build-helper")))))))))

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

(defun t3-shell--go-offline (env &optional reason)
  "Stop ENV's helper and its retries, for REASON if given, and tell listeners.
They are told even if ENV was already disconnected: it no longer retries."
  (let ((down (eq (t3-shell-env-state env) 'disconnected)))
    (setf (t3-shell-env-wanted env) nil
          (t3-shell-env-handshake-in-flight env) nil)
    (t3-shell--stop-helper env)
    ;; Without a process to stop, no sentinel has changed the state.
    (when (or reason (not (eq (t3-shell-env-state env) 'disconnected)))
      (t3-shell--set-state env 'disconnected reason))
    (when down (run-hook-with-args 't3-shell-client-state-functions env))))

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
       ;; What only the user can change; for SSH, retries could also lock the account.
       ((member code '("incompatible_descriptor" "ssh_sign_in" "ssh_host_key" "ssh_not_installed" "ssh_no_program"))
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

(defun t3-shell--continue-later (function &rest args)
  "Call FUNCTION with ARGS once the current process filter has returned.
A command goes on this way after a reply, where it may prompt or switch
buffers.  Its refusals are shown as in the command itself, not as a
timer's error."
  (run-at-time 0 nil (lambda ()
                       (condition-case err
                           (apply function args)
                         (user-error (message "%s" (error-message-string err)))))))

(defvar t3-shell-unanswered nil
  "Non-nil in the callback of a request that got no answer.
T3 may have done what it asked for.")

(defun t3-shell--call-back (env callback result failure &optional code)
  "Call CALLBACK of a request to ENV with RESULT and FAILURE.
CODE is the server's code for that failure; one of T3 Shell's own has none."
  (cl-letf (((t3-shell-env-last-error-code env) code))
    (funcall callback result failure)))

(defun t3-shell--finish (env entry result failure &optional code)
  (cancel-timer (car entry))
  (when-let* ((callback (cdr entry)))
    (condition-case err
        (t3-shell--call-back env callback result (t3-shell--redact env failure) code)
      (error (message "T3 Shell callback error: %s" (error-message-string err))))))

(defun t3-shell--fail-pending (env failure)
  (let ((pending (t3-shell-env-pending env)) entries)
    (maphash (lambda (_id entry) (push entry entries)) pending)
    (clrhash pending)
    (let ((t3-shell-unanswered t))
      (dolist (entry entries) (t3-shell--finish env entry nil failure)))))

(defun t3-shell--dispatch (env frame)
  (let ((event (alist-get 'event frame)))
    (cond
     ((equal event "connection")
      (let ((state (pcase (alist-get 'state frame)
                     ("connected" 'connected) ("connecting" 'connecting) (_ 'disconnected))))
        ;; Finding or installing T3 on an SSH host takes a while.
        (when (and (eq state 'connecting) (alist-get 'message frame) (t3-shell-env-ssh-p env))
          (message "T3 Shell: %s…" (alist-get 'message frame)))
        (t3-shell--set-state env state (alist-get 'message frame) (alist-get 'code frame))))
     ((equal event "provider-status-error")
      (message "T3 Shell (%s): %s" (t3-shell-env-label env) (alist-get 'message frame)))
     (event (run-hook-with-args 't3-shell-client-event-functions env frame))
     (t
      (let* ((id (alist-get 'id frame))
             (entry (gethash id (t3-shell-env-pending env))))
        (when entry
          (remhash id (t3-shell-env-pending env))
          (t3-shell--finish env entry (alist-get 'result frame) (alist-get 'error frame)
                            (when (alist-get 'error frame) (alist-get 'errorCode frame)))))))))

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
              ;; A failing handler must not drop the frames after it in this chunk.
              (condition-case-unless-debug err
                  (t3-shell--dispatch env frame)
                (error (message "T3 Shell %s handler: %s" (or (alist-get 'event frame) "reply")
                                (t3-shell--redact env (error-message-string err)))))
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

(defun t3-shell--spawn-helper-process (env command)
  "Spawn helper COMMAND for ENV and attach process filters."
  (let* ((script-dir (and (cdr command) (file-name-directory (car (last command)))))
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
    process))

(defun t3-shell--finish-helper-update (fallback path err)
  "Complete a coalesced helper update with PATH or ERR and wake queued waiters."
  (let ((waiters (nreverse t3-shell--helper-update-waiters))
        (err-msg (and err (if (stringp err) err (error-message-string err)))))
    (setq t3-shell--helper-update-in-flight nil
          t3-shell--helper-update-waiters nil)
    (let ((command (or (and path (list "node" path))
                       (and fallback (list "node" fallback)))))
      (when (and err fallback)
        (message "T3 Shell: helper update failed (%s); using existing helper" err-msg))
      (dolist (entry waiters)
        (let ((env (car entry))
              (cb (cdr entry)))
          (condition-case spawn-err
              (if command
                  (progn
                    (or (and (process-live-p (t3-shell-env-process env)) (t3-shell-env-process env))
                        (t3-shell--spawn-helper-process env command))
                    (funcall cb (t3-shell-env-process env) nil))
                (funcall cb nil (or err-msg "Could not install T3 helper")))
            (error (funcall cb nil (error-message-string spawn-err)))))))))

(defun t3-shell--start-helper (env &optional on-ready)
  "Ensure ENV's helper process is running.
When ON-READY is supplied and an async helper update is started or already in
flight, enqueue ON-READY to run with (PROCESS ERROR) and return `updating'."
  (or (and (process-live-p (t3-shell-env-process env)) (t3-shell-env-process env))
      (if (and on-ready t3-shell--helper-update-in-flight)
          (progn
            (push (cons env on-ready) t3-shell--helper-update-waiters)
            (setf (t3-shell-env-handshake-in-flight env) t)
            (t3-shell--set-state env 'connecting "Updating T3 helper…")
            'updating)
        (let* ((info (t3-shell--pick-helper-candidate))
               (external (plist-get info :external))
               (fresh (plist-get info :fresh))
               (fallback (plist-get info :fallback))
               (staleness (plist-get info :fallback-staleness)))
          (cond
           (external (t3-shell--spawn-helper-process env external))
           (fresh (t3-shell--spawn-helper-process env (list "node" fresh)))
           ((not on-ready)
            (t3-shell--spawn-helper-process env (t3-shell--resolve-helper-command t)))
           ((and t3-shell--helper-update-declined fallback)
            (t3-shell--spawn-helper-process env (list "node" fallback)))
           (t
            (let ((mode (t3-shell--normalize-auto-install-mode)))
              (when (eq mode 'ask)
                (setq mode (or (car t3-shell--helper-answer)
                               (t3-shell--ask-helper-action fallback staleness)))
                (when t3-shell--helper-answer (setcar t3-shell--helper-answer mode)))
              (pcase mode
                ((or 'download 'build 'auto)
                 (setq t3-shell--helper-update-in-flight t)
                 (push (cons env on-ready) t3-shell--helper-update-waiters)
                 (setf (t3-shell-env-handshake-in-flight env) t)
                 (t3-shell--set-state env 'connecting "Updating T3 helper…")
                 (t3-shell--ensure-managed-helper-async
                  mode (lambda (path err) (t3-shell--finish-helper-update fallback path err)))
                 'updating)
                ('keep
                 (setq t3-shell--helper-update-declined t)
                 (t3-shell--spawn-helper-process env (list "node" fallback)))
                (_
                 (if fallback
                     (progn
                       (unless t3-shell--helper-stale-warned
                         (setq t3-shell--helper-stale-warned t)
                         (message "T3 Shell: existing helper is %s; run M-x t3-shell-install-helper or M-x t3-shell-build-helper"
                                  (if (eq staleness 'source-changed) "out of date" "incompatible")))
                       (t3-shell--spawn-helper-process env (list "node" fallback)))
                   (user-error "No T3 helper found; run M-x t3-shell-install-helper or M-x t3-shell-build-helper")))))))))))

(defun t3-shell--restart-env-helper (env)
  "Stop ENV's current helper process cleanly and reconnect."
  (t3-shell--cancel-reconnect env)
  (when-let* ((proc (t3-shell-env-process env)))
    (process-put proc 't3-shell-env nil)
    (when (process-live-p proc) (delete-process proc)))
  (when-let* ((err (t3-shell-env-stderr env)))
    (when (process-live-p err) (delete-process err)))
  (setf (t3-shell-env-process env) nil
        (t3-shell-env-stderr env) nil
        (t3-shell-env-fragments env) nil
        (t3-shell-env-helper-info env) nil)
  (t3-shell--fail-pending env "Restarting T3 helper…")
  (setf (t3-shell-env-state env) 'disconnected)
  (t3-shell--connect env nil))

;;;###autoload
(defun t3-shell-restart-helpers ()
  "Restart helper processes for all wanted T3 environments."
  (interactive)
  (setq t3-shell--helper-update-declined nil
        t3-shell--helper-stale-warned nil)
  (let ((count 0))
    (dolist (env (t3-shell-environments))
      (when (t3-shell-env-wanted env)
        (cl-incf count)
        (t3-shell--restart-env-helper env)))
    (when (called-interactively-p 'interactive)
      (message "T3 Shell: restarted %d helper(s)" count))
    count))

(defun t3-shell--after-helper-updated (&optional notify)
  "Restart wanted environments whose running helper predates the updated install."
  (setq t3-shell--helper-update-declined nil
        t3-shell--helper-stale-warned nil)
  (unless t3-shell--helper-update-in-flight
    (let* ((resolved (ignore-errors (cadr (t3-shell--resolve-helper-command nil))))
           (restarted 0))
      (dolist (env (t3-shell-environments))
        (when (t3-shell-env-wanted env)
          (let* ((proc (t3-shell-env-process env))
                 (cmd (and proc (process-command proc)))
                 (running-script (and (cdr cmd) (car (last cmd))))
                 (info (t3-shell-env-helper-info env))
                 (stale (or (and resolved running-script
                                 (not (equal (expand-file-name running-script)
                                             (expand-file-name resolved))))
                            (and info (t3-shell--meta-staleness info t)))))
            (when stale
              (cl-incf restarted)
              (t3-shell--restart-env-helper env)))))
      (when (and notify (> restarted 0))
        (message "T3 Shell: restarted %d helper(s) with updated helper" restarted)))))

(defun t3-shell-mode-line-escape (string)
  "STRING with each % doubled, keeping text properties; nil stays nil.
A string an `:eval' form returns to `header-line-format' or the mode line
is read as a format, so a % in a thread title or a percentage would vanish
or expand."
  (if (not (and string (string-search "%" string)))
      string
    (let ((start 0) parts pos)
      (while (setq pos (string-search "%" string start))
        (push (substring string start (1+ pos)) parts)
        (push (substring string pos (1+ pos)) parts)
        (setq start (1+ pos)))
      (push (substring string start) parts)
      (apply #'concat (nreverse parts)))))

(declare-function t3-shell--replay-count "t3-shell-session" (env))

(defun t3-shell--request-seconds (env method params)
  "Seconds to wait for METHOD with PARAMS on ENV.
`t3-shell-request-timeout', plus what the helper may take on top: 60 s and
the bytes at 64 KiB/s for each attached file, and 30 s for each open thread a
connect replays.  A shorter wait reports a timeout for work that then runs."
  (+ t3-shell-request-timeout
     (cl-loop for file across (let ((files (and (listp params) (alist-get 'files params))))
                                ;; Answers name theirs per question.
                                (if (consp files) (apply #'vconcat (mapcar #'cdr files)) (or files [])))
              for path = (alist-get 'path file)
              for size = (and path (condition-case nil
                                       (file-attribute-size (file-attributes (file-truename path)))
                                     (file-error nil)))
              sum (+ 60 (ceiling (or size 0) 65536)))
     ;; An SSH host may have to download and start T3 first.
     (if (and (equal method "connect") (t3-shell-env-ssh-p env)) 1200 0)
     (if (and (equal method "connect") (fboundp 't3-shell--replay-count))
         (* 30 (t3-shell--replay-count env))
       0)))

(defun t3-shell-request (env method params &optional callback timeout)
  "Send METHOD with PARAMS to ENV's helper; call CALLBACK with (RESULT ERROR).
PARAMS is an alist (or nil).  Returns the request id."
  (let* ((process (t3-shell-env-process env))
         (id (cl-incf (t3-shell-env-next-id env))))
    (unless (process-live-p process)
      (if callback (t3-shell--call-back env callback nil "The T3 helper is not running")
        (user-error "T3 server %s is not connected" (t3-shell-env-label env))))
    (when (process-live-p process)
      (let ((timer (run-at-time (or timeout (t3-shell--request-seconds env method params)) nil
                                (lambda ()
                                  (when-let* ((entry (gethash id (t3-shell-env-pending env))))
                                    (remhash id (t3-shell-env-pending env))
                                    (let ((t3-shell-unanswered t))
                                      (t3-shell--finish env entry nil
                                                        (format "T3 did not answer %s in time; it may still have run" method))))))))
        (puthash id (cons timer callback) (t3-shell-env-pending env))
        (when-let* ((failure
                     (condition-case nil
                         (let ((line (json-serialize `((id . ,id) (method . ,method)
                                                       (params . ,(or params t3-shell--empty-object))))))
                           ;; Node's readline ends a line at U+2028 and U+2029 too.
                           (pcase-dolist (`(,bytes . ,escape) '(("\xe2\x80\xa8" . "\\u2028") ("\xe2\x80\xa9" . "\\u2029")))
                             (setq line (string-replace bytes escape line)))
                           (condition-case nil (progn (process-send-string process (concat line "\n")) nil)
                             (error "Could not write to the T3 helper")))
                       (error "Could not encode this for T3; it may hold a byte that is not text"))))
          (remhash id (t3-shell-env-pending env))
          (t3-shell--finish env (cons timer callback) nil failure))))
    id))

(defun t3-shell-request-sync (env method &optional params timeout)
  "Call METHOD on ENV and wait for its result; signal a `user-error' on failure."
  (let (done result failure)
    (t3-shell-request env method params (lambda (value err) (setq result value failure err done t)) timeout)
    (let ((deadline (+ (float-time) (or timeout (t3-shell--request-seconds env method params)))))
      (while (and (not done) (< (float-time) deadline))
        (accept-process-output nil 0.05)))
    (cond ((not done) (user-error "T3 did not answer %s" method))
          (failure (user-error "%s" failure))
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
  "Normalize a bare HTTP(S) or SSH URL, never a path, credential or pairing link."
  (or (t3-shell--ssh-address url)
      (let ((case-fold-search t))
        (when (and (stringp url)
                   (string-match-p (rx bos "http" (? "s") "://"
                                       (or (seq "[" (+ (any "0-9a-fA-F:.")) "]")
                                           (+ (or alnum (any "._-"))))
                                       (? (seq ":" (+ digit))) (? "/") eos)
                                   url))
          (t3-shell--url-origin url)))))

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
  (let ((mode (or (and (t3-shell--ssh-address (plist-get server :url)) 'pairing) (plist-get server :auth) 'bearer)))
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
                             ;; Nobody asked for this attempt just now: never prompt.
                             (let ((t3-shell--helper-answer (list 'skip)))
                               (t3-shell--connect env nil)))))))))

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
        ((and (t3-shell-env-ssh-p env) (not (eq t (alist-get 'sshHosts (alist-get 'helperCapabilities info)))))
         (setf (t3-shell-env-last-error-code env) "unsupported_helper")
         (funcall callback nil "This T3 helper cannot connect over SSH; update it with M-x t3-shell-install-helper"))
        ((not (eq t (alist-get 'renewablePairing (alist-get 'helperCapabilities info))))
         (setf (t3-shell-env-last-error-code env) "unsupported_helper")
         (funcall callback nil
                  "This T3 helper lacks renewable pairing. Build the helper from the same checkout as the Emacs package and select it with t3-shell-helper-command."))
        (t (t3-shell-request env method params callback)))))))

(cl-defun t3-shell--send-connect (env callback &aux (generation (cl-incf (t3-shell-env-connect-generation env))))
  "Perform the helper `connect' RPC for ENV and invoke CALLBACK.
A newer attempt supersedes this one: GENERATION tells their replies apart."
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
       ,@(prog1 (t3-shell-env-connect-params env) (setf (t3-shell-env-connect-params env) nil))
       ,@(when-let* ((label (and (t3-shell-env-ssh-p env) (t3-shell-string (t3-shell-env-client-label env))))) `((clientLabel . ,label)))
       ,@(if pairing
             `((authMode . "pairing")
               (authDir . ,(expand-file-name t3-shell-auth-directory)))
           `((token . ,(t3-shell-env-token env))))
       ,@(when (eq t (plist-get configured :allow-http))
           '((allowHttp . t)))))
   (lambda (result failure)
     ;; A newer attempt owns the state now, whatever became of this one.
     (if (= generation (t3-shell-env-connect-generation env))
         (setf (t3-shell-env-handshake-in-flight env) nil)
       (setq failure (or failure "The connection attempt was superseded.")))
     (if failure
         (when (and (= generation (t3-shell-env-connect-generation env))
                    (memq (t3-shell-env-state env) '(connecting connected)))
           (t3-shell--set-state env 'disconnected failure (t3-shell-env-last-error-code env)))
       (setf (t3-shell-env-id env) (alist-get 'environmentId result))
       (setf (t3-shell-env-capabilities env) (alist-get 'capabilities result))
       (setf (t3-shell-env-server-version env) (t3-shell-string (alist-get 'serverVersion result)))
       (setf (t3-shell-env-missing-methods env) (append (alist-get 'missingMethods result) nil))
       (setf (t3-shell-env-peer-address env) (t3-shell-string (alist-get 'peerPairingAddress result)))
       (setf (t3-shell-env-web-origin env) (t3-shell-string (alist-get 'webOrigin result)))
       (let ((info (cl-loop for k in '(helperVersion helperProtocol helperSourceHash
                                       t3CodeTag t3CodeRev helperCapabilities)
                            when (assq k result) collect (cons k (alist-get k result)))))
         (when info
           (let ((old (t3-shell-env-helper-info env)))
             (setf (t3-shell-env-helper-info env) info)
             (unless (equal old info)
               (when-let* ((warning (t3-shell--helper-pin-warning info)))
                 (message "T3 Shell (%s): %s" (t3-shell-env-label env) warning))
               (let ((proto (alist-get 'helperProtocol info)))
                 (when (and (assq 'helperCapabilities info)
                            (or (null proto) (< proto t3-shell--minimum-helper-protocol)))
                   (message "T3 Shell (%s): helper protocol %s is older than required %d; run M-x t3-shell-install-helper or M-x t3-shell-build-helper"
                            (t3-shell-env-label env) (or proto 1) t3-shell--minimum-helper-protocol))))))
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

(defun t3-shell--helper-start-failure (err)
  "Say why ERR kept the helper from starting."
  (if (eq (car err) 'file-missing)
      (format "Cannot run %s; install it or add its directory to `exec-path'" (car (last err)))
    (error-message-string err)))

(defun t3-shell--connect (env callback)
  (when (and (eq (t3-shell-env-auth-mode env) 'bearer)
             (not (eq env t3-shell--supplied-token-env)))
    (t3-shell--refresh-token env))
  (let ((start (condition-case err
                   (t3-shell--start-helper
                    env
                    (lambda (_proc failure)
                      (cond
                       ((not (t3-shell-env-wanted env))
                        (t3-shell--go-offline env)
                        (when callback (funcall callback nil "Disconnected before the helper was ready")))
                       (failure
                        (setf (t3-shell-env-handshake-in-flight env) nil)
                        (t3-shell--set-state env 'disconnected failure)
                        (when callback (funcall callback nil failure)))
                       (t (t3-shell--send-connect env callback)))))
                 ;; Trying again changes nothing here; the user has to act.
                 (error
                  (let ((failure (t3-shell--helper-start-failure err)))
                    (t3-shell--go-offline env failure)
                    (message "T3 Shell (%s): %s" (t3-shell-env-label env) failure)
                    (when callback (funcall callback nil failure))
                    'failed)))))
    (unless (memq start '(updating failed))
      (t3-shell--send-connect env callback))))

(defun t3-shell--forget-typed-secret (command)
  "Drop COMMAND's newest `command-history' entry.
Its arguments hold a typed secret; `call-interactively' records the
entry before it runs COMMAND."
  (when (eq (car-safe (car command-history)) command)
    (pop command-history)))

;;;###autoload
(defun t3-shell-update-token (env token &optional callback)
  "Update ENV's session credential to TOKEN without dropping an open connection.
When ENV is disconnected, reconnect with TOKEN.  CALLBACK gets (ENV ERROR).
Interactively, ENV is the current buffer's server; with a prefix argument,
choose the server."
  (interactive
   (let ((env (t3-shell-read-context-environment "Update token for T3 server: " current-prefix-arg)))
     (when (eq (t3-shell-env-auth-mode env) 'pairing)
       (user-error "Server %s uses pairing authentication; run M-x t3-shell-pair to re-pair"
                   (t3-shell-env-label env)))
     (list env (read-passwd (format "New T3 token for %s: " (t3-shell-env-label env))))))
  (t3-shell--forget-typed-secret 't3-shell-update-token)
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
  "Report the helper version and pinned t3code revision for ENV.
Interactively, ENV is the current buffer's server; with a prefix argument,
choose the server."
  (interactive (list (t3-shell-read-context-environment "Helper info for T3 server: " current-prefix-arg)))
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
      (require 'url)
      (let* ((origin (string-trim-right (or url "") "/"))
             (probe (concat origin "/.well-known/t3/environment"))
             (buffer (condition-case nil
                         (progn
                           ;; url reads the proxy variables on first use, once and aloud.
                           (let ((inhibit-message t))
                             (url-do-setup)
                             (url-scheme-get-property (if (string-prefix-p "https:" probe) "https" "http") 'name))
                           ;; The helper connects directly, whatever the proxy settings say.
                           (let ((url-proxy-services nil)) (url-retrieve-synchronously probe t t (or timeout 3))))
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
                           (format "%s answers, but not as a T3 server" origin)))
                        (status (format "T3 server at %s returned HTTP %s" origin status))
                        (t (format "Could not reach T3 server at %s" origin)))))
            (kill-buffer buffer))))))))

(defun t3-shell--connect-paired (url &optional name callback client-label)
  "Connect to already-paired T3 server at URL using persisted DPoP auth.
Calls CALLBACK with (ENV ERROR) when settled.  Returns ENV."
  (setq url (t3-shell--environment-key url))
  (when (and (null callback) (t3-shell--ssh-address url)) (setq callback (t3-shell-ssh--settled url)))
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
                 (unless (t3-shell--ssh-address target) (read-passwd "One-time pairing code: ")))))
    (list target code (plist-get matched :name) nil (plist-get matched :client-label))))

;;;###autoload
(defun t3-shell-pair (input &optional code name callback client-label)
  "Pair with a T3 server using a pairing link or URL and one-time CODE.
INPUT may be a full pairing link (direct, hosted, or `t3code://pair') or a
server URL (or configured server :name when CODE is supplied).  Persists a
per-environment proof key and connects on success.  CALLBACK gets (ENV ERROR).
An SSH host (\"ssh://HOST\") needs no code: logging in there is enough."
  (interactive (t3-shell--read-pair-interactive))
  (t3-shell--forget-typed-secret 't3-shell-pair)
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
     ((t3-shell--ssh-address effective-input)
      (t3-shell-connect-ssh effective-input name callback client-label '((pair . t))))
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
                 (ephemeral (null existing))
                 (send-pair
                  (lambda ()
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
                             (unless (or (t3-shell-env-wanted rpc-env)
                                         (memq (t3-shell-env-state rpc-env) '(connected connecting retrying)))
                               (t3-shell--stop-helper rpc-env))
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
                                    (message "T3: paired and connected %s" (t3-shell-env-label connected))))))))))))
                 (start (t3-shell--start-helper
                         rpc-env
                         (lambda (_proc failure)
                           (if failure
                               (if callback (funcall callback nil failure)
                                 (message "T3 pairing failed: %s" failure))
                             (funcall send-pair))))))
            (unless (eq start 'updating)
              (funcall send-pair)))))))))

;;;###autoload
(defun t3-shell-unpair (env &optional callback)
  "Disconnect ENV and delete its persisted pairing key and session credentials.
CALLBACK gets (REMOVED ERROR).  Interactively, offer only paired servers,
use the current buffer's server (with a prefix argument, choose one), and
confirm first; answering no does nothing."
  (interactive
   (let* ((envs (or (seq-filter (lambda (env) (eq (t3-shell-env-auth-mode env) 'pairing))
                                (t3-shell-environments))
                    (user-error "No paired T3 server")))
          (env (t3-shell-read-context-environment "Unpair T3 server: " current-prefix-arg nil envs)))
     (list (and (yes-or-no-p (format "Unpair %s and delete its credentials? " (t3-shell-env-label env)))
                env))))
  (when env
    (let ((url (t3-shell-env-url env)))
      (setf (t3-shell-env-wanted env) nil)
      (t3-shell--cancel-reconnect env)
      (let* ((send-unpair
              (lambda ()
                (t3-shell--pairing-request
                 env "unpair" `((url . ,url) (authDir . ,(expand-file-name t3-shell-auth-directory)))
                 (lambda (result failure)
                   (when (and (not failure) (eq (t3-shell-env-auth-mode env) 'pairing))
                     (setf (t3-shell-env-auth-failed env) 'unpaired))
                   (t3-shell--go-offline env)
                   (let ((removed (t3-shell-truthy (alist-get 'removed result))))
                     (if callback
                         (funcall callback removed failure)
                       (if failure (message "T3 unpair failed: %s" failure)
                         (message (if removed "T3: removed pairing credentials for %s"
                                    "T3: no pairing credentials found for %s")
                                  (t3-shell-env-label env)))))))))
             (start (t3-shell--start-helper
                     env
                     (lambda (_proc failure)
                       (if failure
                           (if callback (funcall callback nil failure)
                             (message "T3 unpair failed: %s" failure))
                         (funcall send-unpair))))))
        (unless (eq start 'updating)
          (funcall send-unpair))))))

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
      (cdr (assoc (completing-read (format-prompt "Connect to T3 server" all) choices nil t nil nil all)
                  choices)))))

(defun t3-shell--connect-unlisted ()
  (pcase (completing-read (format-prompt "T3 authentication method" "pairing")
                          '("pairing" "bearer" "ssh") nil t nil nil "pairing")
    ("pairing" (call-interactively #'t3-shell-pair))
    ("ssh" (call-interactively #'t3-shell-connect-ssh))
    (_ (t3-shell-connect (let ((default "http://127.0.0.1:3773"))
                           (read-string (format-prompt "T3 server URL" default) nil nil default))
                         (read-passwd "T3 token: ")))))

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
        (left 0)
        (t3-shell--helper-answer (list nil)))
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

(defun t3-shell--environments-on ()
  "Return the servers that are connected, connecting or retrying."
  (seq-filter (lambda (env) (or (t3-shell-env-wanted env)
                                (memq (t3-shell-env-state env) '(connected connecting))))
              (t3-shell-environments)))

(defun t3-shell--env-in-use-p (env)
  "Whether the user wants ENV connected, also when it refused the credentials.
That leaves out a server the user disconnected or unpaired."
  (or (t3-shell-env-wanted env)
      (not (memq (t3-shell-env-auth-failed env) '(nil unpaired)))))

(defun t3-shell--environments-down ()
  "Return the servers that are neither connected nor connecting."
  (seq-remove (lambda (env) (memq (t3-shell-env-state env) '(connected connecting)))
              (t3-shell-environments)))

;;;###autoload
(defun t3-shell-disconnect (env)
  "Disconnect ENV and stop its helper.
ENV may be `all', which the prompt offers when several servers are on.
Interactively, ENV is the current buffer's server; with a prefix argument,
choose among the servers that are connected, connecting or retrying."
  (interactive
   (list (t3-shell-read-context-environment
          "Disconnect T3 server: " current-prefix-arg nil
          (or (t3-shell--environments-on) (user-error "No T3 server is connected"))
          "All servers")))
  (dolist (env (if (eq env 'all) (t3-shell--environments-on) (list env)))
    (t3-shell--go-offline env)))

;;;###autoload
(defun t3-shell-reconnect-now (env)
  "Retry ENV's connection now instead of waiting for its next scheduled attempt.
Stock's \"Retry now\" on its reconnecting banner.  ENV may be `all', which
the prompt offers when several servers are down that you did not disconnect
yourself.  Interactively, ENV is the current buffer's server; with a prefix
argument, choose among the servers that are neither connected nor connecting."
  (interactive
   (list (t3-shell-read-context-environment
          "Reconnect T3 server: " current-prefix-arg nil
          (or (t3-shell--environments-down) (user-error "Every T3 server is connected or connecting"))
          (cons "All servers in use" (seq-count #'t3-shell--env-in-use-p (t3-shell--environments-down))))))
  (if (eq env 'all)
      (let ((t3-shell--helper-answer (list nil)))
        ;; One refusal skips just that server.
        (dolist (env (seq-filter #'t3-shell--env-in-use-p (t3-shell--environments-down)))
          (condition-case err (t3-shell--reconnect-now-1 env)
            (user-error (message "%s: %s" (t3-shell-env-label env) (error-message-string err))))))
    (t3-shell--reconnect-now-1 env)))

(defun t3-shell--reconnect-now-1 (env)
  "Retry ENV's connection now; see `t3-shell-reconnect-now'."
  (pcase (t3-shell-env-state env)
    ('connected (user-error "T3 server %s is already connected" (t3-shell-env-label env)))
    ('connecting (user-error "T3 server %s is already connecting" (t3-shell-env-label env))))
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
        (unless (t3-shell-string (string-trim (or token "")))
          (user-error "No saved token; configure a token source or run M-x t3-shell-connect"))
        ;; The helper checks the address before it sends the token, and Emacs goes on meanwhile.
        (t3-shell--connect-bearer url (string-trim token) (plist-get configured :name) nil
                                  (when configured
                                    (append (when-let* ((f (plist-get configured :token-file))) (list :token-file f))
                                            (when-let* ((fn (plist-get configured :token))) (list :token fn))
                                            (when-let* ((as (plist-get configured :auth-source))) (list :auth-source as)))))))))

(defun t3-shell-read-environment (prompt &optional connected-only environments default all)
  "Read an environment with PROMPT; return it.
A single candidate is returned directly.  Use ENVIRONMENTS if supplied.
A label names the state of a server that is not connected.
DEFAULT is the environment offered first.  With ALL, a label such as
\"All servers\", several candidates also offer that label, which returns `all'.
ALL can be (LABEL . COUNT) when it is about COUNT of them only."
  (let* ((envs (or environments (if connected-only (t3-shell-connected-environments) (t3-shell-environments))))
         (labels (mapcar (lambda (env)
                           (concat (t3-shell-env-label env)
                                   (unless (eq 'connected (t3-shell-env-state env))
                                     (format " (%s)" (t3-shell-env-state env)))))
                         envs))
         (choices (cl-mapcar (lambda (env label)
                               ;; Nicknames need not be unique across machines.
                               (cons (if (member label (cdr (member label labels)))
                                         (format "%s [%s]" label (t3-shell-env-url env))
                                       label)
                                     env))
                             envs labels)))
    (pcase-let ((`(,all . ,count) (if (consp all) all (cons all (length choices)))))
      (when (and all (> count 1))
        (setq choices (append choices (list (cons (format "%s (%d)" all count) 'all))))))
    (cond ((null choices) (user-error "No T3 server; run `t3-shell-connect' or set `t3-shell-servers'"))
          ((null (cdr choices)) (cdar choices))
          (t (let ((label (car (rassq default choices))))
               (cdr (assoc (completing-read (if label (format-prompt (string-trim-right prompt "[: ]+") label) prompt)
                                            choices nil t nil nil label)
                           choices)))))))

(defvar-local t3-shell-context-environment-function nil
  "Function of no arguments returning the T3 server this buffer is about, or nil.
Modes whose buffers belong to one server (a shell, a viewport, a dashboard,
the sidebar row at point) set it locally for
`t3-shell-read-context-environment'.")

(defun t3-shell-context-environment ()
  "Return the T3 server the current buffer is about, or nil."
  (let ((env (and t3-shell-context-environment-function
                  (funcall t3-shell-context-environment-function))))
    (and (t3-shell-env-p env) env)))

(defun t3-shell-read-context-environment (prompt &optional choose connected-only environments all)
  "Return the current buffer's server, or read one with PROMPT.
Without CHOOSE (interactively, a prefix argument), a context server among the
candidates is returned without asking; otherwise it is the default offered.
CONNECTED-ONLY, ENVIRONMENTS and ALL are as in `t3-shell-read-environment'."
  (let* ((envs (or environments (if connected-only (t3-shell-connected-environments) (t3-shell-environments))))
         (context (car (memq (t3-shell-context-environment) envs))))
    (if (and context (not choose))
        context
      (t3-shell-read-environment prompt connected-only envs context all))))

(provide 't3-shell-client)
;;; t3-shell-client.el ends here
