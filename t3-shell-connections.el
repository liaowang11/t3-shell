;;; t3-shell-connections.el --- Explicit T3 connection actions -*- lexical-binding: t; -*-

;;; Commentary:
;; Shared, read-only host summaries for the sidebar and project index.
;; Rendering never creates an environment or resolves credentials.

;;; Code:

(require 'cl-lib)
(require 't3-shell-client)
(require 't3-shell-t3-connect)
(require 't3-shell-ssh)
(require 't3-shell-util)

(declare-function t3-shell-rows "t3-shell-session" (env))
(declare-function t3-shell-row-status "t3-shell-session" (row))
(declare-function t3-shell-not-connected "t3-shell" (env))

;;;; Server versions

(defvar t3-shell-connections--updates (make-hash-table :test #'equal)
  "What is known of newer T3 releases: server URL -> plist.
:id is the server that answered there, :for the version of T3 that was asked
about, :release the answer, and :stage and :target describe an update under
way.")

(defun t3-shell-connections--known (url)
  "What is known of T3 releases for the server that answers at URL now."
  (let ((env (t3-shell-env-by-url url)) (known (gethash url t3-shell-connections--updates)))
    (and env (equal (plist-get known :id) (t3-shell-env-id env)) known)))

(defun t3-shell-connections--update-put (env &rest plist)
  "Record PLIST for ENV and draw the page again."
  (let ((known (or (t3-shell-connections--known (t3-shell-env-url env)) (list :id (t3-shell-env-id env)))))
    (while plist (setq known (plist-put known (pop plist) (pop plist))))
    (puthash (t3-shell-env-url env) known t3-shell-connections--updates)
    (t3-shell-connections--draw)))

(defun t3-shell-connections--update-get (url key)
  "What is known as KEY of the T3 release for the server at URL."
  (plist-get (t3-shell-connections--known url) key))

(defun t3-shell-connections--ask-release (env then)
  "Ask ENV which T3 release is newer; call THEN with an error text or nil."
  (let ((version (t3-shell-env-server-version env)) (id (t3-shell-env-id env)))
    (unless (equal version (t3-shell-connections--update-get (t3-shell-env-url env) :for))
      (t3-shell-connections--update-put env :for version :release nil))
    (t3-shell-request env "server-release" nil
                      (lambda (release failure)
                        (if (not (equal id (t3-shell-env-id env)))
                            (funcall then (format "A different T3 server now answers at %s" (t3-shell-env-url env)))
                          (t3-shell-connections--update-put env :release release)
                          (funcall then failure)))
                      30)))

(defun t3-shell-connections--check-releases (&optional again)
  "Ask each ready server that was not asked yet for a newer T3 release.
With AGAIN, ask every ready server."
  (dolist (env (t3-shell-environments))
    (let ((url (t3-shell-env-url env)))
      (when (and (t3-shell-env-ready-p env) (t3-shell-env-server-version env)
                 (not (t3-shell-connections--update-get url :stage))
                 (or again (not (equal (t3-shell-env-server-version env)
                                       (t3-shell-connections--update-get url :for)))))
        (t3-shell-connections--ask-release env #'ignore)))))

(defun t3-shell-connections--version (url)
  "Say which T3 the server at URL runs, and what is newer or under way."
  (let* ((env (t3-shell-env-by-url url)) (version (and env (t3-shell-env-server-version env)))
         (known (t3-shell-connections--known url))
         (new (alist-get 'version (t3-shell-connections--release url))))
    (concat (when version (format " · T3 %s" version))
            (pcase (plist-get known :stage)
              ("downloading" (format " · Downloading %s…" (plist-get known :target)))
              ("installing" (format " · Installing %s…" (plist-get known :target)))
              ("restarting" " · Restarting…")
              ("asked" (format " · Updating to %s…" (plist-get known :target)))
              (_ (when new (format " · %s available" new)))))))

(defun t3-shell-connections--release (url)
  "The newer release known for the server at URL, unless one is on its way."
  (let ((known (t3-shell-connections--known url)))
    (and known (not (plist-get known :stage))
         (equal (plist-get known :for) (t3-shell-env-server-version (t3-shell-env-by-url url)))
         (plist-get known :release))))

(defun t3-shell-connections--interrupts (env resumes)
  "Say what an update does to the running threads of ENV.
RESUMES says that they go on after the restart."
  (require 't3-shell-session)
  (let ((running 0))
    (maphash (lambda (_ row) (when (eq 'working (car (t3-shell-row-status row))) (cl-incf running))) (t3-shell-rows env))
    (if (zerop running) ""
      (format "%d running thread%s will be interrupted%s. " running (if (= running 1) "" "s")
              (if resumes " and can resume after the restart" "")))))

(defun t3-shell-connections--check (env id release)
  "Signal a user error unless ENV is still server ID and can go to RELEASE."
  (unless (and release (t3-shell-env-ready-p env) (equal id (t3-shell-env-id env))
               (equal release (t3-shell-connections--release (t3-shell-env-url env))))
    (user-error "The T3 server at %s changed meanwhile; look at it again" (t3-shell-env-url env))))

(defun t3-shell-connections--update (env id release)
  "Bring ENV, server ID, to RELEASE as it allows, asking before it restarts."
  (t3-shell-connections--check env id release)
  (let ((name (t3-shell-env-display-label env)) (new (alist-get 'version release))
        (resumes (t3-shell-truthy (alist-get 'resumes release))))
    (pcase (alist-get 'how release)
      ("copy" (kill-new (alist-get 'command release))
       (message "Copied the command that updates %s; run it on that machine: %s" name (alist-get 'command release)))
      ("explain" (message "T3 %s is available. %s" new (alist-get 'text release)))
      (how
       (when (yes-or-no-p
              (concat (if (equal how "desktop")
                          (format "Update the T3 Code desktop app that runs %s to %s?  It will close and relaunch on that machine.  " name new)
                        (format "Update %s from T3 %s to %s?  The server restarts.  " name (t3-shell-env-server-version env) new))
                      (t3-shell-connections--interrupts env resumes)))
         (t3-shell-connections--check env id release)
         (t3-shell-connections--update-put env :stage "asked" :target new)
         (add-hook 't3-shell-client-event-functions #'t3-shell-connections--on-event)
         (add-hook 't3-shell-client-state-functions #'t3-shell-connections--on-restart)
         (t3-shell-request
          env "server-update" `((version . ,new))
          (lambda (result failure)
            (when (equal id (t3-shell-env-id env))
              (t3-shell-connections--update-put env :stage (unless failure "restarting")
                                                :target (or (alist-get 'version result) new)))
            (when failure (message "T3: %s" failure)))
          700))))))

(defun t3-shell-connections--on-event (env frame)
  "Show the stage in FRAME of an update of ENV."
  (when (equal (alist-get 'event frame) "server-update")
    (t3-shell-connections--update-put env :stage (alist-get 'stage frame))))

(defun t3-shell-connections--on-restart (env)
  "Say how the update of ENV went once it is connected again."
  (when (and (t3-shell-env-ready-p env)
             (equal "restarting" (t3-shell-connections--update-get (t3-shell-env-url env) :stage)))
    (let ((target (t3-shell-connections--update-get (t3-shell-env-url env) :target)) (now (t3-shell-env-server-version env)))
      (t3-shell-connections--update-put env :stage nil)
      (message (if (equal now target) "T3: %s runs T3 %s" "T3: %s still runs T3 %s; the update did not take")
               (t3-shell-env-display-label env) now))))

;;;###autoload
(defun t3-shell-update-server (env)
  "Update T3 on ENV, the current buffer's server, to its newest release.
With a prefix argument, choose the server.  You are asked first: the server
restarts, which interrupts running threads.  For a server that cannot
update itself, get the command to run on its machine."
  (interactive (list (t3-shell-read-context-environment "Update T3 on: " current-prefix-arg t)))
  (unless (t3-shell-env-ready-p env) (t3-shell-not-connected env))
  (t3-shell-connections--ask-release
   env (lambda (failure)
         (let ((release (t3-shell-connections--update-get (t3-shell-env-url env) :release)))
           (cond (failure (message "T3: %s" failure))
                 (release (t3-shell--continue-later #'t3-shell-connections--update env (t3-shell-env-id env) release))
                 (t (message "%s knows of no newer T3 release" (t3-shell-env-display-label env))))))))

;;;; The page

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
           (id (and env (t3-shell-env-id env))) (release (and (equal state "Ready") (t3-shell-connections--release url)))
           (pairing (or ssh (eq (plist-get server :auth) 'pairing) (and env (eq (t3-shell-env-auth-mode env) 'pairing))))
           (actions (append (when retry-projects '("Retry projects"))
                            (when (and pairing (equal state "Needs pairing")) '("Pair"))
                            (unless (member state '("Ready" "Loading")) (list (if env "Retry" "Connect")))
                            (when (and pairing (not (member state '("Needs pairing" "Ready" "Loading")))) '("Pair"))
                            (when release
                              (list (if (equal (alist-get 'how release) "copy") "Copy update command" "Update")))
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
        ((or "Update" "Copy update command") (t3-shell-connections--update env id release))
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
    (insert (propertize (format "  %s · %s%s  [RET actions]\n" (t3-shell-connections--name url)
                                (t3-shell-connections--state url)
                                (if hosts-only "" (t3-shell-connections--version url)))
                        't3-shell-connection-row (list url) 'mouse-face 'highlight)))
  (unless hosts-only
    (insert (propertize "  Connect or pair…  [RET]\n" 't3-shell-connection-row '(nil) 'mouse-face 'highlight)
            (propertize "  Connect over SSH…  [RET]\n" 't3-shell-connection-row '(ssh) 'mouse-face 'highlight))))

(defun t3-shell-connections-act-at-point (&optional event)
  "Choose an action for the server on the current line, or at mouse EVENT."
  (interactive (list last-nonmenu-event) t3-shell-connections-mode)
  (when (mouse-event-p event) (posn-set-point (event-end event)))
  (if-let* ((row (get-text-property (line-beginning-position) 't3-shell-connection-row)))
      (if (eq (car row) :t3-connect) (t3-shell-t3-connect--act (cadr row))
        (t3-shell-connections--act (car row)))
    (user-error "No T3 server on this line")))


(defun t3-shell-connections--refresh (&rest _)
  "Draw the page again and ask servers that just connected for releases."
  (t3-shell-connections--draw)
  (when (get-buffer "*T3 Connections*") (t3-shell-connections--check-releases)))

(defun t3-shell-connections--revert (&rest _)
  "Draw the page again and ask every server for a newer release."
  (t3-shell-connections--draw)
  (t3-shell-connections--check-releases t)
  (t3-shell-t3-connect-refresh))

(defun t3-shell-connections--draw ()
  (when-let* ((buffer (get-buffer "*T3 Connections*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (t3-shell-redraw (lambda () (get-text-property (point) 't3-shell-connection-row))
          (erase-buffer)
          (t3-shell-connections--insert)
          (t3-shell-t3-connect--insert))))))

(defvar-keymap t3-shell-connections-mode-map
  :parent special-mode-map
  "RET" #'t3-shell-connections-act-at-point
  "<mouse-1>" #'t3-shell-connections-act-at-point
  "s" #'t3-shell-t3-connect-sign-in
  "n" #'next-line
  "p" #'previous-line)
(t3-shell--evil-panel-keys t3-shell-connections-mode-map "RET" "s")

(define-derived-mode t3-shell-connections-mode special-mode "T3 Connections"
  "Connection state and explicit actions for T3 hosts."
  (setq-local revert-buffer-function #'t3-shell-connections--revert)
  ;; Evil sets itself up after this.
  (setq-local header-line-format '((:eval (format " T3 servers · RET actions · %s refresh%s · q close" (t3-shell-refresh-key)
                                                  (if (and t3-shell-t3-connect-client-id (not t3-shell-t3-connect--state)) " · s T3 Connect" "")))))
  (add-hook 'kill-buffer-hook
            (lambda () (remove-hook 't3-shell-client-state-functions #'t3-shell-connections--refresh)) nil t))

;;;###autoload
(defun t3-shell-connections ()
  "Show each server's state and version, and connect, pair or update one."
  (interactive)
  (let ((buffer (get-buffer-create "*T3 Connections*")))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-connections-mode) (t3-shell-connections-mode))
      (add-hook 't3-shell-client-state-functions #'t3-shell-connections--refresh)
      (t3-shell-connections--refresh)
      (t3-shell-t3-connect-refresh))
    (pop-to-buffer buffer)))

(provide 't3-shell-connections)
;;; t3-shell-connections.el ends here
