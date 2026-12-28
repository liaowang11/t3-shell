;;; t3-shell-settings.el --- Provider and server preferences -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)
(require 't3-shell-ui)

(declare-function t3-shell-open-thread "t3-shell")
(declare-function t3-shell-requests-mcp-sign-in "t3-shell-requests")

(defvar-local t3-shell-settings--providers nil)
(defvar-local t3-shell-settings--saving nil)
(defvar-local t3-shell-settings--result nil "The preferences this view shows.")
(defvar-local t3-shell-settings--sign-ins nil
  "Alist of provider instance id to the last step of its sign-in from here.")
(defvar-local t3-shell-settings--installs nil
  "Alist of provider instance id to the last step of an installation that runs.")
(defvar-local t3-shell-settings--refused nil "What the server did not save, by setting.")
(defvar-local t3-shell-settings--wanted nil "The provider to show once the view has loaded.")

(defun t3-shell-settings--value (value)
  (cond ((eq t value) "On") ((eq :false value) "Off")
        ((memq value '(nil :null)) "Unset")
        ((consp value) (format "%s / %s" (alist-get 'instanceId value) (alist-get 'model value)))
        (t (format "%s" value))))

(defun t3-shell-settings--shown (row value)
  "VALUE of the preference ROW in words."
  (let ((unset (memq value '(nil :null))))
    (cond ((and unset (equal "days" (alist-get 'kind row))) "Off")
          ((or unset (equal value "")) (or (alist-get 'empty row) "Unset"))
          ((equal "days" (alist-get 'kind row)) (format (if (eql 1 value) "%s day" "%s days") value))
          ((seq-some (lambda (choice) (and (equal value (alist-get 'value choice)) (alist-get 'label choice)))
                     (alist-get 'choices row)))
          (t (t3-shell--one-line (t3-shell-settings--value value))))))

(defun t3-shell-settings--render (result)
  (setq t3-shell-settings--providers (alist-get 'providers result)
        t3-shell-settings--result result)
  (t3-shell-dashboard-redraw 't3-shell-setting
                             (lambda (row) (or (alist-get 'instanceId row) (alist-get 'key row)))
                             (lambda () (t3-shell-settings--insert (alist-get 'settings result))))
  (when-let* ((wanted t3-shell-settings--wanted))
    (setq t3-shell-settings--wanted nil)
    (t3-shell-dashboard-show-at 't3-shell-setting (lambda (row) (equal wanted (alist-get 'instanceId row))))))

(defun t3-shell-settings--insert (settings)
  "Insert the providers, then SETTINGS by section."
  (let ((section "Providers"))
    (insert (propertize (substitute-command-keys
                         "\\<t3-shell-settings-mode-map>\\[t3-shell-settings-edit] change   \\[t3-shell-settings-refresh-provider] refresh provider   \\[t3-shell-settings-sign-in] sign in   \\[t3-shell-settings-update-provider] update or install   \\[t3-shell-settings-customize] customize Emacs\n\n")
                        'face 'shadow)
            (propertize "Providers\n" 'face 'bold))
    (dolist (provider t3-shell-settings--providers)
      (let ((id (alist-get 'instanceId provider)) (start (point)))
        (insert (format "  %-4s %s [%s]  ·  %s\n"
                        (t3-shell-settings--value (alist-get 'enabled provider))
                        (t3-shell--one-line (or (alist-get 'displayName provider) id)) id
                        (string-join
                         ;; A provider that is off is "disabled", which its first column says.
                         (append (seq-difference (list (alist-get 'status provider) (alist-get 'auth provider)) '("disabled" "unknown" nil))
                                 (list (if (t3-shell-truthy (alist-get 'installed provider))
                                           (or (alist-get 'version provider) "installed") "not installed")))
                         "  ·  ")))
        (put-text-property start (point) 't3-shell-setting provider))
      (t3-shell-settings--insert-program provider)
      (t3-shell-settings--insert-sign-in provider)
      (when (t3-shell-truthy (alist-get 'enabled provider))
        (seq-do (lambda (failure) (t3-shell-settings--insert-mcp-failure provider failure))
                (alist-get 'mcpFailures provider))))
    (unless t3-shell-settings--providers (insert "  No providers reported\n"))
    (dolist (row settings)
      (unless (equal section (alist-get 'section row))
        (setq section (alist-get 'section row))
        (insert "\n" (propertize section 'face 'bold) "\n"))
      (let ((start (point)))
        (insert (format "  %-34s %s\n" (alist-get 'label row) (t3-shell-settings--shown row (alist-get 'value row))))
        (put-text-property start (point) 't3-shell-setting row)))))

;;;; Signing in to a provider

(defun t3-shell-settings--sign-in-active-p (state)
  "Non-nil while the sign-in whose last step is STATE runs."
  (member (alist-get 'phase state) '("starting" "waiting" "verifying")))

(defun t3-shell-settings--insert-sign-in (provider)
  "Insert where the sign-in of PROVIDER stands, or a button that starts one."
  (let* ((id (alist-get 'instanceId provider))
         (state (alist-get id t3-shell-settings--sign-ins nil nil #'equal))
         (active (t3-shell-settings--sign-in-active-p state))
         (failed (and (equal "failed" (alist-get 'phase state)) (t3-shell-string (alist-get 'message state))))
         (start (point)))
    (when (or active failed
              (and (t3-shell-truthy (alist-get 'canSignIn provider)) (not (equal "authenticated" (alist-get 'auth provider)))))
      (insert "       "
              (cond (active (t3-shell-settings--sign-in-text state))
                    (failed (propertize (concat "✗ " (t3-shell--one-line failed)) 'face 't3-shell-failed))
                    (t (propertize "Not signed in" 'face 'warning))))
      (pcase-dolist (`(,label ,action ,help)
                     (if active (append (t3-shell-settings--sign-in-actions id state)
                                        `(("Cancel" ,(lambda () (t3-shell-settings--auth id "cancel" (t3-shell-settings--flow state))) "Stop this sign-in")))
                       `((,(if (t3-shell-truthy (alist-get 'usesKey provider)) "Connect" "Sign in")
                          ,(lambda () (t3-shell-settings--start-sign-in provider)) "Sign in to this provider on the server"))))
        (insert (if (eq (char-before) ?\]) " " "  ") (t3-shell-ui-button label action help)))
      (insert "\n")
      (put-text-property start (point) 't3-shell-setting `((key . ,(list "sign-in" id)) (signIn . ,id))))))

(defun t3-shell-settings--sign-in-text (state)
  "What the user has to do at STATE of a sign-in."
  (let* ((interaction (alist-get 'interaction state)) (url (t3-shell-string (alist-get 'url state)))
         (host (and url (url-host (url-generic-parse-url url)))))
    (pcase (and (equal "waiting" (alist-get 'phase state)) (or (alist-get 'type interaction) (and url "browser")))
      ("browser" (if (t3-shell-truthy (alist-get 'requiresConsent interaction))
                     (format "It asks to open a page on %s" host)
                   (format "Approve on %s" host)))
      ("deviceCode" (format "Enter %s on %s" (propertize (alist-get 'userCode interaction) 'face 'bold) host))
      ("credentials" (format "%s: %s" (if host (format "Approve on %s, then enter" host) "Enter")
                             (mapconcat (lambda (field) (alist-get 'label field)) (alist-get 'fields interaction) ", ")))
      ("terminal" "This sign-in runs in a terminal: finish it in T3 Code")
      (_ (t3-shell--one-line (or (t3-shell-string (alist-get 'message state)) "Signing in…"))))))

(defun t3-shell-settings--flow (state)
  (list (cons 'flowId (alist-get 'flowId state))))

(defun t3-shell-settings--sign-in-actions (id state)
  "The buttons that answer STATE of the sign-in of provider ID.
Each is (LABEL FUNCTION HELP)."
  (when (equal "waiting" (alist-get 'phase state))
    (let* ((interaction (alist-get 'interaction state)) (type (alist-get 'type interaction))
           (url (t3-shell-string (alist-get 'url state))))
      (append
       (when url `(("Open page" ,(lambda () (t3-shell-settings--open-sign-in id state)) ,url)))
       (when (equal type "deviceCode")
         `(("Copy code" ,(lambda () (kill-new (alist-get 'userCode interaction)) (message "Copied the code")) "Copy it for the page")))
       (when (and url (if (equal type "browser") (t3-shell-truthy (alist-get 'acceptsCallback interaction)) (not interaction)))
         (let ((what (if (equal "code" (alist-get 'callbackKind interaction)) "code" "address")))
           `((,(concat "Paste " what)
              ,(lambda ()
                 ;; It carries a code: keep it out of the history.
                 (let ((text (let ((history-add-new-input nil))
                               (string-trim (t3-shell-dashboard-ask
                                              #'read-string (if (equal what "code") "Code the page shows: "
                                                              "Address of the page the browser ended on, or its code: "))))))
                   (when (string-empty-p text) (user-error "Nothing pasted"))
                   (t3-shell-settings--auth id "complete" `(,@(t3-shell-settings--flow state) (callbackUrl . ,text)))))
              "For a browser on another machine than the server"))))
       (when (equal type "credentials")
         `(("Enter" ,(lambda ()
                       (let ((history-add-new-input nil))
                         (t3-shell-settings--respond
                          id state
                          `((type . "credentials")
                            (values . ,(mapcar (lambda (field)
                                                 (let ((prompt (concat (alist-get 'label field) ": ")))
                                                   (cons (intern (alist-get 'name field))
                                                         (t3-shell-dashboard-ask (if (t3-shell-truthy (alist-get 'secret field)) #'read-passwd #'read-string) prompt))))
                                               (alist-get 'fields interaction)))))))
            "Answer in the minibuffer")))))))

(defun t3-shell-settings--respond (id state response &optional then)
  "Send RESPONSE to what STATE of the sign-in of provider ID asks.
Call THEN once sent."
  (t3-shell-settings--auth id "respond" `(,@(t3-shell-settings--flow state)
                                          (interactionId . ,(t3-shell-get state 'interaction 'id)) (response . ,response))
                           (when then (lambda (_) (funcall then)))))

(defun t3-shell-settings--open-sign-in (id state)
  "Open the page of STATE of the sign-in of provider ID.
Consent first if it asks for that."
  (let ((open (lambda () (browse-url (alist-get 'url state)))))
    (if (t3-shell-truthy (t3-shell-get state 'interaction 'requiresConsent))
        (t3-shell-settings--respond id state '((type . "browser") (action . "accept")) open)
      (funcall open))))

(defun t3-shell-settings--auth (id action params &optional then failed)
  "Do ACTION with PARAMS in the sign-in of provider ID.
Then call THEN with its state; on an error show it and call FAILED."
  (let ((env (t3-shell-dashboard-host)) (buffer (current-buffer)) (host t3-shell-dashboard--id))
    (t3-shell-request
     env "provider-auth" `((instanceId . ,id) (action . ,action) ,@params)
     (lambda (state failure)
       (when failure (message "T3: %s" failure))
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (when (and (eq env t3-shell-dashboard--env) (equal host t3-shell-dashboard--id))
             (if failure (when failed (funcall failed)) (when then (funcall then state)))))))
     60)))

(defun t3-shell-settings--start-sign-in (provider)
  "Sign in to PROVIDER, asking which way when it has several."
  (let ((id (alist-get 'instanceId provider)))
    (when (t3-shell-settings--sign-in-active-p (alist-get id t3-shell-settings--sign-ins nil nil #'equal))
      (user-error "This sign-in is running: use the buttons below the provider"))
    (t3-shell-settings--auth
     id "wait" nil
     (lambda (state)
       (let ((methods (append (alist-get 'methods state) nil))
             (start (lambda (&optional method)
                      (t3-shell-settings--auth id "start"
                                               `((callbackMode . ,(if (t3-shell-env-local-p t3-shell-dashboard--env) "server" "client"))
                                                 ,@(and method `((methodId . ,(alist-get 'id method)))))
                                               (lambda (state) (t3-shell-settings--sign-in-step provider state))))))
         (if (length< methods 2) (funcall start)
           (t3-shell-dashboard-later
            (lambda ()
              (let ((choices (mapcar (lambda (m) (cons (concat (alist-get 'name m)
                                                               (if-let* ((email (t3-shell-string (alist-get 'accountEmail m)))) (format " (%s)" email) ""))
                                                       m))
                                     methods)))
                (funcall start (cdr (assoc (t3-shell-dashboard-ask #'t3-shell-read-choice "Sign in with: " choices) choices))))))))))))

(defun t3-shell-settings--sign-in-step (provider state)
  "Show STATE of the sign-in of PROVIDER and wait for the next.
A nil STATE means that the last one still holds."
  (let* ((id (alist-get 'instanceId provider)) (name (or (alist-get 'displayName provider) id))
         (known (alist-get id t3-shell-settings--sign-ins nil nil #'equal))
         (url (t3-shell-string (alist-get 'url state))))
    (when state
      (setf (alist-get id t3-shell-settings--sign-ins nil t #'equal)
            (and (or (t3-shell-settings--sign-in-active-p state) (equal "failed" (alist-get 'phase state))) state))
      (t3-shell-settings--render t3-shell-settings--result)
      (when (and url (not (equal url (alist-get 'url known)))
                 (not (t3-shell-truthy (t3-shell-get state 'interaction 'requiresConsent))))
        (t3-shell--continue-later #'browse-url url)))
    (let ((now (or state known)))
      (cond ((t3-shell-settings--sign-in-active-p now)
             (t3-shell-settings--auth id "wait" `((seen . ,(alist-get 'revision now)))
                                      (lambda (next) (t3-shell-settings--sign-in-step provider next))
                                      (lambda ()
                                        (setf (alist-get id t3-shell-settings--sign-ins nil t #'equal) nil)
                                        (t3-shell-settings--render t3-shell-settings--result))))
            ((equal "succeeded" (alist-get 'phase now))
             (message "Signed in to %s" name)
             (t3-shell-settings--forget-options t3-shell-dashboard--env)
             ;; The row of the sign-in goes; point would end up on the next provider.
             (when (equal id (alist-get 'signIn (get-text-property (point) 't3-shell-setting)))
               (setq t3-shell-settings--wanted id))
             (t3-shell-settings--refresh))
            (t (message "%s: %s" name (or (t3-shell-string (alist-get 'message now)) "not signed in")))))))

(defun t3-shell-settings--provider ()
  "The provider of the row at point."
  (let* ((row (get-text-property (point) 't3-shell-setting))
         (id (or (alist-get 'instanceId row) (alist-get 'signIn row) (alist-get 'program row) (user-error "Select a provider"))))
    (seq-find (lambda (provider) (equal id (alist-get 'instanceId provider))) t3-shell-settings--providers)))

(defun t3-shell-settings-sign-in ()
  "Sign in to the selected provider on this server."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (let* ((provider (t3-shell-settings--provider)) (name (alist-get 'displayName provider)))
    (unless (t3-shell-truthy (alist-get 'canSignIn provider))
      (user-error "%s has no sign-in here: use its own program on the server, then refresh it" name))
    (when (and (equal "authenticated" (alist-get 'auth provider))
               (not (t3-shell-dashboard-ask #'y-or-n-p (format "%s is signed in.  Sign in again?  Its running agents stop. " name))))
      (user-error "Cancelled"))
    (t3-shell-settings--start-sign-in provider)))

(defun t3-shell-settings-sign-out ()
  "Sign out of the selected provider on this server."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (let* ((provider (t3-shell-settings--provider)) (name (alist-get 'displayName provider)))
    (unless (t3-shell-truthy (alist-get 'canSignOut provider)) (user-error "%s has no sign-out here" name))
    (unless (t3-shell-dashboard-ask #'y-or-n-p (format "Sign out of %s for all clients?  Its running agents stop; threads are kept. "
                                                       name))
      (user-error "Cancelled"))
    (t3-shell-settings--auth (alist-get 'instanceId provider) "logout" nil
                             (lambda (_)
                               (message "Signed out of %s" name)
                               (t3-shell-settings--forget-options t3-shell-dashboard--env)
                               (t3-shell-settings--refresh)))))

;;;; The program of a provider

(defun t3-shell-settings--program-line (provider kind text &rest buttons)
  "Insert TEXT and BUTTONS as the row KIND below PROVIDER.
Each button is (LABEL ACTION HELP)."
  (let ((start (point)) (id (alist-get 'instanceId provider)))
    (insert "       " text)
    (pcase-dolist (`(,label ,action ,help) buttons)
      (insert (if (eq (char-before) ?\]) " " "  ") (t3-shell-ui-button label action help)))
    (insert "\n")
    (put-text-property start (point) 't3-shell-setting `((key . ,(list "program" id kind)) (program . ,id)))))

(defun t3-shell-settings--problem (text)
  (propertize (concat "✗ " (t3-shell--one-line text)) 'face 't3-shell-failed))

(defun t3-shell-settings--insert-program (provider)
  "Insert what there is to do about the program of PROVIDER: update or install it."
  (let* ((program (alist-get 'program provider)) (update (alist-get 'update program)) (install (alist-get 'install program))
         (id (alist-get 'instanceId provider)) (step (alist-get id t3-shell-settings--installs nil nil #'equal))
         (offer (alist-get 'offer install))
         (run (lambda () (t3-shell-settings--update-program provider))))
    (when update
      (let ((failure (t3-shell-string (alist-get 'failure update))))
        (when failure (t3-shell-settings--program-line provider 'failure (t3-shell-settings--problem failure)))
        (if (t3-shell-truthy (alist-get 'isUpdating update))
            (t3-shell-settings--program-line
             provider 'update (string-join (delq nil (list "Updating…" (t3-shell-string (alist-get 'progress update)))) "  "))
          (apply #'t3-shell-settings--program-line provider 'update
                 (concat (propertize (alist-get 'title update) 'face 'warning)
                         (if-let* ((detail (t3-shell-string (alist-get 'detail update)))) (concat ": " (t3-shell--one-line detail)) "")
                         (if-let* ((footer (t3-shell-string (alist-get 'footer update)))) (concat "  " footer) ""))
                 (unless (equal "explain" (t3-shell-get update 'does 'kind))
                   `((,(alist-get 'label update) ,run ,(or (t3-shell-get update 'does 'command) "Update it on the server"))))))))
    (when-let* ((restart (t3-shell-string (alist-get 'restart program))))
      (t3-shell-settings--program-line provider 'restart (propertize (t3-shell--one-line restart) 'face 'warning)))
    (cond
     ((or step (t3-shell-truthy (alist-get 'running install)))
      (t3-shell-settings--program-line
       provider 'install
       (if step (t3-shell-settings--install-text step) (alist-get 'status install))
       (list "Cancel" (lambda () (t3-shell-settings--cancel-install provider)) "Stop this installation"))
      (when (and (not step) (t3-shell-dashboard-connected-p)) (t3-shell-settings--watch-install provider nil)))
     ((and install (or (t3-shell-truthy (alist-get 'failed install)) (not (t3-shell-truthy (alist-get 'installed install)))
                       (t3-shell-truthy (alist-get 'isUpdate offer))))
      (apply #'t3-shell-settings--program-line provider 'install
             (if (t3-shell-truthy (alist-get 'failed install))
                 (t3-shell-settings--problem (or (t3-shell-string (alist-get 'message install)) "The installation failed"))
               (alist-get 'status install))
             (when offer `((,(alist-get 'label offer) ,run ,(or (t3-shell-string (alist-get 'note offer)) "Install it on the server")))))))))

(defun t3-shell-settings--install-text (step)
  "Where the installation at STEP stands."
  (pcase (alist-get 'phase step)
    ("downloading" (concat "Downloading" (if-let* ((done (alist-get 'downloaded step))) (concat "  " done) "")
                           (if-let* ((percent (alist-get 'percent step))) (format " (%d%%)" percent) "")))
    ("extracting" "Extracting")
    ("verifying" "Checking")
    (_ "Starting")))

(defun t3-shell-settings--watch-install (provider step)
  "Follow the installation of PROVIDER from STEP, the last known, to its end."
  (let ((id (alist-get 'instanceId provider)))
    (setf (alist-get id t3-shell-settings--installs nil nil #'equal) (or step '((phase . "starting"))))
    (t3-shell-dashboard-call
     "provider-install" `((instanceId . ,id) (action . "wait") ,@(and step `((seen . ,(alist-get 'seen step)))))
     (lambda (next)
       (let ((next (or next step)))
         (cond ((or (null next) (t3-shell-truthy (alist-get 'running next)))
                (t3-shell-settings--watch-install provider next)
                (t3-shell-settings--render t3-shell-settings--result))
               (t (t3-shell-settings--install-ended provider next)))))
     (lambda () (t3-shell-settings--install-ended provider nil)))))

(defun t3-shell-settings--install-ended (provider step)
  "Forget the installation of PROVIDER, say how it ended at STEP and read again."
  (let ((id (alist-get 'instanceId provider)) (name (alist-get 'displayName provider)))
    (setf (alist-get id t3-shell-settings--installs nil t #'equal) nil)
    (pcase (alist-get 'phase step)
      ("succeeded" (message "Installed %s" name))
      ("cancelled" (message "Cancelled installing %s" name))
      ("failed" (message "Could not install %s: %s" name (or (t3-shell-string (alist-get 'message step)) "it did not finish"))))
    (setq t3-shell-settings--wanted id)
    (t3-shell-settings--forget-options t3-shell-dashboard--env)
    (unless (t3-shell-dashboard-reread) (t3-shell-settings--render t3-shell-settings--result))))

(defun t3-shell-settings--cancel-install (provider)
  "Stop the installation of PROVIDER."
  (let ((id (alist-get 'instanceId provider)))
    (t3-shell-dashboard-call
     "provider-install"
     `((instanceId . ,id) (action . "cancel")
       (operationId . ,(or (alist-get 'operationId (alist-get id t3-shell-settings--installs nil nil #'equal))
                           (t3-shell-get provider 'program 'install 'operationId) (user-error "This installation has only just started"))))
     #'ignore)))

(defun t3-shell-settings--update-program (provider)
  "Do the next thing about the program of PROVIDER, once confirmed.
Update it, copy the command that does, or install it."
  (let* ((id (alist-get 'instanceId provider)) (name (or (alist-get 'displayName provider) id))
         (program (alist-get 'program provider)) (update (alist-get 'update program)) (does (alist-get 'does update))
         (offer (t3-shell-get program 'install 'offer)) (host (t3-shell-env-display-label (t3-shell-dashboard-host)))
         (confirm (lambda (label &optional note)
                    (unless (t3-shell-dashboard-ask #'y-or-n-p (format "%s on %s?%s " label host (if note (concat "  " note) ""))) (user-error "Cancelled")))))
    (cond
     ((or (assoc id t3-shell-settings--installs) (t3-shell-truthy (alist-get 'isUpdating update))) (user-error "%s is being changed already" name))
     ((equal "update" (alist-get 'kind does))
      (funcall confirm (format "%s: %s" name (alist-get 'label update)))
      (message "Updating %s…" name)
      (t3-shell-dashboard-call "provider-update"
                               `((instanceId . ,id) ,@(when-let* ((version (alist-get 'targetVersion does))) `((targetVersion . ,version))))
                               (lambda (_)
                                 (message "Updated %s" name)
                                 (t3-shell-settings--forget-options t3-shell-dashboard--env)
                                 (t3-shell-settings--refresh))
                               #'t3-shell-dashboard-reread 620))
     ((equal "copy" (alist-get 'kind does))
      (kill-new (alist-get 'command does))
      (message "Copied: %s  (run it on %s)" (alist-get 'command does) host))
     (offer
      (funcall confirm (alist-get 'label offer) (t3-shell-string (alist-get 'note offer)))
      (t3-shell-dashboard-call "provider-install" `((instanceId . ,id) (action . "start"))
                               (lambda (step)
                                 (if (not (t3-shell-truthy (alist-get 'running step))) (t3-shell-settings--install-ended provider step)
                                   (t3-shell-settings--watch-install provider step)
                                   (t3-shell-settings--render t3-shell-settings--result)))))
     (update (user-error "%s: %s" (alist-get 'title update) (or (t3-shell-string (alist-get 'detail update)) "update it on the server")))
     (t (user-error "Nothing to update or install for %s here" name)))))

(defun t3-shell-settings-update-provider ()
  "Update or install the program of the selected provider on this server.
Where T3 cannot do it, copy the command that does."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (t3-shell-settings--update-program (t3-shell-settings--provider)))

(defun t3-shell-settings-remove-provider ()
  "Remove the program that T3 downloaded for the selected provider."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (let* ((provider (t3-shell-settings--provider)) (name (alist-get 'displayName provider)))
    (unless (t3-shell-truthy (t3-shell-get provider 'program 'install 'canRemove)) (user-error "T3 downloaded no program for %s" name))
    (unless (t3-shell-dashboard-ask #'yes-or-no-p (format "Remove the downloaded runtime of %s from %s?  Sign-in and thread history are kept. "
                                                          name (t3-shell-env-display-label (t3-shell-dashboard-host))))
      (user-error "Cancelled"))
    (t3-shell-dashboard-call "provider-install" `((instanceId . ,(alist-get 'instanceId provider)) (action . "remove"))
                             (lambda (_) (message "Removed the downloaded runtime of %s" name) (t3-shell-settings--refresh)))))

(defun t3-shell-settings--choices ()
  "What `t3-shell-actions' offers for the row at point."
  (let* ((row (get-text-property (point) 't3-shell-setting))
         (provider (and (or (alist-get 'instanceId row) (alist-get 'signIn row) (alist-get 'program row)) (t3-shell-settings--provider)))
         (program (alist-get 'program provider)))
    (if (null provider) (and (alist-get 'label row) '(("Change this setting" t3-shell-settings-edit)))
      `((,(if (t3-shell-truthy (alist-get 'enabled provider)) "Disable this provider" "Enable this provider") t3-shell-settings-toggle-provider)
        ("Refresh this provider's status and models" t3-shell-settings-refresh-provider)
        ,@(when-let* ((label (or (t3-shell-get program 'update 'label) (t3-shell-get program 'install 'offer 'label))))
            `((,label t3-shell-settings-update-provider)))
        ,@(when (t3-shell-truthy (t3-shell-get program 'install 'canRemove))
            '(("Remove the downloaded runtime" t3-shell-settings-remove-provider)))
        ,@(when (t3-shell-truthy (alist-get 'canSignIn provider)) '(("Sign in to this provider" t3-shell-settings-sign-in)))
        ,@(when (t3-shell-truthy (alist-get 'canSignOut provider)) '(("Sign out of this provider" t3-shell-settings-sign-out)))))))

;;;; MCP servers

(defun t3-shell-settings--insert-mcp-failure (provider failure)
  "Insert a row for FAILURE, an MCP server that did not start in PROVIDER."
  (let* ((start (point)) (name (alist-get 'name failure))
         (row `((key . ,(list "mcp" (alist-get 'instanceId provider) name (alist-get 'projectId failure)))
                (mcpFailure . ,failure)))
         (project (alist-get 'projectId failure)))
    (insert (propertize (format "       MCP server %s%s %s" (t3-shell--one-line name)
                                (if (t3-shell-project t3-shell-dashboard--env project)
                                    (format " (%s)" (t3-shell--one-line (t3-shell-project-name t3-shell-dashboard--env project)))
                                  "")
                                (if (alist-get 'signIn failure) "needs a sign-in" "did not start"))
                        'face 'warning))
    (when (alist-get 'signIn failure)
      (insert "  " (t3-shell-ui-button "Sign in" (lambda () (t3-shell-settings--mcp-sign-in failure))
                                       "Open the thread that reported it and sign in")))
    (insert "\n")
    (put-text-property start (point) 't3-shell-setting row)))

(defun t3-shell-settings--mcp-sign-in (failure)
  "Sign in to the MCP server of FAILURE.
Only the agent session that reported it can: open its thread first."
  (let* ((name (alist-get 'name failure)) (settings (current-buffer))
         (target (or (alist-get 'signIn failure)
                     (user-error "%s did not start.  Check its command or address, then run the agent again" name))))
    (t3-shell-open-thread (t3-shell-dashboard-host) (alist-get 'threadId target) t
                          (lambda ()
                            (t3-shell-requests-mcp-sign-in
                             name (alist-get 'providerThreadId target) nil
                             (lambda ()
                               (when (buffer-live-p settings)
                                 (with-current-buffer settings (t3-shell-dashboard-reread)))))))))

(defun t3-shell-settings--refresh ()
  (t3-shell-dashboard-read "preferences" nil #'t3-shell-settings--render))

(defun t3-shell-settings--follow (event)
  "Read the settings views of the server in EVENT again: its providers changed.
T3 checks them for some seconds after it starts, and says little until then."
  ;; Each open shell gets this event too; the one without a session is for the rest.
  (unless (plist-get event :session)
    (let ((env (plist-get (plist-get event :data) :env)))
      (dolist (buffer (buffer-list))
        (with-current-buffer buffer
          (when (and (derived-mode-p 't3-shell-settings-mode) (eq env t3-shell-dashboard--env)
                     (eq 'connected (t3-shell-env-state env)) (equal (t3-shell-env-id env) t3-shell-dashboard--id))
            (t3-shell-settings--refresh)))))))

(defvar t3-shell-settings--subscription
  (t3-shell-subscribe-to :event "provider-banners" :on-event #'t3-shell-settings--follow)
  "What keeps the settings views up to date.")

(defvar t3-shell-settings--program-subscription
  (t3-shell-subscribe-to :event "providers-changed" :on-event #'t3-shell-settings--follow)
  "What shows the versions and updates of the providers as they change.")

(defun t3-shell-settings--read (row)
  "Read a new value for setting ROW, offering its current value as the default."
  (let ((label (alist-get 'label row)) (value (alist-get 'value row)))
    (pcase (alist-get 'kind row)
      ((or "model" "required-model")
       (let ((model (t3-shell-read-model
                     label
                     (cl-loop for provider in t3-shell-settings--providers
                              for id = (alist-get 'instanceId provider)
                              when (t3-shell-truthy (alist-get 'enabled provider))
                              append (cl-loop for model in (alist-get 'models provider)
                                              collect `((label . ,(format "%s / %s [%s]" id (alist-get 'name model) (alist-get 'model model)))
                                                        (instanceId . ,id) ,@model)))
                     (or value :null)
                     (and (equal (alist-get 'kind row) "model") `((,(or (alist-get 'empty row) "Unset") . :null))))))
         (if (eq model :null) :null
           `((instanceId . ,(alist-get 'instanceId model)) (model . ,(alist-get 'model model))))))
      ("days"
       (let* ((minimum (alist-get 'minimum row)) (maximum (alist-get 'maximum row))
              (default (if (numberp value) (number-to-string value) "off"))
              (text (string-trim (read-string (format-prompt "%s, in days (%d–%d, or off)" default label minimum maximum) nil nil default)))
              (days (and (string-match-p "\\`[0-9]+\\'" text) (string-to-number text))))
         (cond ((or (equal "off" (downcase text)) (and (eql 0 days) (> minimum 0))) :null)
               ((and days (<= minimum days maximum)) days)
               (t (user-error "Enter %d–%d days or off" minimum maximum)))))
      ("text"
       (let ((refused (assoc (alist-get 'key row) t3-shell-settings--refused)))
         (string-trim (read-string (concat label (and (alist-get 'empty row) (format " (empty: %s)" (alist-get 'empty row))) ": ")
                                   (if refused (cdr refused) value)))))
      ((or "choice" "nullable")
       (let* ((choices (mapcar (lambda (choice) (cons (alist-get 'label choice) (alist-get 'value choice))) (alist-get 'choices row)))
              (options (if (equal (alist-get 'kind row) "nullable") (cons '("Unset" . :null) choices) choices))
              (current (t3-shell-settings--shown row value))
              (choice (t3-shell-read-choice (format-prompt label current) options nil (and (assoc current options) current))))
         (cdr (assoc choice options))))
      ("toggle" (if (t3-shell-truthy value) :false t)))))

(defun t3-shell-settings--forget-options (env)
  "Make the shells of ENV ask for their models again."
  (dolist (session t3-shell--sessions)
    (when (and (eq env (t3-shell-session-env session)) (t3-shell-session-live-p session))
      (with-current-buffer (t3-shell-session-buffer session)
        (setq t3-shell--launch-options nil t3-shell--options-requested nil)))))

(defun t3-shell-settings--request (env method params)
  (let ((buffer (current-buffer)) (host (t3-shell-env-id env)) (same (t3-shell-dashboard--same)))
    (setq t3-shell-settings--saving t)
    (t3-shell-request
     env method params
     (lambda (_result failure)
       (when (and (not failure) (equal host (t3-shell-env-id env)))
         (t3-shell-settings--forget-options env)
         (when (equal (alist-get 'key params) "threadGroupsEnabled") (t3-shell-refresh-rows env)))
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (when (funcall same)
             (setq t3-shell-settings--saving nil)
             (when-let* ((key (alist-get 'key params)))
               (setf (alist-get key t3-shell-settings--refused nil t #'equal) (and failure (alist-get 'value params))))
             (unless failure (t3-shell-dashboard-reread)))))
       (when failure (message "T3: %s" failure))))))

(defun t3-shell-settings-edit ()
  "Change one preference or toggle the selected provider after confirmation.
On an MCP server or provider that needs a sign-in, sign in."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (let ((row (get-text-property (point) 't3-shell-setting)))
    (cond ((alist-get 'mcpFailure row) (t3-shell-settings--mcp-sign-in (alist-get 'mcpFailure row)))
          ;; The first button of the row is its next step.
          ((or (alist-get 'signIn row) (alist-get 'program row))
           (goto-char (or (text-property-not-all (line-beginning-position) (line-end-position) 't3-shell-action nil)
                          (user-error "Nothing to do here")))
           (t3-shell-ui-press))
          (t (t3-shell-settings--change)))))

(defun t3-shell-settings--change ()
  "Change the setting or provider at point after confirmation."
  (let* ((env (t3-shell-dashboard-host))
         (row (or (get-text-property (point) 't3-shell-setting) (user-error "Select a provider or preference")))
         (id (alist-get 'instanceId row)) (revision (alist-get 'revision row))
         (old (alist-get (if id 'enabled 'value) row)))
    (when t3-shell-settings--saving (user-error "Wait for the previous change"))
    (let ((new (if id (if (t3-shell-truthy old) :false t) (t3-shell-settings--read row))))
      (when (equal (t3-shell-settings--shown row old) (t3-shell-settings--shown row new)) (user-error "No change"))
      (unless (y-or-n-p (format "Change %s from %s to %s for all clients? "
                                (if id (format "provider %s" id) (alist-get 'label row))
                                (t3-shell-settings--shown row old) (t3-shell-settings--shown row new)))
        (user-error "Cancelled"))
      (unless (and (eq env (t3-shell-dashboard-host)) (eq row (get-text-property (point) 't3-shell-setting)))
        (user-error "The selected setting changed. Review it again"))
      (if id
          (t3-shell-settings--request env "provider-enable" `((instanceId . ,id) (revision . ,revision) (enabled . ,new)))
        (t3-shell-settings--request env "preference-save"
                                    `((key . ,(alist-get 'key row)) (revision . ,revision) (value . ,new)))))))

(defun t3-shell-settings-toggle-provider ()
  "Enable or disable the selected provider after confirmation."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (let ((id (alist-get 'instanceId (t3-shell-settings--provider))))
    (t3-shell-dashboard-show-at 't3-shell-setting (lambda (row) (equal id (alist-get 'instanceId row))))
    (t3-shell-settings--change)))

(defun t3-shell-settings-refresh-provider ()
  "Ask the server to refresh the selected provider's status and models."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (when t3-shell-settings--saving (user-error "Wait for the previous change"))
  (let ((id (alist-get 'instanceId (t3-shell-settings--provider))))
    (t3-shell-settings--request (t3-shell-dashboard-host) "refresh-provider-status" `((instanceId . ,id)))))

(defun t3-shell-settings-customize ()
  "Customize the Emacs client independently of the selected server."
  (interactive) (customize-group 't3-shell))

(defvar-keymap t3-shell-settings-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "RET" #'t3-shell-settings-edit "r" #'t3-shell-settings-refresh-provider
  "C" #'t3-shell-settings-customize "s" #'t3-shell-settings-sign-in "S" #'t3-shell-settings-sign-out
  "u" #'t3-shell-settings-update-provider
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)
(define-derived-mode t3-shell-settings-mode special-mode "T3 Settings"
  "Inspect providers and edit defaults on a single T3 server.

\\{t3-shell-settings-mode-map}"
  (t3-shell-wrap-lines)
  (setq-local wrap-prefix (make-string 7 ?\s)
              t3-shell-dashboard-row-property 't3-shell-setting
              t3-shell-dashboard-choices-function #'t3-shell-settings--choices))
(t3-shell--evil-panel-keys t3-shell-settings-mode-map "RET" "C" "r" "s" "S" "u")

;;;###autoload
(defun t3-shell-settings (env &optional provider)
  "Inspect providers and preferences on ENV, the current buffer's server.
With a prefix argument, choose the server.  Lisp callers can name a PROVIDER
instance to go to."
  (interactive (list (t3-shell-read-context-environment "Settings on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Settings" #'t3-shell-settings-mode #'t3-shell-settings--refresh)
  (setq t3-shell-settings--wanted provider)
  (t3-shell-settings--refresh))

(provide 't3-shell-settings)
;;; t3-shell-settings.el ends here
