;;; shell-terminal.el --- T3 Shell's server terminal against stock T3 -*- lexical-binding: t; -*-
;; The PTY, its history and its end are the server's.  To draw with Ghostel, set T3_TEST_GHOSTEL to its
;; directory and T3_TEST_GHOSTEL_MODULE to its module's; without it, a stand-in inserts the bytes as text.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-tools)

(defvar-local t3-terminal-stock--send nil "Sends bytes to the server terminal of this buffer.")

(if-let* ((dir (getenv "T3_TEST_GHOSTEL")))
    (progn (add-to-list 'load-path dir)
           (defvar ghostel-module-directory)
           (defvar ghostel-module-auto-install)
           (setq ghostel-module-directory (or (getenv "T3_TEST_GHOSTEL_MODULE") dir) ghostel-module-auto-install nil)
           (require 'ghostel)
           (advice-add 'ghostel-make-terminal :after
                       (lambda (buffer &rest args)
                         (with-current-buffer buffer (setq t3-terminal-stock--send (plist-get args :send))))))
  (provide 'ghostel)
  (defalias 'ghostel--new #'ignore)
  (defalias 'ghostel-window-size (lambda () '(100 . 30)))
  (defalias 'ghostel-set-size #'ignore)
  (defalias 'ghostel-end-terminal #'ignore)
  (defalias 'ghostel-make-terminal
    (lambda (buffer &rest args)
      (with-current-buffer buffer
        (kill-all-local-variables)
        (let ((inhibit-read-only t)) (erase-buffer))
        (setq t3-terminal-stock--send (plist-get args :send)))
      buffer))
  (defalias 'ghostel-write-output
    (lambda (bytes &optional _no-reply)
      (goto-char (point-max))
      (insert (replace-regexp-in-string "\e\\[[?0-9;]*[a-zA-Z]\\|\r" "" (decode-coding-string bytes 'utf-8))))))

(defun t3-terminal-stock--state (buffer) (buffer-local-value 't3-shell-terminal--state buffer))

(defun t3-terminal-stock--type (buffer text)
  (with-current-buffer buffer (funcall t3-terminal-stock--send (concat text "\r"))))

(defun t3-terminal-stock--buffers ()
  (seq-filter #'t3-terminal-stock--state (buffer-list)))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (or (cdr (t3-shell-project-for-directory (getenv "T3_TEST_TERMINAL_APP") env)) (error "Bootstrap project missing")))
          (shell (t3-shell-new env (alist-get 'id project) nil t))
          ;; It stays in a window: Ghostel draws only what is shown.
          (open (lambda () (with-current-buffer shell (t3-shell-terminal))))
          (running (lambda (buffer) (equal "running" (t3-shell-terminal--state-status (t3-terminal-stock--state buffer)))))
          (ended (lambda (buffer) (t3-shell-terminal--state-ended (t3-terminal-stock--state buffer))))
          terminal)
     (t3-shell-test-type shell "hello")
     (t3-shell-test-wait "the reply" (lambda () (t3-shell-test-text shell "READY-DONE")) 90)
     (setq terminal (funcall open))
     (let ((answers (lambda (label sum)
                      ;; The sum is in the output only, never in the typed line.
                      (t3-shell-test-wait (concat label ": running") (lambda () (funcall running terminal)) 30)
                      ;; Type at the prompt, as a person does.  (On an overloaded Mac T3 now and then reports a new
                      ;; shell as exited before that; opening it again starts another.)
                      (t3-shell-test-wait (concat label ": prompt")
                                          (lambda () (string-match-p "\\$[ \n]*\\'" (with-current-buffer terminal (buffer-string)))) 30)
                      (t3-terminal-stock--type terminal (format "echo sum=$((%d+1)) in ${PWD##*/}" (1- sum)))
                      (t3-shell-test-wait (concat label ": output")
                                          (lambda () (t3-shell-test-text terminal (format "sum=%d in terminal-app" sum))) 30)))
           (again (lambda ()
                    (unless (eq terminal (funcall open)) (error "Opened another buffer"))
                    (unless (= 1 (length (t3-terminal-stock--buffers))) (error "Left a dead terminal behind")))))
       (funcall answers "first" 42)
       (princ "The server's terminal ran a command in the thread's checkout.\n")
       ;; A new buffer on a terminal that still runs shows what it printed before.
       (let ((kill-buffer-query-functions nil)) (kill-buffer terminal))
       (setq terminal (funcall open))
       (t3-shell-test-wait "the history" (lambda () (t3-shell-test-text terminal "sum=42 in terminal-app")) 30)
       (funcall answers "attached again" 43)
       (princ "Killing the buffer left it running; opening it again showed its history.\n")
       (t3-terminal-stock--type terminal "exit")
       (t3-shell-test-wait "the exit" (lambda () (funcall ended terminal)) 30)
       (funcall again)
       (funcall answers "after exit" 44)
       (princ "After exit, the same buffer got a new shell.\n")
       (cl-letf (((symbol-function 'yes-or-no-p) #'always))
         (with-current-buffer terminal (t3-shell-terminal-close)))
       (t3-shell-test-wait "the close" (lambda () (funcall ended terminal)) 30)
       (accept-process-output nil 1)
       (funcall again)
       (funcall answers "after close" 45)
       (princ "After closing it, too.\n"))
     (princ "PASS shell-terminal\n"))))
