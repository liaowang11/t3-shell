;;; shell-second-client-lib.el --- A second T3 Shell client, run by scenarios in a child Emacs -*- lexical-binding: t; -*-
;; Not a scenario (run-all.sh skips -lib.el files).  A scenario runs it as
;;   emacs -Q --batch -L REPO -l tests/stock/shell-second-client-lib.el
;; with T3_SECOND_THREAD, T3_SECOND_TEXT and T3_SECOND_REPLY (and optionally T3_SECOND_TITLE) set:
;; it opens the thread on its own helper, sends TEXT, waits for REPLY, renames the thread to
;; TITLE, and exits 0.  The scenario's own environment variables name the server and token.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (thread (getenv "T3_SECOND_THREAD"))
          (reply (getenv "T3_SECOND_REPLY"))
          (shell (t3-shell-open-thread env thread t)))
     (t3-shell-test-wait "the thread to open" (lambda () (t3-shell-session-opened (t3-shell-test-session shell))) 60)
     (t3-shell-test-type shell (getenv "T3_SECOND_TEXT"))
     (t3-shell-test-wait reply (lambda () (t3-shell-test-text shell reply)) 120)
     (when-let* ((title (getenv "T3_SECOND_TITLE")))
       (t3-shell-request-sync env "thread-organize" `((threadId . ,thread) (action . "rename") (title . ,title)) 30))
     (princ "second client done\n"))))
