;;; t3-shell-ssh-unit.el --- T3 servers on SSH hosts -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-ssh-unit.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)
(require 't3-shell)
(require 't3-shell-ssh)
(require 't3-shell-connections)
(require 't3-shell-tools)
(require 't3-shell-file)

(defvar t3-ssh-test--requests nil "Requests so far, newest first, as (METHOD PARAMS CALLBACK TIMEOUT).")
(defvar t3-ssh-test--messages nil "What the user was told, newest first.")

(defmacro t3-ssh-test--with (&rest body)
  "Run BODY without servers and with a helper that only notes requests.
Its `helper-info' answers at once."
  (declare (indent 0))
  `(let ((t3-shell--environments (make-hash-table :test #'equal)) (t3-shell-servers nil)
         (t3-shell-client-state-functions nil) (t3-ssh-test--requests nil) (t3-ssh-test--messages nil))
     (cl-letf (((symbol-function 't3-shell--start-helper) (lambda (&rest _) 'running))
               ((symbol-function 't3-shell--stop-helper) #'ignore)
               ((symbol-function 't3-shell--schedule-reconnect) #'ignore)
               ((symbol-function 't3-shell--continue-later) (lambda (function &rest args) (apply function args)))
               ((symbol-function 'message) (lambda (format &rest args)
                                             (when format (push (apply #'format format args) t3-ssh-test--messages))))
               ((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback timeout)
                  (if (equal method "helper-info")
                      (funcall callback '((helperCapabilities . ((renewablePairing . t) (sshHosts . t)))) nil)
                    (push (list method params callback timeout) t3-ssh-test--requests)))))
       ,@body)))

(defun t3-ssh-test--answer (env result &optional failure code)
  "Answer the newest request, made for ENV."
  (setf (t3-shell-env-last-error-code env) code)
  (funcall (nth 2 (car t3-ssh-test--requests)) result failure))

(ert-deftest t3-shell-ssh-address-is-a-server-address ()
  (should (equal "ssh://build-box" (t3-shell--ssh-address "ssh://build-box/")))
  (should (equal "ssh://Me@Box.example:2222" (t3-shell--ssh-address "ssh://Me@Box.example:2222")))
  (should (equal "ssh://[fe80::1]" (t3-shell--ssh-address "ssh://[fe80::1]")))
  (dolist (bad '("ssh://" "ssh://-oProxyCommand=x" "ssh://-l@host" "ssh://host/path" "ssh://a b" "https://host" nil))
    (should-not (t3-shell--ssh-address bad)))
  (let ((env (t3-shell-env--make :url "ssh://localhost:2222")))
    ;; The port may lead to a virtual machine, whose files are not here.
    (should-not (t3-shell-env-local-p env))
    (should (equal "localhost:2222" (t3-shell-env-label env)))
    (should (t3-shell--http-allowed-p (t3-shell-env-url env)))))

(ert-deftest t3-shell-ssh-connects-by-host-name ()
  (t3-ssh-test--with
    (t3-shell-connect-ssh "build-box")
    (let ((env (t3-shell-env-by-url "ssh://build-box")) (request (car t3-ssh-test--requests)))
      (should (equal "connect" (car request)))
      (should (equal "ssh://build-box" (alist-get 'url (nth 1 request))))
      ;; Nothing is installed or paired anew unless the user said so.
      (should-not (or (alist-get 'install (nth 1 request)) (alist-get 'pair (nth 1 request))))
      (should (> (t3-shell--request-seconds env "connect" nil) 600))
      (t3-ssh-test--answer env '((environmentId . "e1") (webOrigin . "http://127.0.0.1:50123")))
      (should (equal "e1" (t3-shell-env-id env)))
      (should (string-search "(:url \"ssh://build-box\")" (car t3-ssh-test--messages)))
      ;; Its pages come from the forwarded port, and it is named by its host.
      (should (t3-shell-file--valid-asset-url-p env "http://127.0.0.1:50123/api/assets/x"))
      (should-not (t3-shell-file--valid-asset-url-p env "http://127.0.0.1:3773/api/assets/x"))
      (should (equal "ssh://build-box [e1]" (t3-shell-file--host-identity env "e1"))))
    (should-error (t3-shell-connect-ssh "-oProxyCommand=x") :type 'user-error)))

(ert-deftest t3-shell-ssh-configured-host-needs-only-its-address ()
  (t3-ssh-test--with
    (setq t3-shell-servers '((:url "ssh://me@build-box:2222" :name "box" :client-label "desk")))
    (should (eq 'pairing (t3-shell--server-auth-mode (car t3-shell-servers))))
    (t3-shell-connect-configured)
    (should (equal "desk" (alist-get 'clientLabel (nth 1 (car t3-ssh-test--requests)))))
    (let ((env (t3-shell-env-by-url "ssh://me@build-box:2222")))
      (should (equal "box" (t3-shell-env-label env)))
      ;; At startup nobody is asked to install anything.
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (ert-fail "Asked at startup"))))
        (t3-ssh-test--answer env nil "T3 Code is not installed on build-box." "ssh_not_installed"))
      (should-not (t3-shell-env-wanted env))
      (should (string-search "not installed on build-box" (car t3-ssh-test--messages))))))

(ert-deftest t3-shell-ssh-installs-only-after-a-question ()
  (t3-ssh-test--with
    (t3-shell-connect-ssh "build-box")
    (let ((env (t3-shell-env-by-url "ssh://build-box")) asked answer)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (setq asked prompt) answer)))
        (t3-ssh-test--answer env nil "T3 Code is not installed on build-box." "ssh_not_installed")
        (should (string-search "Download" asked))
        (should (= 1 (length t3-ssh-test--requests)))
        (setq answer t)
        (t3-shell-connect-ssh "build-box")
        (t3-ssh-test--answer env nil "T3 Code is not installed on build-box." "ssh_not_installed")
        (should (eq t (alist-get 'install (nth 1 (car t3-ssh-test--requests)))))
        ;; The permission was for that attempt.
        (t3-ssh-test--answer env nil "SSH could not reach build-box: connection reset.")
        (t3-shell-reconnect-now env)
        (should-not (alist-get 'install (nth 1 (car t3-ssh-test--requests))))))))

(ert-deftest t3-shell-ssh-refused-login-is-not-retried ()
  (t3-ssh-test--with
    (let (retried)
      (cl-letf (((symbol-function 't3-shell--schedule-reconnect) (lambda (_) (setq retried t))))
        (t3-shell-connect-ssh "build-box")
        (let ((env (t3-shell-env-by-url "ssh://build-box")))
          (t3-ssh-test--answer env nil "build-box did not accept a key." "ssh_sign_in")
          (should-not (or retried (t3-shell-env-wanted env)))
          (should (= 1 (seq-count (lambda (text) (string-search "did not accept" text)) t3-ssh-test--messages)))
          ;; A host that is away is tried again.
          (t3-shell-connect-ssh "build-box")
          (t3-ssh-test--answer env nil "SSH could not reach build-box: connection refused.")
          (should retried))))))

(ert-deftest t3-shell-ssh-old-helper-is-named ()
  (t3-ssh-test--with
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (_env _method _params &optional callback _timeout)
                 (funcall callback '((helperCapabilities . ((renewablePairing . t)))) nil))))
      (t3-shell-connect-ssh "build-box")
      (should (seq-some (lambda (text) (string-search "t3-shell-install-helper" text)) t3-ssh-test--messages)))))

(ert-deftest t3-shell-ssh-pairs-anew-without-a-code ()
  (t3-ssh-test--with
    (cl-letf (((symbol-function 'read-passwd) (lambda (&rest _) (ert-fail "Asked for a secret"))))
      (let ((env (t3-shell-env--make :url "ssh://build-box" :auth-mode 'pairing :auth-failed 're-pair)))
        (puthash "ssh://build-box" env t3-shell--environments)
        (should (equal "Needs pairing" (t3-shell-connections--state "ssh://build-box")))
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Pair")))
          (t3-shell-connections--act "ssh://build-box"))
        (should (equal '("connect" t) (list (caar t3-ssh-test--requests) (alist-get 'pair (nth 1 (car t3-ssh-test--requests))))))))))

(ert-deftest t3-shell-ssh-rows-of-the-connections-page ()
  (t3-ssh-test--with
    (setq t3-shell-servers '((:url "ssh://build-box")))
    (with-temp-buffer
      (t3-shell-connections--insert)
      (should (string-search "build-box · Offline" (buffer-string)))
      (goto-char (point-min)) (search-forward "Connect over SSH…")
      (let (called)
        (cl-letf (((symbol-function 't3-shell-connect-ssh) (lambda (&rest _) (interactive) (setq called t))))
          (t3-shell-connections--act (car (get-text-property (pos-bol) 't3-shell-connection-row))))
        (should called)))))

(ert-deftest t3-shell-ssh-stops-the-server-after-a-question ()
  (t3-ssh-test--with
    (let ((env (t3-shell-env--make :url "ssh://build-box" :auth-mode 'pairing :id "e" :state 'connected :wanted t)) asked)
      (puthash "ssh://build-box" env t3-shell--environments)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (setq asked prompt) nil)))
        (t3-shell-ssh-stop-server env)
        (should (string-search "every agent" asked))
        (should-not t3-ssh-test--requests))
      (cl-letf (((symbol-function 'yes-or-no-p) #'always)
                ((symbol-function 'completing-read) (lambda (_ choices &rest _)
                                                      (should (member "Stop T3 on the host" choices)) "Stop T3 on the host")))
        (t3-shell-connections--act "ssh://build-box")
        ;; A server that is not ours goes on, and so does the connection.
        (t3-ssh-test--answer env nil "T3 Shell did not start the server that runs there.")
        (should (t3-shell-env-wanted env))
        (t3-shell-ssh-stop-server env)
        (should (equal '("ssh-stop" ((url . "ssh://build-box"))) (seq-take (car t3-ssh-test--requests) 2)))
        (t3-ssh-test--answer env nil)
        (should-not (t3-shell-env-wanted env))
        (should (eq 'disconnected (t3-shell-env-state env)))))))

(ert-deftest t3-shell-ssh-pages-of-the-host-open-through-a-forwarded-port ()
  (t3-ssh-test--with
    (let* ((env (t3-shell-env--make :url "ssh://build-box" :id "e" :state 'connected)) opened
           (session (t3-shell-session--make :env env :env-id "e" :thread-id "th" :projection '((thread (worktreePath . "/w"))))))
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Asked for an address")))
                ((symbol-function 'browse-url-default-browser) (lambda (url &rest _) (push url opened)))
                ((symbol-function 'browse-url) (lambda (url &rest _) (push url opened))))
        (t3-shell-tools--open-preview session "http://localhost:5173/app")
        (should (equal '("ssh-forward" ((url . "ssh://build-box") (page . "http://localhost:5173/app"))) (seq-take (car t3-ssh-test--requests) 2)))
        (t3-ssh-test--answer env '((url . "http://localhost:50124/app")))
        (should (equal '("http://localhost:50124/app") opened))
        ;; So does a link in a thread; any other page opens as it is.
        (t3-shell-file-follow-remote "http://127.0.0.1:8000/" env "e" "th" "/w")
        (should (equal "http://127.0.0.1:8000/" (alist-get 'page (nth 1 (car t3-ssh-test--requests)))))
        (t3-shell-file-follow-remote "https://example.org/" env "e" "th" "/w")
        (should (equal "https://example.org/" (car opened)))))))

(ert-deftest t3-shell-ssh-offers-the-configured-hosts ()
  (let* ((home (make-temp-file "t3-ssh-home" t)) (process-environment (cons (concat "HOME=" home) process-environment))
         (t3-shell-servers '((:url "ssh://me@known") (:url "https://web.example"))))
    (unwind-protect
        (progn
          (make-directory (expand-file-name ".ssh" home))
          (write-region "Host build-box\n  HostName 10.0.0.9\nHost *.lan\n  User me\n" nil (expand-file-name ".ssh/config" home) nil 'silent)
          (should (equal '("me@known" "build-box") (t3-shell-ssh--hosts))))
      (delete-directory home t))))

(ert-deftest t3-shell-ssh-stop-leaves-a-changed-connection-alone ()
  (t3-ssh-test--with
    (let ((env (t3-shell-env--make :url "ssh://build-box" :auth-mode 'pairing :id "e" :state 'connected :wanted t :process 'one)))
      (puthash "ssh://build-box" env t3-shell--environments)
      ;; Disconnected, or connected to another server, while the question was open.
      (dolist (change (list (lambda () (t3-shell--go-offline env)) (lambda () (setf (t3-shell-env-id env) "other"))))
        (setf (t3-shell-env-id env) "e" (t3-shell-env-state env) 'connected (t3-shell-env-wanted env) t)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (funcall change) t)))
          (let ((wanted (progn (should-error (t3-shell-ssh-stop-server env) :type 'user-error) (t3-shell-env-wanted env))))
            (should-not t3-ssh-test--requests)
            (should (eq wanted (eq 'connected (t3-shell-env-state env)))))))
      ;; The user disconnects before the answer: the helper is gone when its requests fail.
      (setf (t3-shell-env-id env) "e")
      (cl-letf (((symbol-function 'yes-or-no-p) #'always)) (t3-shell-ssh-stop-server env))
      (setf (t3-shell-env-process env) nil)
      (t3-ssh-test--answer env nil "The T3 helper stopped")
      (should-not (t3-shell-env-wanted env)))))

(ert-deftest t3-shell-ssh-preview-refuses-an-address-with-credentials ()
  (t3-ssh-test--with
    (let* ((env (t3-shell-env--make :url "ssh://build-box" :id "e" :state 'connected))
           (session (t3-shell-session--make :env env :env-id "e" :thread-id "th" :projection '((thread (worktreePath . "/w"))))))
      (dolist (address '("http://user:secret@localhost:5173/" "http://localhost:5173/a b"))
        (should-error (t3-shell-tools--open-preview session address) :type 'user-error))
      (should-not t3-ssh-test--requests))))

(provide 't3-shell-ssh-unit)
;;; t3-shell-ssh-unit.el ends here
