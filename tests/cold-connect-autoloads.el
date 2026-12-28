;;; cold-connect-autoloads.el --- Installed-package connect, before shell loads -*- lexical-binding: t; -*-

;; Run by scripts/check-elisp with the real generated package autoloads in a
;; fresh Emacs.  No network, credentials or helper process is needed.
(require 'ert)
(require 'cl-lib)
(defvar t3-shell-servers)

(ert-deftest t3-shell-cold-connect-first-uses-registered-project ()
  (should (autoloadp (symbol-function 't3-shell-connect)))
  (should (autoloadp (symbol-function 't3-shell)))
  (let* ((url "http://127.0.0.1:3773")
         (t3-shell-servers `((:url ,url :token ,(lambda () "fixture"))))
         (directory default-directory)
         methods project-reply)
    ;; Only load the transport library for the RPC stubs.  In particular do
    ;; not preload the session state hook before invoking the real command.
    (autoload-do-load (symbol-function 't3-shell-connect) 't3-shell-connect)
    (should-not (featurep 't3-shell-session))
    (cl-letf (((symbol-function 't3-shell--start-helper) #'ignore)
              ((symbol-function 'completing-read) (lambda (&rest _) url))
              ((symbol-function 't3-shell-request)
               (lambda (env method _params &optional cb _timeout)
                 (push method methods)
                 (pcase method
                   ("connect" (t3-shell--set-state env 'connected)
                    (funcall cb '((environmentId . "pn50")) nil))
                   ("projects" (setq project-reply cb))
                   ("threads" (funcall cb '((threads)) nil))
                   ("launch-options" (funcall cb nil nil))))))
      (call-interactively #'t3-shell-connect)
      (should (eq (t3-shell-env-state (t3-shell-env-by-url url)) 'connected))
      (should-not (t3-shell-env-handshake-in-flight (t3-shell-env-by-url url)))
      (should-not (featurep 't3-shell-session))
      (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell))
      (should project-reply)
      (should-not (t3-shell-buffers))
      ;; A repeated state announcement must not queue another initial refresh.
      (run-hook-with-args 't3-shell-client-state-functions (t3-shell-env-by-url url))
      (funcall project-reply `(((id . "pn-project") (workspaceRoot . ,directory))) nil)
      (sit-for 0.05)
      (let ((session (t3-shell-buffer-session (car (t3-shell-buffers)))))
        (should (eq (t3-shell-session-env session) (t3-shell-env-by-url url)))
        (should (equal "pn-project" (t3-shell-session-project-id session))))
      (dolist (method '("connect" "projects" "threads" "launch-options"))
        (should (= 1 (cl-count method methods :test #'equal)))))))

;; In another test, something may have loaded grep.el before.
(ert-deftest t3-shell-cold-search-in-a-checkout-here ()
  (require 't3-shell-files)
  (let* ((directory (file-name-as-directory (make-temp-file "t3-cold-search" t))) asked
         ;; Searching remembers the project.
         (project-list-file (expand-file-name "projects.eld" directory)) (project--list 'unset))
    (write-region "hello\n" nil (expand-file-name "a.txt" directory) nil 'silent)
    (unwind-protect
        (cl-letf (((symbol-function 't3-shell-files--checkout) #'ignore)
                  ((symbol-function 't3-shell-files--directory) (lambda (_) directory))
                  ((symbol-function 'read-from-minibuffer) (lambda (&rest _) (setq asked t) "nowhere")))
          (should (string-search "No matches" (cadr (should-error (t3-shell-search-files nil) :type 'user-error))))
          (should asked))
      (delete-directory directory t))))
