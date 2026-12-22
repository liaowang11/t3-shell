;;; shell-limit.el --- Usage-limit notice against stock T3 -*- lexical-binding: t; -*-
;; Run with: tests/stock/run.sh shell-limit [PORT]

(load (expand-file-name "shell-lib.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_LIMIT")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t))
          (row (lambda () (t3-shell-session-row (t3-shell-test-session shell))))
          (press (lambda (label)
                   (with-current-buffer shell
                     (goto-char (point-min))
                     (search-forward label)
                     (goto-char (1+ (match-beginning 0)))
                     (t3-shell-return)))))
     (t3-shell-test-type shell "LIMIT hit")
     (t3-shell-test-wait "the limit" (lambda () (eq 'limited (t3-shell-test-status shell))) 90)
     (t3-shell-test-wait "its notice" (lambda () (t3-shell-test-text shell "Usage limit reached · resets ")) 20)
     (t3-stock-snap "01-limit")
     (funcall press "[ Resume at reset ]")
     (t3-shell-test-wait "auto-resume" (lambda () (t3-shell-test-text shell "[ Cancel auto-resume ]")) 20)
     (t3-shell-test-wait "the server's record"
                         (lambda () (eq t (t3-shell-get (funcall row) 'limitRecovery 'autoResume))) 20)
     (funcall press "[ Snooze until reset ]")
     (t3-shell-test-wait "the snooze" (lambda () (equal "snoozed" (alist-get 'shelf (funcall row)))) 20)
     (t3-shell-test-wait "both arranged" (lambda () (t3-shell-test-text shell "[ Wake now ]")) 20)
     (t3-stock-snap "02-arranged")
     (funcall press "[ Wake now ]")
     (t3-shell-test-wait "the wake" (lambda () (not (equal "snoozed" (alist-get 'shelf (funcall row))))) 20)
     (funcall press "[ Cancel auto-resume ]")
     (t3-shell-test-wait "the cancel" (lambda () (t3-shell-test-text shell "[ Resume at reset ]")) 20)
     (princ "A usage limit offered resume and snooze; both were set and undone on the server.\n")
     ;; The next answered turn clears the notice.  The limit rule would match the history too.
     (write-region "{ \"default\": \"LIMIT-REPLY from the scripted model.\", \"rules\": [] }\n" nil
                   (getenv "T3_TEST_FAKE_ANTHROPIC_SCRIPT") nil 'silent)
     (t3-shell-test-type shell "Carry on")
     (t3-shell-test-wait "the next reply" (lambda () (t3-shell-test-text shell "LIMIT-REPLY")) 90)
     (t3-shell-test-wait "no notice" (lambda () (not (t3-shell-test-text shell "Usage limit reached · resets"))) 20)
     (princ "The notice left once a turn ran.\n"))))
