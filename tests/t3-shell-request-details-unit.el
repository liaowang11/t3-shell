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
                (dolist (line '("Server: same label" "Origin: https://one" "Server ID: env1"
                                "Thread: th1" "Request: rq1" "Command env1/th1/rq1" "Please review."))
                  (should (member line (split-string original "\n")))))
              (with-current-buffer (car shells)
                (push (window-buffer (t3-shell-view-request "rq2")) details))
              ;; Viewing selects the window, so go back for the next one.
              (with-current-buffer (car shells)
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

(ert-deftest t3-shell-request-view-is-named-after-the-thread ()
  "The ids are in the text; in the mode line they hide everything else."
  (let ((shell (t3-shell-request-test--shell "https://one" "env1" "th1" '("rq1"))) view)
    (save-window-excursion
      (unwind-protect
          (progn (with-current-buffer shell (setq view (window-buffer (t3-shell-view-request "rq1"))))
                 (should (equal "*T3 Request: same title*" (buffer-name view))))
        (when view (kill-buffer view))
        (kill-buffer shell)))))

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

(ert-deftest t3-shell-request-details-show-the-change-and-answer-it ()
  (save-window-excursion
    (let* ((shell (t3-shell-request-test--shell "https://one" "env1" "th1" '("rq1" "rq2")))
           (session (t3-shell-buffer-session shell))
           (rows (alist-get 'visibleTurnItems (t3-shell-session-projection session)))
           ;; As ACP agents name them: the same id, a different strength.
           (ref '((nativeId . "call_1") (strength . "weak")))
           answered)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-session-call)
                     (lambda (_session method params &rest _) (push (list method (alist-get 'decision params)) answered))))
            (push `(nativeItemRef . ,ref) (alist-get 'item (nth 0 rows)))
            (push '(options . (((decision . "accept") (label . "Yes")) ((decision . "decline") (label . "No"))))
                  (alist-get 'item (nth 0 rows)))
            (setf (alist-get 'visibleTurnItems (t3-shell-session-projection session))
                  (append rows `(((sourceItemId . "f") (item (id . "f") (type . "file_change")
                                                             (nativeItemRef . ((nativeId . "call_1") (strength . "strong")))
                                                             (diffStr . "@@ -1 +1 @@\n-old line\n+new line\n"))))))
            (switch-to-buffer shell)
            (goto-char (point-min))
            (while (not (equal "rq1" (get-text-property (point) 't3-shell-request))) (forward-line 1))
            (t3-shell-view-request "rq1")
            (let ((view (current-buffer)))
              (should (eq view (window-buffer (selected-window))))
              ;; The question comes first, then the change, coloured, then where it comes from.
              (should (looking-at-p "Command env1/th1/rq1"))
              (search-forward "+new line")
              (should (get-text-property (- (point) 3) 'face))
              (should (search-forward "Request: rq1" nil t))
              (should (equal " y Yes   n No   q Close" (substring-no-properties (t3-shell-requests--view-header))))
              ;; Only what the request offers.
              (should-error (call-interactively (key-binding "!")) :type 'user-error)
              (should-not answered)
              (call-interactively (key-binding "y"))
              (should (equal '(("respond" "accept")) answered))
              (should (eq shell (window-buffer (selected-window))))
              ;; Back at the prompt, as after answering on the card.
              (should (= (point-max) (window-point)))
              (should-not (buffer-live-p view))
              ;; The process is gone: say so, and offer no answer.
              (setf (alist-get 'responseCapability (car (alist-get 'runtimeRequests (t3-shell-session-projection session))))
                    '((type . "not_resumable")))
              (goto-char (point-min))
              (while (not (equal "rq1" (get-text-property (point) 't3-shell-request))) (forward-line 1))
              (with-current-buffer (window-buffer (t3-shell-view-request "rq1"))
                (should (string-search "Provider process is gone" (t3-shell-requests--view-header)))
                (should-error (call-interactively (key-binding "y")) :type 'user-error)
                (should (= 1 (length answered)))
                (quit-window))
              (switch-to-buffer shell)
              ;; Answered meanwhile: say so, and do not answer twice.
              (goto-char (point-min))
              (while (not (equal "rq1" (get-text-property (point) 't3-shell-request))) (forward-line 1))
              (setq view (window-buffer (t3-shell-view-request "rq1")))
              (setf (alist-get 'status (car (alist-get 'runtimeRequests (t3-shell-session-projection session)))) "resolved")
              (switch-to-buffer view)
              (should (string-search "Already answered" (t3-shell-requests--view-header)))
              (should-error (call-interactively (key-binding "n")) :type 'user-error)
              (should (= 1 (length answered)))
              (let ((before (length t3-shell--subscriptions)))
                (kill-buffer view)
                (should (= (1- before) (length t3-shell--subscriptions))))))
        (kill-buffer shell)))))

(ert-deftest t3-shell-request-view-loads-the-change ()
  "T3 streams an edit without its diff, and sends the whole item on demand."
  (save-window-excursion
    (let* ((shell (t3-shell-request-test--shell "https://one" "env1" "th1" '("rq1")))
           (session (t3-shell-buffer-session shell))
           (rows (alist-get 'visibleTurnItems (t3-shell-session-projection session)))
           (change '((id . "f") (type . "file_change") (status . "pending") (updatedAt . "t1")
                     (nativeItemRef . ((nativeId . "call_1") (strength . "strong")))))
           asked view)
      (setf (t3-shell-env-state (t3-shell-session-env session)) 'connected
            (alist-get 'requestKind (alist-get 'item (car rows))) "file-change")
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-request)
                     (lambda (_env method params &optional callback) (push (list method params callback) asked))))
            (setq view (window-buffer (with-current-buffer shell (t3-shell-view-request "rq1"))))
            (with-current-buffer view
              ;; Codex and Claude: T3 has no change to show yet.
              (should (string-search "The agent sent no diff with this request." (buffer-string)))
              (should-not asked)
              ;; It arrives: ask for its diff, once.
              (push '(nativeItemRef . ((nativeId . "call_1") (strength . "weak"))) (alist-get 'item (car rows)))
              (setf (alist-get 'visibleTurnItems (t3-shell-session-projection session))
                    (append rows `(((sourceItemId . "sf") (sourceThreadId . "th0") (item . ,change)))))
              (dotimes (_ 2) (t3-shell--emit "projection" session))
              (should (string-search "Loading the change…" (buffer-string)))
              (should-not (string-search "sent no diff" (buffer-string)))
              (should (equal '("turn-item") (mapcar #'car asked)))
              (should (equal "sf" (alist-get 'itemId (nth 1 (car asked)))))
              (should (equal "th0" (alist-get 'threadId (nth 1 (car asked)))))
              (search-forward "Thread: ")
              (funcall (nth 2 (car asked)) `((item . ((diffStr . "@@ -1 +1 @@\n-old line\n+new line\n") ,@change))) nil)
              (goto-char (point-min))
              (should (search-forward "+new line\n\nServer:" nil t))
              (should-not (string-search "Loading" (buffer-string)))))
        (when view (kill-buffer view))
        (kill-buffer shell)))))

(ert-deftest t3-shell-request-view-follows-a-reopened-thread ()
  (let* ((ask '((id . "a") (type . "approval_request") (status . "waiting") (requestId . "r1") (requestKind . "file-change")
                (prompt . "edit x") (nativeItemRef . ((nativeId . "n1")))))
         (change '((id . "c") (type . "file_change") (status . "running") (fileName . "x.el") (nativeItemRef . ((nativeId . "n1")))
                   (diffStr . "--- a\n+++ b\n@@ -1 +1 @@\n-old\n+brand new line\n")))
         (env (t3-shell-env--make :url "https://reopened" :id "e" :state 'connected))
         (open (lambda ()
                 (let ((session (t3-shell-make-session env "th")))
                   (setf (t3-shell-session-projection session)
                         `((runtimeRequests . (((id . "r1") (status . "pending")))) (visibleTurnItems . (((item . ,ask))))))
                   (t3-shell--session-buffer session)
                   (t3-shell-requests-view session "r1")
                   session)))
         view)
    (cl-letf (((symbol-function 't3-shell-request) #'ignore))
      (save-window-excursion
        (unwind-protect
            (progn
              (let ((first (funcall open)))
                (setq view (current-buffer))
                (kill-buffer (t3-shell-session-buffer first)))
              (let ((session (funcall open)))
                (should (eq view (current-buffer)))
                (setf (alist-get 'visibleTurnItems (t3-shell-session-projection session)) `(((item . ,change)) ((item . ,ask))))
                (t3-shell--emit "projection" session)
                (should (string-search "brand new line" (with-current-buffer view (buffer-string))))
                (kill-buffer (t3-shell-session-buffer session))))
          (when (buffer-live-p view) (kill-buffer view)))))))

(provide 't3-shell-request-details-unit)
;;; t3-shell-request-details-unit.el ends here
