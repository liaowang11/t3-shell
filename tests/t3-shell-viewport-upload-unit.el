;;; t3-shell-viewport-upload-unit.el --- Viewport paste lifetimes -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell-viewport)

(ert-deftest t3-shell-viewport-upload-survives-close-and-can-retry ()
  (let* ((env (t3-shell-env--make :url "https://viewport.invalid" :state 'connected))
         (session (t3-shell-make-session env "thread-1"))
         (shell (t3-shell--session-buffer session))
         (viewport (t3-shell-viewport-buffer shell))
         (payload (unibyte-string 137 80 78 71 0 255))
         file finish)
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (_env method params &optional callback _timeout)
                 (when (equal method "send")
                   (setq file (alist-get 'path (aref (alist-get 'files params) 0))
                         finish callback)))))
      (unwind-protect
          (progn
            (with-current-buffer viewport
              (t3-shell-viewport--enter-compose)
              (t3-shell-compose--yank-image 'image/png payload)
              (t3-shell-viewport-compose-send))
            ;; Close the presenting buffer while the helper still needs the path.
            (kill-buffer viewport)
            (should (functionp finish))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert-file-contents-literally file)
              (should (equal payload (buffer-string))))
            (funcall finish nil "Upload interrupted")
            (with-current-buffer shell
              (should (equal file (plist-get (car t3-shell-compose--files) :path)))
              (should (file-readable-p file))
              (setq finish nil)
              (t3-shell-send-input))
            (should (functionp finish))
            (funcall finish nil nil)
            (should-not (file-exists-p file)))
        (when (buffer-live-p viewport) (kill-buffer viewport))
        (when (buffer-live-p shell) (kill-buffer shell))))))

(ert-deftest t3-shell-viewport-rejected-send-keeps-files-until-discard ()
  (let* ((env (t3-shell-env--make :url "https://viewport.invalid" :state 'disconnected))
         (shell (t3-shell--session-buffer (t3-shell-make-session env "thread-1")))
         (viewport (t3-shell-viewport-buffer shell))
         (source (make-temp-file "t3-viewport-user-file-"))
         image)
    (unwind-protect
        (progn
          (with-current-buffer viewport
            (t3-shell-viewport--enter-compose)
            (insert "keep the images")
            (t3-shell-compose--yank-image 'image/png "paste")
            (setq image (plist-get (car t3-shell-compose--files) :path))
            (t3-shell-attach-file source)
            (should-error (t3-shell-viewport-compose-send) :type 'user-error)
            (should (equal (buffer-string) "keep the images"))
            (should (= 2 (length t3-shell-compose--files)))
            (should (file-exists-p image))
            (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
              (t3-shell-viewport-compose-cancel)))
          (should-not (buffer-local-value 't3-shell-compose--files shell))
          (should-not (file-exists-p image))
          (should (file-exists-p source)))
      (when (buffer-live-p viewport) (kill-buffer viewport))
      (when (buffer-live-p shell) (kill-buffer shell))
      (delete-file source))))

;;; t3-shell-viewport-upload-unit.el ends here
