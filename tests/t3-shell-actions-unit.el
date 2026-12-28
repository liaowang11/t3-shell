;;; t3-shell-actions-unit.el --- Workflow menu and send destinations -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell-actions)
(require 't3-shell-viewport)
(require 't3-shell-projects)
(require 't3-shell-menu)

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

(ert-deftest t3-shell-actions-offer-only-what-the-server-has ()
  (t3-actions-test--with-shell
    (let ((offered (lambda () (assoc "Move this thread to another machine" (t3-shell-actions--choices)))))
      (should (funcall offered))
      (setf (t3-shell-env-missing-methods env) '("threadHandoff.options"))
      (should-not (funcall offered)))))

(ert-deftest t3-shell-actions-five-surfaces-keep-existing-keys ()
  (dolist (map (list t3-shell-mode-map t3-shell-sidebar-mode-map t3-shell-projects-mode-map
                     t3-shell-viewport-view-mode-map t3-shell-viewport-compose-mode-map))
    (should (eq 't3-shell-actions (lookup-key map (kbd "C-c .")))))
  (should (eq 't3-shell-actions (lookup-key t3-shell-sidebar-mode-map (kbd "."))))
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
                   (should (equal "Go to this thread's prompt" (car (all-completions "" table))))
                   (signal 'quit nil))))
        (should (eq 'quit (condition-case nil (t3-shell-actions) (quit 'quit)))))
      ;; The header above already names the server, project, branch and thread.
      (should (equal "T3 Actions: " read-prompt)))
    (should (equal "do not send" (t3-shell--input)))
    (should-not calls)))

(ert-deftest t3-shell-actions-same-destination-in-both-composers ()
  (t3-actions-test--with-shell
    (let ((label (string-join (t3-shell--destination-place session) " · ")))
      (dolist (part '("PN50" "Demo" "⑂ topic")) (should (string-search part label)))
      (should (string-search "Fix tests" (t3-shell--header-line)))
      (should (string-search (concat "To: " label) (t3-shell--header-line)))
      (with-current-buffer (t3-shell-viewport-compose)
        (should (string-search (concat "To: " label) (t3-shell-viewport--header-line))))
      (puthash "https://second.invalid" (t3-shell-env--make :url "https://second.invalid" :name "PN50")
               t3-shell--environments)
      (should (string-search "https://pn50.invalid" (string-join (t3-shell--destination-place session) " · "))))
    (setf (t3-shell-session-projection session) nil)
    (should (string-search "checkout unknown" (string-join (t3-shell--destination-place session) " · ")))
    (should-not (string-search default-directory (string-join (t3-shell--destination-place session) " · ")))))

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

(ert-deftest t3-shell-actions-does-not-submit-a-special-composition ()
  (t3-actions-test--with-shell
    (dolist (special '(t3-shell-compose--editing t3-shell-compose--opening-edit
                       t3-shell-lifecycle--rewind-pending t3-shell-compose--fresh))
      (t3-shell--set-input "draft")
      (cl-progv (list special) '(t) (should-not (t3-shell-actions--submission session))))
    (t3-shell--set-input "/model")
    (should-not (t3-shell-actions--submission session))
    (t3-shell--set-input "")
    (with-current-buffer (t3-shell-viewport-compose)
      (insert "/model")
      (should-not (t3-shell-actions--submission session))
      ;; Text in the shell does not keep the page from sending its own.
      (erase-buffer)
      (insert "do not combine")
      (with-current-buffer shell (t3-shell--set-input "in the shell"))
      (should (t3-shell-actions--submission session)))
    (should (equal "in the shell" (t3-shell--input)))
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
        (dolist (label '("Search this thread" "Review work in this thread"
                         "Inspect queued prompts" "Follow up from the minibuffer"))
          (should (member label labels)))))
    (with-current-buffer (t3-shell-viewport-compose)
      (let ((labels (mapcar #'car (t3-shell-actions--choices))))
        (should (member "Inspect queued prompts" labels))
        (should (member "Review work in this thread" labels))
        (should-not (member "Search this thread" labels))))))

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
                          "remove"))
                        ((symbol-function 'y-or-n-p) (lambda (question) (should (equal "Remove “queued r1”? " question)))))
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
      (should (equal "Review work: " review-prompt)))))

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
                   (t3-actions-test--answers "Search this thread"))
                  ((symbol-function 'read-string) (lambda (&rest _) "needle")))
          (t3-shell-actions))
        (should (equal "find" (nth 1 (car (last calls)))))
        (should (equal "t1" (alist-get 'threadId (nth 2 (car (last calls))))))
        (should (equal '(1 . 2) (t3-shell-viewport-position)))
        (should (looking-at-p "needle"))))))

;;;; Groups, thread and model commands, live keys

(defun t3-actions-test--table ()
  "The completion table `t3-shell-actions' offers here; nothing is chosen."
  (let (table)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt tbl &rest _) (setq table tbl) (signal 'quit nil))))
      (condition-case nil (t3-shell-actions) (quit nil)))
    table))

(defun t3-actions-test--meta (table prop)
  (completion-metadata-get (completion-metadata "" table nil) prop))

(defun t3-actions-test--key (label)
  "The key annotation `t3-shell-actions' shows for LABEL here."
  (let ((table (t3-actions-test--table)))
    (should (member label (all-completions "" table)))
    (string-trim (funcall (t3-actions-test--meta table 'annotation-function) label))))

(defun t3-actions-test--labels () (mapcar #'car (t3-shell-actions--choices)))

(defconst t3-actions-test--thread-labels
  '("Fork from the latest response" "Ask a side question in a side chat" "Open one of this thread's side chats"
    "Rename this thread" "Regenerate this thread's title" "Archive this thread" "Delete this thread"
    "Copy…" "New draft on this thread's branch"))

(defconst t3-actions-test--model-labels
  '("Change model" "Change reasoning effort" "Set a model option" "Change permissions"
    "Switch interaction mode: default or plan"))

(defun t3-actions-test--completed-response (session)
  (setf (alist-get 'visibleTurnItems (t3-shell-session-projection session))
        '(((sourceThreadId . "t1") (sourceItemId . "s1")
           (item . ((id . "a1") (type . "assistant_message") (status . "completed") (runId . "r1") (text . "Done.")))))))

(ert-deftest t3-shell-actions-menu-is-grouped-in-a-fixed-order ()
  (t3-actions-test--with-shell
    (t3-actions-test--completed-response session)
    (let* ((table (t3-actions-test--table))
           (group (t3-actions-test--meta table 'group-function))
           (labels (all-completions "" table))
           (groups (mapcar (lambda (label) (funcall group label nil)) labels)))
      (should group)
      (should (equal labels (t3-actions-test--labels)))
      (should (equal "Rename this thread" (funcall group "Rename this thread" t)))
      (should-not (memq nil groups))
      ;; Each heading once, contiguous, in this order.
      (should (equal '("This turn" "This thread" "Project and model" "Workspace" "Copy and link" "Go elsewhere")
                     (seq-uniq groups)))
      (should (equal (length (seq-uniq groups))
                     (1+ (seq-count #'null (cl-mapcar #'equal groups (cdr groups))))))
      (dolist (case '(("Go to this thread's prompt" . "This turn") ("Rename this thread" . "This thread")
                      ("Change model" . "Project and model") ("Open terminal in checkout" . "Workspace")
                      ("Copy…" . "Copy and link") ("Connect to a server" . "Go elsewhere")))
        (should (equal (cdr case) (funcall group (car case) nil)))))))

(ert-deftest t3-shell-actions-launched-thread-reaches-thread-and-model-commands ()
  (t3-actions-test--with-shell
    (let ((labels (t3-actions-test--labels)))
      (dolist (label (append (remove "Fork from the latest response" t3-actions-test--thread-labels)
                             t3-actions-test--model-labels
                             '("Copy, quote or open a link at point" "Show or hide tool calls")))
        (should (member label labels)))
      ;; Each of these would only signal a user error here.
      (dolist (label '("Fork from the latest response" "Fork from the response at point" "Unarchive this thread"
                       "Rewind to before the prompt at point" "Open the parent thread" "Merge this fork back into its source"
                       "Change this draft's checkout: branch or new worktree"))
        (should-not (member label labels)))
      (should-not (rassoc '(t3-shell-set-destination) (t3-shell-actions--choices))))
    (t3-actions-test--completed-response session)
    ;; The fixture's projection is a literal; change a copy.
    (setf (t3-shell-session-projection session) (copy-tree (t3-shell-session-projection session)))
    (setf (alist-get 'archivedAt (alist-get 'thread (t3-shell-session-projection session))) "2026-12-01T00:00:00Z"
          (alist-get 'lineage (alist-get 'thread (t3-shell-session-projection session)))
          '((parentThreadId . "t0") (relationshipToParent . "fork") (sideChat . t)))
    (let ((labels (t3-actions-test--labels)))
      (dolist (label '("Fork from the latest response" "Unarchive this thread" "Open the parent thread"
                       "Merge this fork back into its source"))
        (should (member label labels)))
      (should-not (member "Archive this thread" labels))
      (should-not (member "Ask a side question in a side chat" labels)))
    ;; Point on that response.
    (let ((inhibit-read-only t))
      (save-excursion
        (goto-char (point-min))
        (insert (propertize "answer\n" 't3-shell-row
                            (car (alist-get 'visibleTurnItems (t3-shell-session-projection session)))))))
    (goto-char (point-min))
    (should (member "Fork from the response at point" (t3-actions-test--labels)))
    (should (member "Show recorded changes for the run at point" (t3-actions-test--labels)))
    ;; Effort and options are offered only when cached launch options allow them.
    (setq-local t3-shell--launch-options '((models . [])))
    (cl-letf (((symbol-function 't3-shell--descriptors) (lambda (_options) '(nil))))
      (should-not (member "Change reasoning effort" (t3-actions-test--labels)))
      (should-not (member "Set a model option" (t3-actions-test--labels))))
    (cl-letf (((symbol-function 't3-shell--descriptors)
               (lambda (_options) '(nil ((id . "effort") (type . "select"))))))
      (should (member "Change reasoning effort" (t3-actions-test--labels)))
      (should (member "Set a model option" (t3-actions-test--labels))))
    (should-not calls)))

(ert-deftest t3-shell-actions-draft-offers-destination-and-branches-only ()
  (t3-actions-test--with-shell
    (let* ((draft (t3-shell-make-session env nil (list :project-id "p1")))
           (side (t3-shell-make-session env nil (list :project-id "p1" :side-parent "t1")))
           (buffers (list (t3-shell--session-buffer draft) (t3-shell--session-buffer side))))
      (unwind-protect
          (progn
            (with-current-buffer (car buffers)
              (let ((labels (t3-actions-test--labels)))
                (dolist (label (append '("Change this draft's project"
                                         "Change this draft's checkout: branch or new worktree")
                                       t3-actions-test--model-labels))
                  (should (member label labels)))
                (dolist (label t3-actions-test--thread-labels) (should-not (member label labels))))
              (setf (t3-shell-session-draft draft)
                    (plist-put (t3-shell-session-draft draft) :workspace-strategy '((type . "worktree") (baseRef . "main"))))
              (should (member "Change this draft's checkout: branch or new worktree" (t3-actions-test--labels))))
            (with-current-buffer (cadr buffers)
              (let ((labels (t3-actions-test--labels)))
                (should (member "Change model" labels))
                (dolist (label (append '("Change this draft's project"
                                         "Change this draft's checkout: branch or new worktree")
                                       t3-actions-test--thread-labels))
                  (should-not (member label labels))))))
        (mapc #'kill-buffer buffers)))
    (should-not calls)))

(ert-deftest t3-shell-actions-keys-come-from-the-live-keymaps ()
  (t3-actions-test--with-shell
    (should (equal "C-c C-x r" (t3-actions-test--key "Rename this thread")))
    (should (equal "C-c C-v" (t3-actions-test--key "Change model")))
    (should (equal "C-c C-w" (t3-actions-test--key "Copy, quote or open a link at point")))
    ;; A rebound prefix shows as rebound.
    (let ((map (make-sparse-keymap)))
      (set-keymap-parent map t3-shell-mode-map)
      (define-key map (kbd "C-c C-x") #'undefined)
      (define-key map (kbd "C-c x") t3-shell-thread-map)
      (use-local-map map)
      (should (equal "C-c x r" (t3-actions-test--key "Rename this thread")))
      (use-local-map t3-shell-mode-map))
    (with-current-buffer (t3-shell-viewport-view)
      (should (equal "C-c C-x r" (t3-actions-test--key "Rename this thread")))
      (should (equal "C-c C-v" (t3-actions-test--key "Change model"))))
    (should-not calls)))

(ert-deftest t3-shell-actions-viewport-runs-thread-commands-in-its-shell ()
  (t3-actions-test--with-shell
    (t3-actions-test--completed-response session)
    (with-current-buffer (t3-shell-viewport-view)
      (let ((labels (t3-actions-test--labels)))
        (dolist (label (append t3-actions-test--thread-labels t3-actions-test--model-labels))
          (should (member label labels)))
        (should (member "Copy, quote or open a link at point" labels))
        ;; Its pages follow the shell's tool visibility, but it is not a prompt.
        (should (member "Show or hide tool calls" labels))
        (dolist (label '("Rewind to before the prompt at point"
                         "Stash the prompt or restore a stashed one"))
          (should-not (member label labels))))
      (should-not calls)
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Renamed")))
        (t3-actions-test--select "Rename this thread")))
    (pcase-let ((`(,e ,method ,params) (car calls)))
      (should (eq env e))
      (should (equal "thread-organize" method))
      (should (equal "t1" (alist-get 'threadId params)))
      (should (equal "rename" (alist-get 'action params)))
      (should (equal "Renamed" (alist-get 'title params))))))

(defmacro t3-actions-test--with-sidebar (&rest body)
  "Run BODY in a sidebar whose rows are threads \"a\", \"b\" and \"c\", point on \"a\"."
  (declare (indent 0))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (env (t3-shell-env--make :url "https://one.invalid" :name "host" :id "e" :state 'connected))
          calls)
     (puthash (t3-shell-env-url env) env t3-shell--environments)
     (t3-shell--apply-rows env (mapcar (lambda (id) `((id . ,id) (title . ,(upcase id)) (projectId . "p1") (shelf . "active")
                                                      (canSnooze . t) (updatedAt . "2026-12-01T00:00:00Z")))
                                       '("a" "b" "c")))
     (cl-letf (((symbol-function 't3-shell-thread-call)
                (lambda (_env id _method params callback)
                  (push (cons id (alist-get 'action params)) calls)
                  (funcall callback nil nil))))
       (with-temp-buffer
         (t3-shell-sidebar-mode)
         (t3-shell-sidebar-render)
         (goto-char (point-min))
         (while (not (equal "a" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point))))) (forward-line))
         ,@body))))

(ert-deftest t3-shell-actions-sidebar-menu-is-about-the-row ()
  (t3-actions-test--with-sidebar
    (let ((labels (t3-actions-test--labels)))
      (should (equal "Open this thread" (car labels)))
      ;; The same words as in the thread itself, and nothing that needs its shell.
      (dolist (label '("Settle this thread" "Snooze this thread" "Pin this thread" "Rename this thread" "Archive this thread"
                       "Delete this thread" "Mark this thread unread" "Search this thread" "Browse issues"))
        (should (member label labels)))
      (dolist (label (cons "Fork from the latest response" t3-actions-test--model-labels)) (should-not (member label labels)))
      (should-not (seq-find (lambda (label) (string-search "marked" label)) labels)))
    (should (equal "e" (t3-actions-test--key "Settle this thread")))
    (t3-actions-test--select "Settle this thread")
    (should (equal '(("a" . "settle")) calls))))

(ert-deftest t3-shell-actions-sidebar-menu-tells-the-row-from-the-marks ()
  (t3-actions-test--with-sidebar
    (setq t3-shell-sidebar--marks (mapcar (lambda (id) (cons (t3-shell-env-url env) id)) '("b" "c")))
    (let ((choices (t3-shell-actions--choices)))
      (should (equal "Marked threads" (t3-shell-actions--group (assoc "Settle the 2 marked threads" choices))))
      (should (equal "This thread" (t3-shell-actions--group (assoc "Settle this thread" choices)))))
    (t3-actions-test--select "Settle this thread")
    (should (equal '(("a" . "settle")) calls))
    (should (= 2 (length t3-shell-sidebar--marks)))
    (setq calls nil)
    (t3-actions-test--select "Settle the 2 marked threads")
    (should (equal '(("b" . "settle") ("c" . "settle")) (sort calls (lambda (x y) (string< (car x) (car y))))))
    (should-not t3-shell-sidebar--marks)))

(ert-deftest t3-shell-menu-tells-the-row-from-the-marks ()
  "The menu bar and the context menu act on what their headings say."
  (t3-actions-test--with-sidebar
    (setq t3-shell-sidebar--marks (mapcar (lambda (id) (cons (t3-shell-env-url env) id)) '("b" "c")))
    (dolist (position (list nil (point)))
      (cl-flet ((choose (label)
                  (eval (aref (seq-find (lambda (item) (equal label (aref item 0)))
                                        (mapcan (lambda (group) (copy-sequence (cdr group)))
                                                (t3-shell-menu--items position)))
                              1)
                        t)))
        (setq calls nil)
        (choose "Settle this thread")
        (should (equal '(("a" . "settle")) calls))
        (should (= 2 (length t3-shell-sidebar--marks)))))
    (setq calls nil)
    (let ((marked (seq-find (lambda (item) (equal "Settle the 2 marked threads" (aref item 0)))
                            (mapcan (lambda (group) (copy-sequence (cdr group))) (t3-shell-menu--items)))))
      (eval (aref marked 1) t))
    (should (equal '("b" "c") (sort (mapcar #'car calls) #'string<)))))

(ert-deftest t3-shell-actions-viewport-offers-what-acts-on-the-message-at-point ()
  (t3-actions-test--with-shell
    (t3-actions-test--completed-response session)
    (with-current-buffer (t3-shell-viewport-view)
      (goto-char (point-min))
      (search-forward "Done")
      (should (member "Fork from the response at point" (t3-actions-test--labels)))
      (let (row)
        (cl-letf (((symbol-function 't3-shell-lifecycle--fork) (lambda (_session r) (setq row r))))
          (t3-actions-test--select "Fork from the response at point"))
        (should (equal "assistant_message" (t3-shell-get row 'item 'type)))))))

(ert-deftest t3-shell-actions-sidebar-group-heading-offers-the-group ()
  (t3-actions-test--with-sidebar
    (let ((inhibit-read-only t))
      (put-text-property (line-beginning-position) (line-end-position) 't3-shell-sidebar-row nil)
      (put-text-property (line-beginning-position) (line-end-position) 't3-shell-sidebar-thread-group '("p1" . "g1")))
    (let ((labels (t3-actions-test--labels)))
      (should (member "Change this group: pin, settle, snooze, rename or ungroup" labels))
      (should-not (member "Settle this thread" labels)))))

(ert-deftest t3-shell-actions-projects-get-no-thread-commands ()
  (with-temp-buffer
    (t3-shell-projects-mode)
    (cl-letf (((symbol-function 'tabulated-list-get-id) (lambda () nil)))
      (dolist (label (append t3-actions-test--thread-labels t3-actions-test--model-labels
                             '("Copy, quote or open a link at point" "Show or hide tool calls")))
        (should-not (member label (t3-actions-test--labels)))))))

(ert-deftest t3-shell-actions-pass-the-prefix-argument-through ()
  (t3-actions-test--with-shell
    (let (got)
      (cl-letf (((symbol-function 't3-shell-terminal) (lambda (fresh) (interactive "P") (setq got (list fresh)))))
        (let ((current-prefix-arg '(4)))
          (t3-actions-test--select "Open terminal in checkout")))
      (should (equal '((4)) got)))))

(ert-deftest t3-shell-actions-offer-disconnect-and-only-public-commands ()
  (t3-actions-test--with-shell
    (let ((choices (t3-shell-actions--choices)))
      (should (eq 't3-shell-disconnect (cadr (assoc "Disconnect a server" choices))))
      (should (eq 't3-shell-show-archived (cadr (assoc "Open an archived thread" choices))))
      (should (equal "Go elsewhere" (t3-shell-actions--group (assoc "Disconnect a server" choices))))
      (dolist (choice choices)
        (should-not (string-search "--" (symbol-name (cadr choice)))))))
  (with-temp-buffer
    (dolist (choice (t3-shell-actions--choices))
      (should-not (string-search "--" (symbol-name (cadr choice)))))))

;; A view of a thread offers what its thread can do, and does it there.
(ert-deftest t3-shell-actions-work-in-views-of-a-thread ()
  (require 't3-shell-git)
  (require 't3-shell-details)
  (require 't3-shell-diff)
  (require 't3-shell-browser-watch)
  (dolist (view `((t3-shell-git-mode . ,(lambda (s) (setq t3-shell-git--session s)))
                  (t3-shell-details-mode . ,(lambda (s) (setq t3-shell-details--session s)))
                  (t3-shell-browser-watch-mode
                   . ,(lambda (s) (setq t3-shell-browser-watch--state (t3-shell-browser-watch--make-state :env (t3-shell-session-env s) :session s))))
                  (t3-shell-diff-mode . ,(lambda (s) (setq t3-shell-diff--context (list :session s))))))
    (ert-info ((symbol-name (car view)))
      (t3-actions-test--with-shell
        (with-temp-buffer
          (funcall (car view))
          (funcall (cdr view) session)
          (should (eq 't3-shell-actions (key-binding (kbd "C-c ."))))
          (let ((panel (current-buffer)))
            (t3-actions-test--select "Regenerate this thread's title")
            (should (eq panel (current-buffer))))
          (should (equal `(,env "thread-organize" ((threadId . "t1") (action . "regenerate-title"))) (car calls)))
          ;; A request is answered in the shell, so that is where this goes.
          (setf (t3-shell-session-status session) 'blocked)
          (save-window-excursion
            (cl-letf (((symbol-function 't3-shell-jump-to-request)
                       (lambda () (interactive) (should (eq shell (current-buffer))) (should (eq shell (window-buffer))))))
              (t3-actions-test--select "Inspect pending request in this thread")))
          ;; Without its shell there is no thread to act on, but one can go elsewhere.
          (kill-buffer shell)
          (let ((labels (mapcar #'car (t3-shell-actions--choices))))
            (should-not (member "Regenerate this thread's title" labels))
            (should (member "Switch or resume by thread title" labels))))))))

;; A draft has no id; the views of one whose shell is gone are about no other draft.
(ert-deftest t3-shell-actions-do-not-take-one-draft-for-another ()
  (require 't3-shell-details)
  (t3-actions-test--with-shell
    (setf (t3-shell-session-thread-id session) nil)
    (let ((gone (t3-shell-session--make :env env :env-id (t3-shell-env-id env) :buffer (generate-new-buffer " gone"))))
      (kill-buffer (t3-shell-session-buffer gone))
      (with-temp-buffer
        (t3-shell-details-mode)
        (setq t3-shell-details--session gone)
        (should-not (t3-shell-actions--view-session))))))

(ert-deftest t3-shell-actions-work-in-server-views ()
  (dolist (feature '(t3-shell-usage t3-shell-settings t3-shell-scheduled t3-shell-forge)) (require feature))
  (dolist (mode '(t3-shell-usage-mode t3-shell-settings-mode t3-shell-scheduled-mode t3-shell-forge-mode
                  t3-shell-forge-detail-mode))
    (with-temp-buffer
      (funcall mode)
      (should (eq 't3-shell-actions (key-binding (kbd "C-c ."))))
      (let ((labels (mapcar #'car (t3-shell-actions--choices))))
        (should (member "Browse pull requests" labels))
        (should-not (member "Rename this thread" labels))))))

;; The page can change while the menu is open: the action is for the row it was opened on.
(ert-deftest t3-shell-actions-of-a-server-view-stay-with-its-row-and-server ()
  (require 't3-shell-scheduled)
  (let ((env (t3-shell-env--make :url "https://one.invalid" :name "One" :id "one" :state 'connected))
        (tasks (lambda (&rest ids) `((tasks . ,(mapcar (lambda (id) `((id . ,id) (title . ,id) (enabled . t) (schedule (type . "interval") (everyMs . 60000)))) ids)))))
        ran)
    (dolist (change (list #'ignore
                          (lambda () (t3-shell-scheduled--render (funcall tasks "b")) (goto-char (point-min)) (t3-shell-dashboard-next-row))
                          (lambda () (setf (t3-shell-env-id env) "two"))
                          (lambda () (setq t3-shell-dashboard--id "two"))))
      (with-temp-buffer
        (t3-shell-scheduled-mode)
        (setf (t3-shell-env-id env) "one")
        (setq t3-shell-dashboard--env env t3-shell-dashboard--id "one" ran nil)
        (t3-shell-scheduled--render (funcall tasks "a" "b"))
        (cl-letf (((symbol-function 't3-shell-scheduled-run) (lambda () (interactive) (setq ran t)))
                  ((symbol-function 'completing-read) (lambda (&rest _) (funcall change) "Run this task now")))
          (if (eq change #'ignore) (progn (t3-shell-actions) (should ran))
            (should-error (t3-shell-actions) :type 'user-error)
            (should-not ran)))))))

(provide 't3-shell-actions-unit)
;;; t3-shell-actions-unit.el ends here
