;;; shell-output.el --- T3 Shell: follow a running command's output (stock's output panel) -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_OUTPUT_ROOT")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t))
          output partial)
     (t3-shell-test-type shell "output: stream")
     (t3-shell-test-wait "the running command" (lambda () (t3-shell-test-text shell "out-step%s")) 60)
     (with-current-buffer shell
       (goto-char (point-min))
       (search-forward "out-step%s")
       (setq output (save-window-excursion (call-interactively (key-binding (kbd "C-c C-u"))))))
     (unless (buffer-live-p output) (error "C-c C-u opened no output buffer"))
     ;; While the command runs, the buffer shows the lines printed so far.
     (t3-shell-test-wait "partial output"
                         (lambda () (with-current-buffer output
                                      (and (equal header-line-format " Command running")
                                           (t3-shell-test-text output "out-step")
                                           (not (t3-shell-test-text output "out-after"))
                                           (setq partial (buffer-string)))))
                         30)
     ;; C-c C-u again shows the same buffer. Asked while the command runs: once
     ;; the turn ends its row folds into "Worked for".
     (with-current-buffer shell
       (goto-char (point-min))
       (search-forward "out-step%s")
       (unless (eq output (save-window-excursion (call-interactively (key-binding (kbd "C-c C-u")))))
         (error "A second C-c C-u opened another buffer")))
     (with-current-buffer output (goto-char (point-max)))
     (display-buffer output)
     (t3-stock-snap "01-running")
     (t3-shell-test-wait "finished output"
                         (lambda () (with-current-buffer output
                                      (and (equal header-line-format " Command finished")
                                           (t3-shell-test-text output "out-step6\nout-after"))))
                         30)
     (princ (format "C-c C-u followed the command: %d line(s) while running, then all output and \"Command finished\".\n"
                    (length (split-string partial "\n" t))))
     (t3-stock-snap "02-finished")
     ;; Killing the buffer ends the subscription.
     (kill-buffer output)
     (when (> (hash-table-count t3-shell-output--views) 0) (error "The subscription outlived its buffer"))
     (t3-shell-test-wait "OUTPUT-DONE" (lambda () (t3-shell-test-text shell "OUTPUT-DONE")) 60)
     ;; T3 streams the finished command without its output; opening it loads the output, in the
     ;; shell and in the reader, which show the same thread with folds of their own.
     (t3-shell-test-wait "the end of the turn" (lambda () (eq 'done (t3-shell-test-status shell))) 30)
     (dolist (reader '(nil t))
       (switch-to-buffer shell)
       (delete-other-windows)
       (when reader (t3-shell-viewport-toggle))
       (with-current-buffer (window-buffer)
         (goto-char (point-min))
         (dolist (row '("Worked for" "Command  "))
           (search-forward row)
           (goto-char (match-beginning 0))
           (call-interactively (key-binding (kbd "RET"))))
         (t3-shell-test-wait "the command's output in its fragment"
                             (lambda () (t3-shell-test-text (current-buffer) "out-step6\nout-after")) 20)
         (when (string-search "Loading" (buffer-string)) (error "It still says that it loads"))
         (t3-stock-snap (if reader "04-reader-loaded" "03-loaded"))))
     (princ "Opening the finished command loaded its output, in the shell and in the reader.\n")
     (princ "PASS shell-output\n"))))
