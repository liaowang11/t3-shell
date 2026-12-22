;;; shell-output.el --- T3 Shell: follow a running command's output (stock's output panel) -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-sidebar)
(require 't3-shell-switch)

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
     ;; A picture the agent read from a file, and one that a tool returned.
     (dolist (case `((,shell image "shot.png" "05-picture-read")
                     (,(t3-shell-new env project '(:runtime-mode "full-access"
                                                   :model-selection ((instanceId . "acpStub") (model . "stub-model")))
                                     t)
                      attachment "take_screenshot" "06-picture-returned")))
       (pcase-let ((`(,shell ,kind ,row ,snap) case))
         (switch-to-buffer shell)
         (delete-other-windows)
         (t3-shell-test-type shell "output: picture")
         (t3-shell-test-wait "PICTURE-DONE" (lambda () (t3-shell-test-text shell "PICTURE-DONE")) 60)
         (t3-shell-test-wait "the end of the turn" (lambda () (eq 'done (t3-shell-test-status shell))) 30)
         (with-current-buffer shell
           (goto-char (point-max))
           (search-backward "Worked for")
           (goto-char (line-beginning-position))
           (call-interactively (key-binding (kbd "RET")))
           (search-forward row)
           (goto-char (line-beginning-position))
           (call-interactively (key-binding (kbd "RET")))
           (t3-shell-test-wait "the picture" (lambda () (t3-shell-test-text shell "[image 1]")) 20)
           (goto-char (point-min))
           (search-forward "[image 1]")
           (let* ((at (match-beginning 0))
                  (figure (get-text-property at 't3-shell-figure))
                  (source (funcall (if (eq kind 'image) t3-shell-figures-image-source-function
                                     t3-shell-figures-attachment-source-function)
                                   (nth 1 figure)))
                  (file (make-temp-file "t3-shell-picture")) place)
             (unless (eq kind (car figure)) (error "%s shows %S" row figure))
             (funcall (cdr source) (lambda (found) (setq place (or found 'none))))
             (t3-shell-test-wait "the picture's place" (lambda () place) 20)
             (unwind-protect
                 (progn
                   (when (plist-get place :url) (call-process "curl" nil nil nil "-sf" "-o" file (plist-get place :url)))
                   (unless (equal (with-temp-buffer
                                    (set-buffer-multibyte nil)
                                    (insert-file-contents-literally (or (plist-get place :file) file))
                                    (buffer-substring 2 5))
                                  "PNG")
                     (error "No picture at %S" place)))
               (delete-file file))
             (when (display-graphic-p)
               (t3-shell-test-wait "the picture drawn" (lambda () (eq 'image (car-safe (get-text-property at 'display)))) 20)))
           (t3-stock-snap snap))))
     (princ (format "A picture that the agent read, and one that a tool returned, are %s.\n"
                    (if (display-graphic-p) "drawn" "named, and there to draw")))
     ;; A thread that works longer than `t3-shell-long-step-after' on one step shows for how
     ;; long, in the sidebar and the switcher, until the next step.
     (let* ((t3-shell-long-step-after 4) (session (t3-shell-test-session shell)) labels
            (label (lambda ()
                     (let ((label (t3-shell-sidebar-status-label (t3-shell-session-row session))))
                       (unless (equal label (car labels)) (push label labels))
                       label))))
       (switch-to-buffer shell)
       (delete-other-windows)
       (t3-shell-test-type shell "output: silent")
       (t3-shell-test-wait "the time of the step" (lambda () (equal "Working now" (funcall label))) 60)
       (with-current-buffer (save-window-excursion (t3-shell-sidebar) (current-buffer))
         (t3-shell-sidebar-render)
         (unless (t3-shell-test-text (current-buffer) "Working now") (error "The sidebar does not show it")))
       (unless (seq-some (lambda (target) (string-search "working now" (t3-shell-switch--annotate (t3-shell-switch--candidate target))))
                         (t3-shell-switch--targets))
         (error "The switcher does not show it"))
       (t3-shell-sidebar)
       (t3-stock-snap "07-long-step")
       (t3-shell-test-wait "SILENT-DONE" (lambda () (funcall label) (t3-shell-test-text shell "SILENT-DONE")) 60)
       (t3-shell-test-wait "the end of the turn" (lambda () (eq 'done (t3-shell-test-status shell))) 30)
       (unless (member "Working" labels) (error "It was never just working: %S" labels))
       (when (equal "Working now" (funcall label)) (error "Still working after the turn"))
       (princ (format "A thread in one long step showed it: %s.\n" (string-join (reverse (delq nil labels)) ", then "))))
     (princ "PASS shell-output\n"))))
