;;; t3-shell-lifecycle-unit.el --- Unit tests for t3-shell-lifecycle -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-lifecycle-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)
(require 't3-shell-links)

(defun t3-lifecycle-unit--draft (&optional draft)
  (t3-shell-make-session (t3-shell-env--make :url "unit" :state 'connected) nil (append '(:project-id "p") draft)))

;; Stock's sideChatDisabledReason: /side needs a launched thread that is not itself a side chat.
(ert-deftest t3-shell-lifecycle-side-refusal ()
  (should (equal "Side chats start after the first message."
                 (t3-shell-lifecycle-side-refusal (t3-lifecycle-unit--draft))))
  (should (equal "Side chats cannot start side chats."
                 (t3-shell-lifecycle-side-refusal (t3-lifecycle-unit--draft '(:side-parent "parent")))))
  (let ((session (t3-shell-make-session (t3-shell-env--make :url "unit") "t1")))
    (should-not (t3-shell-lifecycle-side-refusal session))
    (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (lineage . ((sideChat . t)))))))
    (should (equal "Side chats cannot start side chats." (t3-shell-lifecycle-side-refusal session))))
  (should-not (t3-shell-lifecycle-check-side-command (t3-lifecycle-unit--draft) "an ordinary prompt"))
  (should-error (t3-shell-lifecycle-check-side-command (t3-lifecycle-unit--draft) "/btw why") :type 'user-error))

;; The viewport loads only when first used; two open shells used to be enough for `void-variable'.
(ert-deftest t3-shell-lifecycle-mention-count-without-the-viewport ()
  (should-not (featurep 't3-shell-viewport))
  (let* ((session (t3-lifecycle-unit--draft))
         (buffer (t3-shell--session-buffer session))
         (other (t3-shell--session-buffer (t3-lifecycle-unit--draft))))
    (unwind-protect
        (with-current-buffer buffer
          (should (= 0 (t3-shell-lifecycle--mention-count session)))
          (goto-char (point-max))
          (insert (propertize "@a.el" 't3-shell-mention "a.el" 't3-shell-mention-cwd "/w"))
          (should (= 1 (t3-shell-lifecycle--mention-count session))))
      (kill-buffer buffer)
      (kill-buffer other))))

;; Bare /side and /side QUESTION on a draft say why and keep the prompt; nothing is sent or launched.
(ert-deftest t3-shell-lifecycle-side-on-draft-keeps-prompt ()
  (let* ((session (t3-lifecycle-unit--draft))
         (buffer (t3-shell--session-buffer session))
         sent)
    (unwind-protect
        (with-current-buffer buffer
          (cl-letf (((symbol-function 't3-shell-request) (lambda (&rest args) (push args sent)))
                    ((symbol-function 't3-shell-session-call) (lambda (&rest args) (push args sent))))
            (dolist (text '("/side" "/side what about the tests?"))
              (t3-shell--set-input text)
              (let ((err (should-error (t3-shell-send-input) :type 'user-error)))
                (should (string-search "Side chats start after the first message" (cadr err))))
              (should (equal text (t3-shell--input)))
              (should-not sent)
              (should-not (t3-shell-session-thread-id session)))))
      (kill-buffer buffer))))

;; A rewound prompt keeps its thread references; the links send hook passes them back.
(ert-deftest t3-shell-lifecycle-recalled-text-keeps-records ()
  (let* ((record '((kind . "thread") (contextId . "c1") (threadId . "t9") (environmentId . "e1")
                   (label . "Other") (source . "t3-context://v1/thread/c1")))
         (text (t3-shell-lifecycle-recalled-text "See t3-context://v1/thread/c1 please" (list record)))
         (params (t3-shell-links--references-params (list :string (concat "Unsent\n\n" text)))))
    (should (equal (list record) (t3-shell-links-records text)))
    (should (equal "t9" (alist-get 'threadId (aref (alist-get 'threadReferences params) 0))))
    (should-not (get-text-property 0 't3-shell-links-records (t3-shell-lifecycle-recalled-text "plain" nil)))))

(ert-deftest t3-shell-lifecycle-checkpoint-index ()
  (with-temp-buffer
    (insert "diff --git a/a-first.txt b/a-first.txt\nnew file mode 100644\n--- /dev/null\n+++ b/a-first.txt\n@@ -0,0 +1 @@\n+first\n"
            "diff --git \"a/s\\303\\251cond file.txt\" \"b/s\\303\\251cond file.txt\"\nnew file mode 100644\n"
            "--- /dev/null\n+++ \"b/s\\303\\251cond file.txt\"\n@@ -0,0 +1 @@\n+second\n"
            "diff --git a/gone.txt b/gone.txt\ndeleted file mode 100644\n--- a/gone.txt\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\n")
    (t3-shell-checkpoint-mode)
    (should buffer-read-only)
    (should (equal '("a-first.txt" "sécond file.txt" "gone.txt") (mapcar #'car t3-shell-checkpoint-files)))
    (t3-shell-checkpoint-goto-file "sécond file.txt")
    (should (looking-at-p "diff --git \"a/s"))
    (should-error (t3-shell-checkpoint-goto-file "missing.txt") :type 'user-error)))

(ert-deftest t3-shell-lifecycle-row-target ()
  ;; In the fork, its fork row leads back to the source thread.
  (should (equal "src" (t3-shell-lifecycle-row-target
                        '((type . "fork") (source . ((type . "run") (threadId . "src"))) (targetThreadId . "fork"))
                        "fork")))
  ;; In the source, a row naming the fork leads to it.
  (should (equal "fork" (t3-shell-lifecycle-row-target
                         '((type . "fork") (source . ((type . "run") (threadId . "src"))) (targetThreadId . "fork"))
                         "src")))
  (should (equal "new" (t3-shell-lifecycle-row-target '((type . "thread_created") (targetThreadId . "new")) "here")))
  (should-not (t3-shell-lifecycle-row-target '((type . "thread_created") (targetThreadId . "here")) "here")))

(ert-deftest t3-shell-lifecycle-branch-strategy ()
  (should (equal '((type . "root") (branch . "dev")) (t3-shell-lifecycle-strategy-after nil "dev" nil)))
  (should (equal '((type . "existing_worktree") (branch . "wt") (worktreePath . "/w"))
                 (t3-shell-lifecycle-strategy-after '((type . "root") (branch . "main")) "wt" "/w")))
  (let ((after (t3-shell-lifecycle-strategy-after '((type . "worktree") (baseRef . "main") (startFromOrigin . :false))
                                                  "origin/base" nil)))
    (should (equal "worktree" (alist-get 'type after)))
    (should (equal "origin/base" (alist-get 'baseRef after)))
    (should (eq :false (alist-get 'startFromOrigin after))))
  (should (equal "main (current)" (t3-shell-lifecycle-ref-label '((name . "main") (current . t)))))
  (should (equal "origin/x (remote)" (t3-shell-lifecycle-ref-label '((name . "origin/x") (isRemote . t) (current . :false)))))
  (should (equal "wt · /w" (t3-shell-lifecycle-ref-label '((name . "wt") (worktreePath . "/w"))))))

(ert-deftest t3-shell-lifecycle-side-chat-draft-names-its-parent ()
  (let* ((env (t3-shell-env--make :url "unit" :name "host"))
         (side (t3-shell-make-session env nil '(:side-parent "t1"))))
    (cl-letf (((symbol-function 't3-shell-row) (lambda (_env id) (and (equal id "t1") '((title . "Fix login"))))))
      (should (string-match-p "New side chat of \"Fix login\" in" (t3-shell--intro side)))
      (should (string-match-p "New T3 thread in" (t3-shell--intro (t3-shell-make-session env nil nil)))))))

;; Branch commands need a project draft, or a thread on a connected server.
(ert-deftest t3-shell-lifecycle-branch-needs-project-draft ()
  (dolist (session (list (t3-shell-make-session (t3-shell-env--make :url "unit") "t1")
                         (t3-lifecycle-unit--draft '(:side-parent "parent"))
                         (t3-shell-make-session (t3-shell-env--make :url "unit") nil nil)))
    (let ((buffer (t3-shell--session-buffer session)))
      (unwind-protect
          (with-current-buffer buffer (should-error (t3-shell-set-checkout) :type 'user-error))
        (kill-buffer buffer)))))

(ert-deftest t3-shell-lifecycle-archived-rows ()
  (let ((env (t3-shell-env--make :url "unit")))
    (cl-letf (((symbol-function 't3-shell-request-sync)
               (lambda (_env method params &rest _)
                 (should (equal "threads" method))
                 (should-not (assq 'archived params))
                 '((more . :false)
                   (threads . (((id . "a") (location . "archive") (projectId . "p") (archivedAt . "2026-01-01"))
                   ((id . "b") (location . "active") (projectId . "p"))
                   ((id . "c") (location . "archive") (projectId . "q") (archivedAt . "2026-02-01"))
                   ((id . "d") (location . "archive") (projectId . "p") (archivedAt . "2026-03-01"))))))))
      (should (equal '("d" "a") (mapcar (lambda (r) (alist-get 'id r)) (t3-shell-lifecycle-archived-rows env "p"))))
      (should (equal '("d" "c" "a") (mapcar (lambda (r) (alist-get 'id r)) (t3-shell-lifecycle-archived-rows env)))))))


;; A draft plist may share its tail with a caller's quoted list; choosing a branch must not edit it.
(ert-deftest t3-shell-lifecycle-set-strategy-copies-draft ()
  (let* ((literal (list :runtime-mode "full-access"))
         (session (t3-shell-make-session (t3-shell-env--make :url "unit") nil (append '(:project-id "p") literal))))
    (t3-shell-lifecycle--set-strategy session '((type . "root") (branch . "dev")))
    (should (equal '((type . "root") (branch . "dev")) (plist-get (t3-shell-session-draft session) :workspace-strategy)))
    (should (equal '(:runtime-mode "full-access") literal))
    (kill-buffer (t3-shell--session-buffer session))))

;; A draft's chosen branch or worktree shows in its header before the first send.
(ert-deftest t3-shell-lifecycle-draft-header-shows-branch ()
  (dolist (case '((((type . "root") (branch . "remote-only")) . "remote-only")
                  (((type . "existing_worktree") (branch . "wt-branch") (worktreePath . "/w")) . "⑂ wt-branch")
                  (((type . "worktree") (baseRef . "origin/base-src")) . "⑂ new worktree from origin/base-src")))
    (let* ((session (t3-lifecycle-unit--draft (list :workspace-strategy (car case))))
           (buffer (t3-shell--session-buffer session)))
      (unwind-protect
          (with-current-buffer buffer
            (should (string-search (cdr case) (substring-no-properties (t3-shell--header-line)))))
        (kill-buffer buffer)))))

(ert-deftest t3-shell-lifecycle-thread-strategy ()
  (should (equal '((type . "root") (branch . "dev")) (t3-shell-lifecycle-thread-strategy '((branch . "dev") (worktreePath)))))
  (should (equal '((type . "existing_worktree") (worktreePath . "/w") (branch . "wt"))
                 (t3-shell-lifecycle-thread-strategy '((branch . "wt") (worktreePath . "/w")))))
  (should-not (t3-shell-lifecycle-thread-strategy '((branch) (worktreePath)))))

;; C-c C-x s in a side chat refuses like /side does.
(ert-deftest t3-shell-lifecycle-side-chat-command-refuses-in-side-chat ()
  (let* ((session (t3-shell-make-session (t3-shell-env--make :url "unit") "t1"))
         (buffer (t3-shell--session-buffer session)))
    (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (lineage . ((sideChat . t)))))))
    (unwind-protect
        (with-current-buffer buffer
          (cl-letf (((symbol-function 't3-shell-new) (lambda (&rest _) (error "Opened a draft"))))
            (let ((err (should-error (t3-shell-side-chat) :type 'user-error)))
              (should (string-search "cannot start side chats" (cadr err))))))
      (kill-buffer buffer))))

;; Fork the newest finished answer, never one still streaming, and open the fork on the same server.
(ert-deftest t3-shell-lifecycle-fork-takes-the-latest-completed-response ()
  (let* ((env (t3-shell-env--make :url "unit" :state 'connected))
         (session (t3-shell-make-session env "t1"))
         (buffer (t3-shell--session-buffer session))
         (row (lambda (item status) `((sourceThreadId . "t1") (sourceItemId . ,item)
                                      (item (type . "assistant_message") (status . ,status) (runId . "r")))))
         calls opened)
    (setf (t3-shell-session-projection session)
          `((thread (id . "t1"))
            (visibleTurnItems . ,(vector (funcall row "old" "completed") (funcall row "new" "completed")
                                         (funcall row "live" "in_progress")))))
    (unwind-protect
        (with-current-buffer buffer
          (cl-letf (((symbol-function 't3-shell-session-call)
                     (lambda (_session method params callback) (push (cons method params) calls)
                       (funcall callback '((threadId . "fork")) nil)))
                    ((symbol-function 't3-shell-open-thread) (lambda (e id &rest _) (push (cons e id) opened))))
            (t3-shell-fork)
            (should (equal '(("fork-response" (sourceThreadId . "t1") (sourceItemId . "new"))) calls))
            (should (equal (list (cons env "fork")) opened))
            ;; At point: only a completed response forks.
            (let ((t3-shell-row-override (funcall row "live" "in_progress")))
              (should-error (t3-shell-fork-at-point) :type 'user-error))
            (should (= 1 (length calls)))
            (setf (t3-shell-session-projection session)
                  `((thread (id . "t1")) (visibleTurnItems . ,(vector (funcall row "live" "in_progress")))))
            (should-error (t3-shell-fork) :type 'user-error)))
      (kill-buffer buffer))))

