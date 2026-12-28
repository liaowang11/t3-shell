;;; t3-shell-long-prompt-unit.el --- A prompt over T3's limit -*- lexical-binding: t; -*-
(require 'cl-lib)
(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)

(defmacro t3-shell-long-prompt-test--with (answer &rest body)
  "Run BODY in a shell where the offer gets ANSWER.
CALLS collects what goes to the helper and QUESTIONS what was asked."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (session (t3-shell-make-session (t3-shell-env--make :url "long" :state 'connected) "t1"))
          (shell (t3-shell--session-buffer session))
          calls questions)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &rest _) (push (cons method params) calls)))
               ((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt questions) ,answer)))
       (unwind-protect (with-current-buffer shell ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-shell-long-prompt-test--text (file)
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

(ert-deftest t3-shell-long-prompt-is-refused-or-attached ()
  (let ((text (concat "Start\n" (make-string 121500 ?x) "\nEnd")))
    (t3-shell-long-prompt-test--with nil
      (t3-shell--set-input text)
      (let ((err (should-error (t3-shell-send-input) :type 'user-error)))
        (should (string-search "1,510 characters over T3's limit of 120,000" (cadr err))))
      (should (equal text (t3-shell--input)))
      (should-not calls))
    (t3-shell-long-prompt-test--with t
      (t3-shell--set-input text)
      (should-error (t3-shell-send-input) :type 'user-error)
      (should-not calls)
      (should (equal "" (t3-shell--input)))
      (should (equal text (t3-shell-long-prompt-test--text (plist-get (car t3-shell-compose--files) :path))))
      (t3-shell--set-input "Summarize the file")
      (t3-shell-send-input)
      (should (= 1 (length questions)))
      (should (equal "text/plain" (alist-get 'mimeType (aref (alist-get 'files (cdar calls)) 0)))))))

(ert-deftest t3-shell-long-prompt-counts-as-t3-does ()
  (t3-shell-long-prompt-test--with nil
    (t3-shell--set-input (make-string 120000 ?x))
    (t3-shell-send-input)
    (should (equal "send" (caar calls)))
    ;; An emoji is two characters to T3.
    (setq calls nil)
    (t3-shell--set-input (make-string 60001 ?😀))
    (should-error (t3-shell-send-input) :type 'user-error)
    (should-not calls)
    ;; An answer has no limit.
    (setf (t3-shell-session-projection session)
          '((runtimeRequests . (((id . "q") (status . "pending") (kind . "user_input"))))
            (visibleTurnItems . (((item . ((type . "user_input_request") (requestId . "q")
                                           (questions . (((id . "id") (question . "Which one?")))))))))))
    (setq questions nil)
    (t3-shell-send-input)
    (should (equal "answer-questions" (caar calls)))
    (should-not questions)))

(ert-deftest t3-shell-long-prompt-on-the-compose-page-stays-there ()
  (t3-shell-long-prompt-test--with t
    (let ((viewport (t3-shell-viewport-compose)))
      (unwind-protect
          (with-current-buffer viewport
            (insert (make-string 130000 ?x))
            (should-error (t3-shell-viewport-compose-send) :type 'user-error)
            (should (derived-mode-p 't3-shell-viewport-compose-mode))
            (should (equal "" (buffer-string)))
            (should (= 1 (length t3-shell-compose--files)))
            (should-not (buffer-local-value 't3-shell-compose--files shell))
            (should-not calls))
        (kill-buffer viewport)))))

;; The question lets timers and other windows run.
(ert-deftest t3-shell-long-prompt-changed-while-asked-is-kept ()
  (let ((text (make-string 121500 ?x)))
    (dolist (change (list (lambda () (t3-shell--set-input "Another draft"))
                          (lambda () (push '(:path "/tmp/a.txt" :mime "text/plain") t3-shell-compose--files))
                          (lambda () (setf (t3-shell-session-thread-id t3-shell--session) "t2"))))
      (t3-shell-long-prompt-test--with (progn (funcall change) t)
        (t3-shell--set-input text)
        (let (after)
          (cl-letf* ((y-or-n (symbol-function 'y-or-n-p))
                     ((symbol-function 'y-or-n-p)
                      (lambda (prompt) (prog1 (funcall y-or-n prompt)
                                         (setq after (list (t3-shell--input) t3-shell-compose--files))))))
            (should-error (t3-shell-send-input) :type 'user-error))
          (should (equal after (list (t3-shell--input) t3-shell-compose--files)))
          (should-not calls))))))

(ert-deftest t3-shell-long-prompt-is-attached-whole ()
  "A narrowed prompt goes whole, with its indentation and last lines."
  (let ((text (concat "    code\n" (make-string 121500 ?x) "\n\n")))
    (t3-shell-long-prompt-test--with t
      (t3-shell--set-input text)
      (narrow-to-region t3-shell--input-start (+ 5 t3-shell--input-start))
      (should-error (t3-shell-send-input) :type 'user-error)
      (should (equal "" (t3-shell--input)))
      (should (equal text (t3-shell-long-prompt-test--text (plist-get (car t3-shell-compose--files) :path)))))))

(ert-deftest t3-shell-long-prompt-that-cannot-be-attached-is-kept ()
  (let ((text (make-string 121500 ?x)))
    (t3-shell-long-prompt-test--with t
      (t3-shell--set-input text)
      (cl-letf (((symbol-function 't3-shell-compose--stage) (lambda (&rest _) (user-error "No"))))
        (should-error (t3-shell-send-input) :type 'user-error))
      (should (equal text (t3-shell--input))))))

;;; t3-shell-long-prompt-unit.el ends here
