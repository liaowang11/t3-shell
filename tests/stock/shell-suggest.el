;;; shell-suggest.el --- The suggested next prompt against stock T3 -*- lexical-binding: t; -*-
;; Run with: tests/stock/run.sh shell-suggest [PORT]

(load (expand-file-name "shell-lib.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_SUGGEST")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t))
          (offered (lambda () (with-current-buffer shell (t3-shell-suggest-text))))
          (turns (lambda ()
                   (cl-count "completed" (alist-get 'runs (t3-shell-session-projection (t3-shell-test-session shell)))
                             :key (lambda (run) (alist-get 'status run)) :test #'equal))))
     ;; Claude makes no suggestion in the first turns of a conversation.
     (dotimes (i 3)
       (t3-shell-test-type shell (format "Turn %d" (1+ i)))
       (t3-shell-test-wait (format "turn %d" (1+ i)) (lambda () (= (1+ i) (funcall turns))) 90))
     (t3-shell-test-wait "the suggestion" (lambda () (equal "run the unit tests" (funcall offered))) 60)
     (t3-stock-snap "01-suggestion")
     (with-current-buffer shell
       (goto-char (point-max))
       (cl-assert (equal "" (t3-shell--input)))
       (call-interactively (key-binding (kbd "M-n")))
       (cl-assert (equal "run the unit tests" (t3-shell--input)))
       (cl-assert (not (funcall offered))))
     (princ "T3 suggested the next prompt; M-n put it in the prompt without sending it.\n")
     (with-current-buffer shell (t3-shell-return))
     (t3-shell-test-wait "its turn" (lambda () (= 4 (funcall turns))) 90)
     (princ "It was sent like any prompt.\n"))))
