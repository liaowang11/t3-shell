;;; t3-shell-tools.el --- Checkout tools in Emacs -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)
(require 't3-shell-terminal)
(require 't3-shell-ssh)
(require 'compile)
(require 'shell)
(require 'browse-url)

(defun t3-shell-tools--host (session)
  "Require the original connected host of SESSION."
  (t3-shell-session-check-server session))

(defun t3-shell-tools--directory (session &optional root)
  "Resolve SESSION's checkout or project ROOT through its trusted link mapping."
  (let* ((env (t3-shell-tools--host session))
         (workspace (or root (t3-shell--context-workspace session) (user-error "No checkout yet")))
         (path (if (t3-shell-env-local-p env) workspace
                 (and t3-shell-remote-file-name-function
                      (funcall t3-shell-remote-file-name-function env workspace ".")))))
    (unless (and path (file-name-absolute-p path))
      (user-error "Set t3-shell-remote-file-name-function to map %s on %s" workspace (t3-shell-env-label env)))
    (file-name-as-directory (expand-file-name path))))

(defun t3-shell-tools--run-script (session script)
  "Run SCRIPT only in the explicitly confirmed checkout of SESSION.
Answering no at the confirmation does nothing and returns nil."
  (let* ((env (t3-shell-tools--host session))
         (project (t3-shell-project env (t3-shell-session-project-id session)))
         (root (or (alist-get 'workspaceRoot project) (user-error "No project root")))
         (default-directory (t3-shell-tools--directory session))
         (directory (directory-file-name default-directory))
         (project-dir (directory-file-name (t3-shell-tools--directory session root)))
         (command (alist-get 'command script))
         (name (format "*T3 Script · %s · %s*" (t3-shell-env-label env) (alist-get 'name script)))
         (compilation-environment
          (cons (concat "T3CODE_PROJECT_ROOT=" (file-local-name project-dir))
                (cons (if (equal project-dir directory) "T3CODE_WORKTREE_PATH"
                        (concat "T3CODE_WORKTREE_PATH=" (file-local-name directory)))
                      compilation-environment))))
    (when (yes-or-no-p (format "Run in %s on %s?\n%s\n" directory
                                ;; A mapped checkout can be a shared folder of this machine.
                                (if (or (t3-shell-env-local-p env) (file-remote-p directory))
                                    (t3-shell-env-display-label env)
                                  "this machine")
                                command))
      (unless (equal default-directory (t3-shell-tools--directory session)) (user-error "Checkout changed"))
      (unless (file-directory-p default-directory) (user-error "Checkout does not exist"))
      (compilation-start command 'compilation-mode (lambda (_) (generate-new-buffer-name name))))))

;;;###autoload
(defun t3-shell-project-scripts ()
  "Run, add or edit T3 project scripts for this thread's checkout."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session)) (env (t3-shell-tools--host session))
         (id (or (t3-shell-session-project-id session) (user-error "Choose a project first")))
         (result (t3-shell-request-sync env "project-scripts" `((projectId . ,id)) 15))
         (scripts (alist-get 'scripts result))
         (choices (mapcar (lambda (s) (cons (format "%s  [%s]" (alist-get 'name s) (alist-get 'id s)) s)) scripts))
         (action (t3-shell-read-choice "Project script: "
                                       (append (mapcar #'car choices) '("Add script…" "Edit scripts…")))))
    (unless (equal id (t3-shell-session-project-id session)) (user-error "Project changed"))
    (if-let* ((script (cdr (assoc action choices))))
        (t3-shell-tools--run-script session script)
      (let ((text (alist-get 'edit result)))
        (when (equal action "Add script…")
          (let* ((name (read-string "Name: ")) (command (read-string "Command: "))
                 (item `((id . ,(secure-hash 'sha1 (format "%s%s" name (current-time))))
                         (name . ,name) (command . ,command) (icon . "play") (runOnWorktreeCreate . :false))))
            (setq text (t3-shell-json-text (vconcat (json-parse-string text) (vector item))))))
        (t3-shell-dashboard-edit (t3-shell-tools--host session) (concat "scripts for " (t3-shell-project-name env id))
                                 text "project-scripts-save" `((projectId . ,id) (revision . ,(alist-get 'revision result))))))))

(defvar-local t3-shell-tools--terminal-key nil)

(defun t3-shell-tools--open-shell (session &optional fresh)
  "Open or reuse an Emacs `shell' at SESSION's checkout.
With FRESH, start another shell buffer."
  (let* ((env (t3-shell-tools--host session))
         (default-directory (t3-shell-tools--directory session))
         (key (list (t3-shell-env-id env) (t3-shell-env-url env)
                    (or (t3-shell-session-thread-id session) (t3-shell-session-buffer session))
                    default-directory))
         (live (unless fresh
                 (seq-find (lambda (b) (and (equal key (buffer-local-value 't3-shell-tools--terminal-key b))
                                            (process-live-p (get-buffer-process b))))
                           (buffer-list))))
         (name (format "*T3 Terminal · %s · %s*" (t3-shell-env-label env) (t3-shell-session-title session))))
    (unless (or live (file-directory-p default-directory)) (user-error "Checkout does not exist"))
    (if live (progn (pop-to-buffer live) live)
      (let ((buffer (shell (generate-new-buffer-name name))))
        (with-current-buffer buffer (setq t3-shell-tools--terminal-key key))
        buffer))))

;;;###autoload
(defun t3-shell-terminal (&optional fresh)
  "Open a terminal at this thread's checkout.
With a prefix argument (FRESH), start another terminal instead of reusing one.
Uses Ghostel bridged to T3 Code's server PTY when available and enabled via
`t3-shell-terminal-backend'; otherwise falls back to an Emacs `shell'."
  (interactive "P" t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session))
         (_ (t3-shell-tools--host session))
         (use-ghostel (and (not (eq t3-shell-terminal-backend 'shell))
                           (t3-shell-terminal--bridge-supported-p session))))
    (cond
     ((and use-ghostel (t3-shell-terminal--ghostel-ready-p))
      (t3-shell-terminal--open-ghostel session fresh))
     ((and use-ghostel (eq t3-shell-terminal-backend 'ghostel))
      (user-error "%s" (or (t3-shell-terminal--ghostel-problem) "Ghostel is not available for T3 terminal bridging")))
     (t
      (prog1 (t3-shell-tools--open-shell session fresh)
        (when-let* (use-ghostel (problem (t3-shell-terminal--ghostel-problem)))
          (message "%s.  Opened a local shell instead" problem)))))))

(defun t3-shell-tools--check-url (url)
  "Return URL; signal a `user-error' unless it is a plain web address."
  (unless (and (t3-shell--url-origin url) (not (url-user (url-generic-parse-url url)))
               (not (string-match-p "[[:space:][:cntrl:]]" url)))
    (user-error "Enter an HTTP or HTTPS address without embedded credentials"))
  url)

(defun t3-shell-tools--preview-url (session address)
  "Resolve ADDRESS for the system browser without confusing two hosts."
  (let* ((env (t3-shell-tools--host session))
         (workspace (t3-shell--context-workspace session))
         (mapped (and workspace t3-shell-remote-file-name-function
                      (funcall t3-shell-remote-file-name-function env workspace ".")))
         (url (if (and (not (t3-shell-env-local-p env))
                       (not (and mapped (file-name-absolute-p mapped) (not (file-remote-p mapped))))
                       (or (t3-shell--loopback-url-p address)
                           (member (url-host (url-generic-parse-url address)) '("0.0.0.0" "[::]"))))
                  (read-string (format "%s is local to %s. Enter a forwarded or reachable URL: "
                                       address (t3-shell-env-display-label env)))
                address)))
    (t3-shell-tools--check-url url)))

(defun t3-shell-tools--open-preview (session address)
  "Open ADDRESS of SESSION's host in the system browser."
  (let ((env (t3-shell-tools--host session)))
    (if (t3-shell-ssh-page-p env address) (t3-shell-ssh-browse env (t3-shell-tools--check-url address))
      (browse-url-default-browser (t3-shell-tools--preview-url session address)))))

;;;###autoload
(defun t3-shell-browser (&optional manual)
  "Open a project preview in the system browser.
With a prefix argument (MANUAL), enter a URL instead of choosing a preview."
  (interactive "P" t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session)) (env (t3-shell-tools--host session))
         (project (t3-shell-session-project-id session))
         (rows (unless manual
                 (t3-shell-request-sync env "previews"
                                        `((threadId . ,(t3-shell-session-thread-id session))
                                          ,@(when project `((projectId . ,project)))) 20)))
         (choices (mapcar (lambda (row) (cons (format "%s  %s" (alist-get 'name row) (alist-get 'url row))
                                              (alist-get 'url row))) rows))
         (choice (and choices (t3-shell-read-choice "Preview: "
                                                     (append (mapcar #'car choices) '("Enter URL…")))))
         (url (or (cdr (assoc choice choices)) (read-string "Preview URL: "))))
    (t3-shell-tools--open-preview session url)))

;;;###autoload
(defun t3-shell-stop-dev-server ()
  "Stop a development server that this thread started.
It asks first.  `t3-shell-browser' opens one."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session)) (env (t3-shell-tools--host session)) (id (t3-shell-env-id env))
         (project (t3-shell-session-project-id session)))
    (t3-shell-request env "previews" `((threadId . ,(t3-shell-session-thread-id session))
                                       ,@(when project `((projectId . ,project))))
                      (lambda (rows failure)
                        (if failure (message "T3 could not list the development servers: %s" failure)
                          (t3-shell--continue-later
                           #'t3-shell-tools--stop-server env id
                           (seq-filter (lambda (row) (alist-get 'pid row)) rows)))))))

(defun t3-shell-tools--stop-server (env id rows)
  "Ask which server of ROWS to stop on ENV, and stop it.
ROWS are from the T3 server ID; no other one is asked."
  (t3-shell-check-server env id "Nothing was stopped")
  (unless rows (user-error "T3 can stop no development server of this thread now"))
  (let* ((choices (mapcar (lambda (row) (cons (format "%s  %s" (alist-get 'name row) (alist-get 'url row)) row)) rows))
         (choice (t3-shell-read-choice "Stop server: " (mapcar #'car choices)))
         (row (cdr (assoc choice choices))))
    (when (yes-or-no-p (format "Stop %s? " choice))
      (t3-shell-check-server env id "Nothing was stopped")
      (t3-shell-request env "preview-stop" `((pid . ,(alist-get 'pid row)) (port . ,(alist-get 'port row)))
                        (lambda (_ failure)
                          (if failure (message "%s" failure) (message "Stopped %s" choice)))))))

(provide 't3-shell-tools)
;;; t3-shell-tools.el ends here
