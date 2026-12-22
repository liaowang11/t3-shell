;;; t3-shell-desktop-unit.el --- Shells across an Emacs restart -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'desktop)
(require 't3-shell)
(require 't3-shell-desktop)

(defmacro t3-desktop-test--with (&rest body)
  "Run BODY without environments or sessions; `sent' collects (METHOD . PARAMS)."
  `(let ((t3-shell--sessions nil) sent
         (t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell--rows (make-hash-table :test #'equal)))
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_e method params &optional callback _t)
                  (push (cons method params) sent) (when callback (funcall callback nil nil)))))
       (unwind-protect (progn ,@body)
         (let ((kill-buffer-query-functions nil)) (mapc #'kill-buffer (t3-shell-buffers)))))))

(ert-deftest t3-shell-desktop-round-trip ()
  "A saved shell comes back under its name and loads its thread on connecting."
  (let ((dir (make-temp-file "t3-desktop" t)) (desktop-save-mode nil) (desktop-restore-frames nil) name)
    (unwind-protect
        (progn
          (t3-desktop-test--with
           (let ((env (t3-shell-env--make :url "https://a.invalid" :id "env1" :name "box" :state 'connected)))
             (puthash "https://a.invalid" env t3-shell--environments)
             (setq name (buffer-name (t3-shell--session-buffer (t3-shell-make-session env "t1"))))
             ;; A draft has no thread to come back to.
             (t3-shell--session-buffer (t3-shell-make-session env nil '(:project-id "p1")))
             (let ((desktop-dirname dir)) (desktop-save dir t) (desktop-release-lock dir))))
          (t3-desktop-test--with
           ;; `desktop-read' does nothing in batch.
           (let ((inhibit-message t) (noninteractive nil)) (desktop-read dir))
           (should (= 1 (length (t3-shell-buffers))))
           (should (equal name (buffer-name (car (t3-shell-buffers)))))
           (should-not sent)
           (let* ((session (t3-shell-buffer-session (car (t3-shell-buffers)))) (env (t3-shell-session-env session)))
             (should (equal '("https://a.invalid" "box" "t1")
                            (list (t3-shell-env-url env) (t3-shell-env-name env) (t3-shell-session-thread-id session))))
             (with-current-buffer (car (t3-shell-buffers)) (should (string-search "disconnected" (buffer-string))))
             (setf (t3-shell-env-id env) "env1" (t3-shell-env-state env) 'connected)
             (t3-shell--on-state env)
             (should (equal "t1" (alist-get 'threadId (cdr (assoc "open" sent))))))))
      (delete-directory dir t))))

(ert-deftest t3-shell-desktop-refuses-another-server-at-the-url ()
  (t3-desktop-test--with
   (let* ((buffer (t3-shell-desktop-restore nil "x" '(:url "https://a.invalid" :environment "env1" :thread "t1")))
          (session (t3-shell-buffer-session buffer)) (env (t3-shell-session-env session)))
     (setf (t3-shell-env-id env) "env2" (t3-shell-env-state env) 'connected)
     (t3-shell--on-state env)
     (should-not (assoc "open" sent))
     (should (string-search "different T3 environment" (t3-shell-session-failure session))))
   ;; Restoring the same thread twice shows one shell.
   (let ((saved '(:url "https://b.invalid" :environment "e" :thread "t2")))
     (should (eq (t3-shell-desktop-restore nil "x" saved) (t3-shell-desktop-restore nil "x" saved))))
   (should-not (t3-shell-desktop-restore nil "x" nil))))

(provide 't3-shell-desktop-unit)
;;; t3-shell-desktop-unit.el ends here
