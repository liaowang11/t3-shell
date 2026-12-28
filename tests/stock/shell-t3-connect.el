;;; shell-t3-connect.el --- A machine from T3 Connect, paired with one code -*- lexical-binding: t; -*-
;; The sign-in server and the relay are fakes; the machine they name is the scenario's stock server.
;; Sign in from T3 Connections, pair the machine with one code, find it paired in a later Emacs, sign out.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-connections)

(defun t3-shell-test-json (file)
  (with-temp-buffer (insert-file-contents file) (json-parse-buffer :object-type 'alist)))

(t3-shell-test-run
 (lambda ()
   (let* ((url (getenv "T3_TEST_URL")) (settings (t3-shell-test-json (getenv "T3_TEST_CONNECT_SETTINGS")))
          (descriptor (with-current-buffer (url-retrieve-synchronously (concat url "/.well-known/t3/environment") t t 20)
                        (goto-char url-http-end-of-headers) (json-parse-buffer :object-type 'alist)))
          (t3-shell-auth-directory (expand-file-name "shell-auth/" (getenv "FIXTURE")))
          (t3-shell-servers nil) (t3-shell-reconnect-delays '(1))
          (t3-shell-t3-connect-client-id (alist-get 'clientId settings))
          (t3-shell-t3-connect-issuer (alist-get 'issuer settings))
          (t3-shell-t3-connect-relay-url (alist-get 'relayUrl settings))
          (page (progn (t3-shell-connections) (get-buffer "*T3 Connections*")))
          (codes 0)
          (press (lambda (text key)
                   (with-current-buffer page
                     (goto-char (point-min)) (search-forward text) (beginning-of-line)
                     (call-interactively (key-binding (kbd key)))))))
     (with-temp-file (getenv "T3_TEST_MACHINES")
       (insert (json-serialize `[((id . ,(alist-get 'environmentId descriptor)) (label . "Desk upstairs") (url . ,url))])))
     (when (t3-shell-test-text page "T3 Connect") (error "Signed out, the page speaks of T3 Connect"))

     (with-current-buffer page (call-interactively (key-binding "s")))
     (t3-shell-test-wait "the code" (lambda () (t3-shell-test-text page "Enter WDJB-MJHT at ")) 20)
     (t3-shell-test-wait "the machine" (lambda () (t3-shell-test-text page "Desk upstairs · Needs a pairing code")) 20)
     (unless (t3-shell-test-text page "T3 Connect · ana@example.invalid") (error "The page does not say who signed in"))

     (cl-letf (((symbol-function 'read-passwd)
                (lambda (&rest _) (cl-incf codes) (alist-get 'credential (t3-shell-test-json (getenv "T3_TEST_CODE_FILE"))))))
       (funcall press "Desk upstairs" "RET")
       (t3-shell-test-wait "the paired machine" (lambda () (t3-shell-test-text page "Desk upstairs · Ready")) 40))
     (unless (= codes 1) (error "Asked for %d codes" codes))
     (unless (= 1 (t3-shell-test-count page "Desk upstairs")) (error "The paired machine is shown twice"))
     (t3-shell-request-sync (t3-shell-env-by-url url) "projects" nil 20)

     ;; A later Emacs knows the pairing, though no server is configured.
     (t3-shell-disconnect (t3-shell-env-by-url url))
     (clrhash t3-shell--environments)
     (with-current-buffer page (revert-buffer))
     (t3-shell-test-wait "the pairing found again" (lambda () (t3-shell-test-text page "Desk upstairs · Paired")) 20)
     (cl-letf (((symbol-function 'read-passwd) (lambda (&rest _) (error "Asked for a second code"))))
       (funcall press "Desk upstairs" "RET"))
     (t3-shell-test-wait "connected without a code" (lambda () (t3-shell-test-text page "Desk upstairs · Ready")) 40)

     (t3-shell-t3-connect-sign-out)
     (t3-shell-test-wait "signed out" (lambda () (not (t3-shell-t3-connect--signed-in-p))) 20)
     (when (t3-shell-test-text page "T3 Connect") (error "Signed out, the page still speaks of T3 Connect"))
     (unless (t3-shell-test-text page "Desk upstairs · Ready") (error "Signing out ended the paired connection"))
     (princ "PASS shell-t3-connect\n"))))
