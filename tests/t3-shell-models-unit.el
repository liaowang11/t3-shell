;;; t3-shell-models-unit.el --- The model pickers follow T3's favorites and hidden models -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-actions)
(require 't3-shell-settings)

(defun t3-models-test--model (instance slug rank &rest marks)
  `((instanceId . ,instance) (model . ,slug) (name . ,slug) (label . ,(format "%s / %s" instance slug)) (rank . ,rank)
    (favorite . ,(if (memq 'favorite marks) t :false)) (hidden . ,(if (memq 'hidden marks) t :false))))

(defconst t3-models-test--models
  (list (t3-models-test--model "codex" "g1" 2)
        (t3-models-test--model "codex" "g2" 3 'hidden)
        (t3-models-test--model "codex" "g3" 1)
        (t3-models-test--model "claude" "c1" 0 'favorite)))

(defmacro t3-models-test--with (model &rest body)
  "Run BODY in the shell of a thread on MODEL of codex.
`answers' are the choices to make; `offered' collects what each prompt lists as
\(LABEL . ANNOTATION), newest first; `calls' collects requests, newest first."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (t3-shell--session-buffer session))
          answers offered defaults failed calls)
     (setf (t3-shell-session-projection session)
           `((thread . ((id . "t1") (modelSelection . ((instanceId . "codex") (model . ,,model)))))))
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback _timeout)
                  (push (cons method params) calls)
                  (when callback
                    (funcall callback (when (equal method "launch-options") `((models . ,t3-models-test--models))) failed))))
               ((symbol-function 't3-shell--continue-later) (lambda (function &rest args) (apply function args)))
               ((symbol-function 'completing-read)
                (lambda (_prompt table &optional _pred _require _initial _history default)
                  (let ((annotate (or (cdr (assq 'annotation-function (cdr (funcall table "" nil 'metadata)))) #'ignore)))
                    (push (mapcar (lambda (c) (cons c (string-trim (or (funcall annotate c) "")))) (all-completions "" table)) offered)
                    (push default defaults)
                    (or (pop answers) default)))))
       (unwind-protect (with-current-buffer shell ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(ert-deftest t3-shell-models-favorites-first-and-hidden-ones-on-request ()
  (t3-models-test--with "g1"
    (setq answers '("Show hidden models…" "codex / g2"))
    (t3-shell-set-model)
    (should (equal '(("claude / c1" . "★") ("codex / g3" . "") ("codex / g1" . "") ("Show hidden models…" . "")) (cadr offered)))
    (should (equal '("claude / c1" "codex / g3" "codex / g1" "codex / g2") (mapcar #'car (car offered))))
    (should (equal '("codex / g1" "codex / g1") defaults))
    (should (equal '((modelSelection . ((instanceId . "codex") (model . "g2")))) (last (car calls))))))

(ert-deftest t3-shell-models-a-hidden-model-in-use-stays ()
  (t3-models-test--with "g2"
    (setq answers '("claude / c1"))
    (t3-shell-set-model)
    (should (equal '("claude / c1" "codex / g3" "codex / g1" "codex / g2") (mapcar #'car (car offered))))))

(ert-deftest t3-shell-models-favorite-is-added-and-removed ()
  (t3-models-test--with "g1"
    (t3-shell-toggle-favorite-model)
    (should (equal '("model-favorite" (instanceId . "codex") (model . "g1") (favorite . t)) (car calls)))
    (setq answers '("claude / c1"))
    (t3-shell-toggle-favorite-model)
    (should (equal '((model . "c1") (favorite . :false)) (last (car calls) 2)))
    ;; The next picker asks T3 again.
    (setq calls nil answers '("codex / g1"))
    (t3-shell-set-model)
    (should (member "launch-options" (mapcar #'car calls)))
    (should (member "Add or remove a favorite model" (mapcar #'car (t3-shell-actions--choices))))))

(ert-deftest t3-shell-models-a-change-of-the-settings-is-read-at-the-next-picker ()
  (t3-models-test--with "g1"
    (t3-shell-set-model)
    (setq calls nil)
    (t3-shell-set-model)
    (should-not (member "launch-options" (mapcar #'car calls)))
    (run-hook-with-args 't3-shell-client-event-functions env '((event . "settings-changed")))
    ;; The header keeps the names it knows until then.
    (should (equal "g1" (alist-get 'name (t3-shell--model-entry '((instanceId . "codex") (model . "g1"))))))
    (should-not (member "launch-options" (mapcar #'car calls)))
    (t3-shell-set-model)
    (should (member "launch-options" (mapcar #'car calls)))))

(ert-deftest t3-shell-models-favorite-stays-with-its-server ()
  (t3-models-test--with "g1"
    (setq t3-shell--launch-options `((models . ,t3-models-test--models)))
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (setf (t3-shell-env-id env) "env2") "codex / g3")))
      (should-error (t3-shell-toggle-favorite-model) :type 'user-error))
    ;; The draft moves to another server while the question is open.
    (setf (t3-shell-env-id env) "env1")
    (let ((other (t3-shell-env--make :url "https://b.invalid" :id "env2" :state 'connected)))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _)
                   (setf (t3-shell-session-env t3-shell--session) other (t3-shell-session-env-id t3-shell--session) "env2")
                   "codex / g3")))
        (should-error (t3-shell-toggle-favorite-model) :type 'user-error)))
    (should-not (assoc "model-favorite" calls))))

(ert-deftest t3-shell-models-a-change-during-the-request-is-not-lost ()
  (t3-models-test--with "g1"
    (let (answer)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env method params &optional callback _timeout)
                   (push (cons method params) calls)
                   (setq answer callback))))
        (t3-shell--options #'ignore t)
        (t3-shell--models-changed env)
        (funcall answer `((models . ,t3-models-test--models)) nil)
        (setq calls nil)
        (t3-shell--options #'ignore)
        (should (assoc "launch-options" calls))))))

(ert-deftest t3-shell-models-default-model-setting-uses-the-same-picker ()
  (t3-models-test--with "g1"
    (setq t3-shell-settings--providers
          (cl-loop for instance in '("codex" "claude")
                   collect `((instanceId . ,instance) (enabled . t)
                             (models . ,(seq-filter (lambda (m) (equal instance (alist-get 'instanceId m))) t3-models-test--models))))
          answers '("claude / c1 [c1]"))
    (should (equal '((instanceId . "claude") (model . "c1"))
                   (t3-shell-settings--read '((label . "Default model") (kind . "model") (value (instanceId . "codex") (model . "g1"))))))
    (should (equal '("Unset" "claude / c1 [c1]" "codex / g3 [g3]" "codex / g1 [g1]" "Show hidden models…") (mapcar #'car (car offered))))
    (should (equal "codex / g1 [g1]" (car defaults)))
    (setq answers '("Unset"))
    (should (eq :null (t3-shell-settings--read '((label . "Default model") (kind . "model") (value . :null)))))
    (should (equal "Unset" (car defaults)))))

(provide 't3-shell-models-unit)
;;; t3-shell-models-unit.el ends here
