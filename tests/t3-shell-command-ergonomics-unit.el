;;; t3-shell-command-ergonomics-unit.el --- Guards, defaults and keys of shell commands -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-command-ergonomics-unit.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)
(require 't3-shell-details)
(require 't3-shell-stash)
(require 't3-shell-queue)
(require 't3-shell-voice)
(require 't3-shell-output)

(defconst t3-ergo-test--options
  '((models . [((instanceId . "claudeAgent") (model . "claude-opus-5-5") (providerName . "Claude")
                (label . "Claude · Opus 5.5") (name . "Claude Opus 5.5") (shortName . "Opus 5.5")
                (capabilities . ((optionDescriptors
                                  . [((id . "effort") (label . "Reasoning") (type . "select")
                                      (options . [((id . "medium") (label . "Medium") (isDefault . t))
                                                  ((id . "high") (label . "High"))]))
                                     ((id . "agent") (label . "Agent") (type . "select")
                                      (options . [((id . "build") (label . "Build"))
                                                  ((id . "review") (label . "Review"))]))]))))
               ((instanceId . "codex") (model . "gpt-6") (providerName . "Codex")
                (label . "Codex · GPT-6") (name . "GPT-6") (shortName . "GPT-6"))])))

(defmacro t3-ergo-test--with-shell (&rest body)
  "Run BODY in a fresh shell on a connected server; `env', `session', `shell' and `calls' are bound."
  (declare (indent 0))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "https://ergo.invalid" :id "env1" :name "Ergo" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (progn
                   (setf (t3-shell-session-projection session)
                         '((thread . ((id . "t1") (title . "Ergo") (runtimeMode . "full-access")
                                      (interactionMode . "default")
                                      (modelSelection . ((instanceId . "claudeAgent") (model . "claude-opus-5-5")
                                                         (options . [((id . "effort") (value . "high"))
                                                                     ((id . "agent") (value . "review"))])))))))
                   (t3-shell--session-buffer session)))
          calls)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (e method params &optional callback _timeout)
                  (push (list e method params) calls) (when callback (funcall callback nil nil))))
               ((symbol-function 'run-at-time) (lambda (_time _repeat f &rest args) (apply f args))))
       (unwind-protect
           (with-current-buffer shell
             (setq t3-shell--launch-options t3-ergo-test--options)
             ,@body)
         (when (get-buffer "*T3 Details*") (kill-buffer "*T3 Details*"))
         (when-let* ((viewport (and (buffer-live-p shell) (t3-shell-viewport-buffer shell t)))) (kill-buffer viewport))
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defmacro t3-ergo-test--without-prompts (&rest body)
  (declare (indent 0))
  `(cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (error "Prompted before checking the buffer")))
             ((symbol-function 'read-file-name) (lambda (&rest _) (error "Prompted before checking the buffer")))
             ((symbol-function 'read-string) (lambda (&rest _) (error "Prompted before checking the buffer")))
             ((symbol-function 'y-or-n-p) (lambda (&rest _) (error "Prompted before checking the buffer")))
             ((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "Prompted before checking the buffer"))))
     ,@body))

;;;; Context server

(ert-deftest t3-shell-ergo-shell-names-its-server-as-context ()
  (t3-ergo-test--with-shell
    (should (eq env (t3-shell-context-environment)))
    (should (eq env (t3-shell-read-context-environment "Server: " nil nil (list env))))))

;;;; Commands refuse other buffers before they prompt

(defconst t3-ergo-test--buffer-commands
  '(t3-shell-load-earlier t3-shell-queue-input t3-shell-interrupt t3-shell-previous-input t3-shell-next-input
    t3-shell-jump-to-request t3-shell-rerender t3-shell-return t3-shell-alternate-return t3-shell-send-input
    t3-shell-set-model t3-shell-set-effort t3-shell-set-option t3-shell-set-interaction-mode
    t3-shell-cycle-interaction-mode t3-shell-set-runtime-mode t3-shell-set-tool-visibility
    t3-shell-open-pull-request t3-shell-goto-prompt t3-shell-help
    t3-shell-attach-file t3-shell-paste-image t3-shell-detach t3-shell-cancel-edit
    t3-shell-stash t3-shell-stash-prompt t3-shell-stash-restore
    t3-shell-dictate t3-shell-insert-transcript t3-shell-command-output
    t3-shell-details t3-shell-subagents t3-shell-details-open-child t3-shell-details-stop-agent
    t3-shell-details-agent-steps
    t3-shell-figures-toggle t3-shell-copy-block)
  "Commands that only work in particular T3 buffers.")

(ert-deftest t3-shell-ergo-commands-refuse-other-buffers-before-prompting ()
  (with-temp-buffer
    (text-mode)
    (insert "not a shell")
    (t3-ergo-test--without-prompts
      (dolist (command t3-ergo-test--buffer-commands)
        (ert-info ((symbol-name command))
          (should (command-modes command))
          (should-error (call-interactively command) :type 'user-error))))))

(ert-deftest t3-shell-ergo-stash-restore-checks-the-prompt-before-reading ()
  (let ((t3-shell-stash-directory (make-temp-file "t3-ergo-stash-" t)))
    (unwind-protect
        (t3-ergo-test--with-shell
          (t3-shell-stash-save-composition '(:string "kept"))
          (t3-shell--set-input "draft")
          (t3-ergo-test--without-prompts
            (should-error (call-interactively #'t3-shell-stash-restore) :type 'user-error))
          (should (= 1 (length (t3-shell-stash-entries))))
          ;; The stash message names the key that restores.
          (let (said)
            (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
              (t3-shell-stash-prompt))
            (should (string-search (substitute-command-keys "\\<t3-shell-mode-map>\\[t3-shell-stash]") said))))
      (delete-directory t3-shell-stash-directory t))))

;;;; Pickers offer the current value

(defun t3-ergo-test--picker (log answer)
  "A `completing-read' that records (PROMPT DEFAULT) in LOG's car and returns ANSWER or the default."
  (lambda (prompt collection &optional _pred _req _init _hist def &rest _)
    (push (list prompt def) (car log))
    (or answer (if (consp def) (car def) def) (car (all-completions "" collection)))))

(ert-deftest t3-shell-ergo-pickers-default-to-the-current-value ()
  (t3-ergo-test--with-shell
    (let ((log (list nil)))
      (cl-letf (((symbol-function 'completing-read) (t3-ergo-test--picker log nil)))
        (call-interactively #'t3-shell-set-model)
        (pcase-let ((`(,prompt ,def) (pop (car log))))
          (should (equal "Claude · Opus 5.5" def))
          (should (string-search "Claude · Opus 5.5" prompt)))
        (call-interactively #'t3-shell-set-effort)
        (pcase-let ((`(,prompt ,def) (pop (car log))))
          (should (equal "High" def))
          (should (string-search "High" prompt)))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt collection &optional _pred _req _init _hist def &rest _)
                     (push (list prompt def) (car log))
                     (if (string-prefix-p "Option" prompt) "Agent" (or def (car (all-completions "" collection)))))))
          (call-interactively #'t3-shell-set-option))
        (pcase-let ((`(,prompt ,def) (pop (car log))))
          (should (equal "Review" def))
          (should (string-search "Review" prompt)))
        (call-interactively #'t3-shell-set-interaction-mode)
        (pcase-let ((`(,prompt ,def) (pop (car log))))
          (should (equal "plan" def))
          (should (string-search "plan" prompt)))
        (call-interactively #'t3-shell-set-tool-visibility)
        (pcase-let ((`(,prompt ,def) (pop (car log))))
          (should (equal "Show all" def))
          (should (string-search "Show all" prompt)))
        (call-interactively #'t3-shell-set-runtime-mode)
        (pcase-let ((`(,prompt ,def) (pop (car log))))
          (should (equal "Full access" def))
          (should (equal "Permissions (default Full access): " prompt)))
        ;; Accepting each default sent the current values back unchanged.
        (should (equal '((threadId . "t1") (runtimeMode . "full-access")) (nth 2 (car calls))))))))

;;;; Queue

(ert-deftest t3-shell-ergo-old-queue-menu-is-gone ()
  (should-not (fboundp 't3-shell-queue-menu))
  (should (eq 't3-shell-queue (lookup-key t3-shell-mode-map (kbd "C-c C-q")))))

(ert-deftest t3-shell-ergo-remove-all-queued-asks-with-the-count ()
  (t3-ergo-test--with-shell
    (setf (t3-shell-session-projection session)
          '((thread . ((id . "t1")))
            (visibleTurnItems)
            (runs . [((id . "r0") (status . "running") (userMessageId . "m0") (ordinal . 1))
                     ((id . "r1") (status . "queued") (userMessageId . "m1") (ordinal . 2) (queuePosition . 1))
                     ((id . "r2") (status . "queued") (userMessageId . "m2") (ordinal . 3) (queuePosition . 2))])
            (messages . [((id . "m1") (text . "first")) ((id . "m2") (text . "second"))])))
    (let (asked cancelled)
      (cl-letf (((symbol-function 't3-shell-queue-action)
                 (lambda (action run) (push (list action run) cancelled)))
                ((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) nil)))
        (t3-shell-queue-act shell 'remove-all nil)
        (should (string-search "2" asked))
        (should-not cancelled)
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
          (t3-shell-queue-act shell 'remove-all nil))
        (should (equal '(("cancel" "r1") ("cancel" "r2")) (reverse cancelled)))))))

;;;; Attachments

(ert-deftest t3-shell-ergo-detach-one-or-all ()
  (let ((one (make-temp-file "t3-ergo-one-")) (two (make-temp-file "t3-ergo-two-")))
    (unwind-protect
        (t3-ergo-test--with-shell
          (t3-shell-compose--stage one)
          ;; A lone attachment goes without a picker.
          (let (said)
            (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (error "Prompted for one attachment")))
                      ((symbol-function 'message) (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
              (call-interactively #'t3-shell-detach))
            (should-not t3-shell-compose--files)
            (should (string-search (file-name-nondirectory one) said)))
          (t3-shell-compose--stage one)
          (t3-shell-compose--stage two)
          (let (offered)
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_prompt choices &rest _)
                         (setq offered (mapcar #'car choices))
                         (seq-find (lambda (c) (string-prefix-p "All attachments" c)) offered))))
              (call-interactively #'t3-shell-detach))
            (should (member "All attachments (2)" offered))
            (should-not t3-shell-compose--files)))
      (delete-file one)
      (delete-file two))))

;;;; Keys

(ert-deftest t3-shell-ergo-keys-leave-c-c-letter-to-the-user ()
  (t3-ergo-test--with-shell
    (should (eq 't3-shell-details (key-binding (kbd "C-c C-i"))))
    (should (eq 't3-shell-dictate (key-binding (kbd "C-c C-x V"))))
    (should-not (key-binding (kbd "C-c i")))
    (should-not (key-binding (kbd "C-c m")))
    (with-current-buffer (t3-shell-viewport-compose)
      (should-not (key-binding (kbd "C-c m")))
      ;; The viewport composer reaches dictation through its thread commands.
      (should (lookup-key (t3-shell-viewport--thread-map) "V"))))
  ;; The panel binds only Actions under C-c; q closes it.
  (map-keymap (lambda (key _) (should (eq key ?.))) (keymap-lookup t3-shell-details-mode-map "C-c"))
  (should (eq (quote kill-current-buffer) (keymap-lookup t3-shell-details-mode-map "q"))))

(ert-deftest t3-shell-ergo-motion-and-find-repeat ()
  (let ((items (symbol-value (get 't3-shell-ui-next-item 'repeat-map)))
        (find (symbol-value (get 't3-shell-find 'repeat-map))))
    (should (eq items (symbol-value (get 't3-shell-ui-previous-item 'repeat-map))))
    (should (eq 't3-shell-ui-next-item (lookup-key items "n")))
    (should (eq 't3-shell-ui-previous-item (lookup-key items "p")))
    (should (eq 't3-shell-find-next (lookup-key find "n")))
    (should (eq 't3-shell-find-previous (lookup-key find "p")))
    (should (eq find (symbol-value (get 't3-shell-find-next 'repeat-map))))
    (should (eq 't3-shell-find (lookup-key t3-shell-mode-map (kbd "C-c /"))))))

(ert-deftest t3-shell-ergo-help-menu-keys-are-the-live-keys ()
  "Every key the help menu shows runs its command in the shell."
  (let (suffixes)
    ;; Any list holding :key and :command, whatever shape this transient
    ;; version gives its layout.
    (named-let walk ((node (get 't3-shell-help-menu 'transient--layout)))
      (cond ((vectorp node) (mapc #'walk node))
            ((and (proper-list-p node) (memq :command node) (memq :key node))
             (push (cons (cadr (memq :key node)) (cadr (memq :command node))) suffixes))
            ((consp node) (walk (car node)) (walk (cdr node)))))
    (should (rassq 't3-shell-set-option suffixes))
    (should (rassq 't3-shell-set-effort suffixes))
    (dolist (command '(t3-shell-previous-input t3-shell-recall-input t3-shell-links-copy-message t3-shell-copy-block
                       t3-shell-cycle-interaction-mode t3-shell-figures-toggle))
      (should (rassq command suffixes)))
    (pcase-dolist (`(,key . ,command) suffixes)
      (ert-info (key)
        (let ((binding (lookup-key t3-shell-mode-map (kbd key))))
          (if (eq command 't3-shell-thread-commands)
              (should (eq binding t3-shell-thread-map))
            (should (eq command binding))))))))

;; Transient breaks a row that is wider than the frame into an unreadable one.
(ert-deftest t3-shell-ergo-help-menu-fits-80-columns ()
  (t3-ergo-test--with-shell
    (save-window-excursion
      (switch-to-buffer shell)
      (unwind-protect
          (progn
            (t3-shell-help-menu)
            (with-current-buffer transient--buffer-name
              (should (string-search "All actions" (buffer-string)))
              (dolist (line (split-string (buffer-string) "\n"))
                (should (<= (string-width line) 80)))))
        (transient--emergency-exit)))))

;;;; Details panel

(ert-deftest t3-shell-ergo-details-name-things-as-the-header-does ()
  (t3-ergo-test--with-shell
    (setf (alist-get 'contextWindow (t3-shell-session-projection session))
          '((usedTokens . 151234) (maxTokens . 1000000) (remainingTokens . 848766) (usedPercentage . 15.1)))
    (save-window-excursion
      (switch-to-buffer shell)
      (t3-shell-details)
      (with-current-buffer "*T3 Details*"
        (let ((text (buffer-string)))
          (should (string-search "Provider  Claude\n" text))
          (should (string-match-p "Model  Opus 5\\.5" text))
          (should (string-search "Used  151K of 1.00M · 15%\n" text)))))))

(ert-deftest t3-shell-ergo-details-revert-redraws ()
  (t3-ergo-test--with-shell
    (save-window-excursion
      (switch-to-buffer shell)
      (t3-shell-details)
      (with-current-buffer "*T3 Details*"
        (should (eq 'revert-buffer (key-binding "g")))
        (let ((inhibit-read-only t)) (erase-buffer))
        (revert-buffer)
        (should (string-search "Ergo" (buffer-string)))))))

(ert-deftest t3-shell-ergo-details-stop-agent-asks-y-or-n ()
  (t3-ergo-test--with-shell
    (let ((panel (get-buffer-create "*T3 Details*")) stopped)
      (with-current-buffer panel
        (t3-shell-details-mode)
        (setq t3-shell-details--session session)
        (let ((inhibit-read-only t))
          (insert (propertize "Worker" 't3-shell-agent
                              (list "env1" nil '((id . "a1") (title . "Worker") (runId . "r1") (status . "running")) nil))))
        (goto-char (point-min))
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "Asked yes-or-no")))
                  ((symbol-function 'y-or-n-p) (lambda (prompt) (should (string-search "Worker" prompt)) t))
                  ((symbol-function 't3-shell-session-call)
                   (lambda (_s method params &rest _) (setq stopped (list method params)))))
          (call-interactively #'t3-shell-details-stop-agent))
        (should (equal "stop-subagent" (car stopped)))))))

;; What a workflow runs stops together; what a provider's own subagent did opens to read.
(ert-deftest t3-shell-ergo-details-workflow-and-steps ()
  (t3-ergo-test--with-shell
    (setf (t3-shell-session-projection session)
          '((thread . ((id . "t1") (title . "Ergo")))
            (subagents . (((id . "a1") (title . "Release") (runId . "r1") (status . "running") (origin . "provider_native")
                           (driver . "claudeAgent") (workflow . ((phases) (agents . (((index . 0)) ((index . 1)))))))
                          ((id . "a2") (title . "Worker") (runId . "r1") (status . "running") (origin . "provider_native")
                           (driver . "antigravity") (childThreadId . "c2"))))))
    (save-window-excursion
      (switch-to-buffer shell)
      (t3-shell-details)
      (with-current-buffer "*T3 Details*"
        (should (string-search "workflow of 2 agents" (buffer-string)))
        (let (calls reply)
          (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (should (string-search "whole workflow Release, with its 2 agents" prompt)) t))
                    ((symbol-function 't3-shell-session-call)
                     (lambda (_s method params callback) (push (cons method params) calls) (setq reply callback))))
            (goto-char (point-min))
            (search-forward "Release")
            (backward-char)
            (call-interactively (key-binding "s"))
            (should (equal '("stop-workflow" (subagentId . "a1") (runId . "r1")) (car calls)))
            (should-error (call-interactively (key-binding "w")) :type 'user-error)
            (search-forward "Worker")
            (backward-char)
            (call-interactively (key-binding "w"))
            (should (equal '("native-child-work" (childThreadId . "c2")) (car calls)))
            (unwind-protect
                (progn
                  (funcall reply '((children . (((role . "Researcher") (prompt . "Find it") (truncated . t)
                                                 (steps . (((index . 0) (type . "TOOL_CALL") (status . "RUNNING")
                                                            (toolCalls . (((name . "grep") (input . "needle")))))
                                                           ((index . 1) (type . "MESSAGE") (status . "DONE") (text . "Found it"))))))))
                           nil)
                  (with-current-buffer "*T3 Agent*"
                    (should (string-match-p (concat "Researcher\nFind it\n\nEarlier steps are not shown.\n\n"
                                                    "Tool call · Running\ngrep needle\n\nMessage\nFound it\n")
                                            (buffer-string))))
                  (funcall reply nil nil)
                  (with-current-buffer "*T3 Agent*" (should (string-search "no record" (buffer-string)))))
              (kill-buffer "*T3 Agent*"))))))))

;; T3 stops a workflow only while it runs, so only then is it offered.
(ert-deftest t3-shell-ergo-details-waiting-workflow-cannot-stop ()
  (t3-ergo-test--with-shell
    (setf (t3-shell-session-projection session)
          '((thread . ((id . "t1") (title . "Ergo")))
            (subagents . (((id . "a1") (title . "Release") (runId . "r1") (status . "waiting") (origin . "provider_native")
                           (driver . "claudeAgent") (workflow . ((phases) (agents . (((index . 0)))))))))))
    (save-window-excursion
      (switch-to-buffer shell)
      (t3-shell-details)
      (with-current-buffer "*T3 Details*"
        (goto-char (point-min))
        (search-forward "Release")
        (backward-char)
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (ert-fail "Asked to stop it")))
                  ((symbol-function 't3-shell-session-call) (lambda (&rest _) (ert-fail "Sent a stop"))))
          (should-error (call-interactively #'t3-shell-details-stop-agent) :type 'user-error))))))

;; The steps shown are those of the subagent asked for last, in the panel's thread.
(ert-deftest t3-shell-ergo-details-late-steps-replace-nothing ()
  (t3-ergo-test--with-shell
    (setf (t3-shell-session-projection session)
          '((thread . ((id . "t1") (title . "Ergo")))
            (subagents . (((id . "a1") (title . "First") (runId . "r1") (status . "running") (origin . "provider_native")
                           (driver . "antigravity") (childThreadId . "c1"))
                          ((id . "a2") (title . "Second") (runId . "r1") (status . "running") (origin . "provider_native")
                           (driver . "antigravity") (childThreadId . "c2"))))))
    (save-window-excursion
      (switch-to-buffer shell)
      (t3-shell-details)
      (with-current-buffer "*T3 Details*"
        (let (replies)
          (cl-letf (((symbol-function 't3-shell-session-call)
                     (lambda (_s _method params callback) (push (cons (alist-get 'childThreadId params) callback) replies))))
            (dolist (name '("First" "Second"))
              (goto-char (point-min))
              (search-forward name)
              (backward-char)
              (t3-shell-details-agent-steps)))
          (unwind-protect
              (progn
                (funcall (alist-get "c2" replies nil nil #'equal) nil nil)
                (funcall (alist-get "c1" replies nil nil #'equal) nil nil)
                (with-current-buffer "*T3 Agent*" (should (string-prefix-p "Second" (buffer-string))))
                (kill-buffer "*T3 Agent*")
                (setq-local t3-shell-details--session (t3-shell-make-session (t3-shell-session-env session) "t2"))
                (funcall (alist-get "c2" replies nil nil #'equal) nil nil)
                (should-not (get-buffer "*T3 Agent*")))
            (when (get-buffer "*T3 Agent*") (kill-buffer "*T3 Agent*"))))))))

;; A question card shown in a viewport keeps its option labels as data.
(ert-deftest t3-shell-ergonomics-answer-digit-works-on-a-viewport-card ()
  (let (chosen)
    (with-temp-buffer
      (let* ((shell (current-buffer))
             (text (propertize "card" 't3-shell-request "r1"
                               't3-shell-request-actions
                               (list (cons 'options '("Yes" "No"))
                                     (cons 'digit (lambda (n) (setq chosen n)))))))
        (with-temp-buffer
          (insert (t3-shell-viewport--adapt text shell))
          (goto-char 1)
          (cl-letf (((symbol-function 'completing-read) (lambda (_p coll &rest _) (cadr coll))))
            (call-interactively #'t3-shell-request-answer-digit)))))
    (should (equal 2 chosen))))

;; Evil's g r reads the map's g when it binds, before the mode sets a parent.
(ert-deftest t3-shell-ergonomics-g-refreshes-in-git-and-details ()
  (require 't3-shell-git)
  (should (eq #'revert-buffer (keymap-lookup t3-shell-git-mode-map "g")))
  (should (eq #'revert-buffer (keymap-lookup t3-shell-details-mode-map "g"))))

;; C-u C-c C-x V in a viewport reaches the thread command as in the shell.
(ert-deftest t3-shell-ergonomics-viewport-thread-commands-keep-the-prefix ()
  (cl-letf (((symbol-function 't3-shell-viewport--ensure) #'ignore)
            ((symbol-function 't3-shell-viewport--thread-map) #'ignore)
            ((symbol-function 'set-transient-map) #'ignore))
    (let ((current-prefix-arg '(4)) (prefix-arg nil))
      (t3-shell-viewport-thread-commands)
      (should (equal '(4) prefix-arg)))))

;; A prompt rewound from a viewport is where a prompt is written there: the compose page.
(ert-deftest t3-shell-ergonomics-rewind-from-a-viewport-ends-on-the-compose-page ()
  (pcase-dolist (`(,failure ,keys) '((nil nil) ("No acknowledgement" nil) (nil t)))
    (t3-ergo-test--with-shell
      (let ((viewport (t3-shell-viewport-buffer shell)) said)
        (save-window-excursion
          (switch-to-buffer shell)
          (t3-shell-viewport-view)
          (let ((t3-shell-row-override '((sourceThreadId . "t1") (sourceItemId . "s1")
                                         (item . ((type . "user_message") (text . "hi"))))))
            (cl-letf (((symbol-function 't3-shell-compose--temp-dir-for) (lambda (&rest _) "/fixture"))
                      ((symbol-function 'run-at-time) (lambda (_t _r f &rest args) (apply f args)))
                      ((symbol-function 'completing-read) (lambda (&rest _) "Rewind and keep files"))
                      ((symbol-function 'message) (lambda (format &rest args) (setq said (and format (apply #'format format args)))))
                      ((symbol-function 't3-shell-session-call)
                       (lambda (_s method _p cb)
                         (pcase method
                           ("rewind-plan" (funcall cb '((ok . t)) nil))
                           ("rewind-prepare" (funcall cb '((nonce . "once") (text . "hi again")) nil))
                           ("rewind-commit" (funcall cb (unless failure '((confirmed . t))) failure))))))
              ;; By name, and as `C-c C-x w' runs it.
              (funcall (if keys (lookup-key (t3-shell-viewport--thread-map) "w") #'t3-shell-rewind-at-point))))
          (should (eq viewport (window-buffer)))
          (with-current-buffer viewport
            (should (derived-mode-p 't3-shell-viewport-compose-mode))
            (should (equal "hi again" (buffer-string))))
          (should (string-empty-p (with-current-buffer shell (t3-shell--input))))
          (should (string-search (if failure "Prompt recovered" "Rewound") said)))))))

;; Rewinding from a viewport stages the prompt in the thread's shell.
(ert-deftest t3-shell-ergonomics-rewind-from-a-viewport-runs-in-the-shell ()
  (let* ((env (t3-shell-env--make :url "unit" :state 'connected))
         (session (t3-shell-make-session env "t1"))
         (shell (t3-shell--session-buffer session))
         ran-in)
    (unwind-protect
        (with-temp-buffer
          (setq major-mode 't3-shell-viewport-view-mode)
          (setq-local t3-shell-viewport--session session)
          (let ((t3-shell-row-override '((sourceThreadId . "t1") (sourceItemId . "s1")
                                         (item . ((type . "user_message") (text . "hi"))))))
            (cl-letf (((symbol-function 't3-shell-session-call)
                       (lambda (_s _m _p cb) (funcall cb '((ok . t)) nil)))
                      ((symbol-function 'run-at-time) (lambda (_t _r f) (funcall f)))
                      ((symbol-function 'completing-read) (lambda (&rest _) "Rewind and keep files"))
                      ((symbol-function 't3-shell-lifecycle--rewind)
                       (lambda (&rest _) (setq ran-in (current-buffer)))))
              (t3-shell-rewind-at-point))))
      (let ((kill-buffer-query-functions nil)) (kill-buffer shell)))
    (should (eq shell ran-in))))

;; All servers in use retries each one, even after one refuses.  One that the user
;; disconnected or unpaired stays off.
(ert-deftest t3-shell-ergonomics-reconnect-all-continues-past-a-refusal ()
  (let* ((a (t3-shell-env--make :url "a" :state 'disconnected :wanted t))
         (b (t3-shell-env--make :url "b" :state 'disconnected :wanted t))
         (refused (t3-shell-env--make :url "refused" :state 'disconnected :auth-failed 're-pair))
         (off (t3-shell-env--make :url "off" :state 'disconnected))
         (unpaired (t3-shell-env--make :url "unpaired" :state 'disconnected :auth-failed 'unpaired))
         tried)
    (cl-letf (((symbol-function 't3-shell-environments) (lambda () (list a b refused off unpaired)))
              ((symbol-function 't3-shell--reconnect-now-1)
               (lambda (env) (push (t3-shell-env-url env) tried)
                 (when (eq env a) (user-error "Already connecting")))))
      (t3-shell-reconnect-now 'all))
    (should (equal '("a" "b" "refused") (sort tried #'string<)))))

(ert-deftest t3-shell-ergo-permissions-and-search-use-the-same-names-on-both-pages ()
  (t3-ergo-test--with-shell
    (let* ((segment (alist-get 'access (t3-shell--header-settings session)))
           (tooltip (funcall (get-text-property 0 'help-echo segment))))
      (should (equal "Permissions (C-c C-r)" (substring-no-properties tooltip))))
    (save-window-excursion
      (switch-to-buffer shell)
      (t3-shell-viewport-view)
      (dolist (page (list #'ignore #'t3-shell-viewport-reply))
        (funcall page)
        (let ((compose (derived-mode-p 't3-shell-viewport-compose-mode)))
          (t3-shell-viewport-help)
          (with-current-buffer (help-buffer)
            (should (string-match-p "C-c C-r +Permissions" (buffer-string)))
            (unless compose (should (string-match-p "C-c / +Search this thread" (buffer-string))))
            (should-not (string-search "destination" (buffer-string)))))))))

(ert-deftest t3-shell-ergo-choosing-a-server-uses-its-name ()
  (t3-ergo-test--with-shell
    (let ((other (t3-shell-env--make :url "https://other.invalid" :state 'connected)) asked)
      (cl-letf (((symbol-function 't3-shell-read-environment)
                 (lambda (prompt _connected candidates &rest _)
                   (setq asked (list prompt candidates)) (car candidates))))
        (should (eq env (t3-shell--environment-for-directory temporary-file-directory (list env other))))
        (should (equal (list "Server: " (list env other)) asked))))))

(ert-deftest t3-shell-ergo-thread-errors-name-the-next-step-before-prompting ()
  (require 't3-shell-recall)
  (require 't3-shell-links)
  (let ((open "Open a T3 shell with M-x t3-shell")
        (draft "This draft is not a thread yet.  Send its first prompt first"))
    (t3-ergo-test--without-prompts
      (with-temp-buffer
        (dolist (command '(t3-shell-send-input t3-shell-attach-file t3-shell-stash t3-shell-recall-reader
                           t3-shell-links-copy-thread-link t3-shell-find t3-shell-viewport-toggle t3-shell-ui-next-item))
          (ert-info ((symbol-name command))
            (should (equal open (cadr (should-error (call-interactively command) :type 'user-error)))))))
      (t3-ergo-test--with-shell
        (setf (t3-shell-session-thread-id session) nil)
        (dolist (buffer (list shell (t3-shell-viewport-buffer shell)))
          (with-current-buffer buffer
            (dolist (command '(t3-shell-recall-reader t3-shell-links-copy-thread-link t3-shell-find t3-shell-queue))
              (ert-info ((symbol-name command))
                (should (equal draft (cadr (should-error (call-interactively command) :type 'user-error))))))))
        (should (equal draft (cadr (should-error (t3-shell-queue-input) :type 'user-error))))
        (with-current-buffer (t3-shell-viewport-buffer shell)
          (t3-shell-viewport-reply)
          (insert "keep this")
          (should (equal draft (cadr (should-error (t3-shell-viewport-compose-queue) :type 'user-error))))
          (should (equal "keep this" (buffer-string))))
        (should-not calls)))))

(ert-deftest t3-shell-ergo-offline-send-and-link-errors-name-the-server-and-remedy ()
  (require 't3-shell-links)
  (t3-ergo-test--with-shell
    (let ((kill-ring '("paste")) (interprogram-paste-function nil))
      (setf (t3-shell-env-state env) 'disconnected)
      (t3-shell--set-input "draft")
      (dolist (command '(t3-shell-send-input t3-shell-links-yank))
        (let ((why (cadr (should-error (call-interactively command) :type 'user-error))))
          (should (string-search "Ergo is not connected" why))
          (should (string-search "M-x t3-shell-connections" why))
          (should (commandp 't3-shell-connections))
          (should-not (string-search "Reconnecting" why))))
      (should (equal "draft" (t3-shell--input)))
      (should-not calls))))

(ert-deftest t3-shell-ergo-step-through-search-matches-interactively ()
  (require 't3-shell-recall)
  (t3-ergo-test--with-shell
    (dolist (buffer (list shell (t3-shell-viewport-buffer shell)))
      (with-current-buffer buffer
        (setq t3-shell--find-state '(:query "needle" :index 0 :total 3))
        (let (steps)
          (cl-letf (((symbol-function 't3-shell-find) (lambda (query index) (push (list query index) steps))))
            (call-interactively #'t3-shell-find-next)
            (call-interactively #'t3-shell-find-previous))
          (should (equal '(("needle" 2) ("needle" 1)) steps)))))))

(ert-deftest t3-shell-ergo-server-prompts-name-the-action ()
  (require 't3-shell-projects)
  (dolist (command '(t3-shell-show-archived t3-shell-projects-add t3-shell-projects-import-sessions t3-shell-projects-create
                     t3-shell-projects-browse t3-shell-projects-clone t3-shell-projects-clone-hosted))
    (ert-info ((symbol-name command))
      (let ((prompt (catch 'prompt
                      (cl-letf (((symbol-function 't3-shell-read-context-environment)
                                 (lambda (prompt &rest _) (throw 'prompt prompt))))
                        (call-interactively command)))))
        (should (string-suffix-p " on: " prompt))))))

(ert-deftest t3-shell-ergo-lost-server-errors-say-how-to-reconnect ()
  (dolist (library '(t3-shell-git t3-shell-tools t3-shell-review t3-shell-terminal t3-shell-details t3-shell-file))
    (require library))
  (t3-ergo-test--with-shell
    (cl-flet ((why (function &rest args)
                (cadr (should-error (apply function args) :type 'user-error))))
      (let ((state (t3-shell-terminal--make-state :env env :thread-id "t1" :terminal-id "term")))
        (cl-letf (((symbol-function 't3-shell-terminal--require-bridged-buffer) (lambda () (cons (current-buffer) state)))
                  ((symbol-function 't3-shell--context-workspace) (lambda (&rest _) "/w"))
                  ((symbol-function 't3-shell-lifecycle--movable-draft) (lambda (&rest _) session)))
          (let ((t3-shell-dashboard--env env) (t3-shell-dashboard--id (t3-shell-env-id env)) (id (t3-shell-env-id env)))
            (cl-flet ((each (expected)
                        (dolist (call `((t3-shell-git) (t3-shell-tools--host ,session) (t3-shell-dashboard-host)
                                        (t3-shell-lifecycle--draft-session) (t3-shell-file--check-host ,env ,id)))
                          (ert-info ((format "%S" (car call)))
                            (should (string-search expected (apply #'why call)))))))
              (setf (t3-shell-env-state env) 'disconnected)
              (each "Ergo is not connected.  M-x t3-shell-connections")
              (dolist (command '(t3-shell-terminal-clear t3-shell-terminal-restart t3-shell-terminal-close))
                (should (string-search "Ergo is not connected.  M-x t3-shell-connections" (why command))))
              ;; Another server took over the address: connecting again would not help.
              (setf (t3-shell-env-state env) 'connected (t3-shell-env-id env) "someone-else")
              (each "A different T3 server now answers at "))))))))

(provide 't3-shell-command-ergonomics-unit)
;;; t3-shell-command-ergonomics-unit.el ends here
