;;; t3-shell-actions-unit.el --- Workflow menu and send destinations -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell-actions)
(require 't3-shell-viewport)
(require 't3-shell-projects)

(defmacro t3-actions-test--with-shell (&rest body)
  "Give BODY an isolated live shell and collect helper requests in CALLS."
  (declare (indent 0))
  `(let* ((t3-shell--sessions nil)
          (t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (env (t3-shell-env--make :url "https://pn50.invalid" :id "env1" :name "PN50" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (t3-shell--session-buffer session))
          calls)
     (puthash (t3-shell-env-url env) env t3-shell--environments)
     (puthash (t3-shell-env-url env) '(((id . "p1") (title . "Demo") (workspaceRoot . "/main"))) t3-shell--projects)
     (setf (t3-shell-session-projection session)
           '((thread . ((projectId . "p1") (title . "Fix tests") (branch . "topic") (worktreePath . "/trees/x"))))
           (t3-shell-session-status session) 'done)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (e method params &optional callback _timeout)
                  (push (list e method params) calls) (when callback (funcall callback nil nil)))))
       (unwind-protect (with-current-buffer shell ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-actions-test--select (label &optional before-return)
  (cl-letf (((symbol-function 'completing-read)
             (lambda (_prompt table &rest _)
               (should (member label (all-completions "" table)))
               (when before-return (funcall before-return))
               label)))
    (t3-shell-actions)))

(ert-deftest t3-shell-actions-five-surfaces-keep-existing-keys ()
  (dolist (map (list t3-shell-mode-map t3-shell-sidebar-mode-map t3-shell-projects-mode-map
                     t3-shell-viewport-view-mode-map t3-shell-viewport-compose-mode-map))
    (should (eq 't3-shell-actions (lookup-key map (kbd "C-c .")))))
  (should (eq 't3-shell-sidebar-menu (lookup-key t3-shell-sidebar-mode-map (kbd "."))))
  (should (eq 't3-shell-interrupt (lookup-key t3-shell-mode-map (kbd "C-c C-c"))))
  (should (eq 't3-shell-viewport-compose-submit (lookup-key t3-shell-viewport-compose-mode-map (kbd "C-c C-c")))))

(ert-deftest t3-shell-actions-opening-cancelling-does-not-fetch-or-send ()
  (t3-actions-test--with-shell
    (t3-shell--set-input "do not send")
    (let (read-prompt)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (prompt table &rest _)
                   (setq read-prompt prompt)
                   (should (member "Send prompt" (all-completions "" table)))
                   (signal 'quit nil))))
        (should (eq 'quit (condition-case nil (t3-shell-actions) (quit 'quit)))))
      (dolist (part '("PN50" "https://pn50.invalid" "Demo" "/trees/x" "Fix tests"))
        (should (string-search part read-prompt))))
    (should (equal "do not send" (t3-shell--input)))
    (should-not calls)))

(ert-deftest t3-shell-actions-same-destination-in-both-composers ()
  (t3-actions-test--with-shell
    (let ((label (t3-shell--destination-label session)))
      (dolist (part '("PN50" "Demo" "⑂ topic" "Fix tests")) (should (string-search part label)))
      (should (string-search (concat "To: " label) (t3-shell--header-line)))
      (with-current-buffer (t3-shell-viewport-compose)
        (should (string-search (concat "To: " label) (t3-shell-viewport--header-line))))
      (puthash "https://second.invalid" (t3-shell-env--make :url "https://second.invalid" :name "PN50")
               t3-shell--environments)
      (should (string-search "https://pn50.invalid" (t3-shell--destination-label session))))
    (setf (t3-shell-session-projection session) nil)
    (should (string-search "checkout unknown" (t3-shell--destination-label session)))
    (should-not (string-search default-directory (t3-shell--destination-label session)))))

(ert-deftest t3-shell-actions-explicit-send-steer-queue-ignore-key-preset ()
  (t3-actions-test--with-shell
    (dolist (profile '(t3-shell agent-shell))
      (setq-local t3-shell-busy-key-profile profile)
      (dolist (viewport '(nil t))
        (dolist (case '(("Send prompt" done nil) ("Steer running turn now" working "steer")
                        ("Queue prompt after this turn" working "queue")))
          (setf (t3-shell-session-status session) (nth 1 case))
          (with-current-buffer (if viewport (t3-shell-viewport-compose) shell)
            (if viewport (insert "payload") (t3-shell--set-input "payload"))
            (let ((entry (assoc (car case) (t3-shell-actions--choices))))
              (should entry)
              (should (eq (nth 2 entry)
                          (if (or (eq 'done (nth 1 case))
                                  (eq (eq profile 'agent-shell) (equal (nth 2 case) "queue")))
                              (if viewport 't3-shell-viewport-compose-submit 't3-shell-return)
                            (if viewport 't3-shell-viewport-compose-alternate-submit 't3-shell-alternate-return)))))
            (t3-actions-test--select (car case)))
          (pcase-let ((`(,e ,method ,params) (car calls)))
            (should (eq env e))
            (should (equal "send" method))
            (should (equal "t1" (alist-get 'threadId params)))
            (should (equal (nth 2 case) (alist-get 'mode params)))
            (should (equal "payload" (alist-get 'text params)))))))))

(ert-deftest t3-shell-actions-stale-selection-never-answers-a-request ()
  (t3-actions-test--with-shell
    (t3-shell--set-input "my staged text")
    (should-error
     (t3-actions-test--select "Send prompt"
                              (lambda () (setf (alist-get 'runtimeRequests (t3-shell-session-projection session))
                                               '(((id . "permission") (status . "pending"))))))
     :type 'user-error)
    (should-not (assoc "Send prompt" (t3-shell-actions--choices)))
    (should (assoc "Inspect pending request in this thread" (t3-shell-actions--choices)))
    (should (equal "my staged text" (t3-shell--input)))
    (should-not calls)))

(ert-deftest t3-shell-actions-does-not-submit-a-special-or-parked-composition ()
  (t3-actions-test--with-shell
    (dolist (special '(t3-shell-compose--editing t3-shell-compose--opening-edit
                       t3-shell-lifecycle--rewind-pending t3-shell-compose--fresh))
      (t3-shell--set-input "draft")
      (cl-progv (list special) '(t) (should-not (t3-shell-actions--submission session))))
    (t3-shell--set-input "/model")
    (should-not (t3-shell-actions--submission session))
    (t3-shell--set-input "")
    (with-current-buffer (t3-shell-viewport-compose)
      (insert "do not combine")
      (with-current-buffer shell (t3-shell--set-input "parked"))
      (should-not (t3-shell-actions--submission session))
      (should (equal "do not combine" (buffer-string))))
    (should (equal "parked" (t3-shell--input)))
    (should-not calls)))

(ert-deftest t3-shell-actions-refuses-a-new-row-under-the-menu ()
  (with-temp-buffer
    (t3-shell-sidebar-mode)
    (let ((a (t3-shell-env--make :url "https://one.invalid" :name "host"))
          (b (t3-shell-env--make :url "https://two.invalid" :name "host"))
          (inhibit-read-only t))
      (insert (propertize "Same title" 't3-shell-sidebar-row (cons a '((id . "t1")))))
      (goto-char (point-min))
      (cl-letf (((symbol-function 't3-shell-sidebar-activate) (lambda () (interactive) (ert-fail "stale row opened"))))
        (should-error
         (t3-actions-test--select
          "Open this thread"
          (lambda () (put-text-property (point-min) (point-max) 't3-shell-sidebar-row (cons b '((id . "t1"))))))
         :type 'user-error)))))

(ert-deftest t3-shell-actions-will-not-send-a-replaced-draft ()
  (t3-actions-test--with-shell
    (t3-shell--set-input "the intended draft")
    (should-error (t3-actions-test--select "Send prompt" (lambda () (t3-shell--set-input "replacement")))
                  :type 'user-error)
    (should (equal "replacement" (t3-shell--input)))
    (should-not calls)))

(ert-deftest t3-shell-actions-projects-empty-or-host-status-is-not-a-checkout ()
  (with-temp-buffer
    (t3-shell-projects-mode)
    (dolist (id '(nil (status "https://remote.invalid") (connection "server")))
      (cl-letf (((symbol-function 'tabulated-list-get-id) (lambda () id)))
        (let ((options (t3-shell-actions--choices)))
          (should-not (assoc "New draft in this project" options))
          (should (assoc "Connect to a server" options)))))))

;;;; Viewport buffers

(defun t3-actions-test--queue (session run-id)
  "Give SESSION one queued prompt, RUN-ID."
  (setf (alist-get 'runs (t3-shell-session-projection session))
        `(((id . ,run-id) (status . "queued") (userMessageId . ,(concat "m-" run-id))))
        (alist-get 'messages (t3-shell-session-projection session))
        `(((id . ,(concat "m-" run-id)) (text . ,(concat "queued " run-id))))))

(defun t3-actions-test--answers (&rest answers)
  "A `completing-read' stub returning ANSWERS in turn; each a string or function."
  (lambda (prompt table &rest _)
    (let ((answer (pop answers)))
      (if (functionp answer) (funcall answer prompt table) answer))))

(ert-deftest t3-shell-actions-viewport-offers-shell-workflows ()
  (require 't3-shell-review)
  (t3-actions-test--with-shell
    (t3-actions-test--queue session "r1")
    (with-current-buffer (t3-shell-viewport-view)
      (let ((labels (mapcar #'car (t3-shell-actions--choices))))
        (dolist (label '("Find a message in this thread" "Review work in this thread"
                         "Inspect queued prompts" "Follow up from the minibuffer"))
          (should (member label labels)))))
    (with-current-buffer (t3-shell-viewport-compose)
      (let ((labels (mapcar #'car (t3-shell-actions--choices))))
        (should (member "Inspect queued prompts" labels))
        (should (member "Review work in this thread" labels))
        (should-not (member "Find a message in this thread" labels))))))

(ert-deftest t3-shell-actions-viewport-queue-acts-on-its-own-shell ()
  (t3-actions-test--with-shell
    (t3-actions-test--queue session "r1")
    (let* ((other (t3-shell-make-session env "t2"))
           (other-shell (t3-shell--session-buffer other)))
      (unwind-protect
          (progn
            (setf (t3-shell-session-projection other) (copy-tree (t3-shell-session-projection session)))
            (t3-actions-test--queue other "r2")
            (with-current-buffer (t3-shell-viewport-view)
              ;; The other shell is the most recent T3 buffer.
              (switch-to-buffer other-shell)
              (set-buffer (t3-shell-viewport-buffer shell t))
              (cl-letf (((symbol-function 'completing-read)
                         (t3-actions-test--answers
                          "Inspect queued prompts"
                          (lambda (_prompt table)
                            (let ((all (all-completions "" table)))
                              (should-not (seq-find (lambda (c) (string-search "queued r2" c)) all))
                              (seq-find (lambda (c) (string-search "queued r1" c)) all)))
                          "remove")))
                (t3-shell-actions)))
            (pcase-let ((`(,e ,method ,params) (car calls)))
              (should (eq env e))
              (should (equal "cancel-queued-prompt" method))
              (should (equal "r1" (alist-get 'runId params)))
              (should (equal "t1" (alist-get 'threadId params)))))
        (kill-buffer other-shell)))))

(ert-deftest t3-shell-actions-viewport-review-work-targets-its-thread ()
  (require 't3-shell-review)
  (t3-actions-test--with-shell
    (setf (t3-shell-session-env-id session) "env1")
    (let (review-prompt)
      (with-current-buffer (t3-shell-viewport-view)
        (cl-letf (((symbol-function 'completing-read)
                   (t3-actions-test--answers
                    "Review work in this thread"
                    (lambda (prompt _table) (setq review-prompt prompt) "Close without changes"))))
          (t3-shell-actions)))
      (should (string-search "Fix tests [t1]" review-prompt)))))

(ert-deftest t3-shell-actions-viewport-find-shows-the-match-page ()
  (t3-actions-test--with-shell
    (setf (alist-get 'runs (t3-shell-session-projection session))
          '(((id . "r") (status . "completed") (startedAt . "2026-12-01T00:00:00Z")
             (completedAt . "2026-12-01T00:00:09Z")))
          (alist-get 'visibleTurnItems (t3-shell-session-projection session))
          (cl-loop for (id type text run) in '(("u1" "user_message" "first ask")
                                               ("tool" "command_execution" "ls" "r")
                                               ("a1" "assistant_message" "an early needle here" "r")
                                               ("final" "assistant_message" "finished" "r")
                                               ("u2" "user_message" "second ask") ("a2" "assistant_message" "other"))
                   collect `((sourceItemId . ,(concat "s" id))
                             (item . ((id . ,id) (type . ,type) (text . ,text) (messageId . ,(concat "m" id))
                                      (runId . ,run) (status . "completed"))))))
    (t3-shell-rerender)
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (e method params &optional callback _timeout)
                 (push (list e method params) calls)
                 (when callback
                   (funcall callback (and (equal method "find")
                                          '((total . 1) (index . 0) (match . ((messageId . "ma1")))))
                            nil)))))
      (with-current-buffer (t3-shell-viewport-view)
        (should (equal '(2 . 2) (t3-shell-viewport-position)))
        (should-not (t3-shell-viewport--page-of-key (t3-shell-viewport-pages session) "a1"))
        (cl-letf (((symbol-function 'completing-read)
                   (t3-actions-test--answers "Find a message in this thread"))
                  ((symbol-function 'read-string) (lambda (&rest _) "needle")))
          (t3-shell-actions))
        (should (equal "find" (nth 1 (car (last calls)))))
        (should (equal "t1" (alist-get 'threadId (nth 2 (car (last calls))))))
        (should (equal '(1 . 2) (t3-shell-viewport-position)))
        (should (looking-at-p "needle"))))))

(provide 't3-shell-actions-unit)
;;; t3-shell-actions-unit.el ends here
