;;; shell-guest.el --- T3 Shell: send or dismiss a guest's message -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-recall-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-guest)
(require 't3-shell-sidebar)
(require 't3-shell-viewport)

(defun t3-guest-stock--share (thread-id &rest messages)
  "Give THREAD-ID a guest called Ana who wrote MESSAGES, in this fixture's database."
  (let* ((db (sqlite-open (car (directory-files-recursively (expand-file-name "t3-home" (getenv "FIXTURE")) "\\`statev2\\.sqlite\\'"))))
         (time (lambda (seconds) (format-time-string "%FT%T.000Z" (time-add nil seconds) t)))
         (share `((id . "share-1") (host . "machine.invalid") (createdAt . ,(funcall time 0))
                  (expiresAt . ,(funcall time 3600)) (guestName . "Ana")
                  (messages . ,(vconcat (mapcar (pcase-lambda (`(,id . ,text))
                                                  `((id . ,id) (text . ,text) (status . "pending") (submittedAt . ,(funcall time 0))))
                                                messages))))))
    (unwind-protect
        (progn
          (sqlite-pragma db "busy_timeout = 5000")
          (unless (= 1 (sqlite-execute db "UPDATE orchestration_v2_projection_threads
SET payload_json = json_set(payload_json, '$.guestShare', json(?)) WHERE thread_id = ?"
                                       (list (json-serialize share) thread-id)))
            (error "The shared thread is not in T3's database")))
      (sqlite-close db))))

(defun t3-guest-stock--status (shell id)
  "What T3 says became of guest message ID in SHELL's thread."
  (alist-get 'status (seq-find (lambda (message) (equal id (alist-get 'id message)))
                               (t3-shell-get (t3-shell-session-projection (t3-shell-test-session shell))
                                             'thread 'guestShare 'messages))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (shell (t3-recall-test-launch env (t3-shell-test-project env (getenv "T3_TEST_GUEST")) "Start the shared work"))
          id)
     (t3-shell-test-wait "the owner's turn" (lambda () (and (t3-shell-test-text shell "OWNER-DONE") (eq 'done (t3-shell-test-status shell)))) 60)
     (setq id (t3-shell-session-thread-id (t3-shell-test-session shell)))
     (t3-guest-stock--share id '("g1" . "Try tabs instead") '("g2" . "Delete everything"))
     ;; T3 publishes the thread with its next change.
     (with-current-buffer shell (t3-shell-rename "Shared work"))
     (t3-shell-test-wait "the guest's messages" (lambda () (t3-shell-test-text shell "Try tabs instead")) 20)
     (t3-shell-test-wait "the row that says so"
                         (lambda () (equal "Request" (t3-shell-sidebar-status-label (t3-shell-row env id)))) 20)
     (unless (= 1 (t3-shell-sidebar-need-you-count)) (error "The sidebar does not count the thread"))
     (princ "A guest's messages show in the shell, and the sidebar says Request.\n")
     (t3-stock-snap "01-guest-messages")
     (with-current-buffer (t3-shell-viewport-buffer shell)
       (t3-shell-viewport--render)
       (goto-char (point-min))
       (search-forward "Delete everything")
       (search-backward "[ Dismiss ]")
       (t3-shell-ui-press))
     (t3-shell-test-wait "the dismissal" (lambda () (equal "dismissed" (t3-guest-stock--status shell "g2"))) 20)
     (when (t3-shell-test-text shell "Delete everything") (error "A dismissed message still shows"))
     (princ "T3 took the dismissal made in the viewport.\n")
     (with-current-buffer shell (t3-shell-guest-send))
     (t3-shell-test-wait "the agent's answer to the guest"
                         (lambda () (and (t3-shell-test-text shell "GUEST-DONE") (eq 'done (t3-shell-test-status shell)))) 60)
     (unless (equal "sent" (t3-guest-stock--status shell "g1")) (error "T3 does not say it sent the message"))
     (unless (t3-shell-test-text shell "From Ana, a guest") (error "The prompt does not name the guest"))
     (t3-shell-test-wait "a row that needs nobody" (lambda () (zerop (t3-shell-sidebar-need-you-count))) 20)
     (princ "The guest's message ran as a turn of its own, under the guest's name.\n")
     ;; Another client answers first: Emacs still shows the message, T3 knows better.
     (t3-guest-stock--share id '("g3" . "Too late"))
     (with-current-buffer shell (t3-shell-rename "Shared work again"))
     (t3-shell-test-wait "the late message" (lambda () (t3-shell-test-text shell "Too late")) 20)
     (t3-guest-stock--share id)
     (let (failure)
       (cl-letf (((symbol-function 'message) (lambda (text &rest args) (when text (setq failure (apply #'format text args))))))
         (with-current-buffer shell (t3-shell-guest-send))
         (t3-shell-test-wait "T3's refusal" (lambda () (and failure (string-search "answered already" failure))) 20))
       (unless (t3-shell-test-text shell "[ Send to agent ]") (error "The refused message lost its buttons"))
       (princ (format "%s\n" failure)))
     (t3-stock-snap "02-guest-answered"))))
