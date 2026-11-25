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

(defgroup t3-shell nil
  "An agent-shell style frontend for T3 Code."
  :group 'applications
  :prefix "t3-shell-")

(defconst t3-shell--directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory holding T3 Shell and its default helper.")

(defcustom t3-shell-helper-command
  (list "node" (expand-file-name "dist/helper.mjs" t3-shell--directory))
  "Command that starts the T3 helper.  Never put credentials here."
  :type '(repeat string))

(defcustom t3-shell-servers nil
  "T3 servers to connect to, as a list of plists.
Each entry has :url (an HTTP(S) origin) and one of :token-file (a file
holding a session token) or :token (a function returning one).  Optional
:name labels the environment in lists."
  :type '(repeat (plist :options ((:url string) (:name string) (:token-file file)
                                  (:token function)))))

(defcustom t3-shell-request-timeout 60
  "Seconds to wait for a helper reply before giving up on the request.
A timed-out send or approval may still have reached the server."
  :type 'number)

(defcustom t3-shell-reconnect-delays '(1 2 5 10 30)
  "Seconds between reconnect attempts after a dropped connection.
The last value repeats."
  :type '(repeat number))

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
  (fragment "") (state 'disconnected) message id
  ;; Whether the user wants this environment connected (drives reconnect).
  wanted (attempt 0) reconnect-timer stderr
  ;; What the server supports, from the connect reply: alist such as ((freshContext . t)).
  capabilities
  ;; The address another T3 server can pair with, or nil on loopback.
  peer-address)

(defvar t3-shell--environments (make-hash-table :test #'equal)
  "Environments keyed by server URL.")

(defvar t3-shell-ui-t3-tool-labels)

(defvar t3-shell--empty-object (make-hash-table :test #'equal :size 1)
  "An empty JSON object for requests without parameters.")

(defun t3-shell-environments ()
  "Return every known environment, connected or not, in the order first connected."
  (let (envs)
    (maphash (lambda (_url env) (push env envs)) t3-shell--environments)
    (nreverse envs)))

(defun t3-shell-connected-environments ()
  "Return the connected environments."
  (seq-filter (lambda (env) (eq (t3-shell-env-state env) 'connected)) (t3-shell-environments)))

(defun t3-shell-env-by-url (url)
  "Return the environment for server URL, or nil."
  (gethash url t3-shell--environments))

(defun t3-shell-env-by-id (id)
  "Return the environment whose T3 environment id is ID."
  (seq-find (lambda (env) (equal (t3-shell-env-id env) id)) (t3-shell-environments)))

(defun t3-shell-env-label (env)
  "A short human label for ENV."
  (or (t3-shell-env-name env)
      (replace-regexp-in-string "\\`https?://" "" (t3-shell-env-url env))))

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

;;;; Process plumbing

(defun t3-shell-env-token (env)
  "ENV's session token."
  (gethash (t3-shell-env-url env) t3-shell--tokens))

(defun t3-shell--redact (env text)
  (let ((token (t3-shell-env-token env)))
    (if (and (stringp text) (t3-shell-string token))
        (replace-regexp-in-string (regexp-quote token) "[redacted]" text t t)
      text)))

(defun t3-shell--set-state (env state &optional message)
  (let ((changed (not (eq state (t3-shell-env-state env)))))
    (setf (t3-shell-env-state env) state
          (t3-shell-env-message env) (t3-shell--redact env message))
    (when (eq state 'connected) (setf (t3-shell-env-attempt env) 0))
    (when changed (run-hook-with-args 't3-shell-client-state-functions env))
    (when (and (eq state 'disconnected) (t3-shell-env-wanted env))
      (t3-shell--schedule-reconnect env))))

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
        (t3-shell--set-state env state (alist-get 'message frame))))
     (event (run-hook-with-args 't3-shell-client-event-functions env frame))
     (t
      (let* ((id (alist-get 'id frame))
             (entry (gethash id (t3-shell-env-pending env))))
        (when entry
          (remhash id (t3-shell-env-pending env))
          (t3-shell--finish env entry (alist-get 'result frame) (alist-get 'error frame))))))))

(defun t3-shell--filter (process chunk)
  (when-let* ((env (process-get process 't3-shell-env)))
    (let* ((input (concat (t3-shell-env-fragment env) chunk))
           (start 0)
           (end (cl-position ?\n input :from-end t)))
      (if (not end)
          (setf (t3-shell-env-fragment env) input)
        (setf (t3-shell-env-fragment env) (substring input (1+ end)))
        (while (<= start end)
          (let* ((newline (cl-position ?\n input :start start))
                 (frame (condition-case nil
                            (json-parse-string (substring input start newline)
                                               :object-type 'alist :array-type 'list
                                               :null-object nil :false-object :false)
                          (json-error nil))))
            (setq start (1+ newline))
            (if (consp frame)
                (t3-shell--dispatch env frame)
              (message "T3 Shell: ignored an invalid helper frame"))))))))

(defun t3-shell--sentinel (process _event)
  (unless (process-live-p process)
    (when-let* ((env (process-get process 't3-shell-env)))
      (when (eq (t3-shell-env-process env) process)
        (setf (t3-shell-env-process env) nil (t3-shell-env-fragment env) "")
        (when (process-live-p (t3-shell-env-stderr env)) (delete-process (t3-shell-env-stderr env)))
        (t3-shell--fail-pending env (format "The T3 helper stopped (%s); an unacknowledged request may have run"
                                            (process-exit-status process)))
        (t3-shell--set-state env 'disconnected "The T3 helper stopped")))))

(defun t3-shell--start-helper (env)
  (or (and (process-live-p (t3-shell-env-process env)) (t3-shell-env-process env))
      (let* ((default-directory t3-shell--directory)
             (stderr (make-pipe-process :name "t3-shell-helper-stderr" :noquery t :filter #'ignore))
             (process (condition-case err
                          (make-process :name "t3-shell-helper" :command t3-shell-helper-command
                                        :connection-type 'pipe :coding 'utf-8-unix :noquery t
                                        :stderr stderr :filter #'t3-shell--filter
                                        :sentinel #'t3-shell--sentinel)
                        (error (delete-process stderr) (signal (car err) (cdr err))))))
        (process-put process 't3-shell-env env)
        (setf (t3-shell-env-process env) process (t3-shell-env-stderr env) stderr
              (t3-shell-env-fragment env) "")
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

(defun t3-shell--server-token (server)
  (let ((file (plist-get server :token-file))
        (fn (plist-get server :token)))
    (cond (fn (funcall fn))
          (file (with-temp-buffer (insert-file-contents (expand-file-name file))
                                  (string-trim (buffer-string))))
          (t (read-passwd (format "T3 token for %s: " (plist-get server :url)))))))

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

(defun t3-shell--connect (env callback)
  (t3-shell--start-helper env)
  (t3-shell--set-state env 'connecting)
  (t3-shell-request
   env "connect" `((url . ,(t3-shell-env-url env)) (token . ,(t3-shell-env-token env)))
   (lambda (result failure)
     (if failure
         (when (memq (t3-shell-env-state env) '(connecting connected))
           (t3-shell--set-state env 'disconnected failure))
       (setf (t3-shell-env-id env) (alist-get 'environmentId result))
       (setf (t3-shell-env-capabilities env) (alist-get 'capabilities result))
       (setf (t3-shell-env-peer-address env) (t3-shell-string (alist-get 'peerPairingAddress result)))
       (t3-shell-request env "watch-rows" '((enabled . t)))
       (unless (bound-and-true-p t3-shell-ui-t3-tool-labels)
         (t3-shell-request env "t3-tool-labels" t3-shell--empty-object
                           (lambda (labels failure) (unless failure (setq t3-shell-ui-t3-tool-labels labels)))))
       ;; The helper reports `connected' before this reply; announce the id now that it is known.
       (run-hook-with-args 't3-shell-client-state-functions env))
     (when callback (funcall callback (and (not failure) env) failure)))))

(defun t3-shell-connect (url token &optional name callback)
  "Connect to the T3 server at URL with TOKEN, labelled NAME.
Calls CALLBACK with (ENV ERROR) when the connection settles.  Returns ENV."
  (interactive (list (read-string "T3 server URL: " "http://127.0.0.1:3773")
                     (read-passwd "T3 token: ") nil nil))
  (let ((env (or (gethash url t3-shell--environments)
                 (puthash url (t3-shell-env--make :url url) t3-shell--environments))))
    (puthash url token t3-shell--tokens)
    (setf (t3-shell-env-wanted env) t)
    (when name (setf (t3-shell-env-name env) name))
    (when (timerp (t3-shell-env-reconnect-timer env))
      (cancel-timer (t3-shell-env-reconnect-timer env))
      (setf (t3-shell-env-reconnect-timer env) nil))
    (if (eq (t3-shell-env-state env) 'connected)
        (when callback (funcall callback env nil))
      (t3-shell--connect env callback))
    env))

(defun t3-shell-connect-configured (&optional callback)
  "Connect every server in `t3-shell-servers' that is not connected yet.
CALLBACK runs once with the list of connected environments."
  (let ((servers (seq-remove (lambda (server)
                               (when-let* ((env (gethash (plist-get server :url) t3-shell--environments)))
                                 (memq (t3-shell-env-state env) '(connected connecting))))
                             t3-shell-servers))
        (left 0))
    (if (null servers)
        (when callback (funcall callback (t3-shell-connected-environments)))
      (setq left (length servers))
      (dolist (server servers)
        (t3-shell-connect (plist-get server :url) (t3-shell--server-token server) (plist-get server :name)
                          (lambda (_env failure)
                            (when failure (message "T3 Shell: %s" failure))
                            (when (and (zerop (cl-decf left)) callback)
                              (funcall callback (t3-shell-connected-environments)))))))))

(defun t3-shell-disconnect (env)
  "Disconnect ENV and stop its helper."
  (interactive (list (t3-shell-read-environment "Disconnect: ")))
  (setf (t3-shell-env-wanted env) nil)
  (when (timerp (t3-shell-env-reconnect-timer env)) (cancel-timer (t3-shell-env-reconnect-timer env)))
  (when (process-live-p (t3-shell-env-process env)) (delete-process (t3-shell-env-process env))))

(defun t3-shell-reconnect-now (env)
  "Retry ENV's connection now instead of waiting for its next scheduled attempt.
Stock's \"Retry now\" on its reconnecting banner."
  (interactive (list (t3-shell-read-environment "Reconnect: ")))
  (pcase (t3-shell-env-state env)
    ('connected (user-error "T3 environment %s is connected" (t3-shell-env-label env)))
    ('connecting (user-error "T3 environment %s is already connecting" (t3-shell-env-label env))))
  (t3-shell-connect (t3-shell-env-url env) (t3-shell-env-token env)))

(defun t3-shell-read-environment (prompt &optional connected-only)
  "Read an environment with PROMPT; return it.
A single candidate is returned directly."
  (let* ((envs (if connected-only (t3-shell-connected-environments) (t3-shell-environments)))
         (choices (mapcar (lambda (env) (cons (format "%s (%s)" (t3-shell-env-label env) (t3-shell-env-state env)) env))
                          envs)))
    (cond ((null choices) (user-error "No T3 environment; run `t3-shell-connect' or set `t3-shell-servers'"))
          ((null (cdr choices)) (cdar choices))
          (t (cdr (assoc (completing-read prompt choices nil t) choices))))))

(provide 't3-shell-client)
;;; t3-shell-client.el ends here
