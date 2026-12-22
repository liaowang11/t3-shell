;;; t3-shell-request-details-unit.el --- Approval review and focus tests -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)

(defun t3-shell-request-test--shell (origin env-id thread ids)
  "Make an offline shell at ORIGIN with pending approvals IDS."
  (let* ((env (t3-shell-env--make :url origin :name "same label" :id env-id))
         (session (t3-shell-make-session env thread)))
    (setf (t3-shell-session-projection session)
          `((thread . ((id . ,thread) (title . "same title")))
            (runtimeRequests . ,(mapcar (lambda (id) `((id . ,id) (status . "pending"))) ids))
            (visibleTurnItems .
                              ,(mapcar (lambda (id)
                                         `((sourceItemId . ,id)
                                           (item (id . ,id) (requestId . ,id) (type . "approval_request")
                                                 (requestKind . "command") (status . "pending")
                                                 (prompt . ,(format "Command %s/%s/%s" env-id thread id))
                                                 (reason . "Please review."))))
                                       ids))))
    (t3-shell--session-buffer session)))

(ert-deftest t3-shell-request-details-isolate-origin-environment-thread-and-request ()
  ;; Exercise the inline card's actual v binding with deliberately colliding
  ;; labels, thread titles and request IDs.  Preserve the first view verbatim.
  (let (shells details)
    (save-window-excursion
      (unwind-protect
          (let ((open-card (lambda (shell)
                             (with-current-buffer shell
                               (t3-shell-jump-to-request)
                               (window-buffer
                                (call-interactively
                                 (lookup-key (get-text-property (point) 'keymap) (kbd "v"))))))))
            (push (t3-shell-request-test--shell "https://one" "env1" "th1" '("rq2" "rq1")) shells)
            (let* ((first (funcall open-card (car shells)))
                   (original (with-current-buffer first (buffer-string))))
              (push first details)
              (with-current-buffer first
                (should buffer-read-only)
                (should (derived-mode-p 'special-mode))
                (dolist (line '("Environment: same label" "Origin: https://one" "Environment ID: env1"
                                "Thread: th1" "Request: rq1" "Command env1/th1/rq1" "Please review."))
                  (should (member line (split-string original "\n")))))
              (with-current-buffer (car shells)
                (push (window-buffer (t3-shell-view-request "rq2")) details)
                (should (eq first (window-buffer (t3-shell-view-request "rq1")))))
              (dolist (case '(("https://one" "env1" "th2")
                              ("https://one" "replacement" "th1")
                              ("https://two" "env1" "th1")))
                (push (apply #'t3-shell-request-test--shell (append case '(("rq1")))) shells)
                (push (funcall open-card (car shells)) details))
              (should (= 5 (length (delete-dups (copy-sequence details)))))
              (should (equal original (with-current-buffer first (buffer-string))))))
        (mapc #'kill-buffer details)
        (mapc #'kill-buffer shells)))))

(ert-deftest t3-shell-request-arrival-protects-composition-but-keeps-manual-jump ()
  (let ((shell (t3-shell-request-test--shell "https://one" "env1" "th1" '("rq1"))))
    (unwind-protect
        (with-current-buffer shell
          (dolist (state '(idle text files opening editing saving fresh sending))
            (t3-shell--set-input (if (eq state 'text) "partway through a thought" ""))
            (let ((t3-shell-compose--files (and (eq state 'files) '((:path "/tmp/staged.txt"))))
                  (t3-shell-compose--opening-edit (eq state 'opening))
                  (t3-shell-compose--editing (pcase state ('editing '(:run-id "q")) ('saving '(:run-id "q" :saving t))))
                  (t3-shell-compose--fresh (eq state 'fresh))
                  (t3-shell-compose--sending (if (eq state 'sending) 1 0)))
              (ert-info ((format "Composer state: %s" state))
                (goto-char (point-max))
                ;; Use the real session subscription, including its rerender.
                ;; Batch Emacs is never idle; the user of this test is.
                (cl-letf (((symbol-function 'current-idle-time) (lambda () '(0 5 0 0))))
                  (t3-shell--emit "permission-request" t3-shell--session))
                (if (eq state 'idle)
                    (should (get-text-property (point) 't3-shell-request))
                  (should (= (point) (point-max)))
                  (t3-shell-jump-to-request)
                  (should (get-text-property (point) 't3-shell-request)))))))
      (kill-buffer shell))))

(provide 't3-shell-request-details-unit)
;;; t3-shell-request-details-unit.el ends here
