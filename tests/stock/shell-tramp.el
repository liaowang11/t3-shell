;;; shell-tramp.el --- T3 Shell with a checkout reached through TRAMP -*- lexical-binding: t; -*-
;; The local server counts as another host here.  Its files come through TRAMP's own sh handler, with
;; /bin/sh in place of an SSH login, so nothing leaves the machine.  For a real login, set T3_TEST_TRAMP
;; to a prefix such as "/ssh:HOST:", where HOST sees the fixture under the same path.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 'tramp)
(require 't3-shell-tools)
(require 't3-shell-sidebar)

(add-to-list 'tramp-methods '("mock" (tramp-login-program "/bin/sh") (tramp-login-args (("-i")))
                              (tramp-remote-shell "/bin/sh") (tramp-remote-shell-args ("-c"))
                              (tramp-connection-timeout 10)))
(setq tramp-verbose 1)
(advice-add 't3-shell-env-local-p :override #'ignore)
(setq t3-shell-remote-file-name-function
      (lambda (_env workspace path) (concat (or (getenv "T3_TEST_TRAMP") "/mock:localhost:") (expand-file-name path workspace))))

(defconst t3-tramp-stock--lexical
  '(file-remote-p expand-file-name file-name-as-directory file-name-directory file-name-nondirectory
    directory-file-name substitute-in-file-name abbreviate-file-name file-name-completion)
  "File operations that do not ask the host.")

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect)) (root (getenv "T3_TEST_TRAMP_APP"))
          (shell (t3-shell-new env (t3-shell-test-project env root) nil t))
          (session (t3-shell-test-session shell)) file)
     (t3-shell-test-type shell "hello")
     (t3-shell-test-wait "the reply" (lambda () (t3-shell-test-text shell "READY-DONE")) 90)

     (write-region "one\ntwo\nthree\n" nil (expand-file-name "notes with space.txt" root) nil 'silent)
     (switch-to-buffer shell)
     (t3-shell--follow-source-link "notes%20with%20space.txt:2" env (t3-shell-env-id env)
                                   (t3-shell-session-thread-id session) session)
     (setq file (window-buffer))
     (with-current-buffer file
       (unless (and buffer-file-name (file-remote-p buffer-file-name)) (error "Opened %S" buffer-file-name))
       (unless (= 2 (line-number-at-pos (window-point))) (error "Line %d" (line-number-at-pos (window-point)))))
     (princ "A file link opened over TRAMP at its line.\n")

     (with-current-buffer file (t3-shell-send-region (point-min) (point-max) "about this" shell))
     (t3-shell-test-wait "the region" (lambda () (t3-shell-test-text shell "about this")) 30)
     (unless (t3-shell-test-text shell "notes with space.txt") (error "The prompt does not name the file"))
     (when (or (t3-shell-test-text shell "/mock:") (t3-shell-test-text shell "/ssh:")) (error "The prompt has a TRAMP name"))
     (t3-shell-test-wait "the turn's end" (lambda () (eq 'done (t3-shell-test-status shell))) 60)
     (princ "Its region went to the agent under the name the agent knows.\n")

     (let* ((explicit-shell-file-name "/bin/sh") (t3-shell-terminal-backend 'shell)
            (terminal (with-current-buffer shell (t3-shell-terminal))))
       (with-current-buffer terminal
         (unless (file-remote-p default-directory) (error "The shell is in %s" default-directory))
         (goto-char (point-max))
         (insert "echo here=${PWD##*/}-$((1+1))")
         (comint-send-input))
       (t3-shell-test-wait "the shell" (lambda () (t3-shell-test-text terminal "here=tramp-app-2")) 30)
       (unless (eq terminal (with-current-buffer shell (t3-shell-terminal))) (error "Opened a second shell")))
     (princ "A shell ran in the checkout.\n")

     (cl-letf (((symbol-function 'yes-or-no-p) #'always))
       (let ((output (t3-shell-tools--run-script session '((name . "Show") (command . "echo root=$T3CODE_PROJECT_ROOT; ls")))))
         (t3-shell-test-wait "the script" (lambda () (t3-shell-test-text output "finished")) 30)
         (unless (t3-shell-test-text output "README.md") (error "It ran elsewhere"))
         (with-current-buffer output
           (goto-char (point-min))
           (unless (re-search-forward "^root=/.*tramp-app$" nil t) (error "No T3CODE_PROJECT_ROOT: %s" (buffer-string))))))
     (princ "A project script ran there with its variables.\n")

     ;; A host that does not answer must not freeze what only draws.
     (let (asked)
       (cl-letf* ((handler (symbol-function 'tramp-file-name-handler))
                  ((symbol-function 'tramp-file-name-handler)
                   (lambda (operation &rest args)
                     (unless (memq operation t3-tramp-stock--lexical) (push operation asked))
                     (apply handler operation args))))
         (with-current-buffer shell (t3-shell-rerender))
         (t3-shell-sidebar)
         (accept-process-output nil 1))
       (when asked (error "Drawing asked the host for %S" asked)))
     (princ "Drawing never asked the host.\nPASS shell-tramp\n"))))
