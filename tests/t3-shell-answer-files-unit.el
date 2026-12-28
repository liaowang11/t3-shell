;;; t3-shell-answer-files-unit.el --- Files with an answer -*- lexical-binding: t; -*-
(require 'cl-lib)
(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)

(defconst t3-shell-answer-files-test--questions
  '(((id . "where") (header . "Where") (question . "Where is it?") (options . (((label . "Here")) ((label . "There")))))
    ((id . "why") (header . "Why") (question . "Why there?") (options . (((label . "Light")) ((label . "Heat")))))))

(defmacro t3-shell-answer-files-test--with (questions &rest body)
  "Run BODY in a shell waiting on QUESTIONS, with \"map.txt\" staged.
CALLS collects (METHOD . PARAMS), and FAILURE is what each call answers with."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (file (make-temp-file "map" nil ".txt" "here"))
          (env (t3-shell-env--make :url "files" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (t3-shell--session-buffer session))
          calls failure)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback _timeout)
                  (push (cons method params) calls)
                  (when callback (funcall callback nil failure)))))
       (unwind-protect
           (with-current-buffer shell
             (setf (t3-shell-session-projection session)
                   `((thread . ((id . "t1") (title . "Unit")))
                     (runtimeRequests . (((id . "q1") (status . "pending") (kind . "user_input"))))
                     (visibleTurnItems . (((sourceItemId . "i1") (sourceThreadId . "t1")
                                           (item . ((id . "i1") (type . "user_input_request") (requestId . "q1")
                                                    (questions . ,,questions))))))))
             (t3-shell-attach-file file)
             (t3-shell-rerender)
             ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))
         (delete-file file)))))

(defun t3-shell-answer-files-test--sent (call id)
  "The names of the files CALL sends with the answer to question ID."
  (mapcar (lambda (file) (file-name-nondirectory (alist-get 'path file)))
          (append (alist-get id (alist-get 'files (cdr call))) nil)))

(ert-deftest t3-shell-answer-files-go-with-a-typed-answer ()
  (t3-shell-answer-files-test--with (list (car t3-shell-answer-files-test--questions))
    (let ((name (file-name-nondirectory file)))
      (should (string-match-p (concat (regexp-quote name) ".*goes with your answer") (buffer-string)))
      ;; A refusal keeps the text and the file.
      (setq failure "T3 said no")
      (t3-shell--set-input "On the map")
      (cl-letf (((symbol-function 'message) #'ignore)) (t3-shell-send-input))
      (should (equal "On the map" (t3-shell--input)))
      (should t3-shell-compose--files)
      (setq failure nil calls nil)
      (t3-shell-send-input)
      (let ((call (assoc "answer-questions" calls)))
        (should (equal '((where . "On the map")) (alist-get 'answers (cdr call))))
        (should (equal (list name) (t3-shell-answer-files-test--sent call 'where))))
      (should-not t3-shell-compose--files)
      (should-not (string-search "goes with your answer" (buffer-string))))))

(ert-deftest t3-shell-answer-files-go-with-a-chosen-option ()
  (t3-shell-answer-files-test--with (list (car t3-shell-answer-files-test--questions))
    (let ((name (file-name-nondirectory file)))
      (t3-shell-jump-to-request)
      (setq failure "T3 said no")
      (cl-letf (((symbol-function 'message) #'ignore)) (call-interactively (key-binding "2")))
      (should t3-shell-compose--files)
      (setq failure nil calls nil)
      (t3-shell-jump-to-request)
      (call-interactively (key-binding "2"))
      (should (equal '((where . "There")) (alist-get 'answers (cdar calls))))
      (should (equal (list name) (t3-shell-answer-files-test--sent (car calls) 'where)))
      (should-not t3-shell-compose--files))))

(ert-deftest t3-shell-answer-files-go-with-the-question-at-point ()
  (t3-shell-answer-files-test--with t3-shell-answer-files-test--questions
    (let ((name (file-name-nondirectory file)))
      (should (string-search "goes with the question at point" (buffer-string)))
      (setf (t3-shell-session-picks session) '(("q1" ("where" "Here") ("why" "Heat"))))
      (goto-char (point-min))
      (search-forward "Why there?")
      (goto-char (match-beginning 0))
      (t3-shell-answer "q1")
      (should (equal (list name) (t3-shell-answer-files-test--sent (car calls) 'why)))
      (should-not (t3-shell-answer-files-test--sent (car calls) 'where)))))

(ert-deftest t3-shell-answer-files-the-compose-page-says-they-answer ()
  (t3-shell-answer-files-test--with (list (car t3-shell-answer-files-test--questions))
    (should (equal "answer" (t3-shell-viewport--request-label session)))))

;;; t3-shell-answer-files-unit.el ends here
