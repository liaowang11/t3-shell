;;; t3-shell-send-to-models-unit.el --- One prompt to several models -*- lexical-binding: t; -*-
(require 'cl-lib)
(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)
(require 't3-shell-actions)
(require 't3-shell-models)

(defconst t3-shell-models-test--options
  '((isRepo . t) (refs . (((name . "main") (current . t) (isDefault . t)) ((name . "topic"))))
    (models . (((instanceId . "claude") (model . "opus") (label . "Opus") (rank . 1))
               ((instanceId . "codex") (model . "gpt") (label . "GPT") (rank . 2) (favorite . t))
               ((instanceId . "claude") (model . "old") (label . "Old") (rank . 3) (hidden . t))))))

(defmacro t3-shell-models-test--with (chosen refused &rest body)
  "Run BODY in a draft where the user picks CHOSEN and T3 refuses models REFUSED.
CALLS collects the launch params and MESSAGES what was said."
  (declare (indent 2))
  `(let* ((t3-shell--sessions nil) (t3-shell--projects (make-hash-table :test #'equal)) (refused ,refused)
          (session (t3-shell-make-session (t3-shell-env--make :url "models" :state 'connected) nil
                                          (list :project-id "p" :runtime-mode "full-access"
                                                :model-selection '((instanceId . "claude") (model . "opus")
                                                                   (options . (((id . "effort") (value . "high"))))))))
          (shell (t3-shell--session-buffer session))
          calls messages offered)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback _timeout)
                  (when (equal method "launch")
                    (push params calls)
                    (pcase (seq-find (lambda (entry) (equal (car (ensure-list entry)) (t3-shell-get params 'modelSelection 'model))) refused)
                      ;; (MODEL . FUNCTION) answers in its own way.
                      (`(,_ . ,answer) (funcall answer callback))
                      ('nil (funcall callback '((threadId . "new")) nil))
                      (_ (funcall callback nil "T3 said no"))))))
               ((symbol-function 't3-shell-refresh-rows) #'ignore)
               ((symbol-function 'completing-read-multiple)
                (lambda (_prompt table &rest args)
                  (setq offered (list (all-completions "" table) (nth 4 args)))
                  ,chosen))
               ((symbol-function 'message)
                (lambda (format &rest args) (when format (push (apply #'format-message format args) messages)))))
       (unwind-protect
           (with-current-buffer shell
             (setq t3-shell--launch-options t3-shell-models-test--options t3-shell--options-stale nil)
             ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(ert-deftest t3-shell-send-to-models-starts-one-worktree-thread-per-model ()
  (t3-shell-models-test--with '("Opus" "GPT") nil
    (t3-shell--set-input "Compare the parsers")
    (should (seq-some (lambda (choice) (memq 't3-shell-send-to-models choice)) (t3-shell-actions--choices)))
    (call-interactively #'t3-shell-send-to-models)
    (should (equal '(("Opus" "GPT") "Opus") offered))
    (should (equal '(((instanceId . "claude") (model . "opus") (options . [((id . "effort") (value . "high"))]))
                     ((instanceId . "codex") (model . "gpt")))
                   (nreverse (mapcar (lambda (params) (alist-get 'modelSelection params)) calls))))
    (dolist (params calls)
      (should (equal "Compare the parsers" (alist-get 'text params)))
      (should (equal "full-access" (alist-get 'runtimeMode params)))
      (should (equal '((type . "worktree") (baseRef . "main") (startFromOrigin . :false)) (alist-get 'workspaceStrategy params)))
      (should-not (assq 'messageId params)))
    (should (equal "" (t3-shell--input)))
    (should-not (t3-shell-session-thread-id session))
    (should (equal "Started 2 threads" (car messages)))
    ;; The next plain send is an ordinary one.
    (cl-letf (((symbol-function 't3-shell-open-session) #'ignore))
      (setq calls nil)
      (t3-shell--set-input "Alone")
      (t3-shell-send-input)
      (should (= 1 (length calls))))))

(ert-deftest t3-shell-send-to-models-keeps-the-prompt-for-those-that-failed ()
  (t3-shell-models-test--with '("Opus" "GPT") '("gpt")
    (t3-shell--set-input "Compare the parsers")
    (t3-shell-send-to-models)
    (should (equal "Compare the parsers" (t3-shell--input)))
    (should (equal "Started 1 thread.  Not started, and the prompt is kept: GPT (T3 said no)" (car messages)))
    ;; Those are the default of the next try.
    (setq refused nil)
    (t3-shell-send-to-models)
    (should (equal "GPT" (cadr offered)))
    (should (equal "" (t3-shell--input)))))

(ert-deftest t3-shell-send-to-models-never-offers-the-one-that-started-again ()
  "Not even when T3 no longer lists the one that failed."
  (t3-shell-models-test--with (if refused '("Opus" "GPT") '("Opus")) '("gpt")
    (t3-shell--set-input "Compare the parsers")
    (t3-shell-send-to-models)
    (setq t3-shell--launch-options (copy-tree t3-shell--launch-options))
    (cl-callf2 seq-remove (lambda (model) (equal "gpt" (alist-get 'model model))) (alist-get 'models t3-shell--launch-options))
    (setq refused nil)
    (t3-shell-send-to-models)
    (should (equal "" (or (cadr offered) "")))))

(ert-deftest t3-shell-send-to-models-refuses-where-it-cannot-work ()
  (t3-shell-models-test--with '("Opus") nil
    (should-error (t3-shell-send-to-models) :type 'user-error)
    (t3-shell--set-input "Text")
    (setq t3-shell--launch-options '((models . (((instanceId . "claude") (model . "opus") (label . "Opus"))))))
    (let ((err (should-error (t3-shell-send-to-models) :type 'user-error)))
      (should (string-search "no Git branch" (cadr err))))
    (should (equal "Text" (t3-shell--input)))
    (setf (t3-shell-session-thread-id session) "t1")
    (should-error (t3-shell-send-to-models) :type 'user-error)
    (should-not calls)))

(ert-deftest t3-shell-send-to-models-works-from-the-compose-page ()
  (t3-shell-models-test--with '("Opus" "GPT") nil
    (let ((viewport (t3-shell-viewport-compose)))
      (unwind-protect
          (progn
            (with-current-buffer viewport
              (insert "From the page")
              (t3-shell-send-to-models))
            (should (equal '("From the page" "From the page") (mapcar (lambda (params) (alist-get 'text params)) calls))))
        (kill-buffer viewport)))))

;; Loading the models and picking some lets other things happen to the draft.
(ert-deftest t3-shell-send-to-models-sends-only-the-draft-it-asked-about ()
  (dolist (page '(nil t))
    (dolist (when '(loading picking))
      (dolist (change (list (lambda () (goto-char (point-max)) (insert " and more"))
                            (lambda () (push '(:path "/tmp/a.txt" :mime "text/plain") t3-shell-compose--files))
                            ;; Detach the second of two files.
                            (lambda () (cl-letf (((symbol-function 'completing-read)
                                                  (lambda (_ choices &rest _) (car (nth 1 choices)))))
                                         (t3-shell-detach)))
                            ;; Another client gives the project another folder.
                            (lambda () (puthash "models" '(((id . "p") (workspaceRoot . "/srv/new"))) t3-shell--projects))
                            (lambda () (let ((session (t3-shell-current-session)))
                                         (plist-put (t3-shell-session-draft session) :project-id "other")))
                            (lambda () (setf (t3-shell-env-id (t3-shell-session-env (t3-shell-current-session))) "other"))
                            (lambda () (setf (t3-shell-session-thread-id (t3-shell-current-session)) "t1"))))
        (t3-shell-models-test--with '("Opus" "GPT") nil
          (let* ((composer (if page (t3-shell-viewport-compose) shell)) after
                 (pick (symbol-function 'completing-read-multiple))
                 (change (lambda ()
                           (with-current-buffer composer
                             (funcall change)
                             (setq after (list (t3-shell--input) t3-shell-compose--files)))))
                 (request (symbol-function 't3-shell-request)) reply)
            (with-current-buffer composer
              (goto-char (point-max))
              (insert "Compare the parsers")
              (setq t3-shell-compose--files (list (list :path "/tmp/one.txt") (list :path "/tmp/two.txt"))))
            (cl-letf (((symbol-function 'completing-read-multiple)
                       (lambda (&rest args) (when (eq when 'picking) (funcall change)) (apply pick args)))
                      ((symbol-function 't3-shell-request)
                       (lambda (env method params &optional callback timeout)
                         (cond ((equal method "launch-options") (setq reply callback))
                               ((member method '("launch" "send")) (if (equal method "send") (push params calls) (funcall request env method params callback timeout))))))
                      ((symbol-function 't3-shell--continue-later) (lambda (function &rest args) (apply function args))))
              (if (eq when 'picking)
                  (with-current-buffer composer (should-error (t3-shell-send-to-models) :type 'user-error))
                (with-current-buffer shell (setq t3-shell--launch-options nil))
                (with-current-buffer composer (t3-shell-send-to-models))
                (funcall change)
                (should reply)
                (funcall reply t3-shell-models-test--options nil)))
            (should-not calls)
            (with-current-buffer composer
              (should (equal after (list (t3-shell--input) t3-shell-compose--files))))
            (when page (kill-buffer composer))))))))

(ert-deftest t3-shell-send-to-models-is-checked-on-the-actions-path ()
  (t3-shell-models-test--with '("Opus") nil
    (t3-shell--set-input "Compare the parsers")
    (goto-char (point-max))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _) (insert " and more") "Send this prompt to several models")))
      (should-error (t3-shell-actions) :type 'user-error))
    (should-not calls)))

(ert-deftest t3-shell-send-to-models-starts-from-the-drafts-branch ()
  (dolist (case '((((type . "existing_worktree") (worktreePath . "/w/topic") (branch . "topic")) . "topic")
                  (((type . "existing_worktree") (worktreePath . "/w/topic")) . "topic")
                  (((type . "root") (branch . "topic")) . "topic")
                  (((type . "root")) . "main")
                  (((type . "worktree") (baseRef . "release") (startFromOrigin . t)) . "release")
                  (((type . "existing_worktree") (worktreePath . "/w/gone")))
                  (((type . "root") (branch . "gone")))))
    (t3-shell-models-test--with '("GPT") nil
      (setq t3-shell--launch-options
            (cons '(refs . (((name . "main") (current . t) (isDefault . t)) ((name . "topic") (worktreePath . "/w/topic"))))
                  t3-shell-models-test--options))
      (plist-put (t3-shell-session-draft session) :workspace-strategy (car case))
      (t3-shell--set-input "Compare")
      (if (null (cdr case))
          (progn (should-error (t3-shell-send-to-models) :type 'user-error)
                 (should-not calls)
                 (should (equal "Compare" (t3-shell--input))))
        (t3-shell-send-to-models)
        (should (equal (cdr case) (t3-shell-get (car calls) 'workspaceStrategy 'baseRef)))))))

(ert-deftest t3-shell-send-to-models-tells-equal-names-apart ()
  "A comma would end a label, and a name T3 does not list is refused."
  (let ((options `((models . (((instanceId . "p") (model . "one") (label . "Same / Fast (p, one)"))
                              ((instanceId . "p") (model . "two") (label . "Same / Fast (p, two)"))
                              ((instanceId . "q") (model . "x") (label . "A, B"))
                              ((instanceId . "q") (model . "y") (label . "A · B"))))
                   ,@(assq-delete-all 'models (copy-sequence t3-shell-models-test--options)))))
    (t3-shell-models-test--with '("Same / Fast (p · two)" "A · B (q · x)") '("two")
      (setq t3-shell--launch-options options)
      (t3-shell--set-input "Compare")
      (t3-shell-send-to-models)
      (should-not (seq-find (lambda (label) (string-search "," label)) (car offered)))
      (should (equal '("two" "x") (nreverse (mapcar (lambda (params) (t3-shell-get params 'modelSelection 'model)) calls))))
      (t3-shell-send-to-models)
      (should (equal "Same / Fast (p · two)" (cadr offered))))
    (t3-shell-models-test--with '("A · B (q · x)" "Nonsense") nil
      (setq t3-shell--launch-options options)
      (t3-shell--set-input "Compare")
      (should-error (t3-shell-send-to-models) :type 'user-error)
      (should-not calls))))

(ert-deftest t3-shell-send-to-models-does-not-offer-what-may-have-started ()
  "Without an answer the thread may exist: sending again could make a second one."
  (t3-shell-models-test--with '("Opus" "GPT")
      (list (cons "opus" (lambda (callback) (let ((t3-shell-unanswered t)) (funcall callback nil "T3 did not answer"))))
            (cons "gpt" (lambda (callback) (funcall callback '((threadId . "new") (warning . "No link.")) nil))))
    (t3-shell--set-input "Compare")
    (t3-shell-send-to-models)
    (should (equal "Compare" (t3-shell--input)))
    (should (equal (concat "Started 1 thread.  Look at GPT (No link.).  The prompt is kept, but these may have started, "
                           "so check the thread list first: Opus (T3 did not answer)")
                   (car messages)))
    (setq refused (list (cons "gpt" (lambda (callback)
                                      (setf (t3-shell-env-last-error-code (t3-shell-session-env session)) "uncertain")
                                      (funcall callback nil "T3 could not confirm")))))
    (t3-shell-send-to-models)
    ;; Opus was the draft's own model.
    (should (equal "" (cadr offered)))
    (should (string-search "may have started" (car messages)))
    (should-not (string-search "Not started" (car messages)))))

(ert-deftest t3-shell-send-to-models-does-not-offer-what-started ()
  "The draft's own model started, and only of another is it unknown."
  (t3-shell-models-test--with '("Opus" "GPT")
      (list (cons "gpt" (lambda (callback) (let ((t3-shell-unanswered t)) (funcall callback nil "T3 did not answer")))))
    (t3-shell--set-input "Compare")
    (t3-shell-send-to-models)
    (t3-shell-send-to-models)
    (should (equal "" (cadr offered)))))

;;; t3-shell-send-to-models-unit.el ends here
