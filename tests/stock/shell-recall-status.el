;;; shell-recall-status.el --- T3 Shell program status: blocked and error reports against stock T3 -*- lexical-binding: t; -*-
;; `t3-shell-program-status-mode' writes OSC 7501 reports to a terminal frame on a pty this
;; scenario holds (as Rex would see them); the scenario decodes what Emacs wrote.
(eval-and-compile (load (expand-file-name "shell-recall-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-program-status)

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_STATUS")))
          (pty (t3-recall-test-open-pty)))
     (unwind-protect
         (progn
           (unless (t3-shell-program-status--rex-terminal-p (frame-terminal (car pty))) (error "The pty is not a Rex terminal"))
           (t3-shell-program-status-mode 1)
           ;; Blocked: a permission request on an approval-required thread.
           (let* ((asker (t3-recall-test-launch env project "STATUS ask please" '(:runtime-mode "approval-required")))
                  (slug (t3-shell-program-status--segment (t3-shell-session-thread-id (t3-shell-test-session asker)))))
             (t3-shell-test-wait "blocked" (lambda () (eq 'blocked (t3-shell-test-status asker))) 90)
             (t3-shell-test-wait "the blocked report"
                                 (lambda () (t3-recall-test-report-p '(state . "blocked") `(id . ,slug) '(kind . "permission")))
                                 10)
             (t3-stock-snap "01-blocked" :path (t3-shell-test-web-path asker) :waitText "STATUS ask please")
             (princ (format "Permission request reported %S.\n" (car (last (t3-recall-test-reports-of slug)))))
             ;; Allowing it moves the record back to working, then done.
             (with-current-buffer asker (t3-shell-jump-to-request))
             (t3-shell-test-key asker "y")
             (t3-shell-test-wait "the asked turn" (lambda () (and (t3-shell-test-text asker "ASKED-DONE") (eq 'done (t3-shell-test-status asker)))) 90)
             (t3-shell-test-wait "the done report" (lambda () (t3-recall-test-report-p '(state . "done") `(id . ,slug) '(msg . "ASKED-DONE"))) 10)
             (let ((states (mapcar #'car (t3-recall-test-reports-of slug))))
               (unless (member "working" (member "blocked" states)) (error "No working report after the answer: %S" states))
               (princ (format "Asker's reports: %S\n" (t3-recall-test-reports-of slug)))))
           ;; Error: the provider refuses the turn; the report carries T3's error text.
           (let* ((failer (t3-recall-test-launch env project "STATUS fail please"))
                  (slug (t3-shell-program-status--segment (t3-shell-session-thread-id (t3-shell-test-session failer)))))
             (t3-shell-test-wait "failed" (lambda () (memq (t3-shell-test-status failer) '(failed limited))) 120)
             (t3-shell-test-wait "the error report" (lambda () (t3-recall-test-report-p '(state . "error") `(id . ,slug))) 10)
             (let ((report (t3-recall-test-report-p '(state . "error") `(id . ,slug)))
                   (last-error (t3-shell-string (alist-get 'lastError (t3-shell-row env (t3-shell-session-thread-id (t3-shell-test-session failer)))))))
               (unless (and last-error (equal last-error (alist-get 'msg report)))
                 (error "The error report's message %S is not T3's lastError %S" (alist-get 'msg report) last-error))
               (princ (format "Provider failure reported error with %S.\n" (alist-get 'msg report))))
             (t3-stock-snap "02-error" :path (t3-shell-test-web-path failer) :waitText "STATUS fail please")
             ;; Showing the failed shell acknowledges the error.
             (switch-to-buffer failer)
             (run-hook-with-args 'window-buffer-change-functions (selected-window))
             (t3-shell-test-wait "the acknowledgement"
                                 (lambda () (equal "idle" (car (car (last (t3-recall-test-reports-of slug)))))) 10)
             (princ "Showing the failed shell reported idle.\n"))
           (princ "PASS shell-recall-status\n"))
       (t3-shell-program-status-mode -1)
       (t3-recall-test-close-pty pty)))))
