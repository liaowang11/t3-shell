;;; t3-shell-destination-unit.el --- Changing an unsent draft's destination -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-actions)
(require 't3-shell-viewport)

(defconst t3-destination-test--opus
  '((instanceId . "claudeAgent") (model . "opus") (providerName . "Claude") (name . "Claude Opus") (shortName . "Opus")))
(defconst t3-destination-test--codex
  '((instanceId . "codex") (model . "gpt") (providerName . "Codex") (name . "GPT") (shortName . "GPT")))

(defun t3-destination-test--options (default &rest models)
  `((models . ,(vconcat models))
    (defaults . ((modelSelection . ((instanceId . ,(alist-get 'instanceId default)) (model . ,(alist-get 'model default))))
                 (runtimeMode . "full-access") (interactionMode . "default")))))

(defmacro t3-destination-test--with-draft (&rest body)
  "Give BODY an unsent draft on PN50 in Demo, a second server LAB, and CALLS.
Launch options come from OPTIONS, an alist keyed by project id.  While DEFER
is non-nil, replies wait in PENDING as functions of no arguments."
  (declare (indent 0))
  `(let* ((t3-shell--sessions nil)
          (t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (env (t3-shell-env--make :url "https://pn50.invalid" :id "env1" :name "PN50" :state 'connected))
          (lab (t3-shell-env--make :url "https://lab.invalid" :id "env2" :name "Lab" :state 'connected))
          (options (list (cons "p1" (t3-destination-test--options t3-destination-test--opus t3-destination-test--opus))
                         (cons "p2" (t3-destination-test--options t3-destination-test--opus t3-destination-test--opus))
                         (cons "q1" (t3-destination-test--options t3-destination-test--codex t3-destination-test--codex))))
          (session (progn
                     (puthash (t3-shell-env-url env) env t3-shell--environments)
                     (puthash (t3-shell-env-url lab) lab t3-shell--environments)
                     (puthash (t3-shell-env-url env) '(((id . "p1") (title . "Demo") (workspaceRoot . "/main"))
                                                       ((id . "p2") (title . "Other") (workspaceRoot . "/other")))
                              t3-shell--projects)
                     (puthash (t3-shell-env-url lab) '(((id . "q1") (title . "Remote") (workspaceRoot . "/srv/remote")))
                              t3-shell--projects)
                     (t3-shell-make-session
                      env nil (list :project-id "p1"
                                    :model-selection '((instanceId . "claudeAgent") (model . "opus")
                                                       (options . [((id . "effort") (value . "high"))]))
                                    :runtime-mode "approval-required"
                                    :workspace-strategy '((type . "root") (branch . "topic"))))))
          (shell (t3-shell--session-buffer session))
          calls pending defer)
     (ignore lab options pending defer)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (e method params &optional callback _timeout)
                  (push (list e method params) calls)
                  (let ((reply (lambda ()
                                 (when callback
                                   (funcall callback
                                            (and (equal method "launch-options")
                                                 (cdr (assoc (alist-get 'projectId params) options)))
                                            nil)))))
                    (if defer (setq pending (append pending (list reply))) (funcall reply))))))
       (unwind-protect (with-current-buffer shell ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-destination-test--compose ()
  "Type a prompt with a mention and stage a file; return (STRING . FILES)."
  (t3-shell--set-input "look at ")
  (goto-char (point-max))
  (let ((inhibit-read-only t))
    (insert (propertize "@src/a.el" 't3-shell-mention "src/a.el" 't3-shell-mention-cwd "/main" 'face 'link)))
  (setq t3-shell-compose--files (list (list :path "/tmp/shot.png" :mime "image/png")))
  (cons (buffer-substring t3-shell--input-start (point-max)) t3-shell-compose--files))

(ert-deftest t3-shell-destination-retarget-keeps-the-composition ()
  (t3-destination-test--with-draft
    (pcase-let ((`(,string . ,files) (t3-destination-test--compose)))
      (t3-shell-retarget-draft session lab "q1")
      ;; The same buffer, text, text properties and staged files.
      (should (eq shell (t3-shell-session-buffer session)))
      (should (eq shell (current-buffer)))
      (should (equal-including-properties string (buffer-substring t3-shell--input-start (point-max))))
      (should (eq files t3-shell-compose--files))
      ;; The session names the new server and project, and nothing of the old checkout.
      (should (eq lab (t3-shell-session-env session)))
      (should (equal "env2" (t3-shell-session-env-id session)))
      (should (equal "q1" (t3-shell-session-project-id session)))
      (should-not (plist-get (t3-shell-session-draft session) :workspace-strategy))
      (should (string-search "Remote" (buffer-name)))
      (let ((header (substring-no-properties (t3-shell--header-line))))
        (should (string-search "To: Lab · Remote" header))
        (should-not (string-search "topic" header)))
      ;; The first send launches there, with the staged file.
      (setq calls nil)
      (t3-shell-send-input)
      (pcase-let ((`(,e ,_ ,params) (seq-find (lambda (call) (equal "launch" (nth 1 call))) calls)))
        (should (eq lab e))
        (should (equal "q1" (alist-get 'projectId params)))
        (should (equal "look at @src/a.el" (alist-get 'text params)))
        (should (equal "/tmp/shot.png" (alist-get 'path (aref (alist-get 'files params) 0))))
        (should-not (alist-get 'workspaceStrategy params))))))

(ert-deftest t3-shell-destination-retarget-reloads-launch-options-and-models ()
  (t3-destination-test--with-draft
    (setq t3-shell--launch-options (cdr (assoc "p1" options))
          t3-shell-compose--file-cache '(("stale")) t3-shell-compose--commands '(("stale")))
    ;; Another project with the same catalog keeps the model and its options.
    (t3-shell-retarget-draft session env "p2")
    (should (equal (list env "launch-options" '((projectId . "p2"))) (car calls)))
    (should (eq (cdr (assoc "p2" options)) t3-shell--launch-options))
    (should (equal "opus" (alist-get 'model (plist-get (t3-shell-session-draft session) :model-selection))))
    (should (alist-get 'options (plist-get (t3-shell-session-draft session) :model-selection)))
    (should-not t3-shell-compose--file-cache)
    (should-not t3-shell-compose--commands)
    ;; A server without that model gets its own default; chosen modes stay.
    (t3-shell-retarget-draft session lab "q1")
    (should (equal (list lab "launch-options" '((projectId . "q1"))) (car calls)))
    (should (eq (cdr (assoc "q1" options)) t3-shell--launch-options))
    (should (equal '((instanceId . "codex") (model . "gpt"))
                   (plist-get (t3-shell-session-draft session) :model-selection)))
    (should (equal "approval-required" (plist-get (t3-shell-session-draft session) :runtime-mode)))
    (should (string-search "Codex ➤ GPT" (substring-no-properties (t3-shell--header-line))))))

(ert-deftest t3-shell-destination-drops-late-replies-for-the-old-destination ()
  (t3-destination-test--with-draft
    ;; A picker's request for the old project is still in flight.
    (setq defer t)
    (t3-shell--options #'ignore)
    (setq defer nil)
    (t3-shell-retarget-draft session lab "q1")
    (should (eq (cdr (assoc "q1" options)) t3-shell--launch-options))
    (funcall (car pending))
    (should (eq (cdr (assoc "q1" options)) t3-shell--launch-options))
    (should (equal "gpt" (alist-get 'model (plist-get (t3-shell-session-draft session) :model-selection)))))
  ;; So is the defaults request a new draft makes.
  (t3-destination-test--with-draft
    (setq defer t)
    (let* ((buffer (t3-shell-new env "p1"))
           (fresh (t3-shell-buffer-session buffer)))
      (unwind-protect
          (with-current-buffer buffer
            (setq defer nil)
            (t3-shell-retarget-draft fresh lab "q1")
            (funcall (car pending))
            (should (eq (cdr (assoc "q1" options)) t3-shell--launch-options))
            (should (equal "gpt" (alist-get 'model (plist-get (t3-shell-session-draft fresh) :model-selection)))))
        (kill-buffer buffer)))))

(ert-deftest t3-shell-destination-refuses-what-cannot-move ()
  (t3-destination-test--with-draft
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (error "Asked before refusing"))))
      ;; A send in flight still owns the draft.
      (setq t3-shell-compose--sending 1)
      (should (string-search "being sent" (cadr (should-error (t3-shell-set-destination) :type 'user-error))))
      (setq t3-shell-compose--sending 0)
      ;; A side chat runs where its parent runs.
      (setf (t3-shell-session-draft session) (list :side-parent "t0" :project-id "p1"))
      (should (string-search "side chat" (cadr (should-error (t3-shell-set-destination) :type 'user-error))))
      (setf (t3-shell-session-draft session) (list :project-id "p1"))
      ;; A started thread stays where it started.
      (setf (t3-shell-session-thread-id session) "t9")
      (should (string-search "started" (cadr (should-error (t3-shell-set-destination) :type 'user-error))))
      (should-error (t3-shell-retarget-draft session lab "q1") :type 'user-error))
    (should (eq env (t3-shell-session-env session)))
    (should (equal "p1" (t3-shell-session-project-id session)))
    (should-not calls)))

(defmacro t3-destination-test--choosing (choices &rest body)
  "Run BODY answering each prompt with the candidate that starts as the next of CHOICES.
Collect (PROMPT DEFAULT . CANDIDATES) in ASKED, last first."
  (declare (indent 1))
  `(let ((answers ,choices) asked)
     (ignore asked)
     (cl-letf (((symbol-function 'completing-read)
                (lambda (prompt collection &optional _p _r _i _h def &rest _)
                  (let ((all (all-completions "" collection)) (answer (pop answers)))
                    (push (cons prompt (cons def all)) asked)
                    (cond ((eq answer 'quit) (signal 'quit nil))
                          ((eq answer 'default) def)
                          (t (or (seq-find (lambda (c) (string-prefix-p answer c)) all)
                                 (error "No %S in %S" answer all)))))))
               ((symbol-function 't3-shell-request-sync)
                (lambda (e method params &rest _)
                  (push (list e method params) calls)
                  [((name . "main") (current . t)) ((name . "topic")) ((name . "origin/main") (isRemote . t))])))
       ,@body)))

(ert-deftest t3-shell-destination-is-one-list-of-every-servers-projects ()
  (t3-destination-test--with-draft
    (pcase-let ((`(,string . ,files) (t3-destination-test--compose)))
      ;; A server whose projects are archived or scratch adds only its scratch entry.
      (puthash (t3-shell-env-url lab) '(((id . "q1") (title . "Remote") (workspaceRoot . "/srv/remote"))
                                        ((id . "q2") (title . "Old") (archived . t))
                                        ((id . "q3") (title . "No project") (scratch . t)))
               t3-shell--projects)
      (t3-destination-test--choosing '("Remote · Lab")
        (t3-shell-set-destination)
        (should (= 1 (length asked)))
        (pcase-let ((`(,_ ,default . ,all) (car asked)))
          (should (string-prefix-p "Demo · PN50" default))
          (should (equal '("Demo · PN50  /main" "Other · PN50  /other" "Remote · Lab  /srv/remote"
                           "No project (scratch) · PN50" "No project (scratch) · Lab")
                         (mapcar #'substring-no-properties all)))))
      (should (eq lab (t3-shell-session-env session)))
      (should (equal "q1" (t3-shell-session-project-id session)))
      ;; The branch named the old project's.
      (should-not (plist-get (t3-shell-session-draft session) :workspace-strategy))
      (should (equal "gpt" (alist-get 'model (plist-get (t3-shell-session-draft session) :model-selection))))
      (should-not (seq-find (lambda (call) (member (nth 1 call) '("draft-switch-ref" "launch" "send"))) calls))
      (should (equal-including-properties string (buffer-substring t3-shell--input-start (point-max))))
      (should (eq files t3-shell-compose--files))
      ;; To no project, and back.
      (t3-destination-test--choosing '("No project (scratch) · PN50" "Demo")
        (t3-shell-set-destination)
        (should (eq env (t3-shell-session-env session)))
        (should-not (t3-shell-session-project-id session))
        (should (string-search "scratch" (substring-no-properties (t3-shell--header-line))))
        (t3-shell-set-destination)
        (should (string-prefix-p "No project (scratch) · PN50" (cadr (car asked))))
        (should (equal "p1" (t3-shell-session-project-id session)))))))

(ert-deftest t3-shell-destination-lists-the-last-used-project-first ()
  (t3-destination-test--with-draft
    (let ((t3-shell--rows (make-hash-table :test #'equal)) (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell-rows-changed-hook nil))
      (t3-shell--apply-rows env '(((id . "a") (projectId . "p2") (updatedAt . "2026-12-02T00:00:00Z"))
                                  ((id . "b") (projectId . "p1") (updatedAt . "2026-12-01T00:00:00Z"))))
      (t3-shell--apply-rows lab '(((id . "c") (projectId . "q1") (updatedAt . "2026-12-03T00:00:00Z"))))
      (should (equal (list (cons lab "q1") (cons env "p2") (cons env "p1")) (t3-shell-checkouts)))
      ;; One server's list does not name it.
      (remhash (t3-shell-env-url lab) t3-shell--environments)
      (t3-destination-test--choosing '(default)
        (t3-shell-set-destination)
        (should (equal '("Other  /other" "Demo  /main" "No project (scratch)")
                       (mapcar #'substring-no-properties (cddr (car asked))))))
      ;; Staying in the project keeps the checkout.
      (should (equal '((type . "root") (branch . "topic"))
                     (plist-get (t3-shell-session-draft session) :workspace-strategy))))))

(ert-deftest t3-shell-checkout-is-one-list-of-branches-and-a-new-worktree ()
  (t3-destination-test--with-draft
    (cl-flet ((strategy () (plist-get (t3-shell-session-draft session) :workspace-strategy))
              (switched () (nth 2 (seq-find (lambda (call) (equal "draft-switch-ref" (nth 1 call))) calls))))
      (let ((answer (symbol-function 't3-shell-request)))
        (cl-letf (((symbol-function 't3-shell-request)
                   (lambda (e method params &optional callback timeout)
                     (if (not (equal method "draft-switch-ref")) (funcall answer e method params callback timeout)
                       (push (list e method params) calls)
                       (funcall callback `((refName . ,(alist-get 'refName params))) nil)))))
          ;; The branch in use is the default.
          (t3-destination-test--choosing '("Project checkout")
            (t3-shell-set-checkout)
            (should (equal "topic" (cadr (car asked))))
            (should (equal '("Project checkout, on main" "New worktree…" "New branch…" "main (current)" "topic" "origin/main (remote)")
                           (cddr (car asked)))))
          (should-not (strategy))
          (should-not (switched))
          (t3-destination-test--choosing '("New worktree" default)
            (t3-shell-set-checkout)
            (should (equal '("main (current)" "main (current)" "topic" "origin/main (remote)") (cdr (car asked)))))
          (should (alist-get 'base (switched)))
          (should (equal "main" (alist-get 'baseRef (strategy))))
          (should (equal "worktree" (alist-get 'type (strategy))))
          (should (string-search "new worktree from main" (substring-no-properties (t3-shell--header-line))))
          ;; A branch takes the place of the planned worktree.
          (setq calls nil)
          (t3-destination-test--choosing '("topic")
            (t3-shell-set-checkout)
            (should (equal "New worktree…" (cadr (car asked))))
            ;; T3 names the branch of a planned worktree.
            (should-not (member "New branch…" (car asked))))
          (should-not (alist-get 'base (switched)))
          (should (equal '((type . "root") (branch . "topic")) (strategy)))
          ;; A new branch is created where the draft runs.
          (cl-letf* ((answer (symbol-function 't3-shell-request))
                     ((symbol-function 'read-string) (lambda (&rest _) "feature/x"))
                     ((symbol-function 't3-shell-request)
                      (lambda (e method params &optional callback timeout)
                        (if (not (equal method "draft-create-ref")) (funcall answer e method params callback timeout)
                          (funcall callback `((refName . ,(alist-get 'refName params))) nil)))))
            (t3-destination-test--choosing '("New branch…")
              (let (got)
                (t3-shell-set-checkout (lambda (&rest result) (setq got result)))
                (should (equal '("feature/x" nil) got)))))
          (should (equal '((type . "root") (branch . "feature/x")) (strategy)))
          ;; In a worktree of its own the draft switches branches there; a quit changes nothing.
          (let ((worktree '((type . "existing_worktree") (worktreePath . "/trees/w") (branch . "main"))))
            (t3-shell-lifecycle--set-strategy session worktree)
            (setq calls nil)
            (t3-destination-test--choosing '(quit)
              (should (eq 'quit (condition-case nil (progn (t3-shell-set-checkout) nil) (quit 'quit)))))
            (t3-destination-test--choosing '("New worktree" quit)
              (should (eq 'quit (condition-case nil (progn (t3-shell-set-checkout) nil) (quit 'quit)))))
            (should-not (switched))
            (should (equal worktree (strategy)))
            (t3-destination-test--choosing '("topic") (t3-shell-set-checkout))
            (should (equal "/trees/w" (alist-get 'worktreePath (switched))))))))
    (should (eq 't3-shell-set-checkout (lookup-key t3-shell-mode-map (kbd "C-c C-x b"))))))

(ert-deftest t3-shell-checkout-must-finish-before-a-launch-or-another-move ()
  (dolist (create '(nil t))
    (t3-destination-test--with-draft
      (let ((request (symbol-function 't3-shell-request)) reply)
        (cl-letf (((symbol-function 't3-shell-request)
                   (lambda (e method params &optional callback timeout)
                     (if (member method '("draft-switch-ref" "draft-create-ref"))
                         (setq reply callback)
                       (funcall request e method params callback timeout)))))
          (t3-shell--set-input "start here")
          (if create (t3-shell-create-branch "feature")
            (t3-destination-test--choosing '("main") (t3-shell-set-checkout)))
          (should reply)
          (should-error (t3-shell-send-input) :type 'user-error)
          (should (equal "start here" (t3-shell--input)))
          (should-not (seq-find (lambda (call) (equal "launch" (cadr call))) calls))
          (should-error (t3-shell-create-branch "another") :type 'user-error)
          (should-error (t3-shell-set-destination) :type 'user-error)
          (funcall reply (if create '((refName . "feature")) '((refName . "main"))) nil)
          (t3-shell-send-input)
          (let ((launch (seq-find (lambda (call) (equal "launch" (cadr call))) calls)))
            (should (equal (if create "feature" "main") (t3-shell-get (nth 2 launch) 'workspaceStrategy 'branch)))))))))

(ert-deftest t3-shell-checkout-failure-leaves-the-draft-ready-to-retry ()
  (t3-destination-test--with-draft
    (let (reply result)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env _method _params callback) (setq reply callback))))
        (t3-shell-create-branch "feature" (lambda (&rest args) (setq result args)))
        (funcall reply nil "Refused")
        (should (equal '(nil "Refused") result))
        (should (equal "topic" (alist-get 'branch (plist-get (t3-shell-session-draft session) :workspace-strategy))))
        (t3-shell-create-branch "another" (lambda (&rest args) (setq result args)))
        (funcall reply '((refName . "another")) nil)
        (should (equal '("another" nil) result))))))

(ert-deftest t3-shell-checkout-late-reply-cannot-move-another-project ()
  (t3-destination-test--with-draft
    (let (reply result)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env _method _params callback) (setq reply callback))))
        (t3-destination-test--choosing '("main")
          (t3-shell-set-checkout (lambda (&rest args) (setq result args)))))
      (t3-shell-retarget-draft session lab "q1")
      (funcall reply '((refName . "main") (worktreePath . "/other/tree")) nil)
      (should (equal "q1" (t3-shell-session-project-id session)))
      (should-not (plist-get (t3-shell-session-draft session) :workspace-strategy))
      (should (stringp (cadr result))))))

(ert-deftest t3-shell-checkout-leaves-the-old-pull-request-behind ()
  (t3-destination-test--with-draft
    (setf (t3-shell-session-draft session)
          (plist-put (t3-shell-session-draft session) :pull-request-url "https://example.invalid/pull/1"))
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (_env _method _params callback) (funcall callback '((refName . "new")) nil))))
      (t3-shell-create-branch "new"))
    (t3-shell--set-input "start")
    (t3-shell-send-input)
    (let ((launch (nth 2 (seq-find (lambda (call) (equal "launch" (cadr call))) calls))))
      (should (equal "new" (t3-shell-get launch 'workspaceStrategy 'branch)))
      (should-not (alist-get 'pullRequestUrl launch)))))

(ert-deftest t3-shell-checkout-refuses-a-replaced-server ()
  (t3-destination-test--with-draft
    (setf (t3-shell-env-id env) "replacement")
    (t3-destination-test--choosing '("main")
      (should-error (t3-shell-set-checkout) :type 'user-error)
      (should-error (t3-shell-create-branch "example") :type 'user-error))
    (should-not calls)
    (should (equal "topic" (alist-get 'branch (plist-get (t3-shell-session-draft session) :workspace-strategy))))))

(ert-deftest t3-shell-checkout-refuses-a-stale-branch-picker ()
  (t3-destination-test--with-draft
    (t3-destination-test--choosing '("main")
      (let ((read (symbol-function 'completing-read)))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (&rest args)
                     (t3-shell-retarget-draft session lab "q1")
                     (apply read args))))
          (should-error (t3-shell-set-checkout) :type 'user-error))))
    (should-not (seq-find (lambda (call) (equal "draft-switch-ref" (cadr call))) calls))
    (should (equal "q1" (t3-shell-session-project-id session)))))

(ert-deftest t3-shell-new-thread-opens-a-draft-where-you-are ()
  (t3-destination-test--with-draft
    (let ((t3-shell--projects-loaded (make-hash-table :test #'equal))
          (inside (file-name-as-directory (make-temp-file "t3-inside" t)))
          opened)
      (dolist (e (list env lab)) (puthash (t3-shell-env-url e) t t3-shell--projects-loaded))
      (puthash (t3-shell-env-url lab) `(((id . "q1") (title . "Remote") (workspaceRoot . ,inside))) t3-shell--projects)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-new) (lambda (e id draft &rest _) (push (list e id draft) opened))))
            ;; In a thread, and on its viewport: its project, at once.
            (t3-destination-test--choosing nil
              (call-interactively #'t3-shell-new-thread)
              (with-current-buffer (t3-shell-viewport-compose) (call-interactively #'t3-shell-new-thread))
              (should (equal (list (list env "p1" nil) (list env "p1" nil)) opened))
              ;; In a file: the project that holds it.
              (setq opened nil)
              (with-temp-buffer (setq default-directory inside) (call-interactively #'t3-shell-new-thread))
              (should (equal (list (list lab "q1" nil)) opened))
              (should-not asked))
            ;; Outside every project it asks, once, and says why; so does C-u.
            (setq opened nil)
            (t3-destination-test--choosing '("Other" "No project (scratch) · Lab")
              (with-temp-buffer (setq default-directory "/") (call-interactively #'t3-shell-new-thread))
              (should (string-search "no project holds" (car (car asked))))
              (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell-new-thread))
              (should (= 2 (length asked)))
              ;; This thread's project is offered first.
              (should (string-prefix-p "Demo · PN50" (cadr (car asked)))))
            (should (equal (list (list lab nil nil) (list env "p2" nil)) opened)))
        (delete-directory inside t)))))

(ert-deftest t3-shell-destination-is-reachable-from-header-menu-and-keys ()
  (t3-destination-test--with-draft
    (let* ((header (t3-shell--header-line))
           (at (string-search "To: " header)))
      (should (eq 't3-shell-set-destination
                  (lookup-key (get-text-property at 'local-map header) [header-line mouse-1])))
      (should (get-text-property at 'help-echo header)))
    (should (eq 't3-shell-set-destination (lookup-key t3-shell-thread-map "t")))
    (should (eq 't3-shell-set-destination (lookup-key t3-shell-mode-map (kbd "C-c C-x t"))))
    (should (rassoc '(t3-shell-set-destination) (t3-shell-actions--choices)))
    (with-current-buffer (t3-shell-viewport-compose)
      (should (rassoc '(t3-shell-set-destination) (t3-shell-actions--choices)))
      (let* ((header (t3-shell-viewport--header-line))
             (at (string-search "To: " header)))
        (should (eq 't3-shell-set-destination
                    (lookup-key (get-text-property at 'local-map header) [header-line mouse-1])))))
    ;; A started thread offers neither.
    (setf (t3-shell-session-thread-id session) "t9")
    (let ((header (t3-shell--header-line)))
      (should-not (get-text-property (string-search "To: " header) 'local-map header)))
    (should-not (rassoc '(t3-shell-set-destination) (t3-shell-actions--choices)))))

(ert-deftest t3-shell-destination-from-the-viewport-moves-the-shell-draft ()
  (t3-destination-test--with-draft
    (with-current-buffer (t3-shell-viewport-compose)
      (insert "typed in the compose page")
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   (seq-find (lambda (c) (string-prefix-p "Remote" c)) (all-completions "" collection)))))
        (t3-shell-set-destination))
      (should (equal "typed in the compose page" (buffer-string)))
      (should (string-search "To: Lab · Remote" (substring-no-properties (t3-shell-viewport--header-line)))))
    (should (eq lab (t3-shell-session-env session)))
    (should (eq (cdr (assoc "q1" options)) t3-shell--launch-options))))

(ert-deftest t3-shell-reports-a-directory-outside-every-project ()
  (t3-destination-test--with-draft
    (let* ((t3-shell--projects-loaded (make-hash-table :test #'equal))
           (t3-shell-session-strategy 'new)
           (t3-shell-default-project-function (lambda (_env) '((id . "p2") (title . "Other"))))
           (outside (file-name-as-directory (make-temp-file "t3-outside" t)))
           (inside (file-name-as-directory (make-temp-file "t3-inside" t)))
           opened)
      (remhash (t3-shell-env-url lab) t3-shell--environments)
      (puthash (t3-shell-env-url env) t t3-shell--projects-loaded)
      (puthash (t3-shell-env-url env) `(((id . "p1") (title . "Demo") (workspaceRoot . ,inside))
                                        ((id . "p2") (title . "Other") (workspaceRoot . "/other")))
               t3-shell--projects)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell--display-buffer) (lambda (buffer &rest _) (push buffer opened) buffer)))
            ;; Outside every project: the draft says so, names the directory and the way to change it.
            (let ((default-directory outside)) (t3-shell))
            (with-current-buffer (car opened)
              (let ((text (buffer-substring-no-properties (point-min) (point-max))))
                (should (equal "p2" (t3-shell-session-project-id t3-shell--session)))
                (should (string-search "No T3 project holds" text))
                (should (string-search (abbreviate-file-name (directory-file-name outside)) text))
                (should (string-search "Other" text))
                (should (string-search (key-description (where-is-internal 't3-shell-set-destination nil t)) text)))
              ;; Choosing a destination settles it.
              (t3-shell-retarget-draft t3-shell--session env "p1")
              (should-not (string-search "No T3 project holds"
                                         (buffer-substring-no-properties (point-min) (point-max)))))
            ;; Inside a project: no notice.
            (let ((default-directory inside)) (t3-shell))
            (with-current-buffer (car opened)
              (should (equal "p1" (t3-shell-session-project-id t3-shell--session)))
              (should-not (string-search "No T3 project holds"
                                         (buffer-substring-no-properties (point-min) (point-max)))))
            ;; The picker's prompt carries the same report, where a message would be hidden.
            (let ((t3-shell-session-strategy 'prompt) prompt)
              (cl-letf (((symbol-function 't3-shell-resume-read)
                         (lambda (_env _project _head &optional p) (setq prompt p) :switch))
                        ((symbol-function 't3-shell-other-buffer) #'ignore))
                (let ((default-directory outside)) (t3-shell))
                (should (string-search "no project holds" prompt))
                (should (string-search "Other" prompt))
                (let ((default-directory inside)) (t3-shell))
                (should (string-search "Demo" prompt))
                (should-not (string-search "no project holds" prompt)))))
        (dolist (buffer opened) (when (buffer-live-p buffer) (kill-buffer buffer)))
        (delete-directory outside t)
        (delete-directory inside t)))))

(ert-deftest t3-shell-destination-holds-a-send-until-the-models-are-known ()
  (t3-destination-test--with-draft
    (t3-shell--set-input "go")
    (setq defer t)
    (t3-shell-retarget-draft session lab "q1")
    (setq defer nil calls nil)
    ;; The old server's model must not launch on the new one.
    (should (string-search "models" (cadr (should-error (t3-shell-send-input) :type 'user-error))))
    (should (equal "go" (t3-shell--input)))
    (should-not calls)
    (funcall (car pending))
    (t3-shell-send-input)
    (pcase-let ((`(,e ,_ ,params) (seq-find (lambda (call) (equal "launch" (nth 1 call))) calls)))
      (should (eq lab e))
      (should (equal "gpt" (alist-get 'model (alist-get 'modelSelection params)))))))

(ert-deftest t3-shell-destination-asks-again-when-the-models-did-not-load ()
  (t3-destination-test--with-draft
    (t3-shell--set-input "go")
    (let ((answer (symbol-function 't3-shell-request)) (fail t))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (e method params &optional callback timeout)
                   (if (and fail (equal method "launch-options"))
                       (progn (push (list e method params) calls)
                              (funcall callback nil "T3 did not answer launch-options in time"))
                     (funcall answer e method params callback timeout)))))
        (t3-shell-retarget-draft session lab "q1")
        (setq calls nil)
        ;; A failed load never lets the old server's model launch: each send asks again.
        (should-error (t3-shell-send-input) :type 'user-error)
        (should (equal '("launch-options") (mapcar #'cadr calls)))
        (should (equal "go" (t3-shell--input)))
        (setq fail nil calls nil)
        (t3-shell-send-input)
        (pcase-let ((`(,e ,_ ,params) (seq-find (lambda (call) (equal "launch" (nth 1 call))) calls)))
          (should (eq lab e))
          (should (equal "gpt" (alist-get 'model (alist-get 'modelSelection params)))))))))

(ert-deftest t3-shell-destination-keeps-a-runtime-catalog-model ()
  (t3-destination-test--with-draft
    ;; A driver that discovers models at runtime keeps a model its catalog does not list.
    (setf (t3-shell-session-draft session)
          (plist-put (t3-shell-session-draft session) :model-selection '((instanceId . "pi") (model . "local/custom"))))
    (setcdr (assoc "q1" options)
            (t3-destination-test--options t3-destination-test--codex t3-destination-test--codex
                                          '((instanceId . "pi") (model . "other") (driver . "pi") (name . "Other"))))
    (t3-shell-retarget-draft session lab "q1")
    (should (equal '((instanceId . "pi") (model . "local/custom"))
                   (plist-get (t3-shell-session-draft session) :model-selection)))))

(ert-deftest t3-shell-destination-late-picker-reply-is-not-run-in-the-filter ()
  (t3-destination-test--with-draft
    (let (got)
      (setq defer t)
      (t3-shell--options (lambda (opts) (push opts got)))
      (setq defer nil)
      (t3-shell-retarget-draft session lab "q1")
      (funcall (car pending))
      ;; Never inside the reply handler: a picker reads from the minibuffer.
      (should-not got)
      (let ((deadline (+ (float-time) 2)))
        (while (and (not got) (< (float-time) deadline)) (sit-for 0.01)))
      (should (equal (list (cdr (assoc "q1" options))) got)))))

;; The view page has no prompt: this used to signal `wrong-type-argument'.
(ert-deftest t3-shell-set-checkout-from-the-viewport-counts-every-draft ()
  (t3-destination-test--with-draft
    (let ((mention (propertize "@a.el" 't3-shell-mention "a.el" 't3-shell-mention-cwd "/w"))
          (view (t3-shell-viewport-buffer (current-buffer))))
      (unwind-protect
          (cl-letf (((symbol-function 'completing-read) (lambda (_p table &rest _) (car (last (all-completions "" table)))))
                    ((symbol-function 't3-shell-request-sync) (lambda (&rest _) [((name . "topic"))])))
            (with-current-buffer view
              (t3-shell-viewport-view-mode)
              (setq t3-shell-viewport--session session)
              (dolist (parked (list nil (list :string (concat "see " mention) :files nil :point 0)))
                (setq calls nil t3-shell-viewport--compose-snapshot parked)
                (t3-shell-set-checkout)
                (let ((params (nth 2 (seq-find (lambda (call) (equal "draft-switch-ref" (nth 1 call))) calls))))
                  (should (equal "topic" (alist-get 'refName params)))
                  ;; T3 must not move a draft whose mentions name files of its checkout.
                  (should (eq (and parked t) (alist-get 'keepCheckout params)))))))
        (kill-buffer view)))))

(ert-deftest t3-shell-destination-warns-about-mentions-only-when-the-checkout-changes ()
  (t3-destination-test--with-draft
    (t3-destination-test--compose)
    (setf (t3-shell-session-draft session)
          (plist-put (t3-shell-session-draft session) :workspace-strategy nil))
    (remhash (t3-shell-env-url lab) t3-shell--environments)
    (let ((project "Demo") said)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   (seq-find (lambda (c) (string-prefix-p project c)) (all-completions "" collection))))
                ((symbol-function 'message) (lambda (format &rest args) (setq said (apply #'format format args)))))
        ;; The same project and checkout: nothing to warn about.
        (t3-shell-set-destination)
        (should (string-search "Draft goes to" said))
        (should-not (string-search "mention" said))
        ;; Another project: the mention was picked in the old checkout.
        (setq project "Other")
        (t3-shell-set-destination)
        (should (string-search "1 @ mention" said))
        ;; From the compose page the page's own mentions count, however the command is reached.
        (t3-shell--set-input "")
        (setq project "Demo")
        (with-current-buffer (t3-shell-viewport-compose)
          (insert (propertize "@src/b.el" 't3-shell-mention "src/b.el" 't3-shell-mention-cwd "/other"))
          (call-interactively (lookup-key (t3-shell-viewport--thread-map) "t")))
        (should (equal "p1" (t3-shell-session-project-id session)))
        (should (string-search "1 @ mention" said))))))

(ert-deftest t3-shell-destination-clears-what-named-the-old-checkout ()
  (t3-destination-test--with-draft
    (setf (t3-shell-session-draft session)
          (plist-put (t3-shell-session-draft session) :pull-request-url "https://example.invalid/pull/7"))
    ;; The same checkout keeps the pull request link.
    (t3-shell-retarget-draft session env "p1" '((type . "root") (branch . "topic")))
    (should (plist-get (t3-shell-session-draft session) :pull-request-url))
    ;; Another checkout of the same project is not that pull request's.
    (t3-shell-retarget-draft session env "p1" '((type . "worktree") (baseRef . "main") (startFromOrigin . :false)))
    (should-not (plist-get (t3-shell-session-draft session) :pull-request-url))
    ;; The viewport is renamed with its shell.
    (let ((viewport (t3-shell-viewport-compose)))
      (t3-shell-retarget-draft session lab "q1")
      (should (string-search "Remote" (buffer-name viewport)))
      (should-not (string-search "Demo" (buffer-name viewport))))))

(ert-deftest t3-shell-directory-follows-the-checkout-of-the-thread ()
  (let* ((root (file-name-as-directory (file-truename (make-temp-file "t3-follow" t))))
         (main (expand-file-name "main/" root)) (tree (expand-file-name "tree/" root))
         (t3-shell--projects (make-hash-table :test #'equal)) (t3-shell--sessions nil)
         (t3-shell--rows (make-hash-table :test #'equal))
         (default-directory temporary-file-directory)
         (env (t3-shell-env--make :url "http://127.0.0.1:9" :state 'connected))
         (session (t3-shell-make-session env "t1")) shell viewport)
    (cl-letf (((symbol-function 't3-shell-request) #'ignore))
      (unwind-protect
          (progn
            (make-directory main) (make-directory tree)
            ;; As after a restart: neither the project nor the thread is known yet.
            (setq shell (t3-shell--session-buffer session)
                  viewport (t3-shell-viewport-buffer shell))
            (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (projectId . "p1")))))
            (puthash "http://127.0.0.1:9" `(((id . "p1") (title . "App") (workspaceRoot . ,main))) t3-shell--projects)
            (run-hooks 't3-shell-rows-changed-hook)
            (should (equal main (buffer-local-value 'default-directory shell)))
            (should (equal main (buffer-local-value 'default-directory viewport)))
            ;; Your own cd stays while the checkout does.
            (with-current-buffer shell (setq default-directory root))
            (t3-shell--emit "projection" session)
            (should (equal root (buffer-local-value 'default-directory shell)))
            ;; The thread moves into its worktree.
            (setf (t3-shell-session-projection session) `((thread . ((id . "t1") (projectId . "p1") (worktreePath . ,tree)))))
            (t3-shell--emit "projection" session)
            (should (equal tree (buffer-local-value 'default-directory shell)))
            (should (equal tree (buffer-local-value 'default-directory viewport))))
        (when (buffer-live-p viewport) (kill-buffer viewport))
        (when (buffer-live-p shell) (kill-buffer shell))
        (delete-directory root t)))))

(provide 't3-shell-destination-unit)
;;; t3-shell-destination-unit.el ends here
