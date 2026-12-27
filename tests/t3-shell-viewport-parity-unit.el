;;; t3-shell-viewport-parity-unit.el --- The viewport does what the shell does -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-viewport-parity-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)
(require 't3-shell-queue)
(require 't3-shell-review)

(defvar t3-parity-unit--calls nil "Session calls of a test: (METHOD . PARAMS), newest first.")

(defun t3-parity-unit--session (env id)
  "A connected session of ENV's thread ID with one turn."
  (let ((session (t3-shell-make-session env id)))
    (setf (t3-shell-session-projection session)
          `((thread . ((id . ,id) (title . ,id)))
            (messages . (((id . "m1") (text . "hi"))))
            (visibleTurnItems . (((sourceItemId . "s1")
                                  (item . ((id . "u1") (type . "user_message") (text . "hi") (status . "completed"))))))))
    session))

(defmacro t3-parity-unit--with (&rest body)
  "Run BODY with SESSION, its SHELL and VIEWPORT, which the selected window shows."
  (declare (indent 0))
  `(let* ((t3-shell--sessions nil)
          (t3-shell-display-action '((display-buffer-same-window)))
          (env (t3-shell-env--make :url "parity-unit" :state 'connected :capabilities '((freshContext . t))))
          (session (t3-parity-unit--session env "t1"))
          (shell (t3-shell--session-buffer session))
          (viewport (with-current-buffer shell (t3-shell-viewport-buffer shell)))
          (t3-parity-unit--calls nil))
     (cl-letf (((symbol-function 't3-shell-session-call)
                (lambda (_session method params callback)
                  (push (cons method params) t3-parity-unit--calls)
                  (funcall callback (and (equal method "queued-prompt-edit") '((text . "queued text"))) nil)))
               ((symbol-function 't3-shell-compose-check-edit) #'ignore)
               ;; A question would wait for input in batch.
               ((symbol-function 'y-or-n-p) (lambda (prompt) (error "Asked: %s" prompt)))
               ((symbol-function 'completing-read) (lambda (prompt &rest _) (error "Asked: %s" prompt))))
       (unwind-protect
           (save-window-excursion
             (switch-to-buffer viewport)
             (t3-shell-viewport-refresh)
             ,@body)
         (when (buffer-live-p viewport) (kill-buffer viewport))
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-parity-unit--header ()
  (substring-no-properties (t3-shell-viewport--header-line)))

(ert-deftest t3-shell-viewport-clear-starts-a-fresh-session ()
  (t3-parity-unit--with
    (t3-shell-viewport-reply)
    (should-not (string-search "fresh session" (t3-parity-unit--header)))
    ;; What the completion of /clear runs, in the page it was completed on.
    (t3-shell-compose-run-builtin "clear")
    (should (string-search "fresh session" (t3-parity-unit--header)))
    (insert "start over")
    (t3-shell-viewport-compose-submit)
    (should (equal "send" (caar t3-parity-unit--calls)))
    (should (eq t (alist-get 'freshContext (cdar t3-parity-unit--calls))))))

(ert-deftest t3-shell-viewport-cancel-keeps-the-session-before-the-draft ()
  (t3-parity-unit--with
    (t3-shell-viewport-reply)
    (insert "draft")
    (t3-shell-compose-run-builtin "clear")
    (t3-shell-viewport-compose-cancel)
    (should (derived-mode-p 't3-shell-viewport-compose-mode))
    (should (equal "draft" (buffer-string)))
    (should-not (string-search "fresh session" (t3-parity-unit--header)))
    (should-not (buffer-local-value 't3-shell-compose--fresh shell))))

(ert-deftest t3-shell-viewport-queued-edit-shows-the-prompt ()
  (t3-parity-unit--with
    (t3-shell-viewport-reply)
    (insert "draft")
    (t3-shell-viewport-previous-page)
    ;; The queue card's Edit button runs in the shell.
    (with-current-buffer shell (t3-shell-queue-edit "r1"))
    (should (eq shell (window-buffer (selected-window))))
    (with-current-buffer shell
      (should (equal "queued text" (t3-shell--input)))
      (t3-shell-cancel-edit)
      (should (equal "draft" (t3-shell--input))))))

(ert-deftest t3-shell-queue-edit-leaves-other-windows-alone ()
  (t3-parity-unit--with
    (switch-to-buffer (get-buffer-create "*parity other*"))
    (with-current-buffer shell (t3-shell-queue-edit "r1"))
    (should (equal "*parity other*" (buffer-name (window-buffer (selected-window)))))))

(ert-deftest t3-shell-queue-in-a-viewport-means-its-own-thread ()
  (t3-parity-unit--with
    (let ((other (t3-shell--session-buffer (t3-parity-unit--session env "t2"))))
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-queue--runs)
                     (lambda (s) (and (equal "t2" (t3-shell-session-thread-id s)) '((((id . "r2"))))))))
            (should (eq shell (t3-shell-queue--shell))))
        (kill-buffer other)))))

(ert-deftest t3-shell-review-work-in-a-viewport-settles-its-thread ()
  (t3-parity-unit--with
    (setf (t3-shell-env-id env) "machine" (t3-shell-session-env-id session) "machine")
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt choices &rest _)
                 (car (seq-find (lambda (c) (equal "settle" (cdr c))) choices)))))
      (call-interactively #'t3-shell-review-work))
    (should (equal '("thread-organize" (action . "settle")) (car t3-parity-unit--calls)))
    (with-temp-buffer
      (should-error (call-interactively #'t3-shell-review-work) :type 'user-error))))

(ert-deftest t3-shell-viewport-reading-marks-the-thread-read ()
  (t3-parity-unit--with
    (let ((unread (lambda () (setq t3-parity-unit--calls nil)
                    (puthash "t1" (list (cons 'id "t1") (cons 'unread t)) (t3-shell-rows env))))
          (visited (lambda () (assoc "thread-organize" t3-parity-unit--calls)))
          (focus t))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&optional _) focus)))
        ;; A turn ends while its viewport is read.
        (funcall unread)
        (with-current-buffer shell (t3-shell--maybe-visit))
        (should (equal "visit" (alist-get 'action (cdr (funcall visited)))))
        ;; Coming back to Emacs, on either page.
        (dolist (page (list #'ignore #'t3-shell-viewport-reply))
          (funcall page)
          (funcall unread)
          (funcall after-focus-change-function)
          (should (funcall visited)))
        ;; Selecting the viewport's window.
        (funcall unread)
        (run-hook-with-args 'window-selection-change-functions (selected-window))
        (should (funcall visited))
        ;; Not while another buffer is read.
        (funcall unread)
        (switch-to-buffer (get-buffer-create "*parity other*"))
        (with-current-buffer shell (t3-shell--maybe-visit))
        (should-not (funcall visited))))))

(provide 't3-shell-viewport-parity-unit)
;;; t3-shell-viewport-parity-unit.el ends here
