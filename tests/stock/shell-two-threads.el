;;; shell-two-threads.el --- T3 Shell: two live shells, approval, Markdown -*- lexical-binding: t; -*-
;; Drives the new T3 Shell UI (t3-shell.el), not the old transcript, against stock T3.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(t3-shell-test-run
 (lambda ()
   (let* ((root (getenv "T3_TEST_SHELL_APP"))
          (env (t3-shell-test-connect)))
     (let* ((project (or (cdr (t3-shell-project-for-directory root env)) (error "Bootstrap project missing")))
            (project-id (alist-get 'id project))
            (a (t3-shell-new env project-id '(:runtime-mode "approval-required") t)))
       (unless (t3-shell-test-text a "New T3 thread") (error "Draft shell did not show its intro"))
       (t3-stock-snap "01-new-shell")
       ;; Launch A: the first prompt creates the thread; the fake asks for a Bash call.
       (t3-shell-test-type a "ALPHA write the file")
       (t3-shell-test-wait "thread A to launch" (lambda () (t3-shell-session-thread-id (buffer-local-value 't3-shell--session a))))
       (t3-shell-test-wait "the permission box" (lambda () (t3-shell-test-text a "Tool Permission")) 90)
       (with-current-buffer a
         (let ((session t3-shell--session))
           (unless (eq (t3-shell-session-status session) 'blocked)
             (t3-shell-test-wait "blocked status" (lambda () (eq (t3-shell-session-status session) 'blocked)) 20))))
       (princ "Launched a draft shell; T3 asked for permission inside the shell.\n")
       (t3-stock-snap "02-permission" :path (t3-shell-test-web-path a) :waitText "ALPHA write the file")
       ;; Allow with the box's own key binding.
       (with-current-buffer a
         (t3-shell-jump-to-request)
         (let ((command (lookup-key (get-text-property (point) 'keymap) (kbd "y"))))
           (unless (commandp command) (error "The permission box has no y binding"))
           (call-interactively command)))
       (t3-shell-test-wait "ALPHA-DONE" (lambda () (t3-shell-test-text a "ALPHA-DONE")) 90)
       (unless (file-exists-p (expand-file-name "alpha-written" (with-current-buffer a (t3-shell--directory t3-shell--session))))
         (error "The approved command did not run"))
       (when (t3-shell-test-text a "ALPHA-DONE: wrote `alpha") (error "Inline code markup was not hidden"))
       (princ "Allowed the command with y; it ran and the reply rendered.\n")
       ;; Open B while A stays open, and check B renders Markdown.
       (let ((b (t3-shell-new env project-id nil t)))
         (t3-shell-test-type b "BETA explain the code")
         (t3-shell-test-wait "BETA-DONE" (lambda () (t3-shell-test-text b "BETA-DONE")) 90)
         (dolist (needle '("┌" "│ add  │ src/math.ts │" "•"))
           (unless (t3-shell-test-text b needle) (error "Markdown render missing %S" needle)))
         (dolist (raw '("**add**" "## Summary" "| --- |" "```"))
           (when (t3-shell-test-text b raw) (error "Raw Markdown %S shown" raw)))
         (princ "A second shell rendered headings, tables, code and lists without Markdown markup.\n")
         ;; Stock's Copy code and Copy table.
         (with-current-buffer b
           (goto-char (point-min)) (search-forward "add(2, 3)")
           (call-interactively (key-binding (kbd "C-c M-c")))
           (unless (equal "add(2, 3); // 5" (car kill-ring)) (error "Copy code gave %S" (car kill-ring)))
           (goto-char (point-min)) (search-forward "src/math.ts │")
           (call-interactively (key-binding (kbd "C-c M-c")))
           (unless (string-prefix-p "| Name | File | Lines |\n| --- | --- | --- |\n| add | src/math.ts | 1-3 |" (car kill-ring))
             (error "Copy table gave %S" (car kill-ring))))
         (princ "C-c M-c copied the code block and the table as Markdown.\n")
         (t3-stock-snap "03-markdown" :path (t3-shell-test-web-path b) :waitText "BETA-DONE")
         ;; Both subscriptions are live: a follow-up in A still streams into A.
         (t3-shell-test-type a "ALPHA again please")
         (t3-shell-test-wait "ALPHA-AGAIN-DONE" (lambda () (t3-shell-test-text a "ALPHA-AGAIN-DONE")) 90)
         (when (t3-shell-test-text b "ALPHA-AGAIN-DONE") (error "A's reply leaked into B"))
         (princ "A follow-up in the first shell streamed while the second stayed open.\n")
         ;; Fragments: the Bash call folds; RET on its header expands it to show the command.
         (with-current-buffer a
           ;; A finished turn folds its work under "Worked for".
           (t3-shell-test-open-folds a "t:")
           (goto-char (point-min))
           ;; Several tool calls fold under one activity header; expand it to reach each call.
           (when-let* ((group (text-property-search-forward 't3-shell-fold nil (lambda (_ v) (and v (string-prefix-p "g:" v))))))
             (goto-char (prop-match-beginning group))
             (unless (string-match-p "Ran" (buffer-substring (point) (line-end-position))) (error "Activity header lacks a summary"))
             (t3-shell-ui-toggle))
           (goto-char (point-min))
           (let ((pos (and (search-forward "Command  printf shell" nil t)
                           (progn (goto-char (line-beginning-position))
                                  (text-property-search-forward 't3-shell-fold nil (lambda (_ v) (and v (string-prefix-p "i:" v))))))))
             (unless pos (princ (buffer-substring-no-properties (point-min) (point-max))) (error "No tool fragment in A"))
             (goto-char (prop-match-beginning pos))
             (when (t3-shell-test-text a "$ printf shell") (error "Tool fragment was not folded by default"))
             (t3-shell-ui-toggle)
             (unless (t3-shell-test-text a "$ printf shell")
               (princ (buffer-substring-no-properties (point-min) (point-max)))
               (dolist (row (alist-get 'visibleTurnItems (t3-shell-session-projection t3-shell--session)))
                 (let ((item (alist-get 'item row)))
                   (princ (format "ITEM %s %s %s %S\n" (alist-get 'type item) (alist-get 'status item) (alist-get 'id item)
                                  (truncate-string-to-width (format "%S" (or (alist-get 'input item) (alist-get 'text item))) 120)))))
               (error "Expanding the fragment did not show the command"))))
         (princ "Tool calls fold into fragments that RET expands.\n")
         ;; Rows: both threads are known with derived status, without opening anything else.
         (t3-shell-test-wait "rows to settle"
                             (lambda () (let ((sa (buffer-local-value 't3-shell--session a))
                                              (sb (buffer-local-value 't3-shell--session b)))
                                          (and (eq (t3-shell-session-status sa) 'done)
                                               (eq (t3-shell-session-status sb) 'done))))
                             30)
         (switch-to-buffer a)
         (t3-stock-snap "04-fragment" :path (t3-shell-test-web-path a))
         ;; Killing B drops only B's subscription; A keeps working.
         (let ((b-id (t3-shell-session-thread-id (buffer-local-value 't3-shell--session b))))
           (kill-buffer b)
           (t3-shell-test-type a "ALPHA again once more")
           (t3-shell-test-wait "A after closing B"
                               (lambda () (with-current-buffer a
                                            (save-excursion (goto-char (point-max))
                                                            (let ((n 0)) (while (search-backward "ALPHA-AGAIN-DONE" nil t) (cl-incf n)) (>= n 2)))))
                               90)
           (when (t3-shell-find-session env b-id) (error "Killed shell kept its session")))
         (princ "Closing one shell left the other live.\n")
         (princ "PASS shell-two-threads\n"))))))
