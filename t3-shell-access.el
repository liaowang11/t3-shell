;;; t3-shell-access.el --- Who can connect to a T3 server -*- lexical-binding: t; -*-

;;; Commentary:
;; Clients, pairing links and linked machines of one server.  A pairing link is
;; a password: it goes to the kill ring and is never shown.

;;; Code:
(require 't3-shell-dashboard)
(require 't3-shell-requests)
(require 't3-shell-ui)

(defvar-local t3-shell-access--result nil "What the server said last.")
(defvar-local t3-shell-access--typed nil
  "What was typed for a request that failed: alist of prompt kind to text.")

;;;; The page

(defun t3-shell-access--refresh ()
  (t3-shell-dashboard-read "access" nil #'t3-shell-access--render))

(defun t3-shell-access--render (result)
  (setq t3-shell-access--result result)
  (t3-shell-dashboard-redraw 't3-shell-access (lambda (row) (cons (car row) (alist-get 'id (cdr row))))
                             (lambda () (t3-shell-access--insert result))))

(defun t3-shell-access--insert-row (kind data &rest text)
  "Insert the strings TEXT as a row about DATA.
KIND is `client', `link' or `machine'."
  (let ((start (point)))
    (apply #'insert "  " text)
    (insert "\n")
    (put-text-property start (point) 't3-shell-access (cons kind data))))

(defun t3-shell-access--date (iso)
  "Show the time ISO: its clock time today, else its date."
  (if-let* ((time (t3-shell-time iso)))
      (format-time-string (if (equal (format-time-string "%F" time) (format-time-string "%F")) "%H:%M" "%F") time)
    "unknown"))

(defun t3-shell-access--can-change-p ()
  "Non-nil when this session may let clients in and out."
  (t3-shell-truthy (alist-get 'canChange t3-shell-access--result)))

(defun t3-shell-access--insert (result)
  "Insert the clients, pairing links and linked machines of RESULT."
  (insert (propertize (substitute-command-keys
                       "\\<t3-shell-access-mode-map>\\[t3-shell-access-act] revoke, connect or unlink   \\[t3-shell-access-create-link] create a pairing link\n\n")
                      'face 'shadow))
  (if-let* ((unavailable (t3-shell-string (alist-get 'unavailable result)))) (insert unavailable "\n")
    (insert (propertize "Clients" 'face 'bold) "\n")
    (dolist (client (alist-get 'clients result))
      (t3-shell-access--insert-row
       'client client (propertize (t3-shell--one-line (alist-get 'name client)) 'face 'bold)
       (cond ((t3-shell-truthy (alist-get 'current client)) (propertize "  ·  This Emacs" 'face 'success))
             ((t3-shell-truthy (alist-get 'live client)) "  ·  Connected")
             ((t3-shell-string (alist-get 'seenAt client)) (format "  ·  Last seen %s" (t3-shell-access--date (alist-get 'seenAt client))))
             (t "  ·  Never connected"))
       "  ·  " (alist-get 'permissions client) "  ·  Until " (t3-shell-access--date (alist-get 'expiresAt client))))
    (insert "\n" (propertize "Pairing links" 'face 'bold) "\n")
    (dolist (link (alist-get 'links result))
      (t3-shell-access--insert-row 'link link (propertize (t3-shell--one-line (alist-get 'name link)) 'face 'bold) "  ·  " (alist-get 'permissions link)
                                   "  ·  Until " (t3-shell-access--date (alist-get 'expiresAt link))))
    (unless (alist-get 'links result) (insert "  None waiting\n"))
    (when (t3-shell-truthy (alist-get 'canLink result)) (t3-shell-access--insert-machines (alist-get 'machines result)))))

(defun t3-shell-access--insert-machines (machines)
  "Insert MACHINES, those that agents on this server can work on."
  (insert "\n" (propertize "Linked machines" 'face 'bold) "\n")
  (dolist (machine machines)
    (t3-shell-access--insert-row
     'machine machine (propertize (t3-shell--one-line (alist-get 'label machine)) 'face 'bold)
     "  ·  " (or (cdr (assoc (alist-get 'access machine) t3-shell-requests-access-levels)) (alist-get 'access machine))
     (pcase (alist-get 'status machine)
       ("reachable" (format "  ·  Until %s" (t3-shell-access--date (alist-get 'expiresAt machine))))
       ("expired" (propertize "  ·  Expired; link it again" 'face 'warning))
       (_ (propertize (format "  ·  Not reachable%s" (if-let* ((why (t3-shell-string (alist-get 'problem machine)))) (concat ": " (t3-shell--one-line why)) ""))
                      'face 'warning)))
     (if (t3-shell-access--connected machine) "  ·  Connected in Emacs" "")))
  (unless machines (insert "  None\n"))
  (insert "  " (t3-shell-ui-button "Link a machine" #'t3-shell-access-link-machine "Let agents on this server work on another machine") "\n"))

(defun t3-shell-access--connected (machine)
  "The Emacs connection to MACHINE, if there is one."
  (seq-find (lambda (env) (equal (t3-shell-env-id env) (alist-get 'id machine))) (t3-shell-connected-environments)))

(defun t3-shell-access--check ()
  "Signal an error outside the page or without the right to change access."
  (t3-shell-dashboard-ensure "a T3 access view" 't3-shell-access-mode)
  (t3-shell-dashboard-host)
  (unless (t3-shell-access--can-change-p) (user-error "This session may not change who has access")))

;;;; Acting on a row

(defun t3-shell-access-act ()
  "Revoke the client or link at point, or connect to or unlink that machine."
  (interactive nil t3-shell-access-mode)
  (t3-shell-access--check)
  (pcase (or (get-text-property (point) 't3-shell-access) (user-error "Select a client, link or machine"))
    (`(client . ,client)
     (if (t3-shell-truthy (alist-get 'current client)) (t3-shell-access--give-up client)
       (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Revoke %s?  %s  " (alist-get 'name client) (alist-get 'consequence client)))
         (t3-shell-access--call "access-revoke-client" client "Revoked %s"))))
    (`(link . ,link)
     (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Revoke the pairing link %s?  Nobody can use it any more.  " (alist-get 'name link)))
       (t3-shell-access--call "access-revoke-link" link "Revoked the link %s")))
    (`(machine . ,machine)
     (pcase (t3-shell-dashboard-ask #'t3-shell-read-choice (format "%s: " (alist-get 'label machine))
                                    `(,@(unless (t3-shell-access--connected machine) '("Connect Emacs to it")) "Unlink"))
       ("Unlink"
        (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Unlink %s?  Agents on this server can no longer work there.  " (alist-get 'label machine)))
          (t3-shell-dashboard-call
           "machine-unlink" `((id . ,(alist-get 'id machine)))
           (lambda (result)
             (message (if (t3-shell-truthy (alist-get 'endedThere result)) "Unlinked %s"
                        "Unlinked %s here.  It could not be told: revoke this server among its clients too")
                      (alist-get 'label machine))
             (t3-shell-dashboard-reread))
           #'t3-shell-dashboard-reread 90)))
       (_ (t3-shell-access--pair machine))))))

(defun t3-shell-access--call (method row said)
  "Send METHOD about ROW, show SAID and read the page again."
  (t3-shell-dashboard-call method `((id . ,(alist-get 'id row)))
                           (lambda (_) (message said (alist-get 'name row)) (t3-shell-dashboard-reread))
                           #'t3-shell-dashboard-reread))

(defun t3-shell-access--give-up (client)
  "Offer to unpair Emacs, which CLIENT is.
The server never ends the session that asks, so Emacs gives it up itself."
  (let ((env (t3-shell-dashboard-host)))
    (unless (eq (t3-shell-env-auth-mode env) 'pairing)
      (user-error "This is the session Emacs uses.  Its token comes from your settings; revoke it on the server's machine"))
    (when (t3-shell-dashboard-ask #'yes-or-no-p (format "%s is this Emacs.  Unpair it from %s and lose this connection?  "
                                                        (alist-get 'name client) (t3-shell-env-display-label env)))
      (let ((t3-shell-context-environment-function (lambda () env)) (current-prefix-arg nil))
        ;; It asks once more, naming the credentials.
        (call-interactively #'t3-shell-unpair)))))

;;;; Letting someone in

(defun t3-shell-access--read-scopes ()
  "Read what a new client may do; return the scopes."
  (let* ((presets (seq-filter (lambda (preset) (alist-get 'scopes preset)) (alist-get 'presets t3-shell-access--result)))
         (scopes (alist-get 'scopes t3-shell-access--result))
         (choice (t3-shell-read-choice "Access: " (append (mapcar (lambda (preset) (alist-get 'label preset)) presets) '("Choose permissions…")))))
    (vconcat
     (or (alist-get 'scopes (seq-find (lambda (preset) (equal choice (alist-get 'label preset))) presets))
         (let* ((table (mapcar (lambda (scope) (cons (alist-get 'title scope) scope)) scopes))
                (completion-extra-properties
                 (list :annotation-function (lambda (title) (concat "  " (alist-get 'description (cdr (assoc title table))))))))
           (mapcar (lambda (title) (alist-get 'scope (cdr (assoc title table))))
                   (completing-read-multiple "Permissions, with commas between: " table nil t)))
         (user-error "Choose at least one permission")))))

(defun t3-shell-access-create-link ()
  "Create a pairing link and put it in the kill ring.
It lets one client in, once, with the access you choose; the server decides
how long it stays valid.  The link is a password, so it is not shown."
  (interactive nil t3-shell-access-mode)
  (t3-shell-access--check)
  (let ((name (string-trim (t3-shell-dashboard-ask #'read-string "Name for the new client (optional): " (alist-get 'name t3-shell-access--typed))))
        (scopes (t3-shell-dashboard-ask #'t3-shell-access--read-scopes)))
    (t3-shell-dashboard-call
     "access-create-link" `((name . ,name) (scopes . ,scopes))
     (lambda (link)
       (setf (alist-get 'name t3-shell-access--typed) nil)
       (kill-new (alist-get 'url link))
       (message "Copied the pairing link.  It works once, until %s%s" (t3-shell-access--date (alist-get 'expiresAt link))
                (if (t3-shell-truthy (alist-get 'local link)) ", on the server's own machine only: Emacs knows no other address of it" ""))
       (t3-shell-dashboard-reread))
     (lambda () (setf (alist-get 'name t3-shell-access--typed) name)))))

(defun t3-shell-access-revoke-others ()
  "Sign out every client of this server except this Emacs."
  (interactive nil t3-shell-access-mode)
  (t3-shell-access--check)
  (when (t3-shell-dashboard-ask
         #'yes-or-no-p (format "Sign out all other clients of %s?  Each needs a new pairing link to connect again.  "
                               (t3-shell-env-display-label (t3-shell-dashboard-host))))
    (t3-shell-dashboard-call "access-revoke-others" nil
                             (lambda (result) (message "%s" (alist-get 'text result)) (t3-shell-dashboard-reread))
                             #'t3-shell-dashboard-reread)))

;;;; Linked machines

(defun t3-shell-access--target (address)
  "The origin that ADDRESS leads to, or nil when it could hold a secret.
ADDRESS is what was typed: an address, or a pairing link in any form."
  (or (t3-shell--extract-pairing-origin address)
      (and (string-match-p "\\`[[:alnum:]._-]+\\(?::[0-9]+\\)?\\'" address)
           ;; One word can be a code typed in the wrong place.
           (string-match-p "[.:]" address)
           address)))

(defun t3-shell-access-link-machine ()
  "Link this server to another machine, so that its agents can work there.
Give the machine's pairing link, or its address and a pairing code from it."
  (interactive nil t3-shell-access-mode)
  (t3-shell-access--check)
  (let* ((address (string-trim (let ((history-add-new-input nil))
                                 (t3-shell-dashboard-ask #'read-string "Address or pairing link of the other machine: " (alist-get 'address t3-shell-access--typed)))))
         (code (unless (t3-shell--pairing-url-has-credential-p address)
                 (when (string-empty-p address) (user-error "Enter the other machine's address"))
                 (t3-shell-dashboard-ask #'read-passwd "Pairing code from that machine: ")))
         (access (or (t3-shell-dashboard-ask #'t3-shell-requests--read-access nil) (user-error "Choose an access level")))
         (target (t3-shell-access--target address)))
    (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Link %s with %s access? " (or target "that machine")
                                                        (cdr (assoc access t3-shell-requests-access-levels))))
      (t3-shell-dashboard-call
       "machine-link" `((address . ,address) (access . ,access) ,@(when code `((code . ,code))))
       (lambda (result)
         (setf (alist-get 'address t3-shell-access--typed) nil)
         (message "Linked %s" (alist-get 'label result))
         (t3-shell-dashboard-reread))
       (lambda ()
         ;; Without the code: it may be used up, and is a password.
         (setf (alist-get 'address t3-shell-access--typed) target)
         (t3-shell-dashboard-reread))
       90))))

(defun t3-shell-access--pair (machine)
  "Connect Emacs to MACHINE with a code that this server gets from it."
  (t3-shell-dashboard-call
   "machine-pair" `((id . ,(alist-get 'id machine)))
   (lambda (result)
     (let ((label (alist-get 'label result)) (url (t3-shell-string (alist-get 'url result))) (view (current-buffer)))
       (if-let* ((code (t3-shell-string (alist-get 'code result))))
           (t3-shell-pair url code label
                          (lambda (_ failure)
                            (if failure (message "T3: Could not pair with %s: %s" label failure)
                              (message "Connected to %s" label)
                              (when (buffer-live-p view) (with-current-buffer view (t3-shell-dashboard-reread))))))
         (message "%s  Pair with a code from %s instead: M-x t3-shell-pair%s" (alist-get 'text result) label (if url (format ", at %s" url) "")))))
   nil 90))

;;;; The mode

(defun t3-shell-access--choices ()
  "What `t3-shell-actions' offers here."
  `(("Create a pairing link" t3-shell-access-create-link)
    ,@(when (get-text-property (point) 't3-shell-access) '(("Revoke, connect or unlink this" t3-shell-access-act)))
    ("Sign out all other clients" t3-shell-access-revoke-others)
    ,@(when (t3-shell-truthy (alist-get 'canLink t3-shell-access--result)) '(("Link another machine to this server" t3-shell-access-link-machine)))))

(defvar-keymap t3-shell-access-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "RET" #'t3-shell-access-act
  "c" #'t3-shell-access-create-link
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)

(define-derived-mode t3-shell-access-mode special-mode "T3 Access"
  "Clients, pairing links and linked machines of one T3 server.

\\{t3-shell-access-mode-map}"
  (t3-shell-wrap-lines)
  (setq-local t3-shell-dashboard-row-property 't3-shell-access
              t3-shell-dashboard-choices-function #'t3-shell-access--choices))
(t3-shell--evil-panel-keys t3-shell-access-mode-map "RET" "c")

;;;###autoload
(defun t3-shell-access (env)
  "Show who can connect to ENV, the current buffer's server, and change it.
Create pairing links, revoke clients and link other machines.  With a prefix
argument, choose the server."
  (interactive (list (t3-shell-read-context-environment "Access to: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Access" #'t3-shell-access-mode #'t3-shell-access--refresh)
  (t3-shell-access--refresh))

(provide 't3-shell-access)
;;; t3-shell-access.el ends here
