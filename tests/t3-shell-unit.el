;;; t3-shell-unit.el --- Unit tests for T3 Shell -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)

(defun t3-shell-unit--face-at (string text)
  (get-text-property (string-search text string) 'face string))

(ert-deftest t3-shell-markdown-hides-markup ()
  (let ((out (t3-shell-markdown-render "# Head\n\nSome **bold**, *it*, `code` and [link](https://x.y).")))
    (should (string-match-p "\\`Head\n" out))
    (should-not (string-match-p "[*`#]\\|\\](" out))
    (should (memq 'bold (ensure-list (t3-shell-unit--face-at out "bold"))))
    (should (equal "https://x.y" (get-text-property (string-search "link" out) 't3-shell-link out)))
    (should (eq 't3-shell-markdown-code (t3-shell-unit--face-at out "code")))))

(ert-deftest t3-shell-markdown-keeps-snake-case-and-urls ()
  (let ((out (t3-shell-markdown-render "use snake_case_name at https://a.b/c.")))
    (should (string-match-p "snake_case_name" out))
    (should (equal "https://a.b/c" (get-text-property (string-search "https" out) 't3-shell-link out)))))

(ert-deftest t3-shell-markdown-table-and-alignment ()
  (let ((out (t3-shell-markdown-render "| a | n |\n|---|--:|\n| x | 7 |\n| yy | 10 |")))
    (should (string-match-p "┌────┬────┐" out))
    (should (string-match-p "│ yy │ 10 │" out))
    (should (string-match-p "│ x  │  7 │" out))))

(ert-deftest t3-shell-markdown-unclosed-fence-streams ()
  (let ((out (t3-shell-markdown-render "Text\n```elisp\n(setq a 1)")))
    (should (string-match-p "(setq a 1)" out))
    (should-not (string-match-p "```" out))))

(ert-deftest t3-shell-row-status-mapping ()
  (should (equal '(blocked . permission)
                 (t3-shell-row-status '((status . "running") (latestRunId . "r") (pendingRuntimeRequest . ((kind . "command")))))))
  (should (equal '(blocked . question)
                 (t3-shell-row-status '((status . "waiting") (latestRunId . "r") (pendingRuntimeRequest . ((kind . "user_input")))))))
  (should (equal '(working) (t3-shell-row-status '((status . "idle") (activityRunStatus . "running") (latestRunId . "r")))))
  (should (equal '(limited) (t3-shell-row-status '((status . "failed") (latestRunId . "r") (lastErrorClass . "usage_limit")))))
  (should (equal '(failed) (t3-shell-row-status '((status . "failed") (latestRunId . "r")))))
  (should (equal '(stopped) (t3-shell-row-status '((status . "interrupted") (latestRunId . "r")))))
  (should (equal '(new) (t3-shell-row-status '((status . "idle")))))
  (should (equal '(done) (t3-shell-row-status '((status . "completed") (latestRunId . "r"))))))

(defun t3-shell-unit--session (items)
  (let* ((env (t3-shell-env--make :url "unit" :state 'connected))
         (session (t3-shell-make-session env "t1")))
    (setf (t3-shell-session-projection session)
          `((thread . ((id . "t1") (title . "Unit")))
            (visibleTurnItems . ,(cl-loop for item in items for n from 0
                                          collect `((sourceItemId . ,(format "s%d" n)) (item . ,item))))))
    session))

;; The header names things as stock's composer does: provider, model short name with its
;; reasoning level, interaction mode, permission mode.
(ert-deftest t3-shell-header-uses-stock-labels ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session)))
    (setf (alist-get 'thread (t3-shell-session-projection session))
          '((id . "t1") (title . "Unit") (runtimeMode . "approval-required")
            (modelSelection . ((instanceId . "claudeAgent") (model . "claude-opus-5-5")))))
    (unwind-protect
        (with-current-buffer buffer
          (setq t3-shell--launch-options
                '((models . [((instanceId . "claudeAgent") (model . "claude-opus-5-5") (providerName . "Claude")
                              (name . "Claude Opus 5.5") (shortName . "Opus 5.5")
                              (capabilities . ((optionDescriptors
                                                . [((id . "effort") (label . "Reasoning") (type . "select")
                                                    (options . [((id . "low") (label . "Low"))
                                                                ((id . "medium") (label . "Medium") (isDefault . t))]))
                                                   ((id . "fastMode") (label . "Fast Mode") (type . "boolean"))]))))])))
          (let ((header (substring-no-properties (t3-shell--header-line))))
            (should (string-match-p "Claude ➤ Opus 5.5 Medium ➤ Default ➤ Supervised" header)))
          ;; A chosen level and fast mode show as stock shows them.
          (setf (alist-get 'modelSelection (alist-get 'thread (t3-shell-session-projection session)))
                '((instanceId . "claudeAgent") (model . "claude-opus-5-5")
                  (options . [((id . "effort") (value . "low")) ((id . "fastMode") (value . t))])))
          (setf (alist-get 'runtimeMode (alist-get 'thread (t3-shell-session-projection session))) "full-access")
          (let ((header (substring-no-properties (t3-shell--header-line))))
            (should (string-match-p "Opus 5.5 Low · Fast ➤ Default ➤ Full access" header))
            (should-not (string-search "archived" header)))
          ;; An archived thread says so.
          (setf (alist-get 'archivedAt (alist-get 'thread (t3-shell-session-projection session))) "2026-11-24T10:00:00Z")
          (should (string-search "  archived" (substring-no-properties (t3-shell--header-line))))
          ;; A cut-off server says it is reconnecting (stock "ENV is reconnecting"), not ready.
          (setf (t3-shell-env-state (t3-shell-session-env session)) 'disconnected)
          (let ((header (substring-no-properties (t3-shell--header-line))))
            (should (string-search "reconnecting" header))
            (should-not (string-search "ready" header))))
      (kill-buffer buffer))))

;; Stock's timeline labels each finished turn with its time: "Worked for 5.2s" (an older turn
;; runs from its first entry to the end of its last), or "You stopped after 12s" when the latest
;; run was interrupted (timed by the run itself); a running turn counts up.
(ert-deftest t3-shell-ui-turn-timing-lines ()
  (let ((projection
         '((runs . (((id . "r1") (status . "completed") (startedAt . "2026-11-24T10:00:00.000Z")
                     (completedAt . "2026-11-24T10:00:05.200Z"))
                    ((id . "r2") (status . "interrupted") (startedAt . "2026-11-24T10:01:00.000Z")
                     (completedAt . "2026-11-24T10:01:12.000Z"))))
           (visibleTurnItems
            . (((sourceItemId . "s1") (item . ((id . "u1") (type . "user_message") (text . "one") (runId . "r1") (status . "completed"))))
               ((sourceItemId . "s1c") (item . ((id . "c1") (type . "command_execution") (input . "ls") (runId . "r1") (status . "completed")
                                                 (startedAt . "2026-11-24T10:00:00.500Z") (completedAt . "2026-11-24T10:00:01.000Z"))))
               ((sourceItemId . "s2") (item . ((id . "a1") (type . "assistant_message") (text . "done one") (runId . "r1") (status . "completed")
                                               (startedAt . "2026-11-24T10:00:04.000Z") (updatedAt . "2026-11-24T10:00:05.700Z"))))
               ((sourceItemId . "s3") (item . ((id . "u2") (type . "user_message") (text . "two") (runId . "r2") (status . "completed"))))
               ((sourceItemId . "s3c") (item . ((id . "c2") (type . "command_execution") (input . "ls") (runId . "r2") (status . "completed"))))
               ((sourceItemId . "s4") (item . ((id . "a2") (type . "assistant_message") (text . "partial") (runId . "r2") (status . "completed")))))))))
    (let ((text (mapconcat #'cdr (t3-shell-ui-blocks projection nil) "")))
      (should (string-match-p "Worked for 5.2s\\(.\\|\n\\)*done one" text))
      (should (string-match-p "You stopped after 12s\\(.\\|\n\\)*partial" text)))
    ;; Like stock, a turn with no tool work has no timing row.
    (setf (alist-get 'visibleTurnItems projection)
          (seq-remove (lambda (row) (equal "command_execution" (alist-get 'type (alist-get 'item row))))
                      (alist-get 'visibleTurnItems projection)))
    (should-not (string-search "Worked for" (mapconcat #'cdr (t3-shell-ui-blocks projection nil) ""))))
  (should (equal "1m 5s" (t3-shell-ui-format-duration 65000)))
  (should (equal "2h 3s" (t3-shell-ui-format-duration (+ 7200000 3000))))
  (should (equal "3s" (t3-shell-ui-working-seconds "2026-11-24T10:00:00Z" (+ (float-time (date-to-time "2026-11-24T10:00:00Z")) 3.7)))))

;; A checkpoint lists its changed files with line counts, as stock's changed-files card does.
(ert-deftest t3-shell-ui-checkpoint-lists-files ()
  (let* ((projection
          '((visibleTurnItems
             . (((sourceItemId . "s1")
                 (item . ((id . "k1") (type . "checkpoint") (status . "completed") (checkpointId . "cp1")
                          (files . [((path . "src/a.ts") (kind . "modified") (additions . 3) (deletions . 1))
                                    ((path . "b.md") (kind . "added") (additions . 1) (deletions . 0))]))))))))
         (text (substring-no-properties (mapconcat #'cdr (t3-shell-ui-blocks projection nil) ""))))
    (should (string-search "2 changed files +4 −1" text))
    (should (string-search "src/a.ts +3 −1" text))
    (should (string-search "b.md +1 −0" text))))

;; Stock marks a steer: "Steer · waiting to be read" until the agent reads it, then "Steer".
(ert-deftest t3-shell-ui-steer-marker ()
  (let ((block (lambda (status)
                 (substring-no-properties
                  (t3-shell-ui--user-block `((type . "user_message") (text . "keep going") (inputIntent . "steer")
                                             (status . ,status)))))))
    (should (string-search "↪ Steer · waiting to be read" (funcall block "pending")))
    (should (string-search "↪ Steer\n" (funcall block "completed")))
    (should-not (string-search "Steer" (substring-no-properties
                                        (t3-shell-ui--user-block '((type . "user_message") (text . "hi") (status . "completed"))))))))

;; Stock's "Tool calls in chat" setting: Hide successful keeps failures, Hide all hides every
;; tool call, Zen shows only prompts and final answers; approvals, questions and errors always show.
(ert-deftest t3-shell-ui-tool-visibility ()
  (let* ((rows '(((id . "u") (type . "user_message") (text . "go") (runId . "r") (status . "completed"))
                 ((id . "ok") (type . "command_execution") (input . "printf okcmd") (runId . "r") (status . "completed"))
                 ((id . "bad") (type . "command_execution") (input . "printf badcmd") (runId . "r") (status . "failed"))
                 ((id . "c") (type . "assistant_message") (text . "COMMENTARY first") (runId . "r") (status . "completed"))
                 ((id . "q") (type . "approval_request") (requestId . "q1") (requestKind . "command") (prompt . "ASKCMD") (runId . "r") (status . "completed"))
                 ((id . "a") (type . "assistant_message") (text . "FINAL answer") (runId . "r") (status . "completed"))))
         (projection `((runs . (((id . "r") (status . "completed"))))
                       (visibleTurnItems . ,(cl-loop for item in rows for n from 0
                                                     collect `((sourceItemId . ,(format "s%d" n)) (item . ,item))))))
         (render (lambda (mode)
                   (let ((t3-shell-ui-tool-visibility mode))
                     (substring-no-properties (mapconcat #'cdr (t3-shell-ui-blocks projection nil) ""))))))
    (let ((all (funcall render 'show-all)))
      ;; Both commands fold under one activity header.
      (should (and (string-search "Ran 2 commands" all) (string-search "COMMENTARY" all))))
    (let ((text (funcall render 'hide-successful)))
      (should-not (string-search "Ran 2 commands" text))
      (should (string-search "badcmd" text)))
    (let ((text (funcall render 'hide-all)))
      (should-not (string-search "okcmd" text))
      (should-not (string-search "badcmd" text))
      (should (string-search "COMMENTARY" text))
      (should (string-search "ASKCMD" text)))
    (let ((text (funcall render 'zen)))
      (should-not (string-search "badcmd" text))
      (should-not (string-search "COMMENTARY" text))
      (should (string-search "FINAL answer" text))
      (should (string-search "T3> go" text))
      (should (string-search "ASKCMD" text)))))

(ert-deftest t3-shell-ui-groups-and-folds ()
  (let* ((session (t3-shell-unit--session
                   '(((id . "u") (type . "user_message") (text . "go") (status . "completed"))
                     ((id . "c1") (type . "command_execution") (input . "ls") (output . "out") (status . "completed"))
                     ((id . "c2") (type . "file_change") (fileName . "a.el") (additions . 2) (deletions . 1) (status . "completed"))
                     ((id . "m") (type . "assistant_message") (text . "**done**") (status . "completed")))))
         (buffer (t3-shell--session-buffer session)))
    (unwind-protect
        (with-current-buffer buffer
          (goto-char (point-min))
          (should (search-forward "Ran a command, edited a file" nil t))
          (should-not (save-excursion (goto-char (point-min)) (search-forward "$ ls" nil t)))
          (t3-shell-ui-toggle)
          (should (save-excursion (goto-char (point-min)) (search-forward "Edit  a.el  +2 -1" nil t)))
          ;; Faces survive Font Lock through font-lock-face.
          (goto-char (point-min))
          (search-forward "done")
          (should (get-text-property (match-beginning 0) 'font-lock-face))
          (should-not (buffer-modified-p)))
      (kill-buffer buffer))))

(ert-deftest t3-shell-ui-streaming-keeps-input-and-undo ()
  (let* ((session (t3-shell-unit--session '(((id . "m") (type . "assistant_message") (text . "one") (status . "running")))))
         (buffer (t3-shell--session-buffer session)))
    (unwind-protect
        (with-current-buffer buffer
          (goto-char (point-max))
          (insert "draft")
          (undo-boundary)
          (insert " more")
          (undo-boundary)
          (setf (t3-shell-session-projection session)
                `((visibleTurnItems . (((sourceItemId . "s0") (item . ((id . "m") (type . "assistant_message")
                                                                         (text . "one two three\n\nfour") (status . "running"))))))))
          (t3-shell-rerender)
          (should (equal "draft more" (t3-shell--input)))
          (should (search-backward "one two three" nil t))
          (goto-char (point-max))
          (undo)
          (should (equal "draft" (t3-shell--input))))
      (kill-buffer buffer))))

(ert-deftest t3-shell-ui-permission-box-keys ()
  (let* ((session (t3-shell-unit--session
                   '(((id . "a") (type . "approval_request") (requestId . "r1") (requestKind . "command")
                      (prompt . "rm -rf build") (status . "pending")))))
         (buffer (t3-shell--session-buffer session))
         answered)
    (setf (alist-get 'runtimeRequests (t3-shell-session-projection session)) '(((id . "r1") (status . "pending"))))
    (unwind-protect
        (with-current-buffer buffer
          (t3-shell-rerender)
          (cl-letf (((symbol-function 't3-shell-respond) (lambda (id decision) (setq answered (list id decision)))))
            (t3-shell-jump-to-request)
            (should (search-backward "Tool Permission" nil t))
            (t3-shell-jump-to-request)
            (call-interactively (lookup-key (get-text-property (point) 'keymap) (kbd "y")))
            (should (equal answered '("r1" "accept")))
            (call-interactively (lookup-key (get-text-property (point) 'keymap) (kbd "!")))
            (should (equal answered '("r1" "acceptForSession")))))
      (kill-buffer buffer))))

(provide 't3-shell-unit)

(ert-deftest t3-shell-markdown-file-references-link ()
  (let ((out (t3-shell-markdown-render "See `src/app.ts:12` and `make test` and `README.md`.")))
    ;; Stock labels a found file with its name and line, and links inline code only with a
    ;; slash or a :LINE (inlineCodeFilePathCandidate).
    (should (equal "src/app.ts:12" (get-text-property (string-search "app.ts · L12" out) 't3-shell-link out)))
    (should-not (get-text-property (string-search "README" out) 't3-shell-link out))
    (should-not (get-text-property (string-search "make test" out) 't3-shell-link out))))

(ert-deftest t3-shell-ui-workspace-preparation-is-a-notice ()
  ;; Stock hides the step unless it deferred work.
  (let ((text (mapconcat #'cdr (t3-shell-ui-blocks
                                '((visibleTurnItems
                                   . (((sourceItemId . "a") (item . ((id . "x:workspace-preparation%3Arun") (type . "command_execution")
                                                                      (input . "Preparing workspace") (status . "completed"))))
                                      ((sourceItemId . "c") (item . ((id . "m") (type . "assistant_message") (text . "hi") (status . "completed")))))))
                                nil) "")))
    (should (string-search "hi" text))
    (should-not (string-search "Preparing workspace" text)))
  (let ((blocks (t3-shell-ui-blocks
                 '((visibleTurnItems
                    . (((sourceItemId . "a") (item . ((id . "x:workspace-preparation%3Arun") (type . "command_execution")
                                                       (input . "Preparing workspace") (deferredWork . t) (status . "completed"))))
                       ((sourceItemId . "b") (item . ((id . "c") (type . "command_execution") (input . "ls") (status . "completed"))))
                       ((sourceItemId . "c") (item . ((id . "m") (type . "assistant_message") (text . "hi") (status . "completed")))))))
                 nil)))
    (should (string-match-p "Preparing workspace" (cdr (nth 0 blocks))))
    (should (string-match-p "Command  ls" (cdr (nth 1 blocks))))
    (should (string-prefix-p "\n" (cdr (nth 1 blocks))))))

(ert-deftest t3-shell-compose-triggers ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session)))
    (unwind-protect
        (with-current-buffer buffer
          (cl-flet ((at (text) (t3-shell--set-input text) (goto-char (point-max))
                      (when-let* ((trigger (t3-shell-compose-trigger)))
                        (list (car trigger) (nth 2 trigger)))))
            (should (equal '(path "src/ma") (at "look at @src/ma")))
            (should (equal '(slash "mo") (at "/mo")))
            (should (equal '(slash "") (at "then /")))
            (should-not (at "/usr/bin"))
            (should (equal '(skill "rev") (at "$rev")))
            (should-not (at "costs $5"))
            (should-not (at "plain words"))
            (should (equal "model" (t3-shell-compose-builtin-at-submit " /model ")))
            (should-not (t3-shell-compose-builtin-at-submit "/model please"))
            (should-not (t3-shell-compose-builtin-at-submit "/compact"))))
      (kill-buffer buffer))))

(ert-deftest t3-shell-compose-mentions-survive-only-intact ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session)))
    (unwind-protect
        (with-current-buffer buffer
          (t3-shell--set-input "see @README.md and @lib/a.el")
          (setq t3-shell-compose--file-cache (make-hash-table :test #'equal))
          (puthash "" '("/w" ("README.md" "lib/a.el") nil) t3-shell-compose--file-cache)
          (let ((start (+ t3-shell--input-start 4)))
            (goto-char (+ start 10))
            (t3-shell-compose--mark-mention session start "README.md"))
          (let ((start (+ t3-shell--input-start (string-search "@lib" (t3-shell--input)))))
            (goto-char (point-max))
            (t3-shell-compose--mark-mention session start "lib/a.el"))
          (should (equal '("/w" "README.md" "lib/a.el") (t3-shell-compose-mentions)))
          (should (eq 't3-shell-mention (get-text-property (+ t3-shell--input-start 5) 'face)))
          ;; Editing a mention's text drops it.
          (goto-char (+ t3-shell--input-start 6))
          (insert "X")
          (should (equal '("/w" "lib/a.el") (t3-shell-compose-mentions))))
      (kill-buffer buffer))))

(ert-deftest t3-shell-compose-passthrough-keeps-server-order ()
  (let* ((table (lambda (string pred action)
                  (if (eq action 'metadata) '(metadata (category . t3-shell-file))
                    (complete-with-action action (and (equal string "ma") '("src/main.el" "lib/format.el")) "" pred))))
         (completion-styles '(basic)))
    ;; Non-prefix matches from T3 survive because the category uses the pass-through style.
    (should (equal '("src/main.el" "lib/format.el")
                   (let ((all (completion-all-completions "ma" table nil 2 '(metadata (category . t3-shell-file)))))
                     (when (consp all) (setcdr (last all) nil))
                     all)))))

(ert-deftest t3-shell-compose-take-and-restore ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session))
         (file (make-temp-file "t3-attach")))
    (unwind-protect
        (with-current-buffer buffer
          (t3-shell-attach-file file)
          (should (string-match-p (regexp-quote (file-name-nondirectory file)) (buffer-string)))
          (t3-shell--set-input "hello")
          (let ((composition (t3-shell-compose-take)))
            (should (equal "" (t3-shell--input)))
            (should-not t3-shell-compose--files)
            (should (equal file (alist-get 'path (aref (alist-get 'files (t3-shell-compose-params composition)) 0))))
            (t3-shell-compose-settle buffer composition "boom")
            (should (equal "hello" (t3-shell--input)))
            (should (equal file (plist-get (car t3-shell-compose--files) :path)))
            (should (zerop t3-shell-compose--sending))))
      (kill-buffer buffer)
      (delete-file file))))

(ert-deftest t3-shell-ui-context-references-become-chips ()
  (let* ((item '((type . "user_message")
                 (text . "Explain [main.el](t3-context://v1/mention/abc-1) and [Other](t3-context://v1/thread/t-2) now")
                 (context . ((records . [((kind . "mention") (contextId . "abc-1") (path . "src/main.el"))])))
                 (attachments . [((name . "notes.txt"))])))
         (out (t3-shell-ui--user-block item)))
    (should (string-match-p "Explain @src/main\\.el and @Other now" out))
    (should-not (string-match-p "t3-context" out))
    (should (equal "src/main.el" (get-text-property (string-search "@src" out) 't3-shell-link out)))
    (should (eq 't3-shell-mention (get-text-property (string-search "@Other" out) 'face out)))
    (should (string-match-p "◈ notes.txt" out))))

(ert-deftest t3-shell-compose-yank-image-stages-a-temp-file ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session))
         dir)
    (unwind-protect
        (with-current-buffer buffer
          (t3-shell-compose--yank-image 'image/png "\x89PNG fake bytes")
          (let ((staged (car t3-shell-compose--files)))
            (should (plist-get staged :temp))
            (should (equal "image/png" (plist-get staged :mime)))
            (should (string-suffix-p ".png" (plist-get staged :path)))
            (should (file-exists-p (plist-get staged :path))))
          (setq dir t3-shell-compose--temp-dir))
      (kill-buffer buffer))
    ;; Killing the buffer with no send in flight removes the clipboard files.
    (should-not (file-exists-p dir))))

(ert-deftest t3-shell-compose-slash-menu-follows-stock-rules ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session)))
    (setf (alist-get 'modelSelection (alist-get 'thread (t3-shell-session-projection session))) '((instanceId . "claude")))
    (setf (alist-get 'messages (t3-shell-session-projection session)) '(((id . "m1") (text . "hi"))))
    (setf (t3-shell-env-capabilities (t3-shell-session-env session)) '((freshContext . t)))
    (unwind-protect
        (with-current-buffer buffer
          (setq t3-shell-compose--commands
                (cons "claude" '((slashCommands . (((name . "clear")) ((name . "model")) ((name . "compact")) ((name . "init"))))
                                 (skills . (((name . "review")))))))
          (cl-flet ((names (text) (t3-shell--set-input text) (goto-char (point-max))
                      (mapcar #'car (t3-shell-compose--slash-entries
                                     session (save-excursion (skip-chars-backward "^ ") (point))))))
            ;; At the start: built-ins first, provider /clear hidden, /model once, /compact allowed alone.
            (let ((all (names "/")))
              (should (equal '("model" "clear" "side" "btw" "compact" "init" "review") all)))
            ;; Mid-prompt: only /model and skills.
            (should (equal '("model" "review") (names "explain this /")))
            ;; /compact needs an otherwise empty prompt.
            (t3-shell--set-input "/ more text")
            (goto-char (+ t3-shell--input-start 1))
            (should-not (member "compact" (mapcar #'car (t3-shell-compose--slash-entries session t3-shell--input-start))))
            ;; Without the server's freshContext capability T3's /clear goes and the provider's shows.
            (setf (t3-shell-env-capabilities (t3-shell-session-env session)) nil)
            (let ((entries (progn (t3-shell--set-input "/") (goto-char (point-max))
                                  (t3-shell-compose--slash-entries session (1- (point))))))
              (should (eq 'provider (nth 2 (assoc "clear" entries)))))))
      (kill-buffer buffer))
    ;; A draft offers no /side, /btw or /clear, and a bare /side is not a built-in there.
    (let ((draft (t3-shell-make-session (t3-shell-env--make :url "unit") nil '(:project-id "p"))))
      (should-not (t3-shell-compose-builtin-at-submit "/side" draft))
      (should (equal "model" (t3-shell-compose-builtin-at-submit "/model" draft))))))

;; /clear arms a fresh session for the next send; C-c C-k drops the arm.
(ert-deftest t3-shell-compose-clear-arms-a-fresh-session ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session))
         sent)
    (setf (alist-get 'messages (t3-shell-session-projection session)) '(((id . "m1") (text . "hi"))))
    (setf (t3-shell-env-capabilities (t3-shell-session-env session)) '((freshContext . t)))
    (unwind-protect
        (with-current-buffer buffer
          (cl-letf (((symbol-function 't3-shell-session-call)
                     (lambda (_s method params callback) (push (cons method params) sent) (funcall callback nil nil))))
            (t3-shell--set-input "/clear")
            (t3-shell-send-input)
            (should (equal "" (t3-shell--input)))
            (should-not sent)
            (should (string-search "fresh session" (buffer-string)))
            (t3-shell-cancel-edit)
            (should-not (string-search "fresh session" (buffer-string)))
            (t3-shell--set-input "/clear")
            (t3-shell-send-input)
            (t3-shell--set-input "start over")
            (t3-shell-send-input)
            (should (equal "send" (car (car sent))))
            (should (eq t (alist-get 'freshContext (cdr (car sent)))))
            (should-not t3-shell-compose--fresh)
            ;; The arm is gone, so the next send is ordinary.
            (t3-shell--set-input "again")
            (t3-shell-send-input)
            (should-not (assq 'freshContext (cdr (car sent))))))
      (kill-buffer buffer))))

;; Fetching the provider's commands waits on T3, and the transcript may re-render meanwhile.
(ert-deftest t3-shell-compose-slash-capf-survives-a-rerender ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session)))
    (setf (alist-get 'modelSelection (alist-get 'thread (t3-shell-session-projection session))) '((instanceId . "claude")))
    (unwind-protect
        (with-current-buffer buffer
          (let ((inhibit-read-only t)) (save-excursion (goto-char (point-min)) (insert "a long streaming block\n")))
          (t3-shell--set-input "/")
          (goto-char (point-max))
          (cl-letf (((symbol-function 't3-shell-compose--provider-commands)
                     (lambda (_session)
                       (let ((inhibit-read-only t)) (delete-region (point-min) (+ (point-min) 10)))
                       '((slashCommands . (((name . "init"))))))))
            (let ((capf (t3-shell-compose-completion-at-point)))
              (should (= (car capf) (point-max)))
              (should (equal "/" (buffer-substring-no-properties (1- (car capf)) (point-max))))
              (should (member "init" (all-completions "" (nth 2 capf)))))))
      (kill-buffer buffer))))

;; The frozen rows API: T3's order survives, the hook runs, and an open session's status follows.
(ert-deftest t3-shell-apply-rows-keeps-order-and-notifies ()
  (let* ((t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell--rows (make-hash-table :test #'equal))
         (t3-shell--row-order (make-hash-table :test #'equal))
         (env (t3-shell-env--make :url "unit" :state 'connected))
         (session (t3-shell-make-session env "t2"))
         (t3-shell--sessions (list session))
         (hook-runs 0) events token)
    (puthash "unit" env t3-shell--environments)
    (should (eq env (t3-shell-env-by-url "unit")))
    (setq token (t3-shell-subscribe-to :event "state-changed" :session session
                                       :on-event (lambda (e) (push (plist-get (plist-get e :data) :to) events))))
    (unwind-protect
        (let ((t3-shell-rows-changed-hook (list (lambda () (cl-incf hook-runs)))))
          (t3-shell--apply-rows env '(((id . "t3") (title . "z") (latestRunId . "r") (status . "completed"))
                                      ((id . "t1") (title . "a") (latestRunId . "r") (status . "completed"))
                                      ((id . "t2") (title . "m") (latestRunId . "r") (status . "running"))))
          (should (equal '("t3" "t1" "t2") (mapcar (lambda (r) (alist-get 'id r)) (t3-shell-row-list env))))
          (should (equal '("t3" "t1" "t2") (mapcar (lambda (e) (alist-get 'id (cdr e))) (t3-shell-all-rows))))
          (should (= 1 hook-runs))
          (should (equal '(working) events))
          ;; A refresh that drops a row and reorders the rest.
          (t3-shell--apply-rows env '(((id . "t2") (title . "m") (latestRunId . "r") (status . "completed"))
                                      ((id . "t3") (title . "z") (latestRunId . "r") (status . "completed"))))
          (should (equal '("t2" "t3") (mapcar (lambda (r) (alist-get 'id r)) (t3-shell-row-list env))))
          (should-not (t3-shell-row env "t1"))
          (should (= 2 hook-runs))
          (should (equal '(done working) events)))
      (t3-shell-unsubscribe token)
      (kill-buffer (t3-shell--session-buffer session)))))

(ert-deftest t3-shell-thread-call-needs-no-session ()
  (let ((env (t3-shell-env--make :url "unit" :state 'connected)) sent)
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (e method params callback &rest _) (setq sent (list e method params)) (funcall callback 'ok nil))))
      (let (result)
        (t3-shell-thread-call env "t9" "thread-organize" '((action . "pin")) (lambda (r _f) (setq result r)))
        (should (eq 'ok result))
        (should (equal (list env "thread-organize" '((threadId . "t9") (action . "pin"))) sent))))
    (setf (t3-shell-env-state env) 'disconnected)
    (should-error (t3-shell-thread-call env "t9" "thread-organize") :type 'user-error)))

(ert-deftest t3-shell-ui-page-and-subagent-rows ()
  (let* ((projection
          '((htmlRenders . ((s9 . ((title . "Fixture Page")))))
            (visibleTurnItems
             . (((sourceItemId . "s9") (item . ((id . "d1") (type . "dynamic_tool") (toolName . "mcp__t3-code__html_render")
                                                 (input . ((html . "<h1>RAW-HTML</h1>"))) (status . "completed"))))
                ((sourceItemId . "s10") (item . ((id . "g1") (type . "subagent") (prompt . "child task") (title . "Subagent: /root/work/code_reviewer")
                                                  (result . "- Found `two` [issues](http://x)") (childThreadId . "thread:subagent:x") (status . "completed"))))))))
         (t3-shell-ui--folds (let ((h (make-hash-table :test #'equal))) (puthash "i:g1" 'open h) h))
         (text (substring-no-properties (mapconcat #'cdr (t3-shell-ui-blocks projection nil) ""))))
    (should (string-search "HTML page: Fixture Page" text))
    (should (string-search "Open rendered page" text))
    (should-not (string-search "RAW-HTML" text))
    (should (string-search "Open agent thread" text))
    (should (string-search "Agent  Code Reviewer  Found two issues" text)))
  (should (equal "Plain" (t3-shell-ui--subagent-title "subagent: Plain")))
  (should-not (t3-shell-ui--subagent-detail "Child task ended with status failed"))
  ;; Without a page record or child id, neither button appears.
  (let* ((t3-shell-ui--folds (let ((h (make-hash-table :test #'equal))) (puthash "i:g1" 'open h) h))
         (text (substring-no-properties
               (mapconcat #'cdr (t3-shell-ui-blocks
                                 '((visibleTurnItems . (((sourceItemId . "s10") (item . ((id . "g1") (type . "subagent") (prompt . "child task") (status . "completed"))))))) nil) ""))))
    (should-not (string-search "Open agent thread" text))
    (should-not (string-search "HTML page" text)))
  ;; A page-only turn has no tool work, so no timing row, as in stock.
  (let ((text (mapconcat #'cdr (t3-shell-ui-blocks
                                '((htmlRenders . ((s9 . ((title . "P")))))
                                  (runs . (((id . "r1") (status . "completed") (startedAt . "2026-11-24T10:00:00Z") (completedAt . "2026-11-24T10:00:02Z"))))
                                  (visibleTurnItems
                                   . (((sourceItemId . "s9") (item . ((id . "d1") (type . "dynamic_tool") (runId . "r1") (status . "completed")))))))
                                nil) "")))
    (should (string-search "HTML page: P" text))
    (should-not (string-search "Worked for" text))))

(ert-deftest t3-shell-ui-t3-tools-use-stock-sentences ()
  (let ((t3-shell-ui-t3-tool-labels '((request_secret . ["Ask for" "Asking for" "Asked for" "a secret"]))))
    (should (equal "request_secret" (t3-shell-ui--t3-tool "mcp__t3-code__request_secret")))
    (should (equal "request_secret" (t3-shell-ui--t3-tool "t3-code · request_secret")))
    (should-not (t3-shell-ui--t3-tool "mcp__other__request_secret"))
    (should-not (t3-shell-ui--t3-tool "Bash"))
    (should (equal '("T3" "Asking for a secret")
                   (seq-take (t3-shell-ui-tool-label '((type . "dynamic_tool") (toolName . "mcp__t3-code__request_secret") (status . "inProgress"))) 2)))
    (should (equal "Asked for a secret" (t3-shell-ui--t3-tool-sentence "request_secret" "completed")))
    (should (equal "Failed to ask for a secret" (t3-shell-ui--t3-tool-sentence "request_secret" "failed")))))

(ert-deftest t3-shell-requests-cards-follow-stock ()
  (require 't3-shell-requests)
  (let ((pending (substring-no-properties
                  (t3-shell-requests-secret-card '((id . "s") (label . "Tok") (secretStatus . "pending")
                                                   (reason . "Get one at https://example.com/x.") (delivery . "file"))
                                                 "local"))))
    (dolist (text '("Tok" "Get one at" "[ Save securely ]" "[ Open example.com ]" "[ Decline ]" "private file"))
      (should (string-search text pending))))
  (should (string-search "Tok · Waiting for an answer in the original thread"
                         (t3-shell-requests-secret-card '((label . "Tok") (secretStatus . "pending")) "inherited")))
  (should (string-search "Tok · Saved securely and kept private" (t3-shell-requests-secret-card '((label . "Tok") (secretStatus . "saved")) "local")))
  (should (string-search "[ Choose machine… ]" (t3-shell-requests-link-card '((id . "l") (linkStatus . "pending")) nil)))
  (should (string-search "Link https://peer.example:8443 to this environment"
                         (t3-shell-requests-link-card '((id . "l") (linkStatus . "pending") (url . "https://peer.example:8443/x")) nil)))
  (should (string-search "Linked vps · Supervised"
                         (t3-shell-requests-link-card '((linkStatus . "linked") (linkedLabel . "vps") (linkedAccess . "approval-required")) nil)))
  (should (string-search "Could not link: refused" (t3-shell-requests-link-card '((linkStatus . "failed") (failure . "refused")) nil))))

(ert-deftest t3-shell-ui-notification-shows-its-summary ()
  (let ((text (substring-no-properties
               (mapconcat #'cdr (t3-shell-ui-blocks
                                 '((visibleTurnItems . (((sourceItemId . "n") (item . ((id . "n1") (type . "notification") (status . "completed")
                                                                                       (outcome . "cancelled") (summary . "Declined to link a machine")))))))
                                 nil) ""))))
    (should (string-search "– Declined to link a machine" text))))

(ert-deftest t3-shell-ui-hides-the-attachment-only-prompt ()
  (let ((text (substring-no-properties
               (mapconcat #'cdr (t3-shell-ui-blocks
                                 `((visibleTurnItems . (((sourceItemId . "u") (item . ((id . "u1") (type . "user_message") (status . "completed")
                                                                                      (text . ,t3-shell-ui-attachment-only-prompt)
                                                                                      (attachments . [((name . "notes.txt"))]))))))) nil) ""))))
    (should (string-search "notes.txt" text))
    (should-not (string-search "User attached" text)))
  (should (equal "Ultrathink:" (t3-shell-ui-strip-bootstrap (concat "Ultrathink: " t3-shell-ui-attachment-only-prompt))))
  (should (equal "keep me" (t3-shell-ui-strip-bootstrap "keep me"))))

(ert-deftest t3-shell-ui-settled-question-shows-question-and-answer ()
  ;; Stock: an answered request shows its question text and the answer; one without an
  ;; answer reads "Input requested".
  (let ((questions [((id . "q1") (header . "Fixture") (question . "Which fixture option?"))]))
    (let ((text (t3-shell-ui-question-block
                 `((requestId . "r1") (questions . ,questions)
                   (questionAnswer (requestId . "r1") (answers (q1 . "Fixture Beta"))
                                   (attachmentsByQuestionId) (questionTextById (q1 . "Which fixture option?"))))
                 nil)))
      (should (string-search "Which fixture option?" text))
      (should (string-search "Fixture Beta" text))
      (should (string-suffix-p "\n\n" text)))
    (let ((text (t3-shell-ui-question-block
                 `((requestId . "r1") (questions . ,questions)
                   (questionAnswer (requestId . "r1") (answers (q1 . ["A" "B"])) (attachmentsByQuestionId)))
                 nil)))
      (should (string-search "A, B" text)))
    (should (string-search "Input requested" (t3-shell-ui-question-block `((requestId . "r1") (questions . ,questions)) nil)))))

(ert-deftest t3-shell-ui-zen-reveals-a-jump-target ()
  ;; Stock's revealedMessageId: Zen still shows the assistant message a quote or search lands on.
  (let* ((rows '(((id . "u") (type . "user_message") (text . "go") (runId . "r") (status . "completed"))
                 ((id . "c") (type . "assistant_message") (messageId . "m-c") (text . "COMMENTARY first") (runId . "r") (status . "completed"))
                 ((id . "a") (type . "assistant_message") (messageId . "m-a") (text . "FINAL answer") (runId . "r") (status . "completed"))))
         (projection `((runs . (((id . "r") (status . "completed"))))
                       (visibleTurnItems . ,(mapcar (lambda (item) `((item . ,item))) rows))))
         (render (lambda (revealed)
                   (let ((t3-shell-ui-tool-visibility 'zen) (t3-shell-ui-revealed-message revealed))
                     (substring-no-properties (mapconcat #'cdr (t3-shell-ui-blocks projection nil) ""))))))
    (should-not (string-search "COMMENTARY" (funcall render nil)))
    (should (string-search "COMMENTARY" (funcall render "m-c")))
    (should (string-search "COMMENTARY" (funcall render "c")))))

(ert-deftest t3-shell-copy-code-and-table ()
  ;; Stock's Copy code and Copy table (Markdown, or CSV).
  (with-temp-buffer
    (insert (t3-shell-markdown-render "```sh\necho hi\n```\n\n| Name | Note |\n| --- | --- |\n| add | a, \"b\" |\n"))
    (goto-char (point-min))
    (search-forward "echo")
    (let ((kill-ring nil))
      (t3-shell-copy-block)
      (should (equal "echo hi" (car kill-ring)))
      (search-forward "add")
      (t3-shell-copy-block)
      (should (equal "| Name | Note |\n| --- | --- |\n| add | a, \"b\" |" (car kill-ring)))
      (t3-shell-copy-block t)
      (should (equal "Name,Note\nadd,\"a, \"\"b\"\"\"" (car kill-ring))))
    (goto-char (point-max))
    (should-error (t3-shell-copy-block) :type 'user-error)))

(ert-deftest t3-shell-ui-sent-attachments-open ()
  ;; Stock shows sent attachments with a view action; each is a button holding its id.
  (let* ((text (t3-shell-ui--user-block '((type . "user_message") (text . "see")
                                          (attachments . [((id . "att-1") (name . "notes.txt"))])))))
    (let ((pos (string-search "notes.txt" text)))
      (should pos)
      (should (equal "att-1" (get-text-property pos 't3-shell-attachment text)))
      (should (get-text-property pos 't3-shell-action text)))))

(ert-deftest t3-shell-option-choices-follow-stock-picker ()
  ;; Stock selectableProviderOptionChoices: Ultrathink is typed in the prompt, never picked;
  ;; withoutPlanAgentOption hides the Plan agent unless it is already selected.
  (let ((effort '((id . "effort") (type . "select")
                  (options . [((id . "low")) ((id . "high")) ((id . "ultrathink"))])
                  (promptInjectedValues . ["ultrathink"])))
        (agent '((id . "agent") (type . "select") (options . [((id . "build")) ((id . "plan"))])))
        (ids (lambda (choices) (mapcar (lambda (c) (alist-get 'id c)) choices))))
    (should (equal '("low" "high") (funcall ids (t3-shell--option-choices effort nil))))
    (should (equal '("build") (funcall ids (t3-shell--option-choices agent nil))))
    (should (equal '("build" "plan")
                   (funcall ids (t3-shell--option-choices
                                 agent '((options ((id . "agent") (value . "plan"))))))))))

;; Stock's composer (deriveEffectiveComposerModelState, resolveAppModelSelectionForInstance):
;; a thread's stored model that its provider's catalog lacks shows, and is sent, as the
;; catalog's default model (else its first); a slug or display name in the catalog stays.
;; Drivers that discover models at runtime keep the unavailable model.
(ert-deftest t3-shell-effective-model-follows-stock-composer ()
  (let ((models '(((instanceId . "codex") (model . "fake-mini") (name . "Fake Mini"))
                  ((instanceId . "codex") (model . "fake-main") (name . "Fake Main") (isDefault . t))
                  ((instanceId . "claudeAgent") (model . "claude-opus-5-5") (name . "Claude Opus 5.5"))
                  ((instanceId . "oc") (model . "oc-a") (name . "A") (driver . "opencode")))))
    (should (equal '((instanceId . "codex") (model . "fake-main"))
                   (t3-shell-effective-model-selection '((instanceId . "codex") (model . "gpt-6-astra")) models)))
    ;; Without a default flag, the catalog's first model.
    (should (equal '((instanceId . "codex") (model . "fake-mini"))
                   (t3-shell-effective-model-selection '((instanceId . "codex") (model . "gone"))
                                                       (seq-remove (lambda (m) (alist-get 'isDefault m)) models))))
    ;; In the catalog: unchanged, options and all; a display name resolves to its slug.
    (let ((kept '((instanceId . "codex") (model . "fake-mini") (options . [((id . "effort") (value . "high"))]))))
      (should (eq kept (t3-shell-effective-model-selection kept models))))
    (should (equal '((instanceId . "codex") (model . "fake-main"))
                   (t3-shell-effective-model-selection '((instanceId . "codex") (model . "fake main")) models)))
    ;; Runtime-catalog drivers, an instance missing from the catalog, or no catalog yet: as stored.
    (dolist (stored '(((instanceId . "oc") (model . "oc-gone"))
                      ((instanceId . "cursor") (model . "x"))))
      (should (eq stored (t3-shell-effective-model-selection stored models))))
    (should (equal '((instanceId . "codex") (model . "x"))
                   (t3-shell-effective-model-selection '((instanceId . "codex") (model . "x")) nil)))))

(ert-deftest t3-shell-header-and-send-use-the-effective-model ()
  (let* ((session (t3-shell-unit--session nil))
         (buffer (t3-shell--session-buffer session))
         sent)
    (setf (alist-get 'thread (t3-shell-session-projection session))
          '((id . "t1") (title . "Unit") (runtimeMode . "full-access")
            (modelSelection . ((instanceId . "codex") (model . "gpt-6-astra")))))
    (setf (alist-get 'messages (t3-shell-session-projection session)) '(((id . "m1") (text . "hi"))))
    (unwind-protect
        (with-current-buffer buffer
          (setq t3-shell--launch-options
                '((models . [((instanceId . "codex") (model . "fake-main") (providerName . "Codex")
                              (name . "Fake Main") (isDefault . t))])))
          (should (string-match-p "Codex ➤ Fake Main ➤" (substring-no-properties (t3-shell--header-line))))
          (cl-letf (((symbol-function 't3-shell-session-call)
                     (lambda (_s method params callback) (push (cons method params) sent) (funcall callback nil nil))))
            (t3-shell--set-input "go")
            (t3-shell-send-input)
            ;; The thread's model moves to the shown one first, then the prompt goes.
            (should (equal '("set-model-selection" "send") (reverse (mapcar #'car sent))))
            (should (equal '((instanceId . "codex") (model . "fake-main"))
                           (alist-get 'modelSelection (cdr (car (last sent))))))
            ;; Once the thread holds it, a send is just a send.
            (setf (alist-get 'modelSelection (alist-get 'thread (t3-shell-session-projection session)))
                  '((instanceId . "codex") (model . "fake-main")))
            (setq sent nil)
            (t3-shell--set-input "again")
            (t3-shell-send-input)
            (should (equal '("send") (mapcar #'car sent)))))
      (kill-buffer buffer))))

;; Stock's thread panel row for the linked pull request (resolveThreadCurrentPullRequestLink,
;; ThreadDetailsThreadPrRows): "#N: TITLE" with its state; the header shows it and opens its URL.
(ert-deftest t3-shell-header-shows-the-linked-pull-request ()
  (let* ((link (lambda (n state linked &optional source)
                 `((number . ,n) (url . ,(format "https://github.com/o/r/pull/%d" n)) (linkedAt . ,linked)
                   (source . ,(or source "manual"))
                   (snapshot . ((title . ,(format "PR %d" n)) (state . ,state) (isDraft . :false)
                                (updatedAt . ,linked))))))
         (pick (lambda (&rest links) (alist-get 'number (t3-shell-current-pull-request links)))))
    ;; The one open link wins over a newer merged one; dismissed stack links never count.
    (should (eq 7 (funcall pick (funcall link 7 "open" "2026-01-01T00:00:00Z") (funcall link 8 "merged" "2026-02-01T00:00:00Z"))))
    (should (eq 8 (funcall pick (funcall link 7 "open" "2026-01-01T00:00:00Z" "stack-dismissed")
                           (funcall link 8 "merged" "2026-02-01T00:00:00Z"))))
    ;; Several open: the newest linked; none open: the latest updated.
    (should (eq 9 (funcall pick (funcall link 7 "open" "2026-01-01T00:00:00Z") (funcall link 9 "open" "2026-03-01T00:00:00Z"))))
    (should (eq 8 (funcall pick (funcall link 7 "closed" "2026-01-01T00:00:00Z") (funcall link 8 "merged" "2026-02-01T00:00:00Z"))))
    (should-not (funcall pick))
    (let* ((session (t3-shell-unit--session nil))
           (buffer (t3-shell--session-buffer session))
           opened)
      (setf (alist-get 'thread (t3-shell-session-projection session))
            `((id . "t1") (title . "Unit") (branch . "pr-head")
              (pullRequests . [,(funcall link 7 "open" "2026-01-01T00:00:00Z")])))
      (unwind-protect
          (with-current-buffer buffer
            (setq t3-shell--launch-options '((models . [])))
            (let ((header (t3-shell--header-line)))
              (should (string-match-p "pr-head ➤ #7: PR 7 · Open ➤ Unit" (substring-no-properties header)))
              (let ((browse-url-browser-function (lambda (url &rest _) (setq opened url))))
                (funcall (lookup-key (get-text-property (string-search "#7" header) 'local-map header) [header-line mouse-1]))
                (should (equal "https://github.com/o/r/pull/7" opened))
                (setq opened nil)
                (t3-shell-open-pull-request)
                (should (equal "https://github.com/o/r/pull/7" opened)))))
        (kill-buffer buffer)))))

(ert-deftest t3-shell-compose-file-capf-keeps-cache-intact ()
  (let* ((env (t3-shell-env--make :url "unit" :state 'connected))
         (session (t3-shell-make-session env "t1"))
         (buffer (t3-shell--session-buffer session)))
    (unwind-protect
        (with-current-buffer buffer
          (setq t3-shell-compose--file-cache (make-hash-table :test #'equal))
          (puthash "foo" (list "/tmp/repo" (list "foo.el" "foobar.el") nil) t3-shell-compose--file-cache)
          (goto-char (point-max))
          (insert "@foo")
          (let* ((capf (t3-shell-compose-completion-at-point))
                 (table (nth 2 capf)))
            (should (equal '("foo.el" "foobar.el" . 0)
                           (t3-shell-compose--passthrough-all "foo" table nil 3)))
            (should (equal '("foo.el" "foobar.el" . 0)
                           (t3-shell-compose--passthrough-all "foo" table nil 3)))
            (let ((cached (nth 1 (gethash "foo" t3-shell-compose--file-cache))))
              (should (listp (cdr (last cached))))
              (should-not (cdr (last cached))))
            (delete-region t3-shell--input-start (point-max))
            (insert "@missing.el")
            (should-not (t3-shell-compose--mark-mention session t3-shell--input-start "missing.el"))))
      (kill-buffer buffer))))

(ert-deftest t3-shell-refresh-rows-coalesces-callbacks ()
  (let ((env (t3-shell-env--make :url "http://127.0.0.1:9999" :state 'connected :id "e1"))
        (t3-shell--row-refresh (make-hash-table :test #'equal))
        (t3-shell--projects (make-hash-table :test #'equal))
        (t3-shell--projects-loaded (make-hash-table :test #'equal))
        (t3-shell--rows (make-hash-table :test #'equal))
        (t3-shell--row-order (make-hash-table :test #'equal))
        (t3-shell-rows-changed-hook nil)
        pending calls)
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (_env method _params &optional callback _timeout)
                 (push (cons method callback) pending))))
      (t3-shell-refresh-rows env)
      (should (equal "projects" (caar pending)))
      (let ((cb1 (cdar pending)))
        (setq pending nil)
        ;; Second caller joins while the first refresh is busy; its callback must run.
        (t3-shell-refresh-rows env (lambda (err) (push (list 'second err) calls)))
        (funcall cb1 nil nil)
        (should (equal "threads" (caar pending)))
        (funcall (cdar pending) '((threads)) nil)
        (should (equal "projects" (caar pending)))
        (funcall (cdar pending) nil nil)
        (funcall (cdar pending) '((threads)) nil)
        (should (equal '((second nil)) calls))
        (should (t3-shell-projects-loaded-p env))))))

(ert-deftest t3-shell-ui-item-navigation-and-request-cards ()
  (let* ((session (t3-shell-unit--session
                   '(((id . "u1") (type . "user_message") (text . "hello") (status . "completed"))
                     ((id . "c1") (type . "command_execution") (input . "ls") (output . "ok") (status . "completed"))
                     ((id . "sr1") (type . "secret_request") (label . "API_KEY") (secretStatus . "pending"))
                     ((id . "lr1") (type . "link_request") (linkStatus . "pending") (reason . "pair")))))
         (buffer (t3-shell--session-buffer session)))
    (unwind-protect
        (with-current-buffer buffer
          (t3-shell-rerender)
          ;; Backward item navigation reaches the first item at point-min, including user turns.
          (goto-char t3-shell-ui--end)
          (t3-shell-ui-previous-item)
          (should (get-text-property (point) 't3-shell-request))
          (t3-shell-ui-previous-item)
          (should (get-text-property (point) 't3-shell-request))
          (t3-shell-ui-previous-item)
          (should (get-text-property (point) 't3-shell-fold))
          (t3-shell-ui-previous-item)
          (should (= (point) (point-min)))
          (should (get-text-property (point) 't3-shell-turn))
          ;; Forward hits fragment, secret request, link request.
          (t3-shell-ui-next-item)
          (should (get-text-property (point) 't3-shell-fold))
          (t3-shell-jump-to-request)
          (should (equal "lr1" (get-text-property (point) 't3-shell-request)))
          (should (get-text-property (point) 't3-shell-action)))
      (kill-buffer buffer))))

(ert-deftest t3-shell-ui-queue-keys-and-approval-cancel-label ()
  (let* ((session (t3-shell-unit--session
                   '(((id . "a") (type . "approval_request") (requestId . "r1") (requestKind . "command")
                      (prompt . "rm -rf build") (status . "pending")
                      (options . (((decision . "accept") (label . "Allow"))
                                  ((decision . "cancel") (label . "Cancel")))))
                     ((id . "u1") (type . "user_message") (text . "queued one") (status . "completed")))))
         (buffer (t3-shell--session-buffer session))
         queue-calls)
    (setf (t3-shell-session-projection session)
          (append (t3-shell-session-projection session)
                  '((runtimeRequests . (((id . "r1") (status . "pending"))))
                    (messages . (((id . "m1") (text . "queued one"))))
                    (runs . (((id . "run-q") (status . "queued") (queueHeld . t) (userMessageId . "m1")))))))
    (unwind-protect
        (with-current-buffer buffer
          (t3-shell-rerender)
          (goto-char (point-min))
          (should (search-forward "[ Cancel (C-c C-k) ]" nil t))
          (should (search-forward "Queued (1)" nil t))
          (cl-letf (((symbol-function 't3-shell-queue-action)
                     (lambda (action run-id) (push (list action run-id) queue-calls)))
                    ((symbol-function 't3-shell-queue-edit)
                     (lambda (run-id) (push (list "edit" run-id) queue-calls))))
            (should (search-forward "queued one" nil t))
            (call-interactively (lookup-key (get-text-property (point) 'keymap) (kbd "s")))
            (call-interactively (lookup-key (get-text-property (point) 'keymap) (kbd "e")))
            (call-interactively (lookup-key (get-text-property (point) 'keymap) (kbd "d")))
            (call-interactively (lookup-key (get-text-property (point) 'keymap) (kbd "r")))
            (should (equal '(("resume" nil) ("cancel" "run-q") ("edit" "run-q") ("promote" "run-q"))
                           queue-calls))))
      (kill-buffer buffer))))

(ert-deftest t3-shell-rename-allows-prefix-shortening ()
  (let* ((env (t3-shell-env--make :url "unit" :state 'connected))
         (session (t3-shell-make-session env "t1"))
         (buffer (t3-shell--session-buffer session)))
    (unwind-protect
        (with-current-buffer buffer
          (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (title . "Fix login bug")))))
          (t3-shell--rename)
          (should (string-search "Fix login bug" (buffer-name)))
          (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (title . "Fix login")))))
          (t3-shell--rename)
          (should-not (string-search "Fix login bug" (buffer-name)))
          (should (string-search "Fix login" (buffer-name))))
      (kill-buffer buffer))))

(ert-deftest t3-shell-evil-shield-protects-cards-without-breaking-lookup-key ()
  (let* ((session (t3-shell-unit--session
                   '(((id . "a") (type . "approval_request") (requestId . "r1") (requestKind . "command")
                      (prompt . "echo hi") (status . "pending")))))
         (buffer (t3-shell--session-buffer session))
         (mock-yank (lambda () (interactive) 'yank))
         answered)
    (dlet ((evil-normal-state-map (let ((m (make-sparse-keymap)))
                                    (define-key m (kbd "y") mock-yank)
                                    m))
           (evil-local-mode nil)
           (evil-state nil))
      (setf (alist-get 'runtimeRequests (t3-shell-session-projection session)) '(((id . "r1") (status . "pending"))))
      (unwind-protect
          (with-current-buffer buffer
            (t3-shell-rerender)
            (t3-shell-jump-to-request)
            ;; Raw keymap lookup stays commandp for vanilla & stock tests.
            (should (commandp (lookup-key (get-text-property (point) 'keymap) (kbd "y"))))
            ;; Simulate Evil normal state: card bare key yields to Evil, while RET and named command work.
            (setq evil-local-mode t evil-state 'normal)
            (t3-shell-ui-sync-evil-overlay)
            (should (eq mock-yank (key-binding (kbd "y"))))
            (should-not (eq (lookup-key (get-text-property (point) 'keymap) (kbd "v"))
                            (key-binding (kbd "v"))))
            (cl-letf (((symbol-function 't3-shell-respond) (lambda (id dec) (setq answered (list id dec)))))
              (t3-shell-request-accept)
              (should (equal '("r1" "accept") answered)))
            ;; Switching to insert state restores card keys.
            (setq evil-state 'insert)
            (t3-shell-ui-sync-evil-overlay)
            (should (eq (lookup-key (get-text-property (point) 'keymap) (kbd "y"))
                        (key-binding (kbd "y")))))
        (kill-buffer buffer)))))

(ert-deftest t3-shell-compose-detach-distinguishes-equal-basenames ()
  (let* ((d1 (make-temp-file "t3-det1-" t))
         (d2 (make-temp-file "t3-det2-" t))
         (f1 (expand-file-name "notes.txt" d1))
         (f2 (expand-file-name "notes.txt" d2))
         (env (t3-shell-env--make :url "unit" :state 'connected))
         (buffer (t3-shell--session-buffer (t3-shell-make-session env "t1")))
         offered)
    (unwind-protect
        (progn
          (with-temp-file f1 (insert "1"))
          (with-temp-file f2 (insert "2"))
          (with-current-buffer buffer
            (t3-shell-compose--stage f1)
            (t3-shell-compose--stage f2)
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_p choices &rest _)
                         (setq offered (mapcar #'car choices))
                         (nth 1 offered))))
              (t3-shell-detach)
              (should (= 2 (length (delete-dups (copy-sequence offered)))))
              (should (equal (list f1) (mapcar (lambda (f) (plist-get f :path)) t3-shell-compose--files))))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory d1 t)
      (delete-directory d2 t))))
