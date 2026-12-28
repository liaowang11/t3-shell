;;; t3-shell-secret-unit.el --- A key stays out of the chat -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-secret)
(require 't3-shell-actions)

(defconst t3-secret-test--file "/srv/t3/secrets/files/0123456789abcdef0123456789abcdef")
(defconst t3-secret-test--reference
  (format "API_KEY (saved in `%s`; read it inside commands and never print it)" t3-secret-test--file))

(defmacro t3-secret-test--with (typed &rest body)
  "Run BODY in a thread's shell where `read-passwd' returns TYPED.
`calls' collects (METHOD PARAMS CALLBACK), newest first, with the parameters
as they were when sent."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (t3-shell--session-buffer session))
          (minibuffer-history (list "before"))
          (secret (copy-sequence ,typed)) calls)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback _timeout)
                  (push (list method (json-parse-string (json-serialize params) :object-type 'alist) callback) calls)))
               ((symbol-function 'read-passwd) (lambda (&rest _) secret))
               ((symbol-function 'read-string) (lambda (_prompt &optional initial &rest _) (or initial "API_KEY"))))
       (unwind-protect (with-current-buffer shell ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-secret-test--traces (value)
  "Where VALUE can still be read: buffers, the prompt's undo list, histories."
  (append
   (cl-loop for buffer in (buffer-list)
            when (with-current-buffer buffer
                   (save-restriction (widen) (save-excursion (goto-char (point-min)) (search-forward value nil t))))
            collect (buffer-name buffer))
   (and (string-search value (prin1-to-string buffer-undo-list)) '(undo))
   (and (string-search value (prin1-to-string (list minibuffer-history kill-ring (ring-elements t3-shell--input-ring)))) '(history))))

(ert-deftest t3-shell-secret-leaves-only-a-reference ()
  (t3-secret-test--with "hunter2-hunter2"
    (buffer-enable-undo)
    (t3-shell--set-input "Log in with ")
    (goto-char (point-max))
    (t3-shell-add-secret)
    (pcase-let ((`(,method ,params ,callback) (car calls)))
      (should (equal "store-secret" method))
      (should (equal '("API_KEY" "hunter2-hunter2" "t1")
                     (list (alist-get 'name params) (alist-get 'value params) (alist-get 'threadId params))))
      ;; The string that held it is wiped.
      (should-not (string-search "hunter2" secret))
      (insert "and go on")
      (funcall callback `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil))
    (should (equal (format "Log in with %s and go on" t3-secret-test--reference) (t3-shell--input)))
    (setq calls nil)
    (should-not (t3-secret-test--traces "hunter2"))
    (should (equal "Log in with API_KEY (secret) now"
                   (substring-no-properties (t3-shell-ui--context-chips (format "Log in with %s now" t3-secret-test--reference) nil))))))

(ert-deftest t3-shell-secret-failure-keeps-the-prompt ()
  (t3-secret-test--with "hunter2-hunter2"
    (t3-shell--set-input "Log in")
    (t3-shell-add-secret)
    (should-not (t3-secret-test--traces "hunter2"))
    (let (said)
      (cl-letf (((symbol-function 'message) (lambda (format &rest args) (setq said (apply #'format format args)))))
        (funcall (nth 2 (car calls)) nil "T3 could not store this secret."))
      (should (equal "T3: T3 could not store this secret." said)))
    (should (equal "Log in" (t3-shell--input)))))

(ert-deftest t3-shell-secret-offers-to-keep-a-pasted-key ()
  (t3-secret-test--with "unused"
    (buffer-enable-undo)
    (t3-shell--set-input "Use ")
    (goto-char (point-max))
    (let ((kill-ring nil) said)
      (kill-new "sk-pasted-1234567890")
      (cl-letf (((symbol-function 'message) (lambda (format &rest args) (when format (setq said (apply #'format format args))))))
        (t3-shell-yank)
        (should (equal "Use sk-pasted-1234567890" (t3-shell--input)))
        (should (equal "pasted-secret-name" (caar calls)))
        (should-not (string-search "looks like a key" (or said "")))
        (funcall (nth 2 (car calls)) '((name . "OPENAI_API_KEY")) nil)
        (should (string-search "looks like a key" said)))
      (setq kill-ring nil)
      (undo-boundary)
      (t3-shell-add-secret)
      (should (equal '("OPENAI_API_KEY" "sk-pasted-1234567890")
                     (list (alist-get 'name (nth 1 (car calls))) (alist-get 'value (nth 1 (car calls))))))
      (funcall (nth 2 (car calls)) `((name . "OPENAI_API_KEY") (text . ,t3-secret-test--reference)) nil)
      (should (equal (format "Use %s " t3-secret-test--reference) (t3-shell--input)))
      (setq calls nil)
      (should-not (t3-secret-test--traces "sk-pasted")))
    ;; An ordinary paste asks nothing.
    (kill-new "just some words to paste")
    (goto-char (point-max))
    (t3-shell-yank)
    (should-not calls)))

(ert-deftest t3-shell-secret-needs-a-server-that-stores-them ()
  (t3-secret-test--with "x"
    (should (assoc "secret" (t3-shell-compose-available-builtins session)))
    (goto-char (point-max))
    (should (seq-find (lambda (choice) (eq 't3-shell-add-secret (cadr choice))) (t3-shell-actions--choices)))
    (setf (t3-shell-env-missing-methods env) '("secrets.storePasted"))
    (should-not (assoc "secret" (t3-shell-compose-available-builtins session)))
    (should-not (seq-find (lambda (choice) (eq 't3-shell-add-secret (cadr choice))) (t3-shell-actions--choices)))
    (should-error (t3-shell-add-secret) :type 'user-error)
    (should-not calls)))