;; Delete asks first, then closes the shell without sending close for a thread the server dropped.
(ert-deftest t3-shell-lifecycle-delete-confirms-and-offers-the-worktree ()
  (let* ((env (t3-shell-env--make :url "unit" :state 'connected))
         (session (t3-shell-make-session env "t1"))
         (buffer (t3-shell--session-buffer session))
         (answers nil) calls)
    (setf (t3-shell-session-projection session) '((thread (id . "t1") (title . "Doomed") (worktreePath . "/wt"))))
    (unwind-protect
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (pop answers)))
                  ((symbol-function 'message) #'ignore)
                  ((symbol-function 'run-at-time) (lambda (_time _repeat fn) (funcall fn)))
                  ((symbol-function 't3-shell-session-call)
                   (lambda (_session method params callback)
                     (push (cons method params) calls)
                     (funcall callback (if (equal method "thread-delete-worktree") "/wt" nil) nil))))
          (with-current-buffer buffer
            (setq answers '(nil))
            (should-error (t3-shell-delete) :type 'user-error)
            (should-not calls)
            ;; Delete the thread, keep the worktree.
            (setq answers '(t nil))
            (t3-shell-delete))
          (should (equal '(("thread-organize" (action . "delete")) ("thread-delete-worktree")) calls))
          (should-not (buffer-live-p buffer))
          (should-not (t3-shell-session-thread-id session)))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

;;;; Prompts, guards and messages

;; The shell and the sidebar word the delete questions the same way.
(ert-deftest t3-shell-lifecycle-delete-asks-like-the-sidebar ()
  (let* ((env (t3-shell-env--make :url "unit" :state 'connected))
         (session (t3-shell-make-session env "t1"))
         (buffer (t3-shell--session-buffer session))
         asked)
    (setf (t3-shell-session-projection session) '((thread (id . "t1") (title . "Doomed") (worktreePath . "/wt"))))
    (unwind-protect
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (push prompt asked) t))
                  ((symbol-function 'message) #'ignore)
                  ((symbol-function 'run-at-time) (lambda (_time _repeat fn) (funcall fn)))
                  ((symbol-function 't3-shell-session-call)
                   (lambda (_session method _params callback)
                     (funcall callback (if (equal method "thread-delete-worktree") "/wt" nil) nil))))
          (with-current-buffer buffer (t3-shell-delete))
          (should (equal (reverse asked)
                         '("Delete thread \"Doomed\"? This permanently clears conversation history for this thread. "
                           "\"Doomed\" is the only thread linked to this worktree: /wt. Delete the worktree too? "))))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(defun t3-lifecycle-unit--own-thread-commands ()
  "Commands of `t3-shell-thread-map' defined in t3-shell-lifecycle.el."
  (let (commands)
    (map-keymap (lambda (_event command)
                  (when (and (symbolp command) (commandp command)
                             (equal "t3-shell-lifecycle" (file-name-base (or (symbol-file command 'defun) ""))))
                    (push command commands)))
                t3-shell-thread-map)
    commands))

(ert-deftest t3-shell-lifecycle-thread-commands-refuse-other-buffers-before-asking ()
  ;; Undo is about what you just did, in whatever buffer that left you; next and previous go to a thread.
  (let ((commands (seq-difference (t3-lifecycle-unit--own-thread-commands)
                                  '(t3-shell-undo t3-shell-next-thread t3-shell-previous-thread))))
    (should (memq 't3-shell-create-branch commands))
    (dolist (command commands)
      (dolist (mode '(t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
        (should (equal (list command mode) (list command (car (memq mode (command-modes command)))))))
      (with-temp-buffer
        (cl-letf* ((fail (lambda (&rest args) (ert-fail (list 'prompted command args))))
                   ((symbol-function 'read-string) fail) ((symbol-function 'completing-read) fail)
                   ((symbol-function 'yes-or-no-p) fail) ((symbol-function 'y-or-n-p) fail))
          (should (equal (list command 'user-error)
                         (list command (car (should-error (call-interactively command) :type 'user-error))))))))))

;; A side chat has no branch of its own, and a checkout changes one step at a
;; time: say so before asking for a name.
(ert-deftest t3-shell-lifecycle-create-branch-checks-before-asking ()
  (dolist (session (list (t3-lifecycle-unit--draft '(:side-parent "parent"))
                         (t3-shell-make-session (t3-shell-env--make :url "unit") "t1")))
   (let ((buffer (t3-shell--session-buffer session)))
    (unwind-protect
        (with-current-buffer buffer
          (setq t3-shell-lifecycle--changing-ref t)
          (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Asked for a name"))))
            (should-error (call-interactively #'t3-shell-create-branch) :type 'user-error)))
      (kill-buffer buffer)))))

(ert-deftest t3-shell-lifecycle-worktree-base-prompt-shows-the-default ()
  (let ((env (t3-shell-env--make :url "unit")) prompts)
    (cl-letf (((symbol-function 't3-shell-request-sync)
               (lambda (&rest _) '((refs . [((name . "dev")) ((name . "main") (current . t))
                                             ((name . "origin/x") (isRemote . t))]))))
              ((symbol-function 'completing-read)
               (lambda (prompt _choices _pred _req _init _hist default) (push prompt prompts) default)))
      (should (equal "main" (alist-get 'baseRef (t3-shell-lifecycle--read-worktree-strategy env "p"))))
      (should (equal '("Base branch (default main): ") prompts)))
    (cl-letf (((symbol-function 't3-shell-request-sync) (lambda (&rest _) '((refs . []))))
              ((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "Asked with no branches"))))
      (should-error (t3-shell-lifecycle--read-worktree-strategy env "p") :type 'user-error))))

(ert-deftest t3-shell-lifecycle-archive-messages-name-the-thread ()
  (let* ((session (t3-shell-make-session (t3-shell-env--make :url "unit" :state 'connected) "t1"))
         (buffer (t3-shell--session-buffer session))
         said)
    (setf (t3-shell-session-projection session) '((thread (id . "t1") (title . "Old work"))))
    (unwind-protect
        (with-current-buffer buffer
          (cl-letf (((symbol-function 't3-shell-session-call) (lambda (_s _m _p callback) (funcall callback nil nil)))
                    ((symbol-function 't3-shell-thread-call) (lambda (_e _i _m _p callback) (funcall callback nil nil)))
                    ((symbol-function 'message) (lambda (format &rest args) (push (apply #'format format args) said))))
            (t3-shell-archive)
            (t3-shell-unarchive)
            (should (string-prefix-p "Archived “Old work”" (car (last said))))
            (should (equal "Unarchived “Old work”" (car said)))))
      (kill-buffer buffer))))

(ert-deftest t3-shell-lifecycle-show-archived-rechecks-the-server-after-completion ()
  (let ((env (t3-shell-env--make :url "one" :id "first" :state 'connected)) opened)
    (cl-letf (((symbol-function 't3-shell-lifecycle-archived-rows) (lambda (&rest _) '(((id . "a") (title . "Old")))))
              ((symbol-function 'completing-read)
               (lambda (_prompt choices &rest _) (setf (t3-shell-env-id env) "second") (caar choices)))
              ((symbol-function 't3-shell-open-thread) (lambda (&rest args) (push args opened))))
      (should-error (t3-shell-show-archived env) :type 'user-error)
      (should-not opened))))

(ert-deftest t3-shell-lifecycle-plan-export-does-not-follow-a-new-row-or-server ()
  (dolist (change '(row server))
    (let* ((t3-shell--sessions nil)
           (env (t3-shell-env--make :url "one" :id "first" :state 'connected))
           (session (t3-shell-make-session env "t1"))
           (shell (t3-shell--session-buffer session))
           (t3-shell-row-override '((sourceThreadId . "t1") (item (type . "proposed_plan") (id . "old")))) calls)
      (unwind-protect
          (with-current-buffer shell
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (&rest _)
                         (if (eq change 'row) (setq t3-shell-row-override '((sourceThreadId . "t1") (item (type . "proposed_plan") (id . "new"))))
                           (setf (t3-shell-env-id env) "other"))
                         "Copy to clipboard"))
                      ((symbol-function 't3-shell-request) (lambda (_env method params &rest _) (push (cons method params) calls))))
              (should-error (call-interactively #'t3-shell-export-plan) :type 'user-error)
              (should-not calls)))
        (kill-buffer shell)))))

(ert-deftest t3-shell-lifecycle-drafts-cannot-inherit-a-replacement-server ()
  (let* ((t3-shell--sessions nil) (env (t3-shell-env--make :url "unit" :id "first" :state 'connected))
         (session (t3-shell-make-session env "t1")) (shell (t3-shell--session-buffer session)) opened)
    (unwind-protect
        (with-current-buffer shell
          (setf (t3-shell-session-projection session) '((thread (id . "t1") (projectId . "p1") (branch . "topic")))
                (t3-shell-env-id env) "second")
          (cl-letf (((symbol-function 't3-shell-new) (lambda (&rest args) (push args opened))))
            (should-error (t3-shell-new-on-branch) :type 'user-error)
            (should-error (t3-shell-side-chat) :type 'user-error)
            (should-not opened)))
      (kill-buffer shell))))

(ert-deftest t3-shell-lifecycle-side-chat-picker-rechecks-the-server-after-completion ()
  (let* ((t3-shell--sessions nil) (env (t3-shell-env--make :url "unit" :id "first" :state 'connected))
         (session (t3-shell-make-session env "t1")) (shell (t3-shell--session-buffer session)) opened)
    (unwind-protect
        (with-current-buffer shell
          (cl-letf (((symbol-function 't3-shell--continue-later) #'funcall)
                    ((symbol-function 't3-shell-request)
                     (lambda (_env method _params reply &rest _)
                       (should (equal "side-chat-list" method)) (funcall reply '(((threadId . "a") (title . "Side"))) nil)))
                    ((symbol-function 'completing-read)
                     (lambda (_prompt choices &rest _) (setf (t3-shell-env-id env) "second") (caar choices)))
                    ((symbol-function 't3-shell-open-thread) (lambda (&rest args) (push args opened))))
            (should-error (t3-shell-side-chats) :type 'user-error)
            (should-not opened)))
      (kill-buffer shell))))

(ert-deftest t3-shell-lifecycle-show-archived-uses-the-buffer-server ()
  (let* ((one (t3-shell-env--make :url "one" :state 'connected))
         (two (t3-shell-env--make :url "two" :state 'connected))
         opened)
    (cl-letf (((symbol-function 't3-shell-connected-environments) (lambda () (list one two)))
              ((symbol-function 't3-shell-environments) (lambda () (list one two)))
              ((symbol-function 't3-shell-lifecycle-archived-rows)
               (lambda (env &rest _) (list `((id . ,(t3-shell-env-url env)) (title . "Gone")))))
              ((symbol-function 'completing-read)
               (lambda (prompt choices &rest _)
                 (if (string-prefix-p "Archived thread" prompt) (caar choices)
                   (car (rassq one choices)))))
              ((symbol-function 't3-shell-open-thread) (lambda (env id &rest _) (push (cons env id) opened))))
      (with-temp-buffer
        (setq-local t3-shell-context-environment-function (lambda () two))
        (call-interactively #'t3-shell-show-archived)
        (should (equal (cons two "two") (pop opened)))
        ;; With a prefix argument, choose the server.
        (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell-show-archived))
        (should (equal (cons one "one") (pop opened)))))))

(ert-deftest t3-shell-lifecycle-thread-commands-list-their-keys ()
  (let (shown)
    (cl-letf (((symbol-function 'set-transient-map)
               (lambda (map &optional _keep _exit message &rest _) (setq shown (list map message)))))
      (t3-shell-thread-commands))
    (should (eq t3-shell-thread-map (car shown)))
    (should (stringp (cadr shown)))
    (should (string-search "rename" (cadr shown)))))

(ert-deftest t3-shell-lifecycle-unbound-copy-link-is-gone ()
  ;; `t3-shell-links-copy-thread-link' copies the link; the old duplicate is gone.
  (should-not (fboundp 't3-shell-copy-link)))

(ert-deftest t3-shell-lifecycle-refused-summary-waits-for-nothing ()
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:3773" :state 'connecting))
         (side (t3-shell-make-session env "side"))
         (buffer (t3-shell--session-buffer side)))
    (setf (t3-shell-session-projection side)
          '((thread . ((id . "side") (lineage . ((parentThreadId . "parent") (relationshipToParent . "fork") (sideChat . t)))))))
    (unwind-protect
        (with-current-buffer buffer
          (should-error (t3-shell-summarize-to-parent) :type 'user-error)
          (should-not t3-shell-lifecycle--summary-token))
      (kill-buffer buffer))))

;;; t3-shell-lifecycle-unit.el ends here

(ert-deftest t3-shell-lifecycle-summary-goes-to-the-parents-draft ()
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:3773" :state 'connected))
         (t3-shell--environments (make-hash-table :test #'equal))
         (parent (t3-shell-make-session env "parent"))
         (side (t3-shell-make-session env "side"))
         (parent-buffer (t3-shell--session-buffer parent)) (side-buffer (t3-shell--session-buffer side))
         earlier
         (answer (lambda (run status &rest texts)
                   (setf (t3-shell-session-projection side)
                         `((thread . ((id . "side") (title . "Aside")
                                      (lineage . ((parentThreadId . "parent") (relationshipToParent . "fork") (sideChat . t)))))
                           (runs . (,@(and earlier '(((id . "old") (ordinal . 1) (status . "completed"))))
                                    ((id . "r0") (ordinal . 5) (status . "completed"))
                                    ,@(and run `(((id . ,run) (status . ,status)
                                                  (ordinal . ,(+ 5 (string-to-number (substring run 1)))))))))
                           (visibleTurnItems
                            . (,@(and earlier '(((item . ((type . "assistant_message") (runId . "old") (status . "completed")
                                                          (text . "ancient answer"))))))
                               ((item . ((type . "assistant_message") (runId . "r0") (status . "completed") (text . "old answer"))))
                               ,@(mapcar (lambda (text)
                                           `((item . ((type . "assistant_message") (runId . ,run) (status . "completed") (text . ,text)))))
                                         texts)))))
                   (t3-shell--emit "projection" side)))
         calls messages)
    (puthash (t3-shell-env-url env) env t3-shell--environments)
    (setf (t3-shell-session-opened parent) t (t3-shell-session-opened side) t)
    (unwind-protect
        (save-window-excursion
          (cl-letf (((symbol-function 't3-shell-session-call)
                     (lambda (_session method params callback) (push (cons method params) calls) (funcall callback nil nil)))
                    ((symbol-function 'message)
                     (lambda (format &rest args) (when format (push (apply #'format-message format args) messages)))))
            (with-current-buffer parent-buffer (t3-shell--set-input "my draft"))
            (funcall answer nil nil)
            (switch-to-buffer side-buffer)
            (t3-shell--set-input "unsent")
            (t3-shell-summarize-to-parent)
            (should (equal "send" (caar calls)))
            (should (string-prefix-p t3-shell-summary-prompt (alist-get 'text (cdar calls))))
            ;; A second request would send the prompt twice.
            (should-error (t3-shell-summarize-to-parent) :type 'user-error)
            ;; Earlier history loaded meanwhile brings runs that are not the answer.
            (setq earlier t)
            (funcall answer nil nil)
            (sleep-for 0.02)
            (funcall answer "r1" "running" "Looking back.")
            (should (equal "my draft" (with-current-buffer parent-buffer (t3-shell--input))))
            (funcall answer "r1" "completed" "Looking back." "It is the cache.")
            (sleep-for 0.02)
            (should (equal "my draft\nFrom the side chat \"Aside\":\n\nIt is the cache.\n"
                           (with-current-buffer parent-buffer (t3-shell--input))))
            (should (eq parent-buffer (window-buffer)))
            (should (equal "The summary is in this draft; nothing was sent" (car messages)))
            (should (equal "unsent" (with-current-buffer side-buffer (t3-shell--input))))
            ;; It is over: the next answer stays here.
            (funcall answer "r2" "completed" "Another.")
            (sleep-for 0.02)
            (should-not (string-search "Another" (with-current-buffer parent-buffer (t3-shell--input))))
            ;; Reading elsewhere by then, you are told and not moved; a stopped run gives nothing.
            (switch-to-buffer side-buffer)
            (t3-shell-summarize-to-parent)
            (switch-to-buffer "*scratch*")
            (funcall answer "r3" "completed" "Late.")
            (sleep-for 0.02)
            (should (equal "*scratch*" (buffer-name (window-buffer))))
            (should (string-search "Late." (with-current-buffer parent-buffer (t3-shell--input))))
            (should (string-match-p "summary" (car messages)))
            ;; Reading this thread in its viewport is still being here.
            (switch-to-buffer side-buffer)
            (require 't3-shell-viewport)
            (t3-shell-viewport-view)
            (should-not (eq side-buffer (window-buffer)))
            (t3-shell-summarize-to-parent)
            (funcall answer "r4" "completed" "Seen from the viewport.")
            (sleep-for 0.02)
            (should (eq parent-buffer (window-buffer)))
            ;; A draft that cannot take it is named, and the summary stays in the side chat.
            (switch-to-buffer side-buffer)
            (t3-shell-summarize-to-parent)
            (with-current-buffer parent-buffer (setq t3-shell-compose--editing '(:run-id "q")))
            (funcall answer "r5" "completed" "Refused.")
            (sleep-for 0.02)
            (with-current-buffer parent-buffer (setq t3-shell-compose--editing nil))
            (should (string-match-p "\\`The summary stays in \"Aside\": Finish editing the queued prompt first" (car messages)))
            (should (eq side-buffer (window-buffer)))
            (switch-to-buffer side-buffer)
            (t3-shell-summarize-to-parent)
            (funcall answer "r6" "interrupted" "Half")
            (sleep-for 0.02)
            (should (string-match-p "No summary" (car messages)))
            (should-not (string-search "Half" (with-current-buffer parent-buffer (t3-shell--input))))
            ;; A thread with no source has nowhere to send one.
            (switch-to-buffer parent-buffer)
            (should-error (t3-shell-summarize-to-parent) :type 'user-error)))
      (kill-buffer side-buffer) (kill-buffer parent-buffer))))

(ert-deftest t3-shell-lifecycle-summary-request-marks-where-the-side-chat-starts ()
  ;; The agent also has the copied history; unmarked, it reports the parent's work as its own.
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:3773" :state 'connected))
         (side (t3-shell-make-session env "side"))
         (request (lambda (more &rest rows)
                    (setf (t3-shell-session-history side) `((hasMoreHistory . ,more))
                          (t3-shell-session-projection side)
                          `((visibleTurnItems
                             . ,(mapcar (lambda (row) `((visibility . ,(car row)) (item . ((type . ,(cadr row)) (text . ,(caddr row))))))
                                        rows))))
                    (t3-shell-lifecycle--summary-request side)))
         (rows '(("inherited" "user_message" "Edit notes.txt") ("local" "assistant_message" "Hm")
                 ("local" "user_message" "What is\nin it?") ("local" "user_message" "And then?")))
         (text (apply request nil rows)))
    (should (string-prefix-p t3-shell-summary-prompt text))
    (should (string-search "starts at the message \"What is in it?\"" text))
    (should-not (string-search "Edit notes.txt" text))
    (should-not (string-search "And then?" text))
    ;; The first message may not be loaded; naming a later one would hide what came before it.
    (let ((text (apply request t rows)))
      (should (string-search "copy of the other thread" text))
      (should-not (string-search "What is in it?" text)))
    (should (< (length (funcall request nil (list "local" "user_message" (make-string 5000 ?x)))) 1000))))

(ert-deftest t3-shell-lifecycle-summary-heading-skips-the-default-title ()
  (should (equal "From the side chat \"Aside\":" (t3-shell-lifecycle--summary-heading t "Aside")))
  (should (equal "From the side chat:" (t3-shell-lifecycle--summary-heading t "Side chat")))
  (should (equal "From the fork \"Side chat\":" (t3-shell-lifecycle--summary-heading nil "Side chat"))))
