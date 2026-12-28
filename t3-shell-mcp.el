;;; t3-shell-mcp.el --- The MCP servers T3 gives to agents -*- lexical-binding: t; -*-

;;; Commentary:
;; One page per server.  A saved secret never reaches Emacs, and a new one is
;; read without showing it.

;;; Code:
(require 't3-shell-dashboard)
(require 't3-shell-ui)

(defvar-local t3-shell-mcp--unsaved nil
  "What T3 did not accept: (PARAMS . REASON), kept until sent or discarded.")
(defvar-local t3-shell-mcp--wanted nil "Name of the server to show once the view has loaded.")
(defvar-local t3-shell-mcp--result nil "What the server said last.")

;;;; The page

(defun t3-shell-mcp--refresh ()
  (t3-shell-dashboard-read "mcp-servers" nil #'t3-shell-mcp--render))

(defun t3-shell-mcp--render (result)
  (setq t3-shell-mcp--result result)
  (t3-shell-dashboard-redraw 't3-shell-mcp #'t3-shell-mcp--key (lambda () (t3-shell-mcp--insert result)))
  (when-let* ((wanted t3-shell-mcp--wanted))
    (setq t3-shell-mcp--wanted nil)
    (t3-shell-dashboard-show-at 't3-shell-mcp (lambda (row) (equal wanted (t3-shell-mcp--key row))))))

(defun t3-shell-mcp--key (row)
  "What names ROW across refreshes."
  (or (alist-get 'key row) (alist-get 'name row)))

(defun t3-shell-mcp--insert-row (row &rest text)
  "Insert the strings TEXT as ROW."
  (let ((start (point)))
    (apply #'insert text)
    (insert "\n")
    (put-text-property start (point) 't3-shell-mcp row)))

(defun t3-shell-mcp--insert (result)
  "Insert the servers of RESULT and those the agents have themselves."
  (let (group)
    (insert (propertize (substitute-command-keys
                         "\\<t3-shell-mcp-mode-map>\\[t3-shell-mcp-act] change, sign in or remove   \\[t3-shell-mcp-add] add\n")
                        'face 'shadow)
            (propertize "Every agent in this environment gets these servers.\n" 'face 'shadow))
    (when-let* ((notice (t3-shell-string (alist-get 'notice result))))
      (insert (propertize notice 'face 'warning) "\n"))
    (t3-shell-mcp--insert-unsaved)
    (dolist (server (alist-get 'servers result))
      (unless (equal group (alist-get 'group server))
        (setq group (alist-get 'group server))
        (insert "\n" (propertize group 'face 'bold) "\n"))
      (let ((on (t3-shell-truthy (alist-get 'enabled server))) (sign-in (alist-get 'signIn server)))
        (t3-shell-mcp--insert-row
         server (propertize (if on "  On   " "  Off  ") 'face (if on 'success 'shadow))
         (propertize (alist-get 'name server) 'face 'bold) "  ·  " (t3-shell--one-line (alist-get 'summary server))
         (if-let* ((note (t3-shell-string (alist-get 'note server))))
             (concat "  ·  " (propertize note 'help-echo (alist-get 'detail server))) "")
         (pcase sign-in
           ("offered" (concat "  " (t3-shell-ui-button "Sign in" #'t3-shell-mcp-sign-in "Sign in for every agent")))
           ("in" (concat "  " (t3-shell-ui-button "Sign out" #'t3-shell-mcp-sign-out "Forget this sign-in")))
           (_ "")))))
    (unless (alist-get 'servers result) (insert "\nNo MCP servers yet\n"))
    (t3-shell-mcp--insert-found (alist-get 'agents result))))

(defun t3-shell-mcp--insert-found (servers)
  "Insert SERVERS, which the agents have in their own configs."
  (when servers
    (insert "\n" (propertize "Found in your agents" 'face 'bold) "\n")
    (dolist (server servers)
      (t3-shell-mcp--insert-row
       server "  " (propertize (t3-shell--one-line (alist-get 'name server)) 'face 'bold)
       "  ·  " (t3-shell--one-line (alist-get 'summary server)) "  ·  " (t3-shell--one-line (alist-get 'from server)) "  "
       (cond ((t3-shell-truthy (alist-get 'added server)) (propertize "Added" 'face 'shadow))
             ((not (t3-shell-truthy (alist-get 'supported server)))
              (propertize "T3 cannot run it: it uses SSE" 'face 'shadow))
             (t (t3-shell-ui-button "Import" #'t3-shell-mcp-act "Give it to every agent")))))))

(defun t3-shell-mcp--insert-unsaved ()
  "Insert what T3 did not accept, with a way to send it again."
  (when t3-shell-mcp--unsaved
    (insert "\n" (propertize (format "Not saved: %s.  " (alist-get 'name (car t3-shell-mcp--unsaved))) 'face 'bold)
            (t3-shell--one-line (cdr t3-shell-mcp--unsaved)) "  "
            (t3-shell-ui-button "Send again" (lambda () (t3-shell-mcp--save (car t3-shell-mcp--unsaved))) "Send what you entered again")
            " " (t3-shell-ui-button "Discard" (lambda () (setq t3-shell-mcp--unsaved nil) (t3-shell-mcp--refresh)) "Forget what you entered")
            "\n")))

;;;; Saving

(defun t3-shell-mcp--save (params)
  "Send PARAMS of `mcp-server-save'; keep them on the page if T3 refuses."
  (let ((name (alist-get 'name params)) (view (current-buffer)) (same (t3-shell-dashboard--same)))
    (t3-shell-request
     (t3-shell-dashboard-host) "mcp-server-save" params
     (lambda (_ failure)
       (if failure (message "T3: %s" failure) (message "Saved %s" name))
       (when (buffer-live-p view)
         (with-current-buffer view
           ;; PARAMS can hold secrets: they stay with the server they were typed for.
           (when (funcall same)
             (setq t3-shell-mcp--unsaved (when failure (cons params failure))
                   t3-shell-mcp--wanted (unless failure name))
             (or (t3-shell-dashboard-reread) (and t3-shell-mcp--result (t3-shell-mcp--render t3-shell-mcp--result)))))))
     60)))

(defun t3-shell-mcp--typed (name key)
  "What was entered as KEY for the server NAME and not saved."
  (let ((params (car t3-shell-mcp--unsaved)))
    (when (equal name (alist-get 'name params)) (alist-get key (alist-get 'changes params)))))

(defun t3-shell-mcp--read-name (&optional default)
  "Read a name for a new server, starting from DEFAULT."
  (let ((name (or default (let ((unsaved (car t3-shell-mcp--unsaved))) (and (alist-get 'add unsaved) (alist-get 'name unsaved)))))
        problem)
    (while (progn
             (setq name (string-trim (t3-shell-dashboard-ask #'read-string (concat problem "Name for agents (such as linear): ") name)))
             (setq problem (cond ((seq-some (lambda (server) (equal name (alist-get 'name server))) (alist-get 'servers t3-shell-mcp--result))
                                  "T3 already has a server with this name.  ")
                                 ((let (case-fold-search) (not (string-match-p "\\`[a-z][a-z0-9_-]*\\'" name)))
                                  "Use lowercase letters, digits, - and _, starting with a letter.  ")))))
    name))

(defun t3-shell-mcp--read-command (&optional old)
  "Read a command line, starting from the list OLD; return its words."
  (let ((words (split-string-shell-command
                (t3-shell-dashboard-ask #'read-string "Command that starts it: " (and old (combine-and-quote-strings (append old nil)))))))
    (vconcat (or words (user-error "Enter the command that starts the server")))))

(defun t3-shell-mcp--read-url (&optional old)
  "Read the address of a server, starting from OLD."
  (let ((url (string-trim (t3-shell-dashboard-ask #'read-string "Address of the server (https://…): " old))))
    (when (string-empty-p url) (user-error "Enter the server's address"))
    url))

(defun t3-shell-mcp--read-value (name http)
  "Read the value of the variable NAME, or of the header when HTTP."
  (let ((secret (t3-shell-dashboard-ask #'y-or-n-p (format "Keep the value of %s secret? " name))))
    `((name . ,name) (secret . ,(or secret :false))
      (value . ,(if secret (t3-shell-dashboard-ask #'read-passwd (format "Value of %s: " name))
                  (t3-shell-dashboard-ask #'read-string (format (if http "Value of %s: " "Value of %s (${NAME} reads one of the server's own variables): ") name)))))))

(defun t3-shell-mcp--read-variable (http)
  "Read a new variable, or a header when HTTP; nil when no name is given."
  (let ((name (string-trim (t3-shell-dashboard-ask #'read-string (if http "Header to send, such as Authorization (RET for none): "
                                                                   "Environment variable (RET for none): ")))))
    (unless (string-empty-p name) (t3-shell-mcp--read-value name http))))

(defun t3-shell-mcp-add ()
  "Add an MCP server that every agent on this T3 server gets.
Whatever T3 does not accept stays on the page, to send again."
  (interactive nil t3-shell-mcp-mode)
  (t3-shell-dashboard-ensure "a T3 MCP servers view" 't3-shell-mcp-mode)
  (t3-shell-dashboard-host)
  (let* ((name (t3-shell-mcp--read-name))
         (http (equal "Address" (t3-shell-dashboard-ask #'t3-shell-read-choice "Reach it by: " '("Command" "Address") nil
                                                       (and (t3-shell-mcp--typed name 'url) "Address"))))
         (reach (if http `(url . ,(t3-shell-mcp--read-url (t3-shell-mcp--typed name 'url)))
                  `(command . ,(t3-shell-mcp--read-command (t3-shell-mcp--typed name 'command)))))
         (variable (t3-shell-mcp--read-variable http)) variables)
    (while variable
      (push variable variables)
      (setq variable (t3-shell-mcp--read-variable http)))
    (t3-shell-mcp--save `((name . ,name) (add . t) (changes ,reach (variables . ,(vconcat (nreverse variables))))))))

(defun t3-shell-mcp--import (server)
  "Give SERVER, found in an agent's own config, to every agent."
  (let ((name (t3-shell-mcp--read-name (alist-get 'as server)))
        (http (string-match-p "\\`[a-z]+://" (alist-get 'summary server))))
    (when-let* ((dropped (append (alist-get 'dropped server) nil)))
      (message "T3 keeps no place for: %s" (string-join dropped ", ")))
    (t3-shell-mcp--save
     `((name . ,name) (import . ,(alist-get 'key server))
       (changes (variables . ,(vconcat (mapcar (lambda (variable) (t3-shell-mcp--read-value variable http))
                                               (alist-get 'enter server)))))))))

;;;; Changing one

(defun t3-shell-mcp--row ()
  "The row at point."
  (or (get-text-property (point) 't3-shell-mcp) (user-error "Select an MCP server")))

(defun t3-shell-mcp--change (server &rest changes)
  "Save the alist CHANGES of SERVER."
  (t3-shell-mcp--save `((name . ,(alist-get 'name server)) (changes . ,changes))))

(defun t3-shell-mcp--actions (server)
  "What can be done with SERVER, as an alist of label to function."
  (let* ((name (alist-get 'name server)) (http (alist-get 'url server)) (oauth (alist-get 'oauth server))
         (sign-in (alist-get 'signIn server)) (what (if http "header" "variable")))
    `(,@(when (equal sign-in "offered") '(("Sign in" . t3-shell-mcp-sign-in)))
      (,(if (t3-shell-truthy (alist-get 'enabled server)) "Turn off" "Turn on") . t3-shell-mcp-toggle)
      ,(if http
           `("Change the address" . ,(lambda () (t3-shell-mcp--change server (cons 'url (t3-shell-mcp--read-url (or (t3-shell-mcp--typed name 'url) http))))))
         `("Change the command" . ,(lambda ()
                                     (t3-shell-mcp--change
                                      server (cons 'command (t3-shell-mcp--read-command (or (t3-shell-mcp--typed name 'command)
                                                                                            (alist-get 'command server))))))))
      (,(concat "Add a " what)
       . ,(lambda () (when-let* ((variable (t3-shell-mcp--read-variable http)))
                       (t3-shell-mcp--change server `(variables . [,variable])))))
      ,@(mapcan (lambda (variable)
                  (let ((label (concat what " " (alist-get 'name variable)
                                       (if (t3-shell-truthy (alist-get 'secret variable)) " (secret)"
                                         (format " (%s)" (alist-get 'value variable))))))
                    `((,(concat "Change " label)
                       . ,(lambda () (t3-shell-mcp--change server `(variables . [,(t3-shell-mcp--read-value (alist-get 'name variable) http)]))))
                      (,(concat "Remove " label)
                       . ,(lambda () (when (t3-shell-dashboard-ask #'y-or-n-p (format "Remove %s from %s? " (alist-get 'name variable) name))
                                       (t3-shell-mcp--change server `(remove . ,(alist-get 'name variable)))))))))
                (append (alist-get 'variables server) nil))
      ,@(if http
            `((,(if oauth (format "Change the client registered by you (%s)" (alist-get 'clientId oauth)) "Set a client that you registered")
               . ,(lambda () (t3-shell-mcp--change server (t3-shell-mcp--read-client oauth))))
              ,@(when oauth
                  `(("Forget the client registered by you"
                     . ,(lambda ()
                          (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Forget the client %s of %s?  T3 deletes its saved secret too.  "
                                                                              (alist-get 'clientId oauth) name))
                            (t3-shell-mcp--change server '(oauth . :null))))))))
          (let ((eager (t3-shell-truthy (alist-get 'eager server))))
            `((,(if eager "Start it on first use" "Start it with every session")
               . ,(lambda () (t3-shell-mcp--change server `(eager . ,(if eager :false t))))))))
      ,@(when (equal sign-in "in") '(("Sign out" . t3-shell-mcp-sign-out)))
      ("Remove" . t3-shell-mcp-remove))))

(defun t3-shell-mcp--read-client (old)
  "Read a client registered with the server's sign-in, starting from OLD."
  (let ((id (string-trim (t3-shell-dashboard-ask #'read-string "Client ID: " (alist-get 'clientId old))))
        (secret (t3-shell-dashboard-ask #'read-passwd (if (t3-shell-truthy (alist-get 'secret old)) "Client secret (RET keeps the saved one): "
                                                       "Client secret (RET for none): ")))
        (issuer (string-trim (t3-shell-dashboard-ask #'read-string "Issuer address (RET for the server's own): " (alist-get 'issuer old))))
        (endpoint (string-trim (t3-shell-dashboard-ask #'read-string "Token address (RET if at the issuer): " (alist-get 'tokenEndpoint old)))))
    `(oauth (clientId . ,id) ,@(unless (string-empty-p secret) `((clientSecret . ,secret)))
            (issuer . ,issuer) (tokenEndpoint . ,endpoint))))

(defun t3-shell-mcp-act ()
  "Choose what to do with the MCP server at point, or import it."
  (interactive nil t3-shell-mcp-mode)
  (t3-shell-dashboard-ensure "a T3 MCP servers view" 't3-shell-mcp-mode)
  (let ((server (t3-shell-mcp--row)))
    (cond ((not (alist-get 'from server))
           (let ((actions (t3-shell-mcp--actions server)))
             (funcall (alist-get (t3-shell-dashboard-ask #'t3-shell-read-choice (format "%s: " (alist-get 'name server)) actions) actions nil nil #'equal))))
          ((t3-shell-truthy (alist-get 'added server)) (user-error "T3 has this server already"))
          ((not (t3-shell-truthy (alist-get 'supported server))) (user-error "T3 cannot run this server: it uses SSE"))
          (t (t3-shell-mcp--import server)))))

(defun t3-shell-mcp--call (method server said &optional params)
  "Send METHOD for SERVER with PARAMS, show SAID and read the page again."
  (t3-shell-dashboard-call method `((name . ,(alist-get 'name server)) ,@params)
                           (lambda (_) (message said (alist-get 'name server)) (t3-shell-dashboard-reread))
                           #'t3-shell-dashboard-reread))

(defun t3-shell-mcp--saved ()
  "The server at point, one that T3 has."
  (t3-shell-dashboard-ensure "a T3 MCP servers view" 't3-shell-mcp-mode)
  (let ((server (t3-shell-mcp--row)))
    (when (alist-get 'from server) (user-error "T3 does not have this server; import it first"))
    server))

(defun t3-shell-mcp-toggle ()
  "Turn the MCP server at point on or off for new agent sessions."
  (interactive nil t3-shell-mcp-mode)
  (let* ((server (t3-shell-mcp--saved)) (on (t3-shell-truthy (alist-get 'enabled server))))
    (t3-shell-mcp--call "mcp-server-enable" server (if on "Turned %s off" "Turned %s on") `((enabled . ,(if on :false t))))))

(defun t3-shell-mcp-remove ()
  "Remove the MCP server at point from T3."
  (interactive nil t3-shell-mcp-mode)
  (let ((server (t3-shell-mcp--saved)))
    (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Remove %s?  %s  " (alist-get 'name server) (alist-get 'removal server)))
      (t3-shell-mcp--call "mcp-server-remove" server "Removed %s"))))

(defun t3-shell-mcp-sign-out ()
  "Sign out of the MCP server at point."
  (interactive nil t3-shell-mcp-mode)
  (let ((server (t3-shell-mcp--saved)))
    (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Sign out of %s?  Agents lose access to it until you sign in again.  " (alist-get 'name server)))
      (t3-shell-mcp--call "mcp-server-sign-out" server "Signed out of %s"))))

(defun t3-shell-mcp-sign-in ()
  "Sign in to the MCP server at point, for every agent.
Open its page in a browser, then paste the address of the page it ends on."
  (interactive nil t3-shell-mcp-mode)
  (let ((server (t3-shell-mcp--saved)))
    (t3-shell-dashboard-call
     "mcp-server-sign-in" `((name . ,(alist-get 'name server)))
     (lambda (result)
       (t3-shell-dashboard-later
        (lambda ()
          (browse-url (alist-get 'url result))
          ;; The address carries a code: keep it out of the history.
          (let ((address (let ((history-add-new-input nil))
                           (string-trim (t3-shell-dashboard-ask
                                         #'read-string "Approve in the browser, then paste the address of the page it ends on: ")))))
            (when (string-empty-p address) (user-error "Not signed in; the button starts over"))
            (t3-shell-mcp--call "mcp-server-sign-in-complete" server "Signed in to %s" `((callbackUrl . ,address))))))))))

;;;; The mode

(defun t3-shell-mcp--choices ()
  "What `t3-shell-actions' offers here."
  `(("Add an MCP server" t3-shell-mcp-add)
    ,@(when (get-text-property (point) 't3-shell-mcp) '(("Change, sign in or remove this server" t3-shell-mcp-act)))))

(defvar-keymap t3-shell-mcp-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "RET" #'t3-shell-mcp-act
  "c" #'t3-shell-mcp-add
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)

(define-derived-mode t3-shell-mcp-mode special-mode "T3 MCP"
  "The MCP servers one T3 server gives to its agents.

\\{t3-shell-mcp-mode-map}"
  (t3-shell-wrap-lines)
  (setq-local t3-shell-dashboard-row-property 't3-shell-mcp
              t3-shell-dashboard-choices-function #'t3-shell-mcp--choices))
(t3-shell--evil-panel-keys t3-shell-mcp-mode-map "RET" "c")

;;;###autoload
(defun t3-shell-mcp-servers (env)
  "Show the MCP servers that ENV, the current buffer's server, gives to agents.
Add, change, import and remove them, and sign in to them.  With a prefix
argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "MCP servers on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "MCP servers" #'t3-shell-mcp-mode #'t3-shell-mcp--refresh)
  (t3-shell-mcp--refresh))

(provide 't3-shell-mcp)
;;; t3-shell-mcp.el ends here
