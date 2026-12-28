;;; t3-shell-header-unit.el --- Fitted headers and settings in shell and viewport -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)

(defconst t3-header-test--options
  '((models . [((instanceId . "claudeAgent") (model . "claude-opus-5-5") (providerName . "Claude")
                (label . "Claude · Opus 5.5") (name . "Claude Opus 5.5") (shortName . "Opus 5.5")
                (capabilities . ((optionDescriptors
                                  . [((id . "effort") (label . "Reasoning") (type . "select")
                                      (options . [((id . "medium") (label . "Medium") (isDefault . t))
                                                  ((id . "high") (label . "High"))]))]))))
               ((instanceId . "codex") (model . "gpt-6") (providerName . "Codex")
                (label . "Codex · GPT-6") (name . "GPT-6") (shortName . "GPT-6"))])))

(defmacro t3-header-test--with-shell (draft &rest body)
  "Give BODY a shell on PN50 in Demo with a long title, branch and loaded models.
With DRAFT non-nil the session is an unsent draft with the same settings."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil)
          (t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (env (t3-shell-env--make :url "https://pn50.invalid" :id "env1" :name "PN50" :state 'connected))
          (selection '((instanceId . "claudeAgent") (model . "claude-opus-5-5")
                       (options . [((id . "effort") (value . "high"))])))
          (session (if ,draft
                       (t3-shell-make-session env nil (list :project-id "p1" :model-selection selection
                                                            :runtime-mode "full-access" :interaction-mode "default"))
                     (t3-shell-make-session env "t1")))
          (shell (progn
                   (puthash (t3-shell-env-url env) env t3-shell--environments)
                   (puthash (t3-shell-env-url env) '(((id . "p1") (title . "Demo") (workspaceRoot . "/main")))
                            t3-shell--projects)
                   (unless ,draft
                     (setf (t3-shell-session-projection session)
                           `((thread . ((projectId . "p1") (title . "Fix viewport reconnect and page routing")
                                        (branch . "topic/viewport-reconnect") (worktreePath . "/trees/x")
                                        (runtimeMode . "full-access") (interactionMode . "default")
                                        (modelSelection . ,selection)))
                             (tasks . (((text . "Inspect") (status . "completed")) ((text . "Test") (status . "running"))))
                             (contextWindow . ((usedTokens . 41000) (maxTokens . 100000) (usedPercentage . 41))))
                           (t3-shell-session-status session) 'done))
                   (t3-shell--session-buffer session)))
          calls)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (e method params &optional callback _timeout)
                  (push (list e method params) calls) (when callback (funcall callback nil nil)))))
       (unwind-protect
           (with-current-buffer shell
             (setq t3-shell--launch-options t3-header-test--options)
             ,@body)
         (when-let* ((viewport (and (buffer-live-p shell) (t3-shell-viewport-buffer shell t)))) (kill-buffer viewport))
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-header-test--shell (&optional width)
  (substring-no-properties (t3-shell--header-line width)))

(ert-deftest t3-shell-header-fits-the-window-by-priority ()
  (t3-header-test--with-shell nil
    (let ((full (t3-header-test--shell))
          (ready (substring-no-properties (t3-shell--status-icon 'done))))
      ;; Unfitted, everything shows and progress no longer leads the line.
      (dolist (part (list "To: PN50 · Demo · ⑂ topic/viewport-reconnect · Fix viewport reconnect and page routing"
                          "Claude ➤ Opus 5.5 High ➤ Default ➤ Full access" ready "Tasks 1/2" "Context 41%"))
        (should (string-search part full)))
      (should (string-prefix-p " To: " full))
      (should (< (string-search ready full) (string-search "Tasks 1/2" full)))
      (should (equal full (t3-header-test--shell 400)))
      ;; Fitted, what decides the next send outlives the title and progress.
      (dolist (width '(110 80 60))
        (let ((header (t3-header-test--shell width)))
          (should (<= (string-width header) width))
          (dolist (part (list "To: PN50 · Demo" "Opus 5.5 High" "Full access" ready))
            (should (string-search part header)))))
      (let ((wide (t3-header-test--shell 110)) (narrow (t3-header-test--shell 80)))
        (should (string-search "⑂ topic/viewport-reconnect" wide))
        (should (string-search "Fix viewport" wide))
        (should (string-search "…" wide))
        (should-not (string-search "Tasks" wide))
        (should-not (string-search "Fix viewport" narrow))
        (should-not (string-search "Default ➤" narrow)))
      ;; Plan mode is a state, not a default: it stays.
      (setf (alist-get 'interactionMode (alist-get 'thread (t3-shell-session-projection session))) "plan")
      (let ((header (t3-header-test--shell 80)))
        (should (<= (string-width header) 80))
        (should (string-search "Plan" header)))
      ;; A waiting child stays first.
      (cl-letf (((symbol-function 't3-shell--header-child-inputs) (lambda (_) "⚠ Question: Review ➤ ")))
        (let ((header (t3-header-test--shell 80)))
          (should (string-prefix-p " ⚠ Question: Review ➤ To: PN50" header))
          (should (string-search ready header)))))))

(ert-deftest t3-shell-header-follows-the-window-that-shows-it ()
  (t3-header-test--with-shell nil
    (let ((ready (substring-no-properties (t3-shell--status-icon 'done))))
      (save-window-excursion
        (delete-other-windows)
        (switch-to-buffer shell)
        (split-window-right 62)
        (let ((header (substring-no-properties (eval (cadr (car header-line-format)) t))))
          (should (<= (string-width header) (window-width)))
          (should (string-search ready header))
          (should (string-search "Full access" header))
          ;; The mode line format doubles the percent sign of what does show.
          (should-not (string-search "Tasks" header)))
        ;; A direct call is not fitted, so callers and tests see the whole line.
        (should (string-search "Tasks 1/2" (t3-header-test--shell)))))))

(ert-deftest t3-shell-header-segments-are-customizable ()
  (t3-header-test--with-shell nil
    (should (equal '(provider model interaction access progress) (default-value 't3-shell-header-segments)))
    (let* ((t3-shell-header-segments '(access model))
           (header (t3-header-test--shell)))
      (should (string-search "Full access ➤ Opus 5.5 High" header))
      (dolist (gone '("Claude" "Default" "Tasks" "Context"))
        (should-not (string-search gone header)))
      (with-current-buffer (t3-shell-viewport-compose)
        (let ((compose (substring-no-properties (t3-shell-viewport--header-line))))
          (should (string-search "Full access" compose))
          (should-not (string-search "Tasks" compose)))))))

(ert-deftest t3-shell-viewport-headers-show-destination-and-settings ()
  (t3-header-test--with-shell nil
    (let ((ready (substring-no-properties (t3-shell--status-icon 'done))))
      (with-current-buffer (t3-shell-viewport-compose)
        (let ((header (substring-no-properties (t3-shell-viewport--header-line))))
          ;; Display names, as the shell shows them; never the raw ids.
          (dolist (part (list "To: PN50 · Demo · ⑂ topic/viewport-reconnect · Fix viewport reconnect"
                              "Opus 5.5 High" "Full access" ready))
            (should (string-search part header)))
          (should-not (string-search "claude-opus-5-5" header))
          (should-not (string-search "claudeAgent" header))
          ;; Progress follows the settings instead of leading.
          (should (< (string-search "Full access" header) (string-search "Tasks 1/2" header))))
        (dolist (width '(100 80))
          (let ((header (substring-no-properties (t3-shell-viewport--header-line width))))
            (should (<= (string-width header) width))
            (dolist (part (list "To: PN50 · Demo" "Opus 5.5 High" "Full access" ready))
              (should (string-search part header)))))
        ;; A setting changed in the shell shows here at once.
        (setf (alist-get 'runtimeMode (alist-get 'thread (t3-shell-session-projection session))) "approval-required")
        (should (string-search "Supervised" (substring-no-properties (t3-shell-viewport--header-line)))))
      (with-current-buffer (with-current-buffer shell (t3-shell-viewport-view))
        (let ((header (substring-no-properties (t3-shell-viewport--header-line))))
          (dolist (part (list "PN50 · Demo · ⑂ topic/viewport-reconnect · Fix viewport reconnect and page routing"
                              "Opus 5.5 High" "Supervised" ready))
            (should (string-search part header))))
        (let ((header (substring-no-properties (t3-shell-viewport--header-line 80))))
          (should (<= (string-width header) 80))
          (dolist (part (list "PN50 · Demo" "Opus 5.5 High" "Supervised" ready))
            (should (string-search part header))))
        ;; The progress counts go before the title is cut.
        (let ((header (substring-no-properties (t3-shell-viewport--header-line 140))))
          (should (string-search "Fix viewport reconnect and page routing" header))
          (should-not (string-search "Tasks" header)))))))

(ert-deftest t3-shell-viewport-key-hints-are-off-by-default ()
  (should-not (default-value 't3-shell-viewport-key-hints))
  (t3-header-test--with-shell nil
    (with-current-buffer (with-current-buffer shell (t3-shell-viewport-view))
      (should-not (string-search "help" (substring-no-properties (t3-shell-viewport--header-line))))
      (let ((t3-shell-viewport-key-hints t))
        (should (string-search "?: help" (substring-no-properties (t3-shell-viewport--header-line)))))
      ;; The compose page's submit key is not a hint to hide.
      (t3-shell-viewport-reply)
      (let ((header (substring-no-properties (t3-shell-viewport--header-line))))
        (should (string-search "C-c C-c: submit" header))
        (should-not (string-search "history" header))))))

;; Whatever is long, the line fits and keeps the status, model and access.
;; The cut used to take the separator with it: "Peer task @ …To: stock".
(ert-deftest t3-shell-header-keeps-a-shortened-notice-apart ()
  (dolist (width '(60 80 100))
    (let ((line (t3-shell--header-layout
                 width (list :head "" :attention (concat "⚠ Subagent needs approval: " (make-string 60 ?x) " ➤ ")
                             :to "To: " :place '("stock" "project" "main") :title "Delegator" :status "  ready"))))
      (should (<= (string-width line) width))
      (should (string-search "… To: " line)))))

(ert-deftest t3-shell-header-fits-with-long-parts ()
  (let ((ready (substring-no-properties (t3-shell--status-icon 'done))))
    (t3-header-test--with-shell nil
      (dolist (case (list
                     ;; A linked pull request with a long title.
                     (lambda ()
                       (setf (alist-get 'branchPullRequest (alist-get 'thread (t3-shell-session-projection session)))
                             `((number . 7) (url . "https://example.invalid/pull/7") (state . "open")
                               (title . ,(make-string 60 ?p)))))
                     ;; A long project name.
                     (lambda ()
                       (puthash (t3-shell-env-url env)
                                `(((id . "p1") (title . ,(concat "Project " (make-string 70 ?n))) (workspaceRoot . "/main")))
                                t3-shell--projects))))
        (funcall case)
        (should (string-search (substring (t3-header-test--shell) 0 10) " To: PN50 "))
        (dolist (width '(120 100 80 60))
          (let ((header (t3-header-test--shell width)))
            (should (<= (string-width header) width))
            ;; The access mode gives way before the destination's last 28 columns do.
            (dolist (part (append (list "To: PN50" "Opus 5.5 High" ready) (and (>= width 80) '("Full access"))))
              (should (string-search part header)))))))
    ;; A long waiting-child notice keeps its start and the status.
    (t3-header-test--with-shell nil
      (cl-letf (((symbol-function 't3-shell--header-child-inputs)
                 (lambda (_) (concat "⚠ Question: " (make-string 90 ?q) " ➤ "))))
        (dolist (width '(100 80 60))
          (let ((header (t3-header-test--shell width)))
            (should (<= (string-width header) width))
            (should (string-prefix-p " ⚠ Question: qqq" header))
            (should (string-search ready header))))
        (with-current-buffer (t3-shell-viewport-compose)
          (let ((header (substring-no-properties (t3-shell-viewport--header-line 80))))
            (should (<= (string-width header) 80))
            (should (string-search "⚠ Question: qqq" header))
            (should (string-search "To: PN50" header))
            (should (string-search ready header))))))))

(ert-deftest t3-shell-viewport-headers-keep-settings-when-narrow ()
  (let ((ready (substring-no-properties (t3-shell--status-icon 'done))))
    (t3-header-test--with-shell nil
      (with-current-buffer (with-current-buffer shell (t3-shell-viewport-view))
        ;; The model and access outlive the title and the destination.
        (dolist (width '(70 60))
          (let ((header (substring-no-properties (t3-shell-viewport--header-line width))))
            (should (<= (string-width header) width))
            (dolist (part (list "Opus 5.5 High" "Full access" ready "0/0"))
              (should (string-search part header)))))
        ;; Hints, when asked for, do not push the settings out.
        (let ((t3-shell-viewport-key-hints t))
          (dolist (width '(140 100))
            (let ((header (substring-no-properties (t3-shell-viewport--header-line width))))
              (should (<= (string-width header) width))
              ;; Hints give way from the last; the first ones still show.
              (dolist (part (list "Opus 5.5 High" "Full access" ready "n: next"))
                (should (string-search part header)))))))
      (with-current-buffer (with-current-buffer shell (t3-shell-viewport-compose))
        ;; A composer keeps its destination's server and project before the access mode.
        (let ((header (substring-no-properties (t3-shell-viewport--header-line 60))))
          (should (<= (string-width header) 60))
          (dolist (part (list "To: PN50 · Demo" "Opus 5.5 High" ready))
            (should (string-search part header))))
        (let ((header (substring-no-properties (t3-shell-viewport--header-line 50))))
          (should (<= (string-width header) 50))
          (dolist (part (list "To: PN50 · Demo" ready))
            (should (string-search part header))))))))

;; Reading sends nothing; a viewport a window shows may fetch the model names once.
(ert-deftest t3-shell-viewport-header-loads-names-only-when-shown ()
  (t3-header-test--with-shell nil
    (setq t3-shell--launch-options nil t3-shell--options-requested nil)
    (let ((viewport (t3-shell-viewport-view)))
      (with-current-buffer viewport
        (should (string-search "claude-opus-5-5" (substring-no-properties (t3-shell-viewport--header-line))))
        (should-not calls))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (e method params &optional callback _timeout)
                   (push (list e method params) calls)
                   (when callback (funcall callback (and (equal method "launch-options") t3-header-test--options) nil)))))
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer viewport)
          (eval (cadr (car header-line-format)) t)
          (should (equal '("launch-options") (mapcar #'cadr calls)))
          (should (string-search "Opus 5.5 High" (eval (cadr (car header-line-format)) t)))
          (should (= 1 (length calls))))))))

(ert-deftest t3-shell-viewport-thread-commands-use-the-row-at-point ()
  (t3-header-test--with-shell nil
    (setf (alist-get 'visibleTurnItems (t3-shell-session-projection session))
          '(((sourceItemId . "s0") (item . ((id . "u1") (type . "user_message") (text . "first prompt"))))
            ((sourceItemId . "s1") (item . ((id . "a1") (type . "assistant_message") (text . "first reply") (runId . "r1"))))))
    (t3-shell-rerender)
    (let (seen)
      (cl-letf (((symbol-function 't3-shell-rewind-at-point)
                 (lambda (&rest _) (interactive) (setq seen (list (current-buffer) (t3-shell-row-at-point))))))
        (with-current-buffer (t3-shell-viewport-view)
          (goto-char (point-min))
          (search-forward "first reply")
          (let ((row (t3-shell-row-at-point)))
            (should row)
            (call-interactively (lookup-key (t3-shell-viewport--thread-map) "w"))
            (should (eq shell (car seen)))
            (should (equal row (cadr seen)))))
        ;; A compose page has no row to act on.
        (setq seen nil)
        (with-current-buffer (t3-shell-viewport-compose)
          (should-error (call-interactively (lookup-key (t3-shell-viewport--thread-map) "w")) :type 'user-error)
          (should-not seen))))))

(ert-deftest t3-shell-viewport-help-lists-the-setting-keys ()
  (t3-header-test--with-shell nil
    (dolist (viewport (list (t3-shell-viewport-view) (t3-shell-viewport-compose)))
      (save-window-excursion
        (with-current-buffer viewport
          (t3-shell-viewport-help)
          (let ((text (with-current-buffer (help-buffer) (buffer-string))))
            (dolist (key '("C-c C-v" "C-c C-r" "C-c C-x"))
              (should (string-search key text)))))))))

(defconst t3-header-test--picker-keys
  '(("C-c C-v" . t3-shell-set-model) ("C-c C-t" . t3-shell-set-effort) ("C-c C-s" . t3-shell-set-option)
    ("C-c C-r" . t3-shell-set-runtime-mode) ("C-c C-m" . t3-shell-set-interaction-mode)
    ("C-<tab>" . t3-shell-cycle-interaction-mode)))

(ert-deftest t3-shell-viewport-pickers-act-on-the-thread ()
  (t3-header-test--with-shell nil
    (dolist (map (list t3-shell-viewport-view-mode-map t3-shell-viewport-compose-mode-map))
      (pcase-dolist (`(,key . ,command) t3-header-test--picker-keys)
        (should (eq command (lookup-key map (kbd key)))))
      (should (commandp (lookup-key map (kbd "C-c C-x")))))
    (dolist (viewport (list (t3-shell-viewport-compose) (t3-shell-viewport-view)))
      (with-current-buffer viewport
        (should-not (bound-and-true-p t3-shell--session))
        (setq calls nil)
        (t3-shell-set-runtime-mode "approval-required")
        (should (equal (list env "set-runtime-mode" '((threadId . "t1") (runtimeMode . "approval-required")))
                       (car calls)))
        (t3-shell-cycle-interaction-mode)
        (should (equal '((threadId . "t1") (interactionMode . "plan")) (nth 2 (car calls))))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt collection &rest _)
                     (let ((all (all-completions "" collection)))
                       (seq-find (lambda (c) (string-match-p (if (string-prefix-p "Model" prompt) "GPT-6" "High") c))
                                 all)))))
          (call-interactively #'t3-shell-set-model)
          (should (equal "set-model-selection" (nth 1 (car calls))))
          (should (equal '((instanceId . "codex") (model . "gpt-6")) (alist-get 'modelSelection (nth 2 (car calls)))))
          (call-interactively #'t3-shell-set-effort)
          (should (equal "set-model-selection" (nth 1 (car calls))))
          (should (equal "high" (alist-get 'value (aref (alist-get 'options (alist-get 'modelSelection (nth 2 (car calls)))) 0)))))
        ;; The header's own segments are buttons for the same commands.
        (let* ((header (t3-shell-viewport--header-line))
               (at (string-search "Opus 5.5 High" header)))
          (should (eq 't3-shell-set-model (lookup-key (get-text-property at 'local-map header) [header-line mouse-1]))))))
    ;; Thread commands run in the shell, where the thread's state lives.
    (with-current-buffer (t3-shell-viewport-compose)
      (let (ran)
        (cl-letf (((symbol-function 't3-shell-rename) (lambda (&rest _) (interactive) (setq ran (current-buffer)))))
          (call-interactively (lookup-key (t3-shell-viewport--thread-map) "r"))
          (should (eq shell ran)))))))

(ert-deftest t3-shell-viewport-pickers-change-an-unsent-draft ()
  (t3-header-test--with-shell t
    (with-current-buffer (t3-shell-viewport-compose)
      (insert "typed")
      (t3-shell-set-runtime-mode "approval-required")
      (t3-shell-set-interaction-mode "plan")
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   (seq-find (lambda (c) (string-search "GPT-6" c)) (all-completions "" collection)))))
        (call-interactively #'t3-shell-set-model))
      (should-not calls)
      (should (equal "typed" (buffer-string)))
      (let ((draft (t3-shell-session-draft session))
            (header (substring-no-properties (t3-shell-viewport--header-line))))
        (should (equal "approval-required" (plist-get draft :runtime-mode)))
        (should (equal "plan" (plist-get draft :interaction-mode)))
        (should (equal "gpt-6" (alist-get 'model (plist-get draft :model-selection))))
        (dolist (part '("GPT-6" "Plan" "Supervised")) (should (string-search part header)))))
    (should (string-search "Codex ➤ GPT-6 ➤ Plan ➤ Supervised" (t3-header-test--shell)))))

(ert-deftest t3-shell-header-of-a-draft-keeps-its-checkout ()
  (t3-header-test--with-shell t
    (setf (t3-shell-session-draft session)
          (plist-put (t3-shell-session-draft session) :workspace-strategy '((type . "worktree") (baseRef . "main") (startFromOrigin . :false))))
    (let ((header (t3-header-test--shell 62)))
      (should (<= (string-width header) 62))
      (should (string-search "⑂ new worktree" header))
      (should-not (string-search "Full access" header)))))

(ert-deftest t3-shell-header-of-a-half-width-draft-says-new-worktree ()
  (let ((parts '(:head " Compose ➤ " :to "To: " :place ("stock" "notes-app" "⑂ new worktree from main") :movable t
                 :title "" :status "  ○ new" :settings ((model . "Opus 5.6 Medium") (access . "Full access")))))
    (dolist (width '(74 75 76 80))
      (let ((header (substring-no-properties (t3-shell--header-layout width parts))))
        (should (<= (string-width header) width))
        (should (string-search "notes-app · ⑂ new worktree ➤ Opus" header))))
    (should (string-search "⑂ new worktree from main" (t3-shell--header-layout nil parts)))))

(ert-deftest t3-shell-header-of-a-draft-cuts-a-long-project-first ()
  (t3-header-test--with-shell t
    (setf (t3-shell-session-draft session)
          (plist-put (t3-shell-session-draft session) :workspace-strategy '((type . "worktree") (baseRef . "main") (startFromOrigin . :false))))
    (puthash (t3-shell-env-url env) `(((id . "p1") (title . ,(concat "Project " (make-string 70 ?n))) (workspaceRoot . "/main")))
             t3-shell--projects)
    (let* ((viewport (t3-shell-viewport-compose))
           (headers (list (lambda (width) (with-current-buffer shell (t3-header-test--shell width)))
                          (lambda (width) (with-current-buffer viewport (substring-no-properties (t3-shell-viewport--header-line width)))))))
      (dolist (show headers)
        ;; There is room for both once the project is cut.
        (dolist (width '(120 100 90))
          (let ((header (funcall show width)))
            (should (<= (string-width header) width))
            (dolist (part '("To: PN50 · Pro" "⑂ new worktree" "Full access"))
              (should (string-search part header)))))
        ;; Then the checkout stays, and without it the access is back.
        (let ((header (funcall show 74)))
          (should (<= (string-width header) 74))
          (should (string-search "⑂ new worktree" header))
          (should-not (string-search "Full access" header)))
        (should (seq-some (lambda (width)
                            (let ((header (funcall show width)))
                              (should (<= (string-width header) width))
                              (and (string-search "Full access" header) (not (string-search "⑂ new worktree" header)))))
                          (number-sequence 72 45 -1)))))))

(provide 't3-shell-header-unit)
;;; t3-shell-header-unit.el ends here
