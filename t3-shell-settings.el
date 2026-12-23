;;; t3-shell-settings.el --- Provider and server preferences -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)
(require 't3-shell-ui)

(declare-function t3-shell-open-thread "t3-shell")
(declare-function t3-shell-requests-mcp-sign-in "t3-shell-requests")

(defvar-local t3-shell-settings--providers nil)
(defvar-local t3-shell-settings--saving nil)

(defun t3-shell-settings--value (value)
  (cond ((eq t value) "On") ((eq :false value) "Off")
        ((memq value '(nil :null)) "Unset")
        ((consp value) (format "%s / %s" (alist-get 'instanceId value) (alist-get 'model value)))
        (t (format "%s" value))))

(defun t3-shell-settings--render (result)
  (setq t3-shell-settings--providers (alist-get 'providers result))
  (t3-shell-dashboard-redraw 't3-shell-setting
                             (lambda (row) (or (alist-get 'instanceId row) (alist-get 'key row)))
                             (lambda () (t3-shell-settings--insert (alist-get 'settings result)))))

(defun t3-shell-settings--insert (settings)
  "Insert the providers, then SETTINGS by section."
  (let (section)
    (insert (propertize (substitute-command-keys
                         "\\<t3-shell-settings-mode-map>\\[t3-shell-settings-edit] change   \\[t3-shell-settings-refresh-provider] refresh provider   \\[t3-shell-settings-customize] customize Emacs\n\n")
                        'face 'shadow)
            (propertize "Providers\n" 'face 'bold))
    (dolist (provider t3-shell-settings--providers)
      (let ((id (alist-get 'instanceId provider)) (start (point)))
        (insert (format "  %-4s %s [%s]  ·  %s  ·  %s  ·  %s\n"
                        (t3-shell-settings--value (alist-get 'enabled provider))
                        (t3-shell--one-line (or (alist-get 'displayName provider) id)) id
                        (alist-get 'status provider) (alist-get 'auth provider)
                        (if (t3-shell-truthy (alist-get 'installed provider))
                            (or (alist-get 'version provider) "installed") "not installed")))
        (put-text-property start (point) 't3-shell-setting provider))
      (when (t3-shell-truthy (alist-get 'enabled provider))
        (seq-do (lambda (failure) (t3-shell-settings--insert-mcp-failure provider failure))
                (alist-get 'mcpFailures provider))))
    (unless t3-shell-settings--providers (insert "  No providers reported\n"))
    (dolist (row settings)
      (unless (equal section (alist-get 'section row))
        (setq section (alist-get 'section row))
        (insert "\n" (propertize section 'face 'bold) "\n"))
      (let ((start (point)))
        (insert (format "  %-34s %s\n" (alist-get 'label row) (t3-shell-settings--value (alist-get 'value row))))
        (put-text-property start (point) 't3-shell-setting row)))))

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
                                 (with-current-buffer settings (t3-shell-settings--refresh)))))))))

(defun t3-shell-settings--refresh ()
  (t3-shell-dashboard-read "preferences" nil #'t3-shell-settings--render))

(defun t3-shell-settings--read (row)
  "Read a new value for setting ROW, offering its current value as the default."
  (let ((label (alist-get 'label row)) (value (alist-get 'value row)))
    (pcase (alist-get 'kind row)
      ("model"
       (let ((choices (cons '("Unset" . :null)
                            (cl-loop for provider in t3-shell-settings--providers
                                     when (t3-shell-truthy (alist-get 'enabled provider))
                                     append (cl-loop for model in (alist-get 'models provider)
                                                     for id = (alist-get 'instanceId provider)
                                                     for slug = (alist-get 'model model)
                                                     collect (cons (format "%s / %s [%s]" id (alist-get 'name model) slug)
                                                                   `((instanceId . ,id) (model . ,slug))))))))
         (let ((current (car (seq-find (lambda (choice) (equal (t3-shell-settings--value (cdr choice))
                                                               (t3-shell-settings--value value)))
                                       choices))))
           (cdr (assoc (t3-shell-read-choice (format-prompt label current) choices nil current) choices)))))
      ("days"
       (let ((days (read-number "Auto-settle after days (1–90, 0 disables): " (or value 0))))
         (cond ((zerop days) :null) ((<= 1 days 90) days) (t (user-error "Enter 1–90 days or 0")))))
      ((or "choice" "nullable")
       (let* ((options (alist-get 'choices row))
              (current (if (memq value '(nil :null)) (and (equal (alist-get 'kind row) "nullable") "Unset")
                         (format "%s" value)))
              (choice (t3-shell-read-choice (format-prompt label current)
                                            (if (equal (alist-get 'kind row) "nullable") (cons "Unset" options) options)
                                            nil current)))
         (if (equal choice "Unset") :null choice)))
      ("toggle" (if (t3-shell-truthy value) :false t)))))

(defun t3-shell-settings--request (env method params)
  (let ((buffer (current-buffer)) (host (t3-shell-env-id env)))
    (setq t3-shell-settings--saving t)
    (t3-shell-request
     env method params
     (lambda (_result failure)
       (when (and (not failure) (equal host (t3-shell-env-id env)))
         (dolist (session t3-shell--sessions)
           (when (and (eq env (t3-shell-session-env session)) (t3-shell-session-live-p session))
             (with-current-buffer (t3-shell-session-buffer session)
               (setq t3-shell--launch-options nil t3-shell--options-requested nil))))
         (when (equal (alist-get 'key params) "threadGroupsEnabled") (t3-shell-refresh-rows env)))
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (setq t3-shell-settings--saving nil)
           (when (and (not failure) (eq env t3-shell-dashboard--env) (equal host (t3-shell-env-id env)))
             (t3-shell-settings--refresh))))
       (when failure (message "T3: %s" failure))))))

(defun t3-shell-settings-edit ()
  "Change one preference or toggle the selected provider after confirmation.
On an MCP server that needs a sign-in, sign in."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (if-let* ((failure (alist-get 'mcpFailure (get-text-property (point) 't3-shell-setting))))
      (t3-shell-settings--mcp-sign-in failure)
    (t3-shell-settings--change)))

(defun t3-shell-settings--change ()
  "Change the setting or provider at point after confirmation."
  (let* ((env (t3-shell-dashboard-host))
         (row (or (get-text-property (point) 't3-shell-setting) (user-error "Select a provider or preference")))
         (id (alist-get 'instanceId row)) (revision (alist-get 'revision row))
         (old (alist-get (if id 'enabled 'value) row)))
    (when t3-shell-settings--saving (user-error "Wait for the previous change"))
    (let ((new (if id (if (t3-shell-truthy old) :false t) (t3-shell-settings--read row))))
      (when (equal (t3-shell-settings--value old) (t3-shell-settings--value new)) (user-error "No change"))
      (unless (y-or-n-p (format "Change %s on %s from %s to %s for all clients? "
                                   (if id (format "provider %s" id) (alist-get 'label row))
                                   (t3-shell-env-display-label env t)
                                   (t3-shell-settings--value old) (t3-shell-settings--value new)))
        (user-error "Cancelled"))
      (unless (and (eq env (t3-shell-dashboard-host)) (eq row (get-text-property (point) 't3-shell-setting)))
        (user-error "The selected setting changed. Review it again"))
      (if id
          (t3-shell-settings--request env "provider-enable" `((instanceId . ,id) (revision . ,revision) (enabled . ,new)))
        (t3-shell-settings--request env "preference-save"
                                    `((key . ,(alist-get 'key row)) (revision . ,revision) (value . ,new)))))))

(defun t3-shell-settings-refresh-provider ()
  "Ask the server to refresh the selected provider's status and models."
  (interactive nil t3-shell-settings-mode)
  (t3-shell-dashboard-ensure "a T3 settings view" 't3-shell-settings-mode)
  (when t3-shell-settings--saving (user-error "Wait for the previous change"))
  (let ((id (or (alist-get 'instanceId (get-text-property (point) 't3-shell-setting)) (user-error "Select a provider"))))
    (t3-shell-settings--request (t3-shell-dashboard-host) "refresh-provider-status" `((instanceId . ,id)))))

(defun t3-shell-settings-customize ()
  "Customize the Emacs client independently of the selected server."
  (interactive) (customize-group 't3-shell))

(defvar-keymap t3-shell-settings-mode-map
  :parent special-mode-map
  "RET" #'t3-shell-settings-edit "r" #'t3-shell-settings-refresh-provider
  "C" #'t3-shell-settings-customize
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)
(define-derived-mode t3-shell-settings-mode special-mode "T3 Settings"
  "Inspect providers and edit defaults on a single T3 server.

\\{t3-shell-settings-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-setting))
(t3-shell--evil-panel-keys t3-shell-settings-mode-map "RET" "C" "r")

;;;###autoload
(defun t3-shell-settings (env)
  "Inspect providers and preferences on ENV, the current buffer's server.
With a prefix argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "Settings on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Settings" #'t3-shell-settings-mode #'t3-shell-settings--refresh)
  (t3-shell-settings--refresh))

(provide 't3-shell-settings)
;;; t3-shell-settings.el ends here
