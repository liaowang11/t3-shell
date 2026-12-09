;;; t3-shell-abandoned-launch-unit.el --- Late launch replies -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)

(ert-deftest t3-shell-launch-acknowledges-only-the-current-local-draft ()
  ;; Exercise the real RET, buffer kill/close, composition settlement and open
  ;; paths; only delay the helper's launch response and observe outbound RPC.
  (dolist (disposition '(killed unregistered live))
    (let* ((t3-shell--sessions nil)
           (env (t3-shell-env--make :url "https://example.test" :state 'connected))
           (session (t3-shell-make-session env nil '(:project-id "proj")))
           (buffer (t3-shell--session-buffer session))
           (dir (make-temp-file "t3-launch-reply-" t))
           (image (expand-file-name "clipboard.png" dir))
           methods ack refresh)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-request)
                     (lambda (_env method _params &optional callback _timeout)
                       (push method methods)
                       (pcase method
                         ("launch" (setq ack callback))
                         ("open" (funcall callback nil nil)))))
                    ((symbol-function 't3-shell-refresh-rows)
                     (lambda (target &optional _callback) (setq refresh target))))
            (write-region "image fixture" nil image nil 'silent)
            (with-current-buffer buffer
              (setq t3-shell-compose--temp-dir dir
                    t3-shell-compose--files (list (list :path image :mime "image/png" :temp t)))
              (t3-shell--set-input "first prompt")
              (t3-shell-return))
            (should (equal methods '("launch")))
            (pcase disposition
              ('killed (kill-buffer buffer))
              ('unregistered (t3-shell-close-session session)))
            (should (file-exists-p image))
            (funcall ack '((threadId . "remote-thread")) nil)
            (should-not (file-exists-p image))
            (should (eq refresh env))
            (if (eq disposition 'live)
                (progn
                  (should (equal methods '("open" "launch")))
                  (should (t3-shell-session-opened session))
                  (should (equal (t3-shell-session-thread-id session) "remote-thread")))
              (should (equal methods '("launch")))
              (should-not (memq session t3-shell--sessions))
              (should-not (t3-shell-session-thread-id session))
              (should-not (t3-shell-session-opened session))))
        (when (buffer-live-p buffer)
          (let ((t3-shell--sessions nil)) (kill-buffer buffer)))
        (when (file-directory-p dir) (delete-directory dir t))))))

(provide 't3-shell-abandoned-launch-unit)
;;; t3-shell-abandoned-launch-unit.el ends here
