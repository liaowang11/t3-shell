;;; t3-shell-connections.el --- Explicit T3 connection actions -*- lexical-binding: t; -*-

;;; Commentary:
;; Shared, read-only host summaries for the sidebar and project index.
;; Rendering never creates an environment or resolves credentials.

;;; Code:

(require 'cl-lib)
(require 't3-shell-client)
(require 't3-shell-ssh)
(require 't3-shell-util)

(defun t3-shell-connections--urls ()
  "Configured and known origins, with equivalent spellings collapsed.
Never expose an invalid configured URL (it might contain a pairing secret)."
  (delete-dups (append (delq nil (mapcar (lambda (s) (t3-shell--bare-origin (plist-get s :url))) t3-shell-servers))
                       (delq nil (mapcar (lambda (env) (t3-shell--bare-origin (t3-shell-env-url env)))
                                         (t3-shell-environments))))))

(defun t3-shell-connections--name (url)
  (or (plist-get (t3-shell--configured-server url) :name)
      (when-let* ((env (t3-shell-env-by-url url))) (t3-shell-env-name env))
      (replace-regexp-in-string "\\`\\(?:https?\\|ssh\\)://" "" url)))

(defun t3-shell-connections--state (url)
  "User-facing connection state of URL without initiating an attempt."
  (let ((env (t3-shell-env-by-url url)))
    (cond ((null env) "Offline")
          ((memq (t3-shell-env-auth-failed env) '(unpaired re-pair env-mismatch)) "Needs pairing")
          ((or (eq (t3-shell-env-state env) 'connecting)
               (and (eq (t3-shell-env-state env) 'connected)
                    (t3-shell-env-handshake-in-flight env))) "Loading")
          ((eq (t3-shell-env-state env) 'connected) "Ready")
          ((t3-shell-env-wanted env) "Retrying")
          (t "Offline"))))

(defun t3-shell-connections--diagnose (url &optional detail)
  "Display URL's last redacted connection reason and optional project DETAIL."
  (let ((env (t3-shell-env-by-url url)))
    (message "%s (%s): %s%s" (t3-shell-connections--name url) url
             (t3-shell-connections--state url)
             (if-let* ((reason (or detail (and env (t3-shell-env-message env)))))
                 (concat " · " (if env (t3-shell--redact env reason) reason)) ""))))

(defun t3-shell-connections--act (url &optional detail retry-projects)
  "Choose an explicit action for URL.  Optionally show DETAIL and RETRY-PROJECTS.
URL is nil to connect or pair another server, or `ssh' for an SSH host."
  (cond
   ((eq url 'ssh) (call-interactively #'t3-shell-connect-ssh))
   ((not url)
    (let ((t3-shell-servers (seq-filter (lambda (server) (t3-shell--bare-origin (plist-get server :url))) t3-shell-servers)))
      (call-interactively #'t3-shell-connect)))
   (t
    (let* ((env (t3-shell-env-by-url url))
           (server (t3-shell--configured-server url))
           (state (t3-shell-connections--state url))
           (ssh (t3-shell--ssh-address url))
           (pairing (or ssh (eq (plist-get server :auth) 'pairing) (and env (eq (t3-shell-env-auth-mode env) 'pairing))))
           (actions (append (when retry-projects '("Retry projects"))
                            (when (and pairing (equal state "Needs pairing")) '("Pair"))
                            (unless (member state '("Ready" "Loading")) (list (if env "Retry" "Connect")))
                            (when (and pairing (not (member state '("Needs pairing" "Ready" "Loading")))) '("Pair"))
                            '("Diagnostics")
                            (when (and env (memq env (t3-shell--environments-on))) '("Disconnect"))
                            (when (and ssh (equal state "Ready")) '("Stop T3 on the host"))
                            (when (and env (eq (t3-shell-env-auth-mode env) 'pairing)
                                       (not (eq (t3-shell-env-auth-failed env) 'unpaired)))
                              '("Unpair"))))
           (choice (completing-read (format "%s · %s: " (t3-shell-connections--name url) state)
                                    actions nil t nil nil (car actions))))
      (pcase choice
        ("Retry projects" (funcall retry-projects))
        ("Diagnostics" (t3-shell-connections--diagnose url detail))
        ("Disconnect" (t3-shell-disconnect env))
        ("Unpair"
         ;; Reuse the command's confirmation, aimed at this row's server.
         (let ((t3-shell-context-environment-function (lambda () env))
               (current-prefix-arg nil))
           (call-interactively #'t3-shell-unpair)))
        ("Stop T3 on the host" (t3-shell-ssh-stop-server env))
        ("Pair" (t3-shell-pair url (unless ssh (read-passwd (format "One-time pairing code for %s: " (t3-shell-connections--name url))))
                               (plist-get server :name) nil (plist-get server :client-label)))
        ((or "Connect" "Retry")
         (if server (t3-shell--connect-configured-server server)
           (t3-shell-reconnect-now env))))))))

(defun t3-shell-connections--insert (&optional urls hosts-only)
  "Insert keyboard-accessible host rows for URLS (or all hosts).
Unless HOSTS-ONLY, end with a row that connects or pairs a server."
  (dolist (url (or urls (t3-shell-connections--urls)))
    (insert (propertize (format "  %s · %s  [RET actions]\n" (t3-shell-connections--name url)
                                (t3-shell-connections--state url))
                        't3-shell-connection-row (list url) 'mouse-face 'highlight)))
  (unless hosts-only
    (insert (propertize "  Connect or pair…  [RET]\n" 't3-shell-connection-row '(nil) 'mouse-face 'highlight)
            (propertize "  Connect over SSH…  [RET]\n" 't3-shell-connection-row '(ssh) 'mouse-face 'highlight))))

(defun t3-shell-connections-act-at-point (&optional event)
  "Choose an action for the server on the current line, or at mouse EVENT."
  (interactive (list last-nonmenu-event) t3-shell-connections-mode)
  (when (mouse-event-p event) (posn-set-point (event-end event)))
  (if-let* ((row (get-text-property (line-beginning-position) 't3-shell-connection-row)))
      (t3-shell-connections--act (car row))
    (user-error "No T3 server on this line")))


(defun t3-shell-connections--refresh (&rest _)
  (when-let* ((buffer (get-buffer "*T3 Connections*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (t3-shell-redraw (lambda () (get-text-property (point) 't3-shell-connection-row))
          (erase-buffer)
          (t3-shell-connections--insert))))))

(defvar-keymap t3-shell-connections-mode-map
  :parent special-mode-map
  "RET" #'t3-shell-connections-act-at-point
  "<mouse-1>" #'t3-shell-connections-act-at-point
  "n" #'next-line
  "p" #'previous-line)
(t3-shell--evil-panel-keys t3-shell-connections-mode-map "RET")

(define-derived-mode t3-shell-connections-mode special-mode "T3 Connections"
  "Connection state and explicit actions for T3 hosts."
  (setq-local revert-buffer-function #'t3-shell-connections--refresh)
  ;; Evil sets itself up after this.
  (setq-local header-line-format '((:eval (format " T3 servers · RET actions · %s refresh · q close" (t3-shell-refresh-key)))))
  (add-hook 'kill-buffer-hook
            (lambda () (remove-hook 't3-shell-client-state-functions #'t3-shell-connections--refresh)) nil t))

;;;###autoload
(defun t3-shell-connections ()
  "Show host status, diagnostics and explicit connect, retry or pairing actions."
  (interactive)
  (let ((buffer (get-buffer-create "*T3 Connections*")))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-connections-mode) (t3-shell-connections-mode))
      (add-hook 't3-shell-client-state-functions #'t3-shell-connections--refresh)
      (t3-shell-connections--refresh))
    (pop-to-buffer buffer)))

(provide 't3-shell-connections)
;;; t3-shell-connections.el ends here
