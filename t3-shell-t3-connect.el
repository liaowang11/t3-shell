;;; t3-shell-t3-connect.el --- The machines of a T3 Connect account -*- lexical-binding: t; -*-

;;; Commentary:
;; Sign in to T3 Connect with a code, and list the account's machines in
;; `t3-shell-connections'.  The tokens stay in the helper and in a private
;; file; Emacs only learns who signed in and which machines there are.
;; T3 Connect does not let this kind of sign-in open a machine, so each one
;; is paired once with a code, at the address that T3 Connect knows.

;;; Code:

(require 'cl-lib)
(require 'map)
(require 'text-property-search)
(require 't3-shell-client)

(declare-function t3-shell-connections "t3-shell-connections" ())
(declare-function t3-shell-connections--draw "t3-shell-connections" ())
(declare-function t3-shell-connections--urls "t3-shell-connections" ())

(defcustom t3-shell-t3-connect-client-id nil
  "OAuth client id with which to sign in to T3 Connect, or nil for none.
T3 has not agreed yet that other clients may use its own ids, so there is no
default.  See https://github.com/pingdotgg/t3code/discussions/67603."
  :type '(choice (const :tag "None" nil) string) :group 't3-shell)

(defcustom t3-shell-t3-connect-issuer "https://clerk.t3.codes"
  "Address of the server that signs you in to T3 Connect."
  :type 'string :group 't3-shell)

(defcustom t3-shell-t3-connect-relay-url "https://relay.t3.codes"
  "Address of the T3 Connect relay, which knows your machines."
  :type 'string :group 't3-shell)

(defvar t3-shell-t3-connect--state nil
  "What is known of the account, as a plist; nil when signed out.
:identity, :sign-in and :machines are the last answer, :problem says why there
is no newer one, and :busy is the request that awaits one.  :sign-in tells one
sign-in from the next, also those of another Emacs.  :code is a sign-in under
way, or t until its code is there.  :leaving means that a sign-out is under way.")

(defvar t3-shell-t3-connect--generation 0
  "Counts the sign-ins and sign-outs: an answer from before one is dropped.")

(defvar t3-shell-t3-connect--env nil
  "Holds the helper that talks to T3 Connect.  It is no T3 server.")

(defun t3-shell-t3-connect--put (&rest plist)
  "Record PLIST and draw the page again."
  (while plist
    (setq t3-shell-t3-connect--state (plist-put t3-shell-t3-connect--state (pop plist) (pop plist))))
  (t3-shell-connections--draw))

(defun t3-shell-t3-connect--signed-in-p ()
  "Whether a sign-in is saved.  Its file is not read here."
  (file-exists-p (expand-file-name "t3-connect.json" t3-shell-auth-directory)))

(defun t3-shell-t3-connect--account ()
  "What changes when another sign-in than the one on the page counts."
  (list t3-shell-t3-connect--generation (plist-get t3-shell-t3-connect--state :sign-in)))

(defun t3-shell-t3-connect--check-account (account)
  "Refuse an answer given while ACCOUNT was on the page and another is now."
  (unless (equal account (t3-shell-t3-connect--account))
    (user-error "The T3 Connect account changed meanwhile.  Look at the list again")))

(defun t3-shell-t3-connect--request (method params callback &optional timeout)
  "Ask the helper for METHOD with PARAMS and the settings.
CALLBACK gets (RESULT FAILURE CODE), unless a sign-in or sign-out came since.
The helper runs only while something is asked."
  (let* ((env (or t3-shell-t3-connect--env
                  (setq t3-shell-t3-connect--env (t3-shell-env--make :url "T3 Connect" :name "T3 Connect"))))
         (generation t3-shell-t3-connect--generation)
         (finish (lambda (result failure)
                   (let ((code (t3-shell-env-last-error-code env)))
                     (setf (t3-shell-env-last-error-code env) nil)
                     (unwind-protect
                         (when (= generation t3-shell-t3-connect--generation) (funcall callback result failure code))
                       (when (zerop (hash-table-count (t3-shell-env-pending env))) (t3-shell--stop-helper env))))))
         (send (lambda ()
                 (t3-shell-request env (concat "t3-connect-" method)
                                   `((issuer . ,t3-shell-t3-connect-issuer) (relayUrl . ,t3-shell-t3-connect-relay-url)
                                     (clientId . ,(or t3-shell-t3-connect-client-id ""))
                                     (authDir . ,(expand-file-name t3-shell-auth-directory)) ,@params)
                                   finish timeout)))
         (start (condition-case err
                    (t3-shell--start-helper env (lambda (_process failure)
                                                  ;; The wait for a new helper has marked it as connecting.
                                                  (setf (t3-shell-env-state env) 'disconnected
                                                        (t3-shell-env-handshake-in-flight env) nil)
                                                  ;; A sign-in or list dropped meanwhile is not worth asking; a sign-out
                                                  ;; still has a file to delete.
                                                  (if (or failure (not (or (= generation t3-shell-t3-connect--generation)
                                                                           (equal method "sign-out"))))
                                                      (funcall finish nil failure)
                                                    (funcall send))))
                  (error (funcall finish nil (t3-shell--helper-start-failure err)) 'failed))))
    (unless (memq start '(updating failed)) (funcall send))))

(defun t3-shell-t3-connect-refresh ()
  "Ask T3 Connect again for the machines of the account, when signed in.
Another Emacs may have signed out: then forget them.  A sign-in under way
asks once it is done."
  (unless (or (t3-shell-t3-connect--signed-in-p) (plist-get t3-shell-t3-connect--state :leaving))
    (setq t3-shell-t3-connect--state (when-let* ((code (plist-get t3-shell-t3-connect--state :code))) (list :code code)))
    (t3-shell-connections--draw))
  (when (and (t3-shell-t3-connect--signed-in-p)
             (not (seq-some (lambda (key) (plist-get t3-shell-t3-connect--state key)) '(:busy :leaving :code))))
    (let ((request (list 'machines)))
      (t3-shell-t3-connect--put :busy request)
      (t3-shell-t3-connect--request
       "machines" `((servers . ,(vconcat (t3-shell-connections--urls))))
       (lambda (result failure code)
         (cond
          ;; The page was cleared since, as the sign-in is gone.
          ((not (eq request (plist-get t3-shell-t3-connect--state :busy))))
          ((not failure)
           (t3-shell-t3-connect--put :busy nil :problem nil :identity (alist-get 'identity result)
                                     :sign-in (alist-get 'signIn result) :machines (alist-get 'machines result)))
          ((equal code "signed-out")
           (setq t3-shell-t3-connect--state nil)
           (t3-shell-connections--draw)
           (message "%s" failure))
          (t (when (equal code "other-settings") (t3-shell-t3-connect--put :machines nil :identity nil :sign-in nil))
             (t3-shell-t3-connect--put :busy nil :problem failure))))))))

;;;; Signing in and out

(defun t3-shell-t3-connect--say-code (code)
  "Say where to enter CODE."
  (message "T3 Connect: enter %s at %s.  RET on the T3 Connect line opens the page or cancels"
           (alist-get 'userCode code) (alist-get 'page code)))

;;;###autoload
(defun t3-shell-t3-connect-sign-in ()
  "Sign in to T3 Connect to see your machines in `t3-shell-connections'.
That page then shows a code and the address to enter it at, in a browser on
any device.  RET on the T3 Connect line opens the address, copies the code or
cancels.  You need `t3-shell-t3-connect-client-id'."
  (interactive)
  (unless (t3-shell-string (string-trim (or t3-shell-t3-connect-client-id "")))
    (user-error "T3 Connect sign-in needs a client id that T3 has agreed to; see https://github.com/pingdotgg/t3code/discussions/67603"))
  (let ((code (plist-get t3-shell-t3-connect--state :code)) (account (t3-shell-t3-connect--account)))
    (when (and (not code) (t3-shell-t3-connect--signed-in-p) (called-interactively-p 'interactive))
      (unless (y-or-n-p "You are signed in to T3 Connect.  Sign in again? ") (user-error "Cancelled"))
      (t3-shell-t3-connect--check-account account))
    (if (consp code) (t3-shell-t3-connect--say-code code)
      (unless code
        (cl-incf t3-shell-t3-connect--generation)
        (t3-shell-t3-connect--put :busy nil :leaving nil :code t)
        (t3-shell-t3-connect--request "sign-in" nil #'t3-shell-t3-connect--wait)))
    (t3-shell-connections)
    (t3-shell-t3-connect--goto)))

(defun t3-shell-t3-connect--wait (code failure _)
  "Show CODE and wait until it was entered, or say FAILURE."
  (if failure (t3-shell-t3-connect--not-signed-in failure)
    (t3-shell-t3-connect--put :code code)
    (t3-shell-t3-connect--say-code code)
    (t3-shell-t3-connect--request
     "wait" nil
     (lambda (result failure _)
       (if failure (t3-shell-t3-connect--not-signed-in failure)
         ;; Nothing that was asked with an earlier sign-in counts now.
         (cl-incf t3-shell-t3-connect--generation)
         (setq t3-shell-t3-connect--state (list :sign-in (alist-get 'signIn result)))
         (message "Signed in to T3 Connect%s" (if-let* ((who (t3-shell-string (alist-get 'identity result)))) (concat " as " who) ""))
         (t3-shell-t3-connect-refresh)))
     (+ 60 (alist-get 'expiresIn code)))))

(defun t3-shell-t3-connect--not-signed-in (failure)
  "End the sign-in under way, for FAILURE."
  (t3-shell-t3-connect--end-code)
  (message "T3: %s" failure))

(defun t3-shell-t3-connect--end-code ()
  "Forget the sign-in under way; one from before it still holds."
  (if (or (plist-get t3-shell-t3-connect--state :identity) (plist-get t3-shell-t3-connect--state :machines))
      (t3-shell-t3-connect--put :code nil :busy nil)
    (setq t3-shell-t3-connect--state nil)
    (t3-shell-t3-connect-refresh)))

(defun t3-shell-t3-connect-cancel-sign-in ()
  "Stop the sign-in to T3 Connect that is under way."
  (interactive)
  (unless (plist-get t3-shell-t3-connect--state :code) (user-error "No sign-in to T3 Connect is under way"))
  (cl-incf t3-shell-t3-connect--generation)
  (t3-shell-t3-connect--end-code)
  (t3-shell-t3-connect--request "cancel" nil #'ignore)
  (message "Cancelled the sign-in to T3 Connect"))

;;;###autoload
(defun t3-shell-t3-connect-sign-out ()
  "Sign out of T3 Connect and delete the saved sign-in.
Machines you paired stay paired."
  (interactive)
  (unless (or t3-shell-t3-connect--state (t3-shell-t3-connect--signed-in-p)) (user-error "You are not signed in to T3 Connect"))
  (let ((account (t3-shell-t3-connect--account)))
    (when (or (not (called-interactively-p 'interactive)) (y-or-n-p "Sign out of T3 Connect?  Machines you paired stay paired. "))
      (t3-shell-t3-connect--check-account account)
      (cl-incf t3-shell-t3-connect--generation)
      (setq t3-shell-t3-connect--state (list :leaving t))
      (t3-shell-connections--draw)
      (t3-shell-t3-connect--request
       ;; Another Emacs may have signed in since: the helper leaves that sign-in alone.
       "sign-out" (when-let* ((sign-in (cadr account))) `((signIn . ,sign-in)))
       (lambda (_ failure _)
         (setq t3-shell-t3-connect--state nil)
         (message (if failure "T3: Could not sign out of T3 Connect: %s" "Signed out of T3 Connect") failure)
         (if failure (t3-shell-t3-connect-refresh) (t3-shell-connections--draw)))))))

;;;; Its part of the page

(defun t3-shell-t3-connect--machines ()
  "The machines that are not among the servers above them already."
  (let ((urls (t3-shell-connections--urls)))
    (seq-remove (lambda (machine)
                  (or (member (alist-get 'url machine) urls) (member (alist-get 'server machine) urls)
                      (t3-shell-env-by-id (alist-get 'id machine))))
                (plist-get t3-shell-t3-connect--state :machines))))

(defun t3-shell-t3-connect--label (machine)
  "The name of MACHINE, with its address or id when another has that name."
  (let ((label (t3-shell--one-line (alist-get 'label machine))) (url (alist-get 'url machine)))
    (cl-flet ((shared-p (key value)
                (cdr (seq-filter (lambda (other) (equal value (funcall key other))) (plist-get t3-shell-t3-connect--state :machines)))))
      (if (not (shared-p (lambda (other) (t3-shell--one-line (alist-get 'label other))) label)) label
        (format "%s (%s)" label
                (if (and url (not (shared-p (lambda (other) (alist-get 'url other)) url))) url
                  (t3-shell--one-line (alist-get 'id machine))))))))

(defun t3-shell-t3-connect--line (id text hint)
  "Insert the row ID with TEXT, and HINT when RET does something there."
  (insert (propertize (concat text (and hint (format "  [RET %s]" hint)) "\n")
                      't3-shell-connection-row (list :t3-connect id) 'mouse-face 'highlight)))

(defun t3-shell-t3-connect--insert ()
  "Insert the account and its machines, or nothing when signed out."
  (when (and t3-shell-t3-connect--state (not (plist-get t3-shell-t3-connect--state :leaving)))
    (pcase-let (((map :identity :machines :problem :busy :code) t3-shell-t3-connect--state))
      (insert "\n")
      (t3-shell-t3-connect--line
       'account
       (concat (propertize "T3 Connect" 'face 'bold)
               (when (t3-shell-string identity) (concat " · " identity))
               (cond ((consp code) (concat " · Enter " (propertize (t3-shell--one-line (alist-get 'userCode code)) 'face 'bold)
                                           " at " (t3-shell--one-line (alist-get 'page code))))
                     (code " · Asking for a code…")
                     (problem (concat (if machines " · Old list: " " · ") problem))
                     ((and busy (not machines)) " · Loading")))
       (if code "opens or cancels" "actions"))
      (dolist (machine (t3-shell-t3-connect--machines))
        (let ((paired (t3-shell-truthy (alist-get 'paired machine))) (url (alist-get 'url machine)))
          (t3-shell-t3-connect--line
           (alist-get 'id machine)
           (format "  %s · %s" (t3-shell-t3-connect--label machine)
                   (cond (paired "Paired") (url "Needs a pairing code") (t "No HTTPS address")))
           (cond (paired "connects") (url "pairs")))))
      (unless (or machines problem busy code) (insert "  No machine is linked to this account\n")))))

(defun t3-shell-t3-connect--goto ()
  "Go to the line of the account."
  (goto-char (point-min))
  (when-let* ((match (text-property-search-forward 't3-shell-connection-row '(:t3-connect account) t)))
    (goto-char (prop-match-beginning match))))

(defun t3-shell-t3-connect--act (id)
  "Do what RET does on the row ID: the account, or a machine."
  (if (eq id 'account) (t3-shell-t3-connect--act-on-account)
    (let* ((account (t3-shell-t3-connect--account))
           (find (lambda () (seq-find (lambda (machine) (equal id (alist-get 'id machine))) (plist-get t3-shell-t3-connect--state :machines))))
           (machine (funcall find))
           (label (t3-shell--one-line (or (alist-get 'label machine) (user-error "This machine is gone"))))
           (url (or (alist-get 'url machine) (user-error "T3 Connect gives no HTTPS address for %s" label))))
      (if (t3-shell-truthy (alist-get 'paired machine)) (t3-shell--connect-paired url label)
        (let ((code (read-passwd (format "One-time pairing code from %s: " (t3-shell-t3-connect--label machine)))))
          (unless (and (equal account (t3-shell-t3-connect--account)) (equal url (alist-get 'url (funcall find))))
            (user-error "The T3 Connect account or this machine changed.  Look at the list again"))
          (t3-shell-pair url code label))))))

(defun t3-shell-t3-connect--act-on-account ()
  "Choose what to do with the account or the sign-in under way."
  (let* ((code (plist-get t3-shell-t3-connect--state :code)) (account (t3-shell-t3-connect--account))
         (choice (completing-read "T3 Connect: " (cond ((consp code) '("Open the page" "Copy code" "Cancel sign-in"))
                                                       (code '("Cancel sign-in"))
                                                       (t '("Refresh" "Sign in again" "Sign out")))
                                  nil t))
         (now (plist-get t3-shell-t3-connect--state :code)))
    ;; The code may have run out, or come, while the menu was open.
    (unless (and (= (car account) t3-shell-t3-connect--generation) (or (eq code now) (and (eq code t) now)))
      (user-error "The sign-in to T3 Connect changed meanwhile.  Choose again"))
    ;; Refresh is for whatever account there is.
    (when (member choice '("Sign in again" "Sign out")) (t3-shell-t3-connect--check-account account))
    (pcase choice
      ("Open the page" (browse-url (alist-get 'link code)))
      ("Copy code" (kill-new (alist-get 'userCode code)) (message "Copied the code"))
      ("Cancel sign-in" (t3-shell-t3-connect-cancel-sign-in))
      ("Refresh" (t3-shell-t3-connect-refresh))
      ("Sign in again" (t3-shell-t3-connect-sign-in))
      ("Sign out" (call-interactively #'t3-shell-t3-connect-sign-out)))))

(provide 't3-shell-t3-connect)
;;; t3-shell-t3-connect.el ends here
