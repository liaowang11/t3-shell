;;; t3-shell-secret-unit.el --- A key stays out of the chat -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-secret)
(require 't3-shell-actions)
(require 't3-shell-stash)
(require 't3-shell-viewport)

(defvar t3-secret-calls nil)

(defconst t3-secret-test--file "/srv/t3/secrets/files/0123456789abcdef0123456789abcdef")
(defconst t3-secret-test--reference
  (format "API_KEY (saved in `%s`; read it inside commands and never print it)" t3-secret-test--file))

(defmacro t3-secret-test--with (typed &rest body)
  "Run BODY in a thread's shell where `read-passwd' returns TYPED.
`t3-secret-calls' collects (METHOD PARAMS CALLBACK), newest first, with the parameters
as they were when sent."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (t3-shell--session-buffer session))
          (minibuffer-history (list "before"))
          (secret (copy-sequence ,typed)) t3-secret-calls)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback _timeout)
                  (push (list method (json-parse-string (json-serialize params) :object-type 'alist) callback) t3-secret-calls)))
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
    (pcase-let ((`(,method ,params ,callback) (car t3-secret-calls)))
      (should (equal "store-secret" method))
      (should (equal '("API_KEY" "hunter2-hunter2" "t1")
                     (list (alist-get 'name params) (alist-get 'value params) (alist-get 'threadId params))))
      ;; The string that held it is wiped.
      (should-not (string-search "hunter2" secret))
      (insert "and go on")
      (funcall callback `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil))
    (should (equal (format "Log in with %s and go on" t3-secret-test--reference) (t3-shell--input)))
    (setq t3-secret-calls nil)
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
        (funcall (nth 2 (car t3-secret-calls)) nil "T3 could not store this secret."))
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
        (should (equal "pasted-secret-name" (caar t3-secret-calls)))
        (should-not (string-search "looks like a key" (or said "")))
        (funcall (nth 2 (car t3-secret-calls)) '((name . "OPENAI_API_KEY")) nil)
        (should (string-search "looks like a key" said)))
      (setq kill-ring nil)
      (undo-boundary)
      (t3-shell-add-secret)
      (should (equal '("OPENAI_API_KEY" "sk-pasted-1234567890")
                     (list (alist-get 'name (nth 1 (car t3-secret-calls))) (alist-get 'value (nth 1 (car t3-secret-calls))))))
      (funcall (nth 2 (car t3-secret-calls)) `((name . "OPENAI_API_KEY") (text . ,t3-secret-test--reference)) nil)
      (should (equal (format "Use %s " t3-secret-test--reference) (t3-shell--input)))
      (setq t3-secret-calls nil)
      (should-not (t3-secret-test--traces "sk-pasted")))
    ;; An ordinary paste asks nothing.
    (kill-new "just some words to paste")
    (goto-char (point-max))
    (t3-shell-yank)
    (should-not t3-secret-calls)))

(ert-deftest t3-shell-secret-needs-a-server-that-stores-them ()
  (t3-secret-test--with "x"
    (should (assoc "secret" (t3-shell-compose-available-builtins session)))
    (goto-char (point-max))
    (should (seq-find (lambda (choice) (eq 't3-shell-add-secret (cadr choice))) (t3-shell-actions--choices)))
    (setf (t3-shell-env-missing-methods env) '("secrets.storePasted"))
    (should-not (assoc "secret" (t3-shell-compose-available-builtins session)))
    (should-not (seq-find (lambda (choice) (eq 't3-shell-add-secret (cadr choice))) (t3-shell-actions--choices)))
    (should-error (t3-shell-add-secret) :type 'user-error)
    (should-not t3-secret-calls)))

;;;; A key in the prompt goes nowhere

(defun t3-secret-test--paste (text &optional reply failure)
  "Paste TEXT at the end of this prompt; T3 answers REPLY or FAILURE, if any."
  (goto-char (point-max))
  (let ((kill-ring nil) (start (point)))
    (insert text)
    (t3-shell-secret-notice-yank start (point)))
  (when (or reply failure) (funcall (nth 2 (car t3-secret-calls)) reply failure)))

(defun t3-secret-test--sent ()
  "The calls that carry something other than questions about a key."
  (seq-remove (lambda (call) (member (car call) '("pasted-secret-name" "store-secret"))) t3-secret-calls))

(defconst t3-secret-test--key "sk-pasted-1234567890")

(ert-deftest t3-shell-secret-held-key-is-not-sent-unasked ()
  (dolist (send (list #'t3-shell-send-input #'t3-shell-queue-input))
    (t3-secret-test--with "unused"
      (let ((answer nil) asked)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (push prompt asked) answer)))
          (t3-shell--set-input "Use ")
          ;; T3 has not said yet what it is.
          (t3-secret-test--paste t3-secret-test--key)
          (should-error (funcall send) :type 'user-error)
          (should-not asked)
          (funcall (nth 2 (car t3-secret-calls)) '((name . "API_KEY")) nil)
          (should-error (funcall send) :type 'user-error)
          (should (string-search "API_KEY" (car asked)))
          (should-not (t3-secret-test--sent))
          (should (ring-empty-p t3-shell--input-ring))
          (setq answer t)
          (funcall send)
          (should (equal (concat "Use " t3-secret-test--key) (alist-get 'text (nth 1 (car (t3-secret-test--sent)))))))))))

(ert-deftest t3-shell-secret-key-stays-while-t3-stores-it ()
  "Neither while storing nor after a failure does the prompt go out by itself."
  (t3-secret-test--with "unused"
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
      (t3-secret-test--paste t3-secret-test--key '((name . "API_KEY")))
      (t3-shell-add-secret)
      (should-error (t3-shell-send-input) :type 'user-error)
      (should-error (t3-shell-add-secret) :type 'user-error)
      (funcall (nth 2 (car t3-secret-calls)) nil "T3 could not store this secret.")
      (should-error (t3-shell-send-input) :type 'user-error)
      (should-not (t3-secret-test--sent))
      (should (equal t3-secret-test--key (t3-shell--input)))
      (t3-shell-add-secret)
      (funcall (nth 2 (car t3-secret-calls)) `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil)
      (t3-shell-send-input)
      (should (equal t3-secret-test--reference (alist-get 'text (nth 1 (car (t3-secret-test--sent)))))))))

(ert-deftest t3-shell-secret-unchecked-paste ()
  "Text pasted without a connection, or that T3 could not check, is asked about."
  (t3-secret-test--with "unused"
    (let (asked)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (push prompt asked) t)))
        (setf (t3-shell-env-state env) 'disconnected)
        (t3-secret-test--paste "ticket-12345")
        (should-not t3-secret-calls)
        (setf (t3-shell-env-state env) 'connected)
        (should-error (t3-shell-send-input) :type 'user-error)
        (should (equal "pasted-secret-name" (caar t3-secret-calls)))
        (funcall (nth 2 (car t3-secret-calls)) '((name . :null)) nil)
        (t3-shell-send-input)
        (should-not asked)
        (should (equal "send" (caar t3-secret-calls)))
        (t3-secret-test--paste "ticket-12345" nil "The connection ended")
        (t3-shell-send-input)
        (should (= 1 (length asked)))))))

(ert-deftest t3-shell-secret-key-stays-out-of-files-and-histories ()
  (let ((t3-shell-stash-directory (make-temp-file "t3-secret-stash-" t)) (kill-ring nil))
    (unwind-protect
        (t3-secret-test--with "unused"
          (t3-shell--set-input "Use ")
          (t3-secret-test--paste t3-secret-test--key '((name . "API_KEY")))
          (insert " for this")
          (should-error (t3-shell-stash-prompt) :type 'user-error)
          (should (equal (format "Use %s for this" t3-secret-test--key) (t3-shell--input)))
          ;; The buffer goes away: the rest of the draft is kept.
          (let ((t3-shell-compose-keep-drafts t)) (t3-shell-compose-keep-drafts session))
          (should (equal "Use [API_KEY, not saved] for this" (substring-no-properties (plist-get (car (t3-shell-stash-entries)) :string))))
          (should-not (process-lines-ignore-status "grep" "-r" t3-secret-test--key t3-shell-stash-directory))
          ;; A recalled prompt is sent; the draft behind it goes to the kill ring.
          (ring-insert t3-shell--input-ring "An earlier prompt")
          (t3-shell-previous-input 1)
          (t3-shell-send-input)
          (should (equal '("send") (mapcar #'car (t3-secret-test--sent))))
          (should (equal "Use [API_KEY, not saved] for this" (substring-no-properties (car kill-ring)))))
      (delete-directory t3-shell-stash-directory t))))

(ert-deftest t3-shell-secret-compose-page-keeps-the-key ()
  (t3-secret-test--with "unused"
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
      (let ((viewport (t3-shell-viewport-compose)))
        (unwind-protect
            (with-current-buffer viewport
              (t3-secret-test--paste t3-secret-test--key '((name . "API_KEY")))
              (should-error (t3-shell-viewport-compose-send) :type 'user-error)
              (should (equal t3-secret-test--key (buffer-string)))
              (should-not (t3-secret-test--sent))
              ;; Reading meanwhile does not lose the reference.
              (t3-shell-add-secret)
              (t3-shell-viewport--park-draft)
              (t3-shell-viewport--enter-view)
              (funcall (nth 2 (car t3-secret-calls)) `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil)
              (t3-shell-viewport--enter-compose)
              (should (equal (concat t3-secret-test--reference " ") (t3-shell--input))))
          (kill-buffer viewport))))))

(ert-deftest t3-shell-secret-parked-draft-keeps-its-point ()
  "What was before, at or after the key is still there when composing goes on."
  (dolist (pasted '(nil t))
    (pcase-dolist (`(,place . ,expected) '((before . "Log |") (end . "REF|") (after . "REF and g|")))
      (t3-secret-test--with "hunter2-hunter2"
        (let ((viewport (t3-shell-viewport-compose)) (kill-ring nil) end)
          (unwind-protect
              (with-current-buffer viewport
                (insert "Log in with ")
                (when pasted (t3-secret-test--paste t3-secret-test--key '((name . "API_KEY"))))
                (t3-shell-add-secret)
                (setq end (point))
                (insert " and go on")
                (goto-char (pcase place ('before 5) ('end end) ('after (+ end 6))))
                (t3-shell-viewport--park-draft)
                (t3-shell-viewport--enter-view)
                (funcall (nth 2 (assoc "store-secret" t3-secret-calls)) `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil)
                (t3-shell-viewport--enter-compose)
                (should (equal (format "Log in with %s and go on" t3-secret-test--reference) (t3-shell--input)))
                (should (string-suffix-p (string-trim-right (string-replace "REF" t3-secret-test--reference expected) "|")
                                         (buffer-substring-no-properties (point-min) (point)))))
            (kill-buffer viewport)))))))

(ert-deftest t3-shell-secret-submitted-command-stays-on-the-compose-page ()
  "As when completion runs it, the reference goes where /secret was typed."
  (t3-secret-test--with "hunter2-hunter2"
    (let ((viewport (t3-shell-viewport-compose)))
      (unwind-protect
          (with-current-buffer viewport
            (insert "/secret")
            (t3-shell-viewport-compose-submit)
            (should (equal "store-secret" (caar t3-secret-calls)))
            (funcall (nth 2 (car t3-secret-calls)) `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil)
            (should (derived-mode-p 't3-shell-viewport-compose-mode))
            (should (equal (concat t3-secret-test--reference " ") (t3-shell--input)))
            ;; What is typed next goes after it.
            (should (= (point) (point-max)))
            (should (equal "" (with-current-buffer shell (t3-shell--input)))))
        (kill-buffer viewport)))))

(ert-deftest t3-shell-secret-changed-while-asked-stores-nothing ()
  "Another server, or another draft, by the end of the questions."
  (dolist (change (list (lambda () (setf (t3-shell-env-id (t3-shell-session-env t3-shell--session)) "env2"))
                        (lambda () (t3-shell--set-input "Another draft"))))
    (dolist (question '(read-string read-passwd))
      (t3-secret-test--with "hunter2-hunter2"
        (t3-shell--set-input "Log in with ")
        (goto-char (point-max))
        (let ((ask (symbol-function question)))
          (cl-letf (((symbol-function question) (lambda (&rest args) (prog1 (apply ask args) (funcall change)))))
            (should-error (t3-shell-add-secret) :type 'user-error)))
        (should-not t3-secret-calls)
        (when (eq question 'read-passwd) (should-not (string-search "hunter2" secret)))))))

(ert-deftest t3-shell-secret-reply-finds-its-own-place ()
  (dolist (case '(edited another-draft another-server))
    (dolist (pasted '(nil t))
      (t3-secret-test--with "hunter2-hunter2"
        (let ((kill-ring nil) before)
          (t3-shell--set-input "Log in with ")
          (goto-char (point-max))
          (when pasted (t3-secret-test--paste t3-secret-test--key '((name . "API_KEY"))))
          (t3-shell-add-secret)
          (pcase case
            ('edited (goto-char (- (point-max) 4)) (insert " my own words "))
            ('another-draft (t3-shell--set-input "Another draft"))
            ('another-server (setf (t3-shell-session-env session) (t3-shell-env--make :url "https://b.invalid" :id "env2" :state 'connected))))
          (setq before (t3-shell--input))
          (funcall (nth 2 (assoc "store-secret" t3-secret-calls)) `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil)
          (pcase (list case pasted)
            ('(edited nil)
             ;; The place holder goes, the words typed into it stay.
             (should (string-search " my own words " (t3-shell--input)))
             (should (string-search t3-secret-test--reference (t3-shell--input)))
             (should-not (string-search "storing" (t3-shell--input))))
            (`(another-server nil) (should (equal "Log in with " (t3-shell--input))))
            (_ (should (equal before (t3-shell--input)))))
          (unless (equal '(edited nil) (list case pasted)) (should (equal t3-secret-test--reference (car kill-ring))))
          (should-not (string-search "hunter2" (prin1-to-string kill-ring))))))))

(ert-deftest t3-shell-secret-second-key-gets-its-own-name ()
  "T3 sees the names the prompt has, and never another key's text."
  (t3-secret-test--with "unused"
    (t3-secret-test--paste t3-secret-test--key '((name . "API_KEY")))
    (insert " ")
    (t3-secret-test--paste "sk-another-0987654321" '((name . "API_KEY")))
    (t3-shell-add-secret)
    (should (equal "[API_KEY, not saved] [API_KEY, not saved]" (alist-get 'prompt (nth 1 (car t3-secret-calls)))))
    (funcall (nth 2 (car t3-secret-calls)) `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil)
    (t3-shell-add-secret)
    (should (equal '("sk-another-0987654321") (list (alist-get 'value (nth 1 (car t3-secret-calls))))))
    (should (string-search t3-secret-test--reference (alist-get 'prompt (nth 1 (car t3-secret-calls)))))))

(ert-deftest t3-shell-secret-undo-brings-back-no-place-holder ()
  (t3-secret-test--with "hunter2-hunter2"
    (buffer-enable-undo)
    (t3-shell--set-input "Log in with ")
    (goto-char (point-max))
    (undo-boundary)
    (t3-shell-add-secret)
    (undo-boundary)
    (funcall (nth 2 (car t3-secret-calls)) `((name . "API_KEY") (text . ,t3-secret-test--reference)) nil)
    (undo-boundary)
    (let ((last-command nil)) (undo))
    (should (string-search "storing" (t3-shell--input)))
    (t3-shell-send-input)
    (should (equal (concat "Log in with " t3-secret-test--reference) (alist-get 'text (nth 1 (car t3-secret-calls)))))))
