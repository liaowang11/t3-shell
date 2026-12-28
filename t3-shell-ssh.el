;;; t3-shell-ssh.el --- T3 servers on hosts that SSH reaches -*- lexical-binding: t; -*-

;;; Commentary:
;; Connects to a T3 server by the name of its SSH host.  The helper runs the
;; system's `ssh': it finds or starts the server there, forwards a local port
;; to it and pairs, since whoever may log in may pair.  Emacs only asks what
;; the user has to decide.  Such a server has the URL ssh://HOST everywhere.

;;; Code:

(require 'seq)
(require 't3-shell-client)
(require 't3-shell-session)

(declare-function tramp-parse-sconfig "tramp" (filename))
(defvar t3-shell-context-environment-function)

(defvar t3-shell-ssh-history nil "SSH hosts connected to with `t3-shell-connect-ssh'.")

(defun t3-shell-ssh--hosts ()
  "The host names that ~/.ssh/config defines, and the configured T3 servers' own."
  (let ((config (expand-file-name "~/.ssh/config")))
    (delete-dups
     (append (delq nil (mapcar (lambda (server)
                                 (when-let* ((address (t3-shell--ssh-address (plist-get server :url))))
                                   (string-remove-prefix "ssh://" address)))
                               t3-shell-servers))
             (when (file-readable-p config)
               (require 'tramp)
               ;; A pattern such as *.example.org is no host.
               (seq-filter (lambda (host) (and (stringp host) (t3-shell--ssh-address (concat "ssh://" host))))
                           (mapcar #'cadr (tramp-parse-sconfig config))))))))

(defun t3-shell-ssh--address (host)
  "The address of HOST, which the user typed, or a `user-error'."
  (let ((host (string-trim host)))
    (or (t3-shell--ssh-address (if (string-prefix-p "ssh://" host) host (concat "ssh://" host)))
        (user-error "Name the host as ssh does, such as build-box or me@build-box:2222"))))

;;;###autoload
(defun t3-shell-connect-ssh (host &optional name callback client-label params)
  "Connect to the T3 server on HOST over SSH, and start it there if need be.
HOST is what you would give to ssh: an alias of ~/.ssh/config, a host name
or USER@HOST:PORT.  T3 Shell uses your keys and never asks for an SSH
password.  It asks before it installs T3 Code on the host.  The server
goes on when you disconnect; `t3-shell-ssh-stop-server' stops it.

NAME, CLIENT-LABEL and CALLBACK are as for `t3-shell-pair'.  PARAMS says
what the helper may do: an alist with `pair' to pair anew and `install'
to download T3 Code."
  (interactive (list (completing-read "Connect to T3 on SSH host: " (t3-shell-ssh--hosts) nil nil nil 't3-shell-ssh-history)))
  (let* ((url (t3-shell-ssh--address host)) (configured (t3-shell--configured-server url))
         (env (or (t3-shell-env-by-url url)
                  (puthash url (t3-shell-env--make :url url :auth-mode 'pairing) t3-shell--environments))))
    (when (eq (t3-shell-env-state env) 'connecting)
      (user-error "Already connecting to %s" (t3-shell-env-label env)))
    (when (and params (eq (t3-shell-env-state env) 'connected)) (t3-shell--go-offline env))
    (setf (t3-shell-env-connect-params env) params)
    (t3-shell--connect-paired url (or name (plist-get configured :name)) callback
                              (or client-label (plist-get configured :client-label)))))

(defun t3-shell-ssh--settled (url)
  "A callback for a connection to URL that the user asked for.
It says how that ended, and offers to install T3 Code where it is missing."
  (lambda (connected failure)
    (let ((env (t3-shell-env-by-url url)))
      (cond
       ((not failure)
        (message "T3: connected to %s over SSH%s" (t3-shell-env-label connected)
                 (if (t3-shell--configured-server url) ""
                   (format ".  To have it in every session, add (:url \"%s\") to `t3-shell-servers'" url))))
       ((and env (equal "ssh_not_installed" (t3-shell-env-last-error-code env)))
        ;; Prompts must not run inside the helper's process filter.
        (t3-shell--continue-later #'t3-shell-ssh--offer-install url failure))
       ;; Where retrying is no use, the state change has said so already.
       ((and env (not (t3-shell-env-wanted env))))
       (t (message "T3: %s" failure))))))

(defun t3-shell-ssh--offer-install (url reason)
  "Say REASON, and ask whether to download T3 Code to the host of URL."
  (if (yes-or-no-p (format "%s  Download it to ~/.t3/runtime there, about 70 MB, and start it? " reason))
      (t3-shell-connect-ssh url nil nil nil '((install . t)))
    (message "Nothing was installed on %s" (string-remove-prefix "ssh://" url))))

;;;###autoload
(defun t3-shell-ssh-stop-server (env)
  "Stop the T3 server that T3 Shell started on the SSH host of ENV.
Ask first: the agents at work there stop too.  A server that somebody
else started, such as a service or the desktop app, is left alone."
  (interactive
   (list (let ((envs (or (seq-filter #'t3-shell-env-ssh-p (t3-shell-connected-environments))
                         (user-error "Not connected to an SSH host"))))
           (t3-shell-read-context-environment "Stop the T3 server on: " current-prefix-arg t envs))))
  (unless (and (t3-shell-env-ssh-p env) (t3-shell-env-ready-p env))
    (user-error "Connect to %s over SSH first" (t3-shell-env-label env)))
  (let ((id (t3-shell-env-id env)))
    (when (yes-or-no-p (format "Stop the T3 server on %s and every agent at work there? " (t3-shell-env-label env)))
      (t3-shell-check-server env id "Nothing was stopped")
      ;; Its end must not count as a lost connection.
      (setf (t3-shell-env-wanted env) nil)
      (let ((helper (t3-shell-env-process env)))
        (t3-shell-request
         env "ssh-stop" `((url . ,(t3-shell-env-url env)))
         (lambda (_ failure)
           (if (not failure)
               (progn (t3-shell--go-offline env)
                      (message "Stopped the T3 server on %s" (t3-shell-env-label env)))
             ;; Not when the user disconnected meanwhile, which ends the helper.
             (when (and (t3-shell-env-ready-p env) (eq helper (t3-shell-env-process env)))
               (setf (t3-shell-env-wanted env) t))
             (message "T3: %s" failure))))))))

(defun t3-shell-ssh-page-p (env address)
  "Non-nil when ADDRESS is a page that the SSH host of ENV serves only to itself."
  (and (t3-shell-env-ssh-p env)
       (string-match-p "\\`https?://" address)
       (or (t3-shell--loopback-url-p address)
           (member (url-host (url-generic-parse-url address)) '("0.0.0.0" "[::]")))))

(defun t3-shell-ssh-browse (env address)
  "Open ADDRESS, a page of ENV's SSH host, in the browser through a forwarded port."
  (unless (t3-shell-env-ready-p env) (user-error "%s is not connected" (t3-shell-env-label env)))
  (t3-shell-request env "ssh-forward" `((url . ,(t3-shell-env-url env)) (page . ,address))
                    (lambda (result failure)
                      (if failure (message "T3: %s" failure)
                        (browse-url-default-browser (alist-get 'url result))))))

(provide 't3-shell-ssh)
;;; t3-shell-ssh.el ends here
