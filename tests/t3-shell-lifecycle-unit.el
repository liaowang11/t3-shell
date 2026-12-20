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

;; Branch commands are for project drafts only.
(ert-deftest t3-shell-lifecycle-branch-needs-project-draft ()
  (dolist (session (list (t3-shell-make-session (t3-shell-env--make :url "unit") "t1")
                         (t3-lifecycle-unit--draft '(:side-parent "parent"))
                         (t3-shell-make-session (t3-shell-env--make :url "unit") nil nil)))
    (let ((buffer (t3-shell--session-buffer session)))
      (unwind-protect
          (with-current-buffer buffer (should-error (t3-shell-choose-branch) :type 'user-error))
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

;;; t3-shell-lifecycle-unit.el ends here
