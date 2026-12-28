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
  `(let* ((t3-shell--sessions nil) (refused ,refused)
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
                    (if (member (t3-shell-get params 'modelSelection 'model) refused)
                        (funcall callback nil "T3 said no")
                      (funcall callback '((threadId . "new")) nil)))))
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

;;; t3-shell-send-to-models-unit.el ends here
