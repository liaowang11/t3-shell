;;; t3-shell-restored-stash-unit.el --- Restored attachment ownership -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-stash)

(defmacro t3-shell-restored-stash-test--with-shell (&rest body)
  "Run BODY with a real shell buffer and isolated stash and source files."
  (declare (indent 0))
  `(let* ((root (make-temp-file "t3-restored-stash-" t))
          (t3-shell-stash-directory (expand-file-name "stash" root))
          (original (expand-file-name "report.txt" root))
          (shell (generate-new-buffer " *t3-restored-stash*")))
     (unwind-protect
         (progn
           (with-temp-file original (insert "original bytes\n"))
           (with-current-buffer shell
             (t3-shell-mode)
             (t3-shell-attach-file original)
             (t3-shell-stash-prompt)
             (let* ((entry (car (t3-shell-stash-entries)))
                    (entry-dir (t3-shell-stash--entry-dir (plist-get entry :id)))
                    (copy (plist-get (car (plist-get entry :files)) :file)))
               (t3-shell-stash-restore entry)
               (should (file-exists-p copy))
               (should-not (t3-shell-stash-entries))
               ,@body))
           (should (equal "original bytes\n" (with-temp-buffer
                                               (insert-file-contents-literally original)
                                               (buffer-string)))))
       (when (buffer-live-p shell) (kill-buffer shell))
       (delete-directory root t))))

(ert-deftest t3-shell-restored-stash-close-reclaims-staged-not-original ()
  (t3-shell-restored-stash-test--with-shell
    ;; The same prompt may also contain a normal user-owned attachment.
    (t3-shell-attach-file original)
    (kill-buffer shell)
    (should-not (file-exists-p copy))
    (should-not (file-exists-p entry-dir))))

(ert-deftest t3-shell-restored-stash-close-reclaims-parked-queue-edit-draft ()
  (t3-shell-restored-stash-test--with-shell
    (cl-letf (((symbol-function 't3-shell-session-call)
               (lambda (_session _method _params callback)
                 (funcall callback '((text . "queued")) nil))))
      (t3-shell-queue-edit "queued-run"))
    (should-not t3-shell-compose--files)
    (should (equal copy (plist-get (car (plist-get t3-shell-compose--editing :stash-files)) :path)))
    (kill-buffer shell)
    (should-not (file-exists-p copy))
    (should-not (file-exists-p entry-dir))))

(ert-deftest t3-shell-restored-stash-close-waits-for-in-flight-attachment ()
  (t3-shell-restored-stash-test--with-shell
    (let ((sending (t3-shell-compose-take)))
      (kill-buffer shell)
      (should (file-exists-p copy))
      (t3-shell-compose-settle shell sending nil)
      (should-not (file-exists-p copy))
      (should-not (file-exists-p entry-dir)))))

(ert-deftest t3-shell-restored-stash-cleanup-preserves-unowned-sibling ()
  (t3-shell-restored-stash-test--with-shell
    ;; Do not recursively remove anything else that still occupies the entry.
    (let ((sibling (expand-file-name "still-held" entry-dir)))
      (with-temp-file sibling (insert "kept"))
      (kill-buffer shell)
      (should-not (file-exists-p copy))
      (should (file-exists-p sibling)))))

(ert-deftest t3-shell-restored-stash-restashing-keeps-new-indexed-copy ()
  (t3-shell-restored-stash-test--with-shell
    (t3-shell-stash-prompt)
    (let* ((new-entry (car (t3-shell-stash-entries)))
           (new-copy (plist-get (car (plist-get new-entry :files)) :file)))
      (should-not (file-exists-p entry-dir))
      (kill-buffer shell)
      (should (file-exists-p new-copy))
      (should (equal new-entry (car (t3-shell-stash-entries)))))))

(provide 't3-shell-restored-stash-unit)
;;; t3-shell-restored-stash-unit.el ends here
