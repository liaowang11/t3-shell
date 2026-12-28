;;; t3-shell-workspace-unit.el --- Where a started thread runs -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 't3-shell)
(require 't3-shell-actions)

(defmacro t3-workspace-test--with (thread &rest body)
  "Run BODY in the shell of thread t1 with the fields THREAD, on a fake server.
`sent' collects (METHOD . PARAMS), newest first.  `replies' maps a method to its
\(RESULT FAILURE).  A command that goes on later goes on at once."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell-workspace--dismissed nil)
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :state 'connected))
          (thread (append ,thread '((id . "t1") (projectId . "p1") (title . "T") (lineage))))
          (row (append '((status . "completed")) thread))
          (session (t3-shell-make-session env "t1"))
          (shell (generate-new-buffer " *t3-workspace*"))
          sent replies messages)
     (ignore row)
     (puthash (t3-shell-env-url env) env t3-shell--environments)
     (puthash (t3-shell-env-url env) '(((id . "p1") (title . "alpha") (workspaceRoot . "/srv/alpha"))) t3-shell--projects)
     (setf (t3-shell-session-projection session) `((thread . ,thread))
           (t3-shell-session-opened session) t
           (t3-shell-session-env-id session) "env1"
           (t3-shell-session-buffer session) shell)
     (unwind-protect
         (cl-letf (((symbol-function 't3-shell-session-row) (lambda (_) row))
                   ((symbol-function 't3-shell-env-ready-p) #'always)
                   ((symbol-function 't3-shell-env-has-p) #'always)
                   ((symbol-function 't3-shell--continue-later) (lambda (f &rest args) (apply f args)))
                   ((symbol-function 'message)
                    (lambda (format &rest args) (when format (push (apply #'format-message format args) messages))))
                   ((symbol-function 't3-shell-request)
                    (lambda (_e method params &optional callback _t)
                      (push (cons method params) sent)
                      (when-let* ((callback) (reply (assoc method replies))) (apply callback (cdr reply))))))
           (with-current-buffer shell
             (t3-shell-mode)
             (setq t3-shell--session session)
             ,@body))
       (kill-buffer shell))))

(defun t3-workspace-test--notices (session)
  (substring-no-properties (mapconcat #'cdr (t3-shell--status-blocks session t) "")))

(defun t3-workspace-test--labels (session command)
  (cl-loop for (label c) in (t3-shell-actions--raw-choices session) when (eq c command) collect label))

;;;; A changed branch

(ert-deftest t3-shell-workspace-notice-names-both-branches ()
  (t3-workspace-test--with '((branch . "topic"))
    ;; Unknown, then the same: nothing to say.
    (should-not (string-search "Branch changed" (t3-workspace-test--notices session)))
    (setq t3-shell--branch "topic")
    (should-not (string-search "Branch changed" (t3-workspace-test--notices session)))
    (should-not (t3-workspace-test--labels session 't3-shell-restore-branch))
    (setq t3-shell--branch "main")
    (let ((text (t3-workspace-test--notices session)))
      (should (string-search "Branch changed from topic to main" text))
      (should (string-search "[ Restore branch ]" text)))
    (should (equal '("Restore this thread's branch: topic") (t3-workspace-test--labels session 't3-shell-restore-branch)))
    ;; A thread in its own worktree has no such notice.
    (push '(worktreePath . "/trees/x") (alist-get 'thread (t3-shell-session-projection session)))
    (should-not (string-search "Branch changed" (t3-workspace-test--notices session)))))

(ert-deftest t3-shell-workspace-dismissed-notice-returns-for-another-branch ()
  (t3-workspace-test--with '((branch . "topic"))
    (setq t3-shell--branch "main")
    (t3-shell-workspace--dismiss-branch session)
    (should-not (string-search "Branch changed" (t3-workspace-test--notices session)))
    ;; The command stays: only the notice is put away.
    (should (t3-workspace-test--labels session 't3-shell-restore-branch))
    (setq t3-shell--branch "other")
    (should (string-search "to other" (t3-workspace-test--notices session)))))

(ert-deftest t3-shell-workspace-restores-the-branch ()
  (t3-workspace-test--with '((branch . "topic"))
    (setq t3-shell--branch "main"
          replies '(("checkout-branch" ((refName . "main") (dirty . :false)) nil)
                    ("restore-branch" ((refName . "topic")) nil)))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (ert-fail "Asked about a clean checkout"))))
      (t3-shell-restore-branch))
    (should (equal '("restore-branch" (threadId . "t1") (checkout . "/srv/alpha") (current . "main")) (car sent)))
    (should (equal "topic" t3-shell--branch))
    (should-not (string-search "Branch changed" (t3-workspace-test--notices session)))))

(ert-deftest t3-shell-workspace-restore-asks-about-uncommitted-changes ()
  (t3-workspace-test--with '((branch . "topic"))
    (setq t3-shell--branch "main"
          replies '(("checkout-branch" ((refName . "main") (dirty . t)) nil)
                    ("restore-branch" nil "T3 could not switch")))
    (let (asked answer)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (q) (push q asked) answer)))
        (t3-shell-restore-branch)
        (should (string-search "uncommitted changes" (car asked)))
        (should (equal '("checkout-branch") (mapcar #'car sent)))
        (setq answer t)
        (t3-shell-restore-branch)
        (should (equal '(dirty . t) (car (last (car sent)))))
        ;; It failed: the notice stays, with the reason in the echo area.
        (should (equal "T3: T3 could not switch" (car messages)))
        (should (string-search "Branch changed" (t3-workspace-test--notices session)))))))

(ert-deftest t3-shell-workspace-restore-sees-a-branch-already-back ()
  (t3-workspace-test--with '((branch . "topic"))
    (setq t3-shell--branch "main" replies '(("checkout-branch" ((refName . "topic") (dirty . t)) nil)))
    (t3-shell-restore-branch)
    (should (equal '("checkout-branch") (mapcar #'car sent)))
    (should (equal "topic" t3-shell--branch))
    (should-error (t3-shell-restore-branch) :type 'user-error)))

(ert-deftest t3-shell-workspace-both-views-redraw-when-the-branch-changes ()
  (t3-workspace-test--with '((branch . "topic"))
    (let ((drawn 0))
      (cl-letf (((symbol-function 't3-shell-rerender) (lambda (&rest _) (cl-incf drawn))))
        (t3-shell--on-session-event (list :event "branch-changed" :session session)))
      (should (= 1 drawn))
      (require 't3-shell-viewport)
      (cl-letf (((symbol-function 'derived-mode-p) #'always)
                ((symbol-function 't3-shell-viewport--render) (lambda (&rest _) (cl-incf drawn))))
        (t3-shell-viewport--on-event (list :event "branch-changed" :session session)))
      (should (= 2 drawn)))))

(ert-deftest t3-shell-workspace-a-prompt-records-the-branch-it-runs-on ()
  (t3-workspace-test--with '((branch . "topic"))
    (setq t3-shell--branch "main")
    (t3-shell--dispatch-input session shell '(:text "go" :string "go") nil)
    (should (equal "send" (caar sent)))
    (should (equal "main" (alist-get 'branch (cdar sent))))
    (setq t3-shell--branch "topic")
    (t3-shell--dispatch-input session shell '(:text "go" :string "go") nil)
    (should-not (assq 'branch (cdar sent)))))

;;;; Another branch or checkout

(defmacro t3-workspace-test--choosing (choice &rest body)
  "Run BODY while every list answers with the choice that starts with CHOICE.
`offered' holds the labels of the last list."
  (declare (indent 1))
  `(let (offered)
     (ignore offered)
     (cl-letf (((symbol-function 'completing-read)
                (lambda (_prompt choices &rest _)
                  (setq offered (all-completions "" choices))
                  (or (seq-find (lambda (label) (string-prefix-p ,choice label)) offered)
                      (error "No %s in %S" ,choice offered)))))
       ,@body)))

(defconst t3-workspace-test--refs
  '("thread-list-refs" (((name . "main") (current . t)) ((name . "topic")) ((name . "in-tree") (worktreePath . "/trees/x"))) nil))

(ert-deftest t3-shell-workspace-started-thread-changes-branch ()
  (t3-workspace-test--with '((branch . "main"))
    (setq t3-shell--branch "main"
          replies `(,t3-workspace-test--refs ("thread-switch-ref" ((refName . "topic") (worktreePath . :null)) nil)))
    (should (t3-workspace-test--labels session 't3-shell-set-checkout))
    (t3-workspace-test--choosing "topic"
      (t3-shell-set-checkout)
      ;; T3 makes a new worktree only when a thread starts.
      (should (equal '("New branch…" "main (current)" "topic" "in-tree · /trees/x") offered)))
    (should (equal '("thread-switch-ref" (threadId . "t1") (checkout . "/srv/alpha") (refName . "topic")) (car sent)))
    (should (equal "This thread now runs on topic" (car messages)))
    ;; The header names the thread's branch until the checkout is asked again.
    (should-not t3-shell--branch)
    (should-not t3-shell-lifecycle--changing-ref)))

(ert-deftest t3-shell-workspace-a-prompt-waits-while-the-checkout-changes ()
  (t3-workspace-test--with '((branch . "main"))
    (setq replies (list t3-workspace-test--refs))
    (t3-workspace-test--choosing "in-tree" (t3-shell-set-checkout))
    (should t3-shell-lifecycle--changing-ref)
    (t3-shell--set-input "Keep me")
    (should-error (t3-shell-send-input) :type 'user-error)
    (should (equal "Keep me" (t3-shell--input)))
    (should-error (t3-shell-set-checkout) :type 'user-error)))

(ert-deftest t3-shell-workspace-asks-before-switching-under-a-working-thread ()
  (t3-workspace-test--with '((branch . "main"))
    (setq replies `(,t3-workspace-test--refs ("thread-switch-ref" ((working . "Other thread")) nil)))
    (let (asked answer)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (q) (push q asked)
                   (setq replies '(("thread-switch-ref" ((refName . "topic")) nil)))
                   answer)))
        (t3-workspace-test--choosing "topic" (t3-shell-set-checkout))
        (should (string-search "\"Other thread\" is working" (car asked)))
        (should (= 1 (seq-count (lambda (call) (equal "thread-switch-ref" (car call))) sent)))
        (setq answer t replies `(,t3-workspace-test--refs ("thread-switch-ref" ((working . "Other thread")) nil)))
        (t3-workspace-test--choosing "topic" (t3-shell-set-checkout))
        (should (equal '(busy . t) (car (last (car sent)))))))))

(ert-deftest t3-shell-workspace-started-thread-gets-a-new-branch ()
  (t3-workspace-test--with '((branch . "in-tree") (worktreePath . "/trees/x"))
    (setq replies `(,t3-workspace-test--refs ("thread-create-ref" ((refName . "next") (worktreePath . "/trees/x")) nil)))
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "next")))
      (t3-workspace-test--choosing "New branch" (t3-shell-set-checkout))
      (should (equal '("thread-create-ref" (threadId . "t1") (checkout . "/trees/x") (refName . "next")) (car sent)))
      (call-interactively #'t3-shell-create-branch))
    (should (= 2 (seq-count (lambda (call) (equal "thread-create-ref" (car call))) sent)))))

(ert-deftest t3-shell-workspace-mentions-keep-a-thread-in-its-checkout ()
  (t3-workspace-test--with '((branch . "main"))
    (setq replies `(,t3-workspace-test--refs ("thread-switch-ref" nil "Remove workspace file mentions before changing checkouts.")))
    (cl-letf (((symbol-function 't3-shell-lifecycle--mention-count) (lambda (_) 1)))
      (t3-workspace-test--choosing "in-tree" (t3-shell-set-checkout)))
    (should (equal '(keepCheckout . t) (car (last (car sent)))))
    (should (string-search "Remove workspace file mentions" (car messages)))
    (should-not t3-shell-lifecycle--changing-ref)))

;;;; Another project

(defmacro t3-workspace-test--with-projects (thread &rest body)
  "As `t3-workspace-test--with', on a server that moves threads between projects."
  (declare (indent 1))
  `(t3-workspace-test--with ,thread
     (setf (t3-shell-env-capabilities env) '((workspaceMoves . t) (projectFromScratch . t)))
     (puthash (t3-shell-env-url env)
              '(((id . "p1") (title . "alpha") (workspaceRoot . "/srv/alpha"))
                ((id . "p2") (title . "beta") (workspaceRoot . "/srv/beta"))
                ((id . "old") (title . "gone") (workspaceRoot . "/srv/gone") (archived . t))
                ((id . "none") (title . "scratch") (workspaceRoot . "/srv/scratch") (scratch . t)))
              t3-shell--projects)
     (puthash (t3-shell-env-url env) t t3-shell--projects-loaded)
     ,@body))

(ert-deftest t3-shell-workspace-moves-a-thread-to-a-project ()
  (t3-workspace-test--with-projects '((branch . "main"))
    (setq t3-shell--branch "main" t3-shell--launch-options '((models))
          replies '(("thread-move-workspace" ((projectId . "p2") (cwd . "/srv/beta")) nil)))
    (should (equal '("Move this thread to another project") (t3-workspace-test--labels session 't3-shell-set-destination)))
    (cl-letf (((symbol-function 't3-shell-connected-environments) (lambda () (list env))))
      (t3-workspace-test--choosing "beta"
        (t3-shell-set-destination)
        ;; Neither the project it is in, nor an archived one.
        (should (equal '("beta  /srv/beta" "No project (scratch)") offered)))
      (should (equal '("thread-move-workspace" (threadId . "t1") (target . ((type . "project") (projectId . "p2")))) (car sent)))
      (should (equal "This thread now runs in beta, in /srv/beta" (car messages)))
      ;; What was known of the old checkout and project no longer holds.
      (should-not t3-shell--branch)
      (should-not t3-shell--launch-options)
      (t3-workspace-test--choosing "No project" (t3-shell-set-destination))
      (should (equal '((type . "scratch")) (alist-get 'target (cdar sent)))))))

(ert-deftest t3-shell-workspace-moves-only-what-t3-moves ()
  (dolist (fields '(((lineage (sideChat . t))) ((lineage (relationshipToParent . "subagent")))
                    ((handoff (state . "departed"))) ((archivedAt . "2026-12-08T00:00:00Z"))))
    (t3-workspace-test--with-projects fields
      (should-not (t3-workspace-test--labels session 't3-shell-set-destination))
      (should-error (t3-shell-set-destination) :type 'user-error)
      (should-not sent)))
  (t3-workspace-test--with-projects nil
    (setq row (cons '(status . "running") row))
    (should-error (t3-shell-set-destination) :type 'user-error)
    ;; An old server has no such move.
    (setq row (cdr row))
    (setf (t3-shell-env-capabilities env) nil)
    (should-not (t3-workspace-test--labels session 't3-shell-set-destination))
    (should-error (t3-shell-set-destination) :type 'user-error)
    (should-not sent)))

(ert-deftest t3-shell-workspace-turns-a-thread-into-a-project ()
  (t3-workspace-test--with-projects '((projectId . "none") (worktreePath . "/srv/scratch/t1"))
    (setq replies '(("project-promote" ((id . "p9")) nil)))
    (should (t3-workspace-test--labels session 't3-shell-turn-into-project))
    (t3-shell-turn-into-project)
    (should (equal '("project-promote" (threadId . "t1")) (car sent)))
    (should (string-search "is a project now" (car messages))))
  ;; A thread of a project is in one already.
  (t3-workspace-test--with-projects '((worktreePath . "/trees/x"))
    (should-not (t3-workspace-test--labels session 't3-shell-turn-into-project))
    (should-error (t3-shell-turn-into-project) :type 'user-error)
    (should-not sent)))

(ert-deftest t3-shell-workspace-sidebar-rows-move-too ()
  (require 't3-shell-sidebar)
  (t3-workspace-test--with-projects '((projectId . "none") (worktreePath . "/srv/scratch/t1"))
    (setq replies '(("thread-move-workspace" ((projectId . "p1") (cwd . "/srv/alpha")) nil)))
    (let ((commands (mapcar #'cdr (t3-shell-sidebar--menu-items (cons env row)))))
      (should (memq 't3-shell-sidebar-move-to-project commands))
      (should (memq 't3-shell-sidebar-turn-into-project commands)))
    (cl-letf (((symbol-function 't3-shell-sidebar--check) #'ignore)
              ((symbol-function 't3-shell-sidebar--entry) (lambda () (cons env row)))
              ((symbol-function 't3-shell-connected-environments) (lambda () (list env))))
      (t3-workspace-test--choosing "alpha" (t3-shell-sidebar-move-to-project))
      (should (equal '((type . "project") (projectId . "p1")) (alist-get 'target (cdar sent))))
      (t3-shell-sidebar-turn-into-project)
      (should (equal "project-promote" (caar sent))))
    (setf (t3-shell-env-capabilities env) nil)
    (should-not (memq 't3-shell-sidebar-move-to-project (mapcar #'cdr (t3-shell-sidebar--menu-items (cons env row)))))))

;;;; A missing folder

(defun t3-workspace-test--lose (session path failure)
  "Have SESSION's last turn fail with FAILURE because PATH is gone."
  (setf (alist-get 'missingWorkspace (t3-shell-session-projection session)) `((path . ,path) (failure . ,failure)))
  (t3-shell--on-session-event (list :event "projection" :session session)))

(ert-deftest t3-shell-workspace-missing-folder-holds-prompts ()
  (t3-workspace-test--with-projects nil
    (setq replies '(("workspace-folder" ((missing . t)) nil)))
    (t3-workspace-test--lose session "/srv/alpha" "e1")
    (should (equal '("workspace-folder" (threadId . "t1") (checkout . "/srv/alpha")) (car sent)))
    (let ((text (t3-workspace-test--notices session)))
      (dolist (part '("Workspace folder missing: /srv/alpha" "[ Change project folder ]" "[ Continue without project ]" "[ Check again ]"))
        (should (string-search part text))))
    ;; The same failure is not looked at again.
    (t3-workspace-test--lose session "/srv/alpha" "e1")
    (should (= 1 (length sent)))
    (t3-shell--set-input "Keep me")
    (should (string-search "/srv/alpha" (cadr (should-error (t3-shell-send-input) :type 'user-error))))
    (should (equal "Keep me" (t3-shell--input)))
    ;; Saving a queued prompt's edit starts no turn.
    (let ((t3-shell-compose--editing t) saved)
      (cl-letf (((symbol-function 't3-shell-compose-save-edit) (lambda () (setq saved t))))
        (t3-shell-send-input)
        (should saved)))
    ;; It is back.
    (setq replies '(("workspace-folder" ((missing . :false)) nil)))
    (t3-shell-check-folder)
    (should-not (string-search "Workspace folder missing" (t3-workspace-test--notices session)))
    (t3-shell-send-input)
    (should (equal "send" (caar sent)))))

(ert-deftest t3-shell-workspace-a-failed-look-does-not-hold-prompts ()
  (t3-workspace-test--with nil
    (setq replies '(("workspace-folder" nil "T3 could not check this folder.")))
    (t3-workspace-test--lose session "/srv/alpha" "e1")
    (should-not (string-search "Workspace folder missing" (t3-workspace-test--notices session)))
    (t3-shell--set-input "Go")
    (t3-shell-send-input)
    (should (equal "send" (caar sent)))
    ;; A later turn that failed the same way is looked at again.
    (setq replies '(("workspace-folder" ((missing . t)) nil)))
    (t3-workspace-test--lose session "/srv/alpha" "e2")
    (let ((text (t3-workspace-test--notices session)))
      (should (string-search "Workspace folder missing" text))
      ;; An old server cannot move the thread.
      (should-not (string-search "folder ]" text)))))

(ert-deftest t3-shell-workspace-choose-a-folder ()
  (dolist (case '((nil "project-directory" "/srv/alpha") (((worktreePath . "/trees/x") (lineage (sideChat . t))) "directory" "/trees/x")))
    (pcase-let ((`(,fields ,type ,path) case))
      (t3-workspace-test--with-projects fields
        (setq replies '(("workspace-folder" ((missing . t)) nil)
                        ("project-browse" ((parentPath . "/srv/") (entries . (((name . "new") (fullPath . "/srv/new"))))) nil)
                        ("thread-move-workspace" ((projectId . "p1") (cwd . "/srv/new")) nil)))
        (t3-workspace-test--lose session path "e1")
        ;; A side chat stays with its parent's project.
        (should (eq (null fields) (and (string-search "Continue without" (t3-workspace-test--notices session)) t)))
        (let ((answers '("new/" "Use this folder")))
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (pop answers))))
            (t3-shell-choose-folder)))
        (should (equal (list (file-name-directory path) "/srv/new/")
                       (nreverse (cl-loop for (method . params) in sent when (equal method "project-browse")
                                          collect (alist-get 'path params)))))
        (should (equal `((type . ,type) (path . "/srv")) (alist-get 'target (cdar sent))))
        (should-not (string-search "Workspace folder missing" (t3-workspace-test--notices session)))))))

(ert-deftest t3-shell-workspace-continue-without-a-project ()
  (t3-workspace-test--with-projects nil
    (setq replies '(("workspace-folder" ((missing . t)) nil) ("thread-move-workspace" ((projectId . "none") (cwd . "/srv/scratch/t1")) nil)))
    (t3-workspace-test--lose session "/srv/alpha" "e1")
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil))) (t3-shell-leave-project))
    (should-not (assoc "thread-move-workspace" sent))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))) (t3-shell-leave-project))
    (should (equal '((type . "scratch")) (alist-get 'target (cdar sent))))))

;;;; Setting up a worktree

(defun t3-workspace-test--setup (env &rest more)
  "Let the helper of ENV report a setup of thread t1 with the fields MORE."
  (t3-shell--on-event env `((event . "worktree-setup") (threadId . "t1")
                            (setup . ,(append more '((phase . "running") (step . "Install") (detail) (tail) (error) (endedAt) (cancellable . t)))))))

(ert-deftest t3-shell-workspace-shows-the-setup-of-a-worktree ()
  (t3-workspace-test--with '((worktreePath . "/trees/x"))
    (let (events)
      (t3-shell-subscribe-to :session session :on-event (lambda (event) (push (plist-get event :event) events)))
      (t3-workspace-test--setup env '(step . "Check out files") '(detail . "40%"))
      (should (equal '("worktree-setup") events)))
    (let ((text (t3-workspace-test--notices session)))
      (should (string-search "Setting up the worktree: Check out files  40%" text))
      (should (string-search "[ Cancel setup ]" text)))
    (t3-workspace-test--setup env '(tail "one" "\e[32mtwo\e[0m"))
    (let ((text (t3-workspace-test--notices session)))
      (should (string-search "Setting up the worktree: Install" text))
      (should (string-match-p "^ +one\n +two$" text)))
    ;; The agent has started: the script goes on, and nothing cancels it.
    (t3-workspace-test--setup env '(cancellable . :false))
    (should-not (string-search "Cancel setup" (t3-workspace-test--notices session)))
    (should-not (t3-workspace-test--labels session 't3-shell-cancel-setup))
    ;; Done: nothing left to say.
    (t3-workspace-test--setup env '(phase . "done") '(step) '(cancellable . :false) '(endedAt . "2026-01-01T00:00:00.000Z"))
    (should (equal "" (t3-workspace-test--notices session)))))

(ert-deftest t3-shell-workspace-both-views-redraw-during-a-setup ()
  (t3-workspace-test--with '((worktreePath . "/trees/x"))
    (let ((drawn 0) (t3-shell-render-synchronously t))
      (cl-letf (((symbol-function 't3-shell-rerender) (lambda (&rest _) (cl-incf drawn))))
        (t3-shell--on-session-event (list :event "worktree-setup" :session session)))
      (should (= 1 drawn))
      (require 't3-shell-viewport)
      (cl-letf (((symbol-function 'derived-mode-p) #'always)
                ((symbol-function 't3-shell-viewport--render) (lambda (&rest _) (cl-incf drawn))))
        (setq t3-shell-viewport--session session)
        (t3-shell-viewport--on-event (list :event "worktree-setup" :session session)))
      (should (= 2 drawn)))))

(ert-deftest t3-shell-workspace-setup-failure-stays-until-the-next-prompt ()
  (t3-workspace-test--with '((worktreePath . "/trees/x"))
    (let ((run (lambda (at) `((id . ,at) (status . "completed") (requestedAt . ,at)))))
      (setf (alist-get 'runs (t3-shell-session-projection session)) (list (funcall run "2026-01-01T00:00:00.000Z")))
      (t3-workspace-test--setup env '(phase . "failed") '(step . "Fetch base branch") '(error . "No such ref") '(cancellable . :false)
                                '(endedAt . "2026-01-01T00:01:00.000Z"))
      (should (string-search "Worktree setup failed at: Fetch base branch\n    No such ref" (t3-workspace-test--notices session)))
      ;; The worktree is there; only the script failed.
      (t3-workspace-test--setup env '(phase . "done") '(tail "boom") '(cancellable . :false) '(endedAt . "2026-01-01T00:01:00.000Z"))
      (let ((text (t3-workspace-test--notices session)))
        (should (string-search "The worktree is ready, but its setup failed at: Install" text))
        (should (string-search "boom" text)))
      (push (funcall run "2026-01-01T00:02:00.000Z") (alist-get 'runs (t3-shell-session-projection session)))
      (should (equal "" (t3-workspace-test--notices session))))))

(ert-deftest t3-shell-workspace-setup-goes-with-the-connection ()
  (t3-workspace-test--with '((worktreePath . "/trees/x"))
    (cl-letf (((symbol-function 't3-shell-open-session) #'ignore))
      (t3-workspace-test--setup env)
      (setf (t3-shell-env-state env) 'disconnected)
      (t3-shell--on-state env)
      (should-not (string-search "Setting up" (t3-workspace-test--notices session)))
      ;; What failed stays true.
      (t3-workspace-test--setup env '(phase . "failed") '(cancellable . :false) '(endedAt . "2026-01-01T00:01:00.000Z"))
      (t3-shell--on-state env)
      (should (string-search "Worktree setup failed" (t3-workspace-test--notices session))))))

(ert-deftest t3-shell-workspace-cancels-a-setup ()
  (t3-workspace-test--with '((worktreePath . "/trees/x"))
    (should-error (t3-shell-cancel-setup) :type 'user-error)
    (t3-workspace-test--setup env)
    (should (equal '("Cancel setting up this thread's worktree") (t3-workspace-test--labels session 't3-shell-cancel-setup)))
    (let ((t3-shell-confirm-interrupt t) answer)
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) answer)))
        (t3-shell-cancel-setup)
        (should-not sent)
        (setq answer t replies '(("worktree-setup-cancel" ((cancelled . :false)) nil)))
        (t3-shell-cancel-setup)))
    (should (equal '(("worktree-setup-cancel" (threadId . "t1"))) sent))
    (should (string-search "can no longer be cancelled" (car messages)))))

(provide 't3-shell-workspace-unit)
;;; t3-shell-workspace-unit.el ends here
