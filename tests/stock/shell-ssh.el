;;; shell-ssh.el --- T3 Shell reaches a stock server over SSH -*- lexical-binding: t; -*-
;; Goes through: a host without T3, which is left alone after "no"; starting the installed T3,
;; pairing and a turn there; a dropped tunnel; a page of the host; stopping the server.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-ssh)

(defvar t3-ssh-stock--dir (getenv "T3_TEST_SSH_DIR"))
(defvar t3-ssh-stock--url "ssh://build-box")

(defun t3-ssh-stock--home (path) (expand-file-name path (expand-file-name "home" t3-ssh-stock--dir)))

(defun t3-ssh-stock--tunnel ()
  "The process id of the ssh that forwards a port, or nil once it has ended."
  (let ((file (expand-file-name "tunnel" t3-ssh-stock--dir)))
    (when (file-exists-p file)
      (let ((pid (with-temp-buffer (insert-file-contents file) (string-to-number (buffer-string)))))
        (and (zerop (signal-process pid 0)) pid)))))

(defun t3-ssh-stock--answers-p ()
  "Non-nil while the host's own port accepts connections."
  (ignore-errors
    (delete-process (open-network-stream "t3-ssh-probe" nil "127.0.0.1" (string-to-number (getenv "T3_TEST_SSH_PORT")))) t))

(t3-shell-test-run
 (lambda ()
   (setenv "PATH" (concat (getenv "T3_TEST_SSH_BIN") ":" (getenv "PATH")))
   (setenv "FAKE_SSH_DIR" t3-ssh-stock--dir)
   (let* ((t3-shell-auth-directory (expand-file-name "ssh-auth" (getenv "FIXTURE")))
          (t3-shell-reconnect-delays '(1)) (t3-shell-servers nil) env asked)
     ;; A host without T3 stays as it was after a "no".
     (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (setq asked prompt) nil)))
       (t3-shell-connect-ssh "build-box")
       (t3-shell-test-wait "the question" (lambda () asked)))
     (unless (string-search "not installed on build-box" asked) (error "Asked %S" asked))
     (when (file-exists-p (t3-ssh-stock--home ".t3/ssh-launch")) (error "Something was installed without a yes"))
     (princ "A host without T3 is asked about and left alone.\n")

     (rename-file (expand-file-name "host-t3" (getenv "FIXTURE")) (t3-ssh-stock--home "bin/t3"))
     (rename-file (expand-file-name "launch-record" (getenv "FIXTURE")) (t3-ssh-stock--home ".t3/ssh-launch"))
     (t3-shell-connect-ssh "build-box")
     (setq env (t3-shell-env-by-url t3-ssh-stock--url))
     (t3-shell-test-wait "the connection" (lambda () (eq 'connected (t3-shell-env-state env))) 120)
     (unless (t3-ssh-stock--answers-p) (error "The server does not run where the scenario expects it"))
     (when (t3-shell-env-local-p env) (error "The host's files count as local"))
     (princ "T3 was started on the host, and paired with.\n")

     (let* ((app (t3-ssh-stock--home "app"))
            (project (alist-get 'id (t3-shell-request-sync env "project-add" `((workspaceRoot . ,app) (title . "app")) 30)))
            (shell (progn (t3-shell-test-wait "the project" (lambda () (t3-shell-projects env)))
                          (t3-shell-new env project nil t))))
       (t3-shell-test-type shell "Say something")
       (t3-shell-test-wait "the reply" (lambda () (t3-shell-test-text shell "HOST-REPLY")))
       (princ "A thread runs on the host.\n")

       ;; The connection comes back by itself, with the pairing it has.
       (let ((tunnel (t3-ssh-stock--tunnel)))
         (signal-process tunnel 'SIGKILL)
         (t3-shell-test-wait "the lost connection" (lambda () (not (eq 'connected (t3-shell-env-state env)))))
         (t3-shell-test-wait "the new connection" (lambda () (eq 'connected (t3-shell-env-state env))) 60)
         (when (equal tunnel (t3-ssh-stock--tunnel)) (error "No new tunnel"))
         (t3-shell-test-type shell "Once more")
         (t3-shell-test-wait "the second reply" (lambda () (= 2 (t3-shell-test-count shell "HOST-REPLY")))))
       (princ "A dropped tunnel was opened again.\n"))

     ;; A page that the host serves to itself opens through a port of this machine.
     (let (opened (page (format "http://localhost:%s/" (getenv "T3_TEST_SSH_PORT"))))
       (cl-letf (((symbol-function 'browse-url-default-browser) (lambda (url &rest _) (setq opened url))))
         (t3-shell-ssh-browse env page)
         (t3-shell-test-wait "the page's address" (lambda () opened)))
       (when (equal opened page) (error "The page was not forwarded"))
       (with-current-buffer (let ((url-proxy-services nil)) (url-retrieve-synchronously opened t t 10))
         (unless (string-match-p "\\`HTTP/1.1 200" (buffer-string)) (error "The forwarded page does not answer"))))
     (princ "A page of the host opens through a forwarded port.\n")

     ;; The server goes on without the connection, and is stopped on request.
     (t3-shell-disconnect env)
     (t3-shell-test-wait "the end of the tunnel" (lambda () (not (t3-ssh-stock--tunnel))))
     (unless (t3-ssh-stock--answers-p) (error "Disconnecting stopped the server"))
     (t3-shell-connect-ssh "build-box")
     (t3-shell-test-wait "the third connection" (lambda () (eq 'connected (t3-shell-env-state env))) 60)
     (cl-letf (((symbol-function 'yes-or-no-p) #'always)) (t3-shell-ssh-stop-server env))
     (t3-shell-test-wait "the server's end" (lambda () (not (or (t3-ssh-stock--answers-p) (t3-shell-env-wanted env)))))
     (princ "The server outlives the connection and stops on request.\nPASS\n"))))
