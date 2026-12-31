;;; t3-shell-sidebar-unit.el --- Unit tests for the T3 Shell sidebar -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-sidebar-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell-sidebar)
(require 't3-shell-groups)

(setq t3-shell-sidebar--redraw-interval 0) ; no timer runs between the steps of a test

(defun t3-shell-sidebar-unit--row (id title &rest fields)
  ;; FIELDS come first, so they win over the defaults in `alist-get'.
  `(,@(cl-loop for (k v) on fields by #'cddr collect (cons k v))
    (id . ,id) (title . ,title) (projectId . "p1") (latestRunId . "r1") (status . "completed")
    (shelf . "active") (updatedAt . ,(format-time-string "%FT%TZ" (time-subtract nil 300) t))))

(defmacro t3-shell-sidebar-unit--with-rows (rows &rest body)
  "Run BODY with one connected server holding ROWS and a sidebar buffer current."
  (declare (indent 1))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell--sessions nil)
          (t3-shell-rows-changed-hook nil)
          (env (t3-shell-env--make :url "unit" :state 'connected)))
     (puthash "unit" env t3-shell--environments)
     (puthash "unit" '(((id . "p1") (title . "alpha"))) t3-shell--projects)
     (t3-shell--apply-rows env ,rows)
     (with-temp-buffer
       (t3-shell-sidebar-mode)
       ;; Every row is drawn, unless a test folds something.
       (setq t3-shell-sidebar--folded nil)
       ,@body)))

(defun t3-shell-sidebar-unit--first-row ()
  (goto-char (car (t3-shell-sidebar--row-starts))))

(defun t3-shell-sidebar-unit--lines ()
  (split-string (buffer-substring-no-properties (point-min) (point-max)) "\n"))

(ert-deftest t3-shell-sidebar-sections-follow-t3-shelves ()
  (let ((row (lambda (&rest fields) (apply #'t3-shell-sidebar-unit--row "t" "T" fields))))
    (should (eq 'pinned (t3-shell-sidebar-section (funcall row 'shelf "pinned" 'attention "approval"))))
    (should (eq 'snoozed (t3-shell-sidebar-section (funcall row 'shelf "snoozed"))))
    (should (eq 'settled (t3-shell-sidebar-section (funcall row 'shelf "settled"))))
    (should (eq 'attention (t3-shell-sidebar-section
                            (funcall row 'pendingRuntimeRequest '((kind . "user_input") (blocking . t))))))
    (should (eq 'attention (t3-shell-sidebar-section (funcall row 'attention "user_input"))))
    (should (eq 'working (t3-shell-sidebar-section (funcall row 'shelf "working"))))
    (should (eq 'working (t3-shell-sidebar-section (funcall row 'activityRunStatus "running"))))
    (should (eq 'idle (t3-shell-sidebar-section (funcall row))))))

;; A pinned thread stays in Pinned but still counts as needing you, and j reaches it.
(ert-deftest t3-shell-sidebar-pinned-thread-can-need-you ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Pinned waits" 'shelf "pinned"
                                        'pendingRuntimeRequest '((kind . "command_approval")))
            (t3-shell-sidebar-unit--row "b" "Done"))
    (t3-shell-sidebar-render)
    (should (eq 'pinned (t3-shell-sidebar-section (t3-shell-row env "a"))))
    (should (string-search "1 need you" header-line-format))
    (goto-char (point-max))
    (t3-shell-sidebar-next-attention)
    (should (equal "a" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))))

;; Opening the list from a thread lands on that thread, and its row stays marked while you
;; read other buffers.
(ert-deftest t3-shell-sidebar-shows-where-you-are ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First" 'providerInstanceId "claudeAgent")
            (t3-shell-sidebar-unit--row "b" "Second" 'providerInstanceId "my_codex"))
    (let ((t3-shell-sidebar--current nil)
          (t3-shell-sidebar--buffer-name " *t3 sidebar unit*")
          (window-selection-change-functions nil) (window-buffer-change-functions nil)
          (t3-shell-client-state-functions nil)
          (shells (mapcar (lambda (id) (t3-shell--session-buffer (t3-shell-make-session env id))) '("a" "b")))
          ;; Emacs calls the default functions with the frame, a buffer's own with its window.
          (changed (lambda () (dolist (function (default-value 'window-buffer-change-functions))
                                (funcall function (selected-frame)))))
          (marked (lambda ()
                    (with-current-buffer t3-shell-sidebar--buffer-name
                      (let ((overlay t3-shell-sidebar--current-overlay))
                        (and (overlay-buffer overlay)
                             (buffer-substring-no-properties (overlay-start overlay) (overlay-end overlay))))))))
      (unwind-protect
          (save-window-excursion
            (delete-other-windows)
            (switch-to-buffer (cadr shells))
            (t3-shell-sidebar)
            (should (equal "b" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))
            (should (string-match-p "\\`.*Second.*\n.*alpha · my_codex\n\\'" (funcall marked)))
            (select-window (get-buffer-window (cadr shells)))
            (switch-to-buffer (car shells))
            (funcall changed)
            (should (string-match-p "\\`.*First.*\n.*alpha · Claude\n\\'" (funcall marked)))
            (switch-to-buffer "*scratch*")
            (funcall changed)
            (should (string-search "First" (funcall marked)))
            (with-current-buffer t3-shell-sidebar--buffer-name (t3-shell-sidebar-render))
            (should (string-search "First" (funcall marked)))
            (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "b" "Second")))
            (with-current-buffer t3-shell-sidebar--buffer-name (t3-shell-sidebar-render))
            (should-not (funcall marked)))
        (mapc #'kill-buffer shells)
        (when (get-buffer t3-shell-sidebar--buffer-name) (kill-buffer t3-shell-sidebar--buffer-name))))))

(ert-deftest t3-shell-sidebar-renders-sections-details-and-families ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Pinned one" 'shelf "pinned")
            (t3-shell-sidebar-unit--row "b" "Asks" 'pendingRuntimeRequest '((kind . "user_input")))
            (t3-shell-sidebar-unit--row "c" "Done one" 'unread t
                                        'latestVisibleMessage '((text . "All tests\npass.")))
            (t3-shell-sidebar-unit--row "d" "Side of done" 'lineage '((sideChat . t) (parentThreadId . "c")))
            (t3-shell-sidebar-unit--row "e" "Broke" 'status "failed" 'lastError "HTTP 400")
            (t3-shell-sidebar-unit--row "f" "Later" 'shelf "snoozed" 'snoozedUntil "2099-01-01T09:00:00Z")
            (t3-shell-sidebar-unit--row "g" "Gone" 'shelf "archive"))
    (t3-shell-sidebar-toggle-layout)
    (should-not (string-search "Side of done" (buffer-string)))
    (search-forward "Done one")
    (call-interactively (key-binding (kbd "TAB")))
    (let* ((text (buffer-string))
           (lines (t3-shell-sidebar-unit--lines))
           (pos (lambda (s) (or (string-search s text) (error "Missing %S" s)))))
      ;; Sections in agent-view order; archived threads are not listed.
      (should (< (funcall pos "Pinned") (funcall pos "Needs input") (funcall pos "Completed") (funcall pos "Snoozed")))
      (should-not (string-search "Gone" text))
      ;; Stock's status label on the title line: the question is Input, the unread completion Done.
      (should (string-match-p "Asks +Input$" text))
      (should (string-match-p "Done one ▾ +Done$" text))
      (should (string-match-p "Broke +Failed$" text))
      ;; Details: the last message on one line, the error, the wake time.
      (should (string-search "All tests pass." text))
      (should (string-search "HTTP 400" text))
      (should (string-search "Wakes " text))
      ;; The side chat sits under its parent, indented, in the parent's section.
      (let ((parent (seq-position lines "Done one" (lambda (s line) (string-search line s))))
            (child (seq-position lines "Side of done" (lambda (s line) (string-search line s)))))
        (should (and parent child (< parent child)))
        (should (string-prefix-p "  ✓" (nth child lines))))
      (should (< (funcall pos "Side of done") (funcall pos "Snoozed")))
      ;; Unread is bold; the header line counts who needs you.
      (should (eq 't3-shell-sidebar-unread (get-text-property (1+ (funcall pos "Done one")) 'face)))
      (should (string-search "1 need you" header-line-format)))))

(ert-deftest t3-shell-sidebar-rows-are-single-stops-and-marks-target-actions ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First" 'latestVisibleMessage '((text . "detail line")))
            (t3-shell-sidebar-unit--row "b" "Second" 'latestVisibleMessage '((text . "more detail"))))
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (should (equal "a" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))
    ;; The detail and project lines belong to the same row: one step reaches the next thread.
    (t3-shell-sidebar-next-row)
    (should (equal "b" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))
    (t3-shell-sidebar-previous-row)
    (should (equal "a" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))
    (let (calls)
      (cl-letf (((symbol-function 't3-shell-thread-call)
                 (lambda (_env id method params callback) (push (list id method params) calls) (funcall callback nil nil))))
        ;; Without marks the action targets the row at point.
        (t3-shell-sidebar-settle)
        (should (equal '(("a" "thread-organize" ((action . "settle")))) calls))
        (setq calls nil)
        (t3-shell-sidebar-mark)
        (t3-shell-sidebar-mark)
        (should (= 2 (length t3-shell-sidebar--marks)))
        (t3-shell-sidebar-mark-unread)
        (should (equal '("a" "b") (sort (mapcar #'car calls) #'string<)))
        (should (seq-every-p (lambda (c) (equal (nth 2 c) '((action . "unread")))) calls))
        ;; A finished bulk action drops the marks.
        (should-not t3-shell-sidebar--marks)))))

(ert-deftest t3-shell-sidebar-keeps-point-on-the-row-across-renders ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second"))
    (t3-shell-sidebar-render)
    (goto-char (point-min))
    (t3-shell-sidebar-next-row)
    (should (equal "b" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))
    ;; "a" is pinned, above "b"; point stays on "b".
    (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "a" "First" 'shelf "pinned")
                                    (t3-shell-sidebar-unit--row "b" "Second")))
    (t3-shell-sidebar-render)
    (should (equal "b" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))))

;;;; Stock labels and shelves

(ert-deftest t3-shell-sidebar-status-labels-follow-stock ()
  (let ((label (lambda (&rest fields) (t3-shell-sidebar-status-label (apply #'t3-shell-sidebar-unit--row "t" "T" fields)))))
    (should (equal "Approval" (funcall label 'pendingRuntimeRequest '((kind . "command_approval")))))
    (should (equal "Input" (funcall label 'pendingRuntimeRequest '((kind . "user_input")))))
    (should (equal "Approval" (funcall label 'attention "approval")))
    (should (equal "Input" (funcall label 'attention "user_input")))
    (should (equal "Working" (funcall label 'activityRunStatus "running")))
    (should (equal "Failed" (funcall label 'status "failed")))
    ;; Stock drops Failed once the failure has been seen (resolveSidebarRowStatus).
    (should (equal "Failed" (funcall label 'status "failed" 'latestRunId "r"
                                     'latestRunCompletedAt "2026-01-02T00:00:00Z"
                                     'lastVisitedAt "2026-01-01T00:00:00Z")))
    (should-not (funcall label 'status "failed" 'latestRunId "r"
                         'latestRunCompletedAt "2026-01-02T00:00:00Z"
                         'lastVisitedAt "2026-01-03T00:00:00Z"))
    (should (equal "Limited" (funcall label 'status "failed" 'lastErrorClass "usage_limit")))
    (should (equal "Done" (funcall label 'unread t)))
    (should (equal "Woke" (funcall label 'wokeAt "2026-01-02T00:00:00Z" 'lastVisitedAt "2026-01-01T00:00:00Z")))
    ;; Milliseconds count: T3 wakes a thread a few ms after a visit.
    (should (equal "Woke" (funcall label 'wokeAt "2026-11-24T13:56:05.273Z" 'lastVisitedAt "2026-11-24T13:56:05.237Z")))
    ;; A visit after the wake acknowledges it.
    (should-not (funcall label 'wokeAt "2026-01-02T00:00:00Z" 'lastVisitedAt "2026-01-03T00:00:00Z"))
    (should-not (funcall label))))

;; What the agent asks comes before a guest's message, which comes before the rest.
(ert-deftest t3-shell-sidebar-says-that-a-guest-waits ()
  (let ((row (lambda (&rest fields)
               (apply #'t3-shell-sidebar-unit--row "t" "T" 'pendingGuestMessageCount 1 fields)))
        (reason "A guest's message waits for you"))
    (dolist (fields '(() (activityRunStatus "running") (status "failed") (unread t)))
      (let ((row (apply row fields)))
        (should (equal "Request" (t3-shell-sidebar-status-label row)))
        (should (equal reason (t3-shell-sidebar-detail row)))
        (should (eq 'attention (t3-shell-sidebar-section row)))))
    (let ((asks (funcall row 'pendingRuntimeRequest '((kind . "command_approval")))))
      (should (equal "Approval" (t3-shell-sidebar-status-label asks)))
      (should-not (equal reason (t3-shell-sidebar-detail asks))))
    (should (equal "Input" (t3-shell-sidebar-status-label (funcall row 'attention "user_input"))))
    (dolist (none '(0 nil :null))
      (let ((row (t3-shell-sidebar-unit--row "t" "T" 'pendingGuestMessageCount none)))
        (should-not (t3-shell-sidebar-status-label row))
        (should (eq 'idle (t3-shell-sidebar-section row)))))))

(ert-deftest t3-shell-sidebar-goes-to-a-thread-with-a-guests-message ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Quiet") (t3-shell-sidebar-unit--row "b" "Shared" 'pendingGuestMessageCount 2))
    (t3-shell-sidebar-render)
    (should (= 1 (t3-shell-sidebar-need-you-count)))
    (goto-char (point-min))
    (t3-shell-sidebar-next-attention)
    (should (equal "b" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))))

;; Stock's list: Pinned, the active threads, the Working shelf below them, Snoozed, Settled.
(ert-deftest t3-shell-sidebar-working-shelf-sits-below-the-active-threads ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Runs" 'shelf "working" 'activityRunStatus "running")
            (t3-shell-sidebar-unit--row "b" "Finished")
            (t3-shell-sidebar-unit--row "c" "Parked" 'shelf "settled"))
    (t3-shell-sidebar-render)
    (let ((text (buffer-string)))
      (should (< (string-search "Finished" text) (string-search "Working" text) (string-search "Settled" text)))
      (should (string-match-p "Runs +Working$" text)))))

;; Snoozed and settled rows are one quiet line each, as stock's shelves draw them.
(ert-deftest t3-shell-sidebar-parked-rows-are-compact ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Parked" 'shelf "settled" 'unread t 'branch "main"
                                        'latestVisibleMessage '((text . "old reply")))
            (t3-shell-sidebar-unit--row "b" "Live" 'branch "feature/x"))
    (t3-shell-sidebar-render)
    (let ((text (buffer-string)))
      (should-not (string-search "old reply" text))
      (should-not (string-search "unread" text))
      (should (string-match-p "Parked +[0-9]+m$" text))
      ;; The live row's project line names its branch, as stock's row does.
      (should (string-search "alpha · feature/x" text))
      (should (string-match-p "^Settled · 1$" (car (seq-filter (lambda (l) (string-search "Settled" l)) (t3-shell-sidebar-unit--lines)))))
      ;; Like agent-shell's, a header has no fold triangle.
      (should-not (string-match-p "[▾▸]" text)))))

;; Like stock, a snoozed row shows how long until it wakes, with the wake time below.
(ert-deftest t3-shell-sidebar-snoozed-row-shows-time-to-wake ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Later" 'shelf "snoozed"
                                        'snoozedUntil (format-time-string "%FT%T.000Z" (time-add nil 3590) t))
            (t3-shell-sidebar-unit--row "b" "Tomorrow" 'shelf "snoozed"
                                        'snoozedUntil (format-time-string "%FT%T.000Z" (time-add nil (* 30 3600)) t)))
    (t3-shell-sidebar-render)
    (should (string-match-p "Later +1h$" (buffer-string)))
    (should (string-match-p "Tomorrow +1d$" (buffer-string)))
    (should (string-search "Wakes " (buffer-string)))))

;; T3 stores "Indefinitely" as a date in 9999; no client may show it as a time.
(ert-deftest t3-shell-sidebar-indefinite-snooze-shows-no-time ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Shelved" 'shelf "snoozed" 'snoozedUntil "9999-12-31T23:59:59.000Z"))
    (t3-shell-sidebar-render)
    (should (string-match-p "Shelved +∞$" (buffer-string)))
    (should-not (string-search "Wakes " (buffer-string)))))

(ert-deftest t3-shell-sidebar-snooze-prompt-drops-the-dash-without-a-time ()
  (let ((env (t3-shell-env--make :url "unit" :state 'connected)) offered)
    (cl-letf (((symbol-function 't3-shell-request-sync)
               (lambda (&rest _)
                 '(((label . "Tomorrow") (whenLabel . "9:00 AM") (snoozedUntil . "2099-01-01T09:00:00.000Z"))
                   ((label . "Indefinitely") (whenLabel . "") (snoozedUntil . "9999-12-31T23:59:59.000Z")))))
              ((symbol-function 't3-shell-read-choice)
               (lambda (_prompt choices &rest _) (setq offered choices) "Indefinitely"))
              ;; Fail, not wait, when the answer is taken for "Custom…".
              ((symbol-function 'read-string) (lambda (&rest _) "asked for a time")))
      (should (equal "9999-12-31T23:59:59.000Z" (t3-shell-sidebar--read-wake env)))
      (should (equal '("Tomorrow — 9:00 AM" "Indefinitely" "Custom…") offered)))))

(ert-deftest t3-shell-sidebar-empty-list-says-no-threads-yet ()
  (t3-shell-sidebar-unit--with-rows nil
    (t3-shell-sidebar-render)
    (should (string-search "No threads yet" (buffer-string)))))

;; Dismissing Woke acknowledges exactly the wake time and opens nothing.
(ert-deftest t3-shell-sidebar-dismiss-wake-sends-the-wake-time ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Woken" 'wokeAt "2026-01-02T00:00:00.000Z" 'lastVisitedAt "2026-01-01T00:00:00.000Z")
            (t3-shell-sidebar-unit--row "b" "Plain"))
    (t3-shell-sidebar-render)
    (should (string-match-p "Woken +Woke$" (buffer-string)))
    (t3-shell-sidebar-unit--first-row)
    (let (calls opened)
      (cl-letf (((symbol-function 't3-shell-thread-call)
                 (lambda (_env id method params callback) (push (list id method params) calls) (funcall callback nil nil)))
                ((symbol-function 't3-shell-open-thread) (lambda (&rest _) (setq opened t))))
        (t3-shell-sidebar-dismiss-wake)
        (should (equal '(("a" "thread-organize" ((action . "dismiss-wake") (wokeAt . "2026-01-02T00:00:00.000Z")))) calls))
        (should-not opened)
        (setq calls nil)
        (t3-shell-sidebar-next-row)
        (should-error (t3-shell-sidebar-dismiss-wake) :type 'user-error)
        (should-not calls)))))

(ert-deftest t3-shell-sidebar-row-menu-keeps-target-through-selection ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Marked A")
            (t3-shell-sidebar-unit--row "b" "Clicked B"))
    (setq t3-shell-sidebar--marks '(("unit" . "a")))
    (t3-shell-sidebar-render)
    (goto-char (point-min))
    (search-forward "Clicked B")
    (let (called finish)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _)
                   ;; Model a redraw changing point while the menu is open.
                   (goto-char (point-min)) (search-forward "Marked A")
                   "Archive this thread"))
                ((symbol-function 't3-shell-thread-call)
                 (lambda (_env id _method params callback)
                   (setq called (list id (alist-get 'action params)) finish callback))))
        (t3-shell-sidebar-menu)
        (should (equal called '("b" "archive")))
        (funcall finish nil nil)
        (should (equal t3-shell-sidebar--marks '(("unit" . "a"))))
        ;; The ordinary keyboard command remains a bulk command.
        (t3-shell-sidebar-archive)
        (should (equal called '("a" "archive")))))))

;; Stock's bulk menu offers Unpin only for the pinned threads among the selection.
(ert-deftest t3-shell-sidebar-bulk-pin-pins-all-unless-all-are-pinned ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Pinned" 'shelf "pinned")
            (t3-shell-sidebar-unit--row "b" "Loose"))
    (t3-shell-sidebar-render)
    (setq t3-shell-sidebar--marks '(("unit" . "a") ("unit" . "b")))
    (let (calls)
      (cl-letf (((symbol-function 't3-shell-thread-call)
                 (lambda (_env id method params callback) (push (list id method params) calls) (funcall callback nil nil))))
        (t3-shell-sidebar-pin)
        (should (equal '(("b" "thread-organize" ((action . "pin")))) calls))
        ;; The one already pinned is as asked too.
        (should-not t3-shell-sidebar--marks)
        (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "a" "Pinned" 'shelf "pinned")
                                        (t3-shell-sidebar-unit--row "b" "Loose" 'shelf "pinned")))
        (setq t3-shell-sidebar--marks '(("unit" . "a") ("unit" . "b")) calls nil)
        (t3-shell-sidebar-pin)
        (should (equal '("b" "a") (mapcar #'car calls)))
        (should (equal '(action . "unpin") (car (nth 2 (car calls)))))))))

(ert-deftest t3-shell-sidebar-delete-asks-with-stock-wording ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "One") (t3-shell-sidebar-unit--row "b" "Two"))
    (t3-shell-sidebar-render)
    (let (asked)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (push prompt asked) nil)))
        (t3-shell-sidebar-unit--first-row)
        (should-error (t3-shell-sidebar-delete) :type 'user-error)
        (setq t3-shell-sidebar--marks '(("unit" . "a") ("unit" . "b")))
        (should-error (t3-shell-sidebar-delete) :type 'user-error))
      (should (equal (reverse asked)
                     '("Delete thread \"One\"? This permanently clears conversation history for this thread. "
                       "Delete 2 threads? This permanently clears conversation history for these threads. "))))))

;;;; Keys, context and guards

(defun t3-shell-sidebar-unit--c-c-letter-keys (map)
  "Keys in MAP that are C-c followed by a plain letter (reserved for users)."
  (let (found)
    (map-keymap (lambda (event binding)
                  (when (and (eq event ?\C-c) (keymapp binding))
                    (map-keymap (lambda (ev _b) (when (and (characterp ev) (<= ?A (downcase ev) ?z)
                                                           (string-match-p "[[:alpha:]]" (string ev)))
                                                  (push (string ev) found)))
                                binding)))
                map)
    found))

(ert-deftest t3-shell-sidebar-keys-follow-emacs-conventions ()
  (let ((map t3-shell-sidebar-mode-map))
    (pcase-dolist (`(,key . ,command)
                   '(("n" . t3-shell-sidebar-next-row) ("p" . t3-shell-sidebar-previous-row)
                     ("C-o" . t3-shell-sidebar-peek)
                     ("m" . t3-shell-sidebar-mark) ("u" . t3-shell-sidebar-unmark)
                     ("U" . t3-shell-sidebar-unmark-all) ("t" . t3-shell-sidebar-toggle-marks)
                     ("*" . t3-shell-sidebar-mark-unread)
                     ("c" . t3-shell-sidebar-new) ("r" . t3-shell-sidebar-rename)
                     ("D" . t3-shell-sidebar-delete)
                     ;; One menu: the row's actions, those for the marked rows, then the rest.
                     ("." . t3-shell-actions) ("C-c ." . t3-shell-actions)
                     ("<mouse-3>" . t3-shell-sidebar-menu)
                     ;; / filters in every T3 list, as f does; C-c / finds in the thread, as in its shell.
                     ("/" . t3-shell-sidebar-filter) ("f" . t3-shell-sidebar-filter)
                     ("C-c /" . t3-shell-sidebar-find)
                     ("<remap> <undo>" . t3-shell-sidebar-undo)))
      (should (equal (cons key command) (cons key (lookup-key map (kbd key))))))
    ;; One key each; C-c C-LETTER means something else in a thread.
    (dolist (key '("M" "C" "k" "C-c C-a" "C-c C-u" "C-c C-r" "C-c C-e"))
      (should-not (commandp (keymap-lookup map key))))
    ;; C-c LETTER belongs to the user.
    (should-not (t3-shell-sidebar-unit--c-c-letter-keys map))))

(ert-deftest t3-shell-sidebar-marks-work-like-dired ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second")
            (t3-shell-sidebar-unit--row "c" "Third"))
    (t3-shell-sidebar-render)
    (let ((first (lambda () (t3-shell-sidebar-unit--first-row))))
      (funcall first)
      ;; m marks (never unmarks) and moves on.
      (t3-shell-sidebar-mark)
      (funcall first)
      (t3-shell-sidebar-mark)
      (should (equal '(("unit" . "a")) t3-shell-sidebar--marks))
      (should (equal "b" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))
      ;; u unmarks and moves on.
      (funcall first)
      (t3-shell-sidebar-unmark)
      (should-not t3-shell-sidebar--marks)
      (should (equal "b" (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))
      ;; t toggles every listed thread; U clears them all.
      (funcall first)
      (t3-shell-sidebar-mark)
      (t3-shell-sidebar-toggle-marks)
      (should (equal '("b" "c") (sort (mapcar #'cdr t3-shell-sidebar--marks) #'string<)))
      (t3-shell-sidebar-unmark-all)
      (should-not t3-shell-sidebar--marks))))

(ert-deftest t3-shell-sidebar-context-server-is-the-row-at-point ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First"))
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (should (eq env (t3-shell-context-environment)))
    (goto-char (point-max))
    (should-not (t3-shell-sidebar--entry-at-point))
    (should-not (t3-shell-context-environment))))

(defmacro t3-shell-sidebar-unit--no-prompts (&rest body)
  "Run BODY failing the test if anything prompts."
  (declare (indent 0))
  `(cl-letf* ((fail (lambda (&rest args) (ert-fail (list 'prompted args))))
              ((symbol-function 'read-string) fail) ((symbol-function 'read-number) fail)
              ((symbol-function 'completing-read) fail) ((symbol-function 'read-key) fail)
              ((symbol-function 'yes-or-no-p) fail) ((symbol-function 'y-or-n-p) fail)
              ((symbol-function 'read-from-minibuffer) fail))
     ,@body))

(defconst t3-shell-sidebar-unit--anywhere
  '(t3-shell-sidebar t3-shell-sidebar-jump-by-key t3-shell-sidebar-dispatch t3-shell-sidebar-jump-to-index
    t3-shell-sidebar-jump-to-attention)
  "Sidebar commands meant to run from any buffer.")

(defun t3-shell-sidebar-unit--commands (map prefix)
  "Commands bound in MAP whose names start with PREFIX."
  (let (commands)
    (cl-labels ((walk (keymap)
                  (map-keymap (lambda (_event binding)
                                (cond ((keymapp binding) (walk binding))
                                      ((and (symbolp binding) (commandp binding)
                                            (string-prefix-p prefix (symbol-name binding)))
                                       (push binding commands))))
                              keymap)))
      (walk map))
    (delete-dups commands)))

(ert-deftest t3-shell-sidebar-commands-refuse-other-buffers-before-asking ()
  (dolist (spec `((,t3-shell-sidebar-mode-map t3-shell-sidebar-mode "t3-shell-sidebar-")
                  (,t3-shell-sidebar-peek-mode-map t3-shell-sidebar-peek-mode "t3-shell-sidebar-peek-")))
    (pcase-let ((`(,map ,mode ,prefix) spec))
      (dolist (command (cl-set-difference (t3-shell-sidebar-unit--commands map prefix) t3-shell-sidebar-unit--anywhere))
        (should (equal (list command mode) (list command (car (memq mode (command-modes command))))))
        (with-temp-buffer
          (t3-shell-sidebar-unit--no-prompts
            (should (equal (list command 'user-error)
                           (list command (car (should-error (call-interactively command) :type 'user-error)))))))))))

(ert-deftest t3-shell-sidebar-jump-prefix-means-other-window ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Pinned" 'shelf "pinned" 'attention "approval")
            (t3-shell-sidebar-unit--row "b" "Done"))
    (t3-shell-sidebar-render)
    (let (opened)
      (cl-letf (((symbol-function 't3-shell-sidebar--open-entry)
                 (lambda (entry &optional other) (push (list (alist-get 'id (cdr entry)) other) opened)))
                ((symbol-function 'read-number) (lambda (&rest _) 2))
                ((symbol-function 't3-shell-switch) (lambda (&rest _) (interactive) (ert-fail "Chose a thread"))))
        (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell-sidebar-jump-to-attention))
        (should (equal '("a" t) (pop opened)))
        ;; C-u alone: other window, and the number is read.
        (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell-sidebar-jump-to-index))
        (should (equal '("b" t) (pop opened)))
        ;; A numeric prefix is the index.
        (let ((current-prefix-arg 1)) (call-interactively #'t3-shell-sidebar-jump-to-index))
        (should (equal '("a" nil) (pop opened)))
        (let ((current-prefix-arg nil)) (call-interactively #'t3-shell-sidebar-jump-to-index))
        (should (equal '("b" nil) (pop opened)))))))

(ert-deftest t3-shell-sidebar-dispatch-from-a-shell-uses-its-thread ()
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:1" :name "local" :state 'connected :id "e1"))
         (other (t3-shell-env--make :url "http://127.0.0.1:2" :name "other" :state 'connected :id "e2"))
         defaults calls)
    (cl-letf (((symbol-function 't3-shell-environments) (lambda () (list env other)))
              ((symbol-function 't3-shell-connected-environments) (lambda () (list env other)))
              ((symbol-function 't3-shell-project-name) (lambda (_e id) id))
              ((symbol-function 't3-shell-request)
               (lambda (e method params &optional cb _timeout)
                 (push (list e method params) calls)
                 (when cb (funcall cb nil nil)))))
      (with-temp-buffer
        (setq-local t3-shell--session (t3-shell-session--make :env env :thread-id "t" :draft '(:project-id "proj-7")))
        (t3-shell-sidebar-unit--no-prompts
          (t3-shell-sidebar-dispatch "hello"))
        (should (equal (list env "launch" '((projectId . "proj-7") (text . "hello"))) (pop calls)))
        ;; With a prefix argument, choose; the shell's server and project are the defaults.
        (cl-letf (((symbol-function 't3-shell-read-checkout)
                   (lambda (_prompt _checkouts &optional default) (push default defaults) (cons other "proj-9"))))
          (let ((current-prefix-arg '(4)))
            (call-interactively (lambda (choose) (interactive "P") (t3-shell-sidebar-dispatch "again" choose)))))
        (should (equal (list (cons env "proj-7")) defaults))
        (should (equal (list other "launch" '((projectId . "proj-9") (text . "again"))) (pop calls)))))))

(ert-deftest t3-shell-sidebar-custom-snooze-rejects-a-bad-time ()
  (let ((env (t3-shell-env--make :url "unit" :state 'connected)))
    (cl-letf (((symbol-function 't3-shell-request-sync) (lambda (&rest _) nil))
              ((symbol-function 'completing-read) (lambda (&rest _) "Custom…"))
              ((symbol-function 'read-string) (lambda (&rest _) "next tuesday-ish")))
      (should (string-match-p "next tuesday-ish"
                              (cadr (should-error (t3-shell-sidebar--read-wake env) :type 'user-error)))))))

(ert-deftest t3-shell-sidebar-peek-digits-run-one-named-command ()
  (let ((command (lookup-key t3-shell-sidebar-peek-mode-map (kbd "3"))) answered)
    (should (eq 't3-shell-sidebar-peek-answer-key command))
    (dotimes (i 9)
      (should (eq command (lookup-key t3-shell-sidebar-peek-mode-map (number-to-string (1+ i))))))
    (cl-letf (((symbol-function 't3-shell-sidebar-peek-answer) (lambda (n) (setq answered n))))
      (with-temp-buffer
        (t3-shell-sidebar-peek-mode)
        (let ((last-command-event ?3)) (call-interactively command))))
    (should (eql 3 answered))))

(ert-deftest t3-shell-sidebar-snooze-asks-nothing-of-a-replaced-server ()
  (let* ((env (t3-shell-env--make :url "unit" :id "new" :state 'connected))
         (t3-shell-sidebar--marks '(("unit" . "a")))
         asked)
    (cl-letf (((symbol-function 't3-shell-sidebar--check) #'ignore)
              ((symbol-function 't3-shell-sidebar--targets)
               (lambda () (list (cons env '((serverId . "old") (id . "a") (canSnooze . t) (shelf . "active"))))))
              ((symbol-function 't3-shell-request-sync) (lambda (&rest _) (setq asked t) nil))
              ((symbol-function 'completing-read) (lambda (&rest _) (setq asked t) (user-error "Asked"))))
      (should-error (t3-shell-sidebar-snooze) :type 'user-error)
      (should-not asked))))

;; With older settled threads not loaded, every server is asked for its groups: together,
;; and without holding up Emacs.
(ert-deftest t3-shell-sidebar-groups-are-asked-of-all-servers-at-once ()
  (dolist (try '(sidebar menu-entry failure))
    (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "One" 'canGroup t))
      (let* ((other (t3-shell-env--make :url "other" :id "o" :state 'connected))
             (t3-shell--older-settled (make-hash-table :test #'eq))
             (group '((id . "g1") (name . "Batch")))
             asked offered calls said later)
        (dolist (e (list env other)) (puthash e '((counts . (((projectId . "p") (count . 1))))) t3-shell--older-settled))
        (t3-shell-sidebar-render)
        (t3-shell-sidebar-unit--first-row)
        (cl-letf (((symbol-function 't3-shell-connected-environments) (lambda () (list env other)))
                  ((symbol-function 't3-shell-request-sync) (lambda (&rest _) (error "Blocks Emacs")))
                  ((symbol-function 't3-shell-request)
                   (lambda (e method _params callback &rest _)
                     (should (equal "threads" method))
                     (push (cons e callback) asked)))
                  ((symbol-function 'run-at-time) (lambda (_t _r f &rest args) (setq later (lambda () (apply f args)))))
                  ((symbol-function 'message) (lambda (format &rest args) (push (and format (apply #'format format args)) said)))
                  ((symbol-function 'completing-read)
                   (lambda (_prompt table &rest _)
                     (setq offered (all-completions "" table))
                     (seq-find (lambda (c) (string-prefix-p "Batch" c)) offered)))
                  ((symbol-function 't3-shell-thread-call)
                   (lambda (_env id _method params &rest _) (push (list id (t3-shell-get params 'group 'id)) calls))))
          (if (eq try 'menu-entry)
              ;; As from the thread's own shell, where point is on no row.
              (let ((t3-shell-sidebar--menu-entry (cons env (t3-shell-row env "a"))))
                (with-temp-buffer (t3-shell-sidebar-group-threads)
                                  (should (equal 2 (length asked)))
                                  (funcall (cdr (assq env asked)) nil nil)
                                  (funcall (cdr (assq other asked)) (list (t3-shell-sidebar-unit--row "x" "X" 'canGroup t 'group group)) nil)
                                  (let (t3-shell-sidebar--menu-entry) (funcall later))))
            (t3-shell-sidebar-group-threads)
            (should (equal 2 (length asked)))
            (should-not offered)
            (goto-char (point-min))
            (funcall (cdr (assq other asked)) (list (t3-shell-sidebar-unit--row "x" "X" 'canGroup t 'group group)) nil)
            (should-not later)
            (funcall (cdr (assq env asked)) nil (and (eq try 'failure) "No answer"))
            (when later (funcall later)))
          (if (eq try 'failure)
              (progn (should-not offered)
                     (should (string-search "No answer" (car said))))
            (should (equal '(("a" "g1")) calls))))))))

(ert-deftest t3-shell-sidebar-group-menu-confirms-only-ungrouping ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "One" 'canGroup t 'group '((id . "g1") (name . "Batch")))
            (t3-shell-sidebar-unit--row "b" "Two" 'canGroup t 'group '((id . "g1") (name . "Batch"))))
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (let (asked applied)
      (cl-letf (((symbol-function 't3-shell-sidebar--apply)
                 (lambda (verb action targets &rest _) (push (list verb action (length targets)) applied)))
                ((symbol-function 'yes-or-no-p) (lambda (prompt) (push (cons 'yes-or-no prompt) asked) t))
                ((symbol-function 'y-or-n-p) (lambda (prompt) (push (cons 'y-or-n prompt) asked) t)))
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Pin group")))
          (t3-shell-sidebar-group-menu))
        (should-not asked)
        (should (equal '("Pinned" "pin" 2) (pop applied)))
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Rename group"))
                  ((symbol-function 'read-string) (lambda (&rest _) "Renamed")))
          (t3-shell-sidebar-group-menu))
        (should-not asked)
        (should (equal '("Grouped" "group" 2) (pop applied)))
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Ungroup threads")))
          (t3-shell-sidebar-group-menu))
        (should (equal '(y-or-n) (mapcar #'car asked)))
        (should (string-search "Batch" (cdar asked)))
        (should (equal '("Ungrouped" "group" 2) (pop applied)))))))

;;;; Row actions: auto-settle, project filter, find

(ert-deftest t3-shell-sidebar-marked-paged-rows-are-action-targets ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "live" "Live"))
    (let ((older (t3-shell-sidebar-unit--row "older" "Older" 'shelf "settled"))
          calls)
      (setq t3-shell-sidebar--older (list (cons env older))
            t3-shell-sidebar--marks '(("unit" . "live") ("unit" . "older")))
      (t3-shell-sidebar-render)
      (should-not (t3-shell-row env "older"))
      (cl-letf (((symbol-function 't3-shell-thread-call)
                 (lambda (_env id _method _params _cb) (push id calls))))
        (t3-shell-sidebar-mark-unread)
        (should (equal '("live" "older") (nreverse calls)))))))

;; A child paged in with `]' is not in the live table, but its parent is: it belongs in the
;; parent's family and section, not at the top of Settled as an orphan.
(ert-deftest t3-shell-sidebar-paged-child-stays-under-its-live-parent ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "c" "Live parent"))
    (setq t3-shell-sidebar--older
          (list (cons env (t3-shell-sidebar-unit--row "d" "Old side chat" 'shelf "settled"
                                                      'lineage '((sideChat . t) (parentThreadId . "c"))))))
    (t3-shell-sidebar-render)
    (goto-char (point-min)) (search-forward "Live parent")
    (call-interactively (key-binding (kbd "TAB")))
    (let* ((lines (t3-shell-sidebar-unit--lines))
           (parent (seq-position lines "Live parent" (lambda (s line) (string-search line s))))
           (child (seq-position lines "Old side chat" (lambda (s line) (string-search line s)))))
      (should (and parent child (< parent child)))
      (should (string-prefix-p "  ✓" (nth child lines)))
      (should-not (seq-some (lambda (line) (string-search line "Settled"))
                            (seq-subseq lines parent child))))))

(defmacro t3-shell-sidebar-unit--calls (&rest body)
  "Run BODY with `t3-shell-thread-call' recorded in `calls' as (ID METHOD PARAMS)."
  `(let (calls)
     (cl-letf (((symbol-function 't3-shell-thread-call)
                (lambda (_env id method params &optional callback)
                  (push (list id method params) calls) (when callback (funcall callback nil nil)))))
       ,@body)
     calls))

(ert-deftest t3-shell-sidebar-auto-settle-offers-stock-choices ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Kept" 'canSetAutoSettle t)
            (t3-shell-sidebar-unit--row "b" "Never settles" 'canSetAutoSettle t 'autoSettleDisabledAt "2026-01-01T00:00:00Z")
            (t3-shell-sidebar-unit--row "c" "Old server"))
    (t3-shell-sidebar-render)
    (let (offered)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt choices &optional _pred _req _init _hist default)
                   (push (list choices default) offered)
                   (if (equal default "Never") "Follow settings" "Never"))))
        (let ((calls (t3-shell-sidebar-unit--calls
                      (t3-shell-sidebar-unit--first-row) (t3-shell-sidebar-auto-settle)
                      (t3-shell-sidebar-next-row) (t3-shell-sidebar-auto-settle)
                      (t3-shell-sidebar-next-row)
                      (should-error (t3-shell-sidebar-auto-settle) :type 'user-error))))
          (should (equal (reverse offered) '((("Follow settings" "Never") "Follow settings")
                                             (("Follow settings" "Never") "Never"))))
          (should (equal (reverse calls) '(("a" "thread-organize" ((action . "auto-settle") (enabled . :false)))
                                           ("b" "thread-organize" ((action . "auto-settle") (enabled . t)))))))))))

(ert-deftest t3-shell-sidebar-filter-by-project-keeps-the-row-group ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First" 'projectId "p1")
            (t3-shell-sidebar-unit--row "b" "Related" 'projectId "p2")
            (t3-shell-sidebar-unit--row "c" "Other" 'projectId "p3"))
    (puthash "unit" '(((id . "p1") (title . "first") (groupKey . "g"))
                      ((id . "p2") (title . "related") (groupKey . "g"))
                      ((id . "p3") (title . "other") (groupKey . "h")))
             t3-shell--projects)
    (cl-letf (((symbol-function 't3-shell-request) (lambda (&rest _) nil)))
      (t3-shell-sidebar-render)
      (t3-shell-sidebar-unit--first-row)
      (t3-shell-sidebar-filter-by-project)
      (should (string-search "First" (buffer-string)))
      (should (string-search "Related" (buffer-string)))
      (should-not (string-search "Other" (buffer-string)))
      (should (string-search "first" header-line-format))
      (t3-shell-sidebar-unit--first-row)
      (t3-shell-sidebar-filter-by-project)
      (should (string-search "Other" (buffer-string))))))

;; Rows, the filter and the menu name a project by its group, as stock's deriveProjectGroupLabel:
;; two checkouts of one repository share its display name; a lone checkout keeps its title.
(ert-deftest t3-shell-sidebar-rows-name-the-project-group ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First" 'projectId "p1" 'branch "main")
            (t3-shell-sidebar-unit--row "b" "Related" 'projectId "p2")
            (t3-shell-sidebar-unit--row "c" "Other" 'projectId "p3"))
    (let ((spoon '((name . "Spoon-Knife") (origin . ((displayName . "octocat/Spoon-Knife") (canonicalKey . "github.com/octocat/spoon-knife")))))
          (hello '((name . "Hello-World") (origin . ((displayName . "octocat/Hello-World"))))))
      (puthash "unit" `(((id . "p1") (title . "first") (groupKey . "g") (repositoryIdentity . ,spoon))
                        ((id . "p2") (title . "related") (groupKey . "g") (repositoryIdentity . ,spoon))
                        ((id . "p3") (title . "unrelated") (groupKey . "h") (repositoryIdentity . ,hello)))
               t3-shell--projects))
    (cl-letf (((symbol-function 't3-shell-request) (lambda (&rest _) nil)))
      (t3-shell-sidebar-render)
      (let ((text (buffer-string)))
        (should (string-search "octocat/Spoon-Knife · main" text))
        (should (string-search "unrelated" text))
        (should-not (string-search "first" text)))
      (t3-shell-sidebar-unit--first-row)
      (should (assoc "Filter by octocat/Spoon-Knife" (t3-shell-sidebar--menu-items (t3-shell-sidebar--entry))))
      (t3-shell-sidebar-filter-by-project)
      (should (string-search "in octocat/Spoon-Knife" header-line-format)))))

;; The project view groups checkouts as stock does: one heading per project group.
(ert-deftest t3-shell-sidebar-project-view-has-one-heading-per-group ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First" 'projectId "p1")
            (t3-shell-sidebar-unit--row "b" "Related" 'projectId "p2")
            (t3-shell-sidebar-unit--row "c" "Other" 'projectId "p3"))
    (let ((spoon '((name . "Spoon-Knife") (origin . ((displayName . "octocat/Spoon-Knife"))))))
      (puthash "unit" `(((id . "p1") (title . "first") (groupKey . "g") (repositoryIdentity . ,spoon))
                        ((id . "p2") (title . "related") (groupKey . "g") (repositoryIdentity . ,spoon))
                        ((id . "p3") (title . "unrelated") (groupKey . "h")))
               t3-shell--projects))
    (setq t3-shell-sidebar--view 'projects)
    (t3-shell-sidebar-render)
    (let ((headings (let (lines)
                      (save-excursion
                        (goto-char (point-min))
                        (while (not (eobp))
                          (when (get-text-property (point) 't3-shell-sidebar-group)
                            (push (buffer-substring-no-properties (line-beginning-position) (line-end-position)) lines))
                          (forward-line)))
                      lines)))
      (should (= 2 (length headings)))
      (should (= 1 (seq-count (lambda (line) (string-search "octocat/Spoon-Knife" line)) headings))))))

(ert-deftest t3-shell-sidebar-find-opens-the-thread-at-its-match ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Target") (t3-shell-sidebar-unit--row "b" "Elsewhere"))
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (let (opened searched)
      (cl-letf (((symbol-function 't3-shell-request-sync)
                 (lambda (_env method params &rest _)
                   (push (cons method params) searched)
                   '((threads . [((id . "b")) ((id . "a"))])
                     (matches . [((threadId . "b") (messageId . "mb")) ((threadId . "a") (messageId . "ma"))]))))
                ((symbol-function 't3-shell-recall-open) (lambda (_env id message query) (setq opened (list id message query)))))
        (t3-shell-sidebar-find "needle")
        (should (equal '("a" "ma" "needle") opened))
        (should (equal '("search" (query . "needle") (projectId . "p1")) (car searched)))))))

;;;; Phase 2: filter DSL, mode-line count, jumps, dispatch, peek

(ert-deftest t3-shell-sidebar-filter-dsl ()
  (should (equal '(:state "done" :text ("alpha")) (t3-shell-sidebar-filter-parse "s:Done alpha")))
  (should (equal '(:project "app" :name "x") (t3-shell-sidebar-filter-parse "project:app n:x")))
  (should-not (t3-shell-sidebar-filter-parse "s: "))
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Alpha one" 'unread t 'latestVisibleMessage '((text . "zebra stripes")))
            (t3-shell-sidebar-unit--row "b" "Beta two" 'pendingRuntimeRequest '((kind . "command_approval")))
            (t3-shell-sidebar-unit--row "c" "Gamma" 'shelf "settled"))
    (let ((ids (lambda (filter)
                 (t3-shell-sidebar-filter filter)
                 (mapcar (lambda (e) (alist-get 'id (cdr e))) (t3-shell-sidebar--entries)))))
      (should (equal '("a") (funcall ids "s:done")))
      (should (equal '("b") (funcall ids "status:approval")))
      (should (equal '("b") (funcall ids "s:needs")))
      (should (equal '("c") (funcall ids "s:settled")))
      ;; The Inbox heading's name works too.
      (should (equal '("a" "b") (funcall ids "s:inbox")))
      (should (equal '("a") (funcall ids "o:zebra")))
      (should (equal '("a" "b" "c") (funcall ids "p:alpha")))
      (should (equal '("b") (funcall ids "n:beta two")))
      (should (equal '("a" "b" "c") (funcall ids "")))
      (should (equal '() (funcall ids "a:nosuchagent"))))))

(ert-deftest t3-shell-sidebar-mode-line-counts-who-needs-you ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Waits" 'pendingRuntimeRequest '((kind . "user_input")))
            (t3-shell-sidebar-unit--row "b" "Child asks" 'attention "approval")
            (t3-shell-sidebar-unit--row "c" "Done"))
    (should (= 2 (t3-shell-sidebar-need-you-count)))
    (should (string-match-p "2 need you" (t3-shell-sidebar--mode-line-text)))
    ;; A side chat's question shows on its parent; stock lists only the parent, so it counts once.
    (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "p" "Parent" 'attention "user_input")
                                    (t3-shell-sidebar-unit--row "s" "Side chat" 'pendingRuntimeRequest '((kind . "user_input"))
                                                                'lineage '((parentThreadId . "p") (sideChat . t)))))
    (should (= 1 (t3-shell-sidebar-need-you-count)))
    (t3-shell-sidebar-render)
    (should (string-search "1 need you" header-line-format))
    (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "c" "Done")))
    (should (equal "" (t3-shell-sidebar--mode-line-text)))
    (unwind-protect
        (progn (t3-shell-sidebar-mode-line-mode 1)
               (should (member 't3-shell-sidebar--mode-line-format global-mode-string))
               (should (memq #'t3-shell-sidebar--update-mode-line t3-shell-rows-changed-hook)))
      (t3-shell-sidebar-mode-line-mode -1))
    (should-not (member 't3-shell-sidebar--mode-line-format global-mode-string))))

;; Like agent-shell-vertico's jump: waiting threads first, then unread ones,
;; skipping the thread already in the selected window; C-u chooses instead.
(ert-deftest t3-shell-sidebar-jump-to-attention-reaches-unread-and-skips-this-thread ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "u" "Finished, unread" 'unread t)
            (t3-shell-sidebar-unit--row "w" "Waits" 'attention "approval")
            (t3-shell-sidebar-unit--row "q" "Parked unread" 'shelf "settled" 'unread t)
            (t3-shell-sidebar-unit--row "r" "Read"))
    (let ((sidebar (current-buffer)) opened other)
      (cl-letf (((symbol-function 't3-shell-sidebar--open-entry)
                 (lambda (entry &optional other-window)
                   (push (alist-get 'id (cdr entry)) opened)
                   (setq other other-window))))
        (t3-shell-sidebar-jump-to-attention)
        (should (equal '("w") opened))
        (with-temp-buffer
          (setq-local t3-shell--session (t3-shell-session--make :env env :thread-id "w"))
          (set-window-buffer (selected-window) (current-buffer))
          (t3-shell-sidebar-jump-to-attention)
          (should (equal '("u" "w") opened))
          (setq-local t3-shell--session (t3-shell-session--make :env env :thread-id "u"))
          (t3-shell-sidebar-jump-to-attention)
          (should (equal '("w" "u" "w") opened)))
        (with-current-buffer sidebar
          ;; A prefix argument shows the thread in another window.
          (t3-shell-sidebar-jump-to-attention '(4))
          (should other)
          (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "u" "Seen") ))
          (should-error (t3-shell-sidebar-jump-to-attention) :type 'user-error))
        ;; Only the thread in view asks: say so instead of a jump that does not move.
        (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "w" "Waits" 'attention "approval")))
        (with-temp-buffer
          (setq-local t3-shell--session (t3-shell-session--make :env env :thread-id "w"))
          (set-window-buffer (selected-window) (current-buffer))
          (setq opened nil)
          (should (equal "No other thread needs you"
                         (cadr (should-error (t3-shell-sidebar-jump-to-attention) :type 'user-error))))
          (should-not opened))))))

(ert-deftest t3-shell-sidebar-jumps-by-index-and-key ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Pinned" 'shelf "pinned")
            (t3-shell-sidebar-unit--row "b" "Done")
            (t3-shell-sidebar-unit--row "c" "Parked" 'shelf "settled"))
    (t3-shell-sidebar-render)
    (let (opened)
      (cl-letf (((symbol-function 't3-shell-sidebar--open-entry) (lambda (entry &rest _) (push (alist-get 'id (cdr entry)) opened))))
        (t3-shell-sidebar-jump-to-index 3)
        (should (equal '("c") opened))
        (should-error (t3-shell-sidebar-jump-to-index 4) :type 'user-error)
        ;; The keys are drawn on the rows while the key is read.
        (cl-letf (((symbol-function 'read-key)
                   (lambda (&rest _)
                     (let ((two (seq-find (lambda (o) (equal "2" (substring-no-properties (overlay-get o 'display))))
                                          (overlays-in (point-min) (point-max)))))
                       (should two)
                       (should (string-search "Done" (buffer-substring (overlay-start two) (save-excursion (goto-char (overlay-start two)) (line-end-position))))))
                     ?2)))
          (t3-shell-sidebar-jump-by-key))
        (should (equal '("b" "c") opened))
        (should-not (overlays-in (point-min) (point-max)))))))

(defun t3-shell-sidebar-unit--label-displays ()
  "(DISPLAY . ROW-TEXT) for each drawn jump label, top first."
  (mapcar (lambda (o)
            (cons (and (overlay-get o 'display)
                       (substring-no-properties (overlay-get o 'display)))
                  (string-trim (buffer-substring-no-properties
                                (overlay-end o)
                                (save-excursion (goto-char (overlay-start o)) (line-end-position))))))
          (sort (seq-filter (lambda (o) (overlay-get o 't3-shell-sidebar-jump-key))
                            (overlays-in (point-min) (point-max)))
                (lambda (a b) (< (overlay-start a) (overlay-start b))))))

(ert-deftest t3-shell-sidebar-jump-by-key-two-key-labels-past-the-keys ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Pinned" 'shelf "pinned")
            (t3-shell-sidebar-unit--row "b" "Done")
            (t3-shell-sidebar-unit--row "c" "Parked" 'shelf "settled"))
    (t3-shell-sidebar-render)
    (let ((t3-shell-sidebar-jump-keys '(?1 ?2))
          opened seen prompts keys)
      (cl-letf (((symbol-function 't3-shell-sidebar--open-entry)
                 (lambda (entry &rest _) (push (alist-get 'id (cdr entry)) opened)))
                ((symbol-function 'read-key)
                 (lambda (prompt &rest _)
                   (push prompt prompts)
                   (push (mapcar #'car (t3-shell-sidebar-unit--label-displays)) seen)
                   (pop keys))))
        ;; Three rows over two keys: every row takes two keys, and the
        ;; first key narrows the labels to the rows it starts.
        (setq keys (list ?2 ?1))
        (t3-shell-sidebar-jump-by-key)
        (should (equal '("c") opened))
        (should (equal (nreverse seen) '(("11" "12" "21") (nil nil " 1"))))
        (should (equal (nreverse prompts) '("Jump to thread (key): " "Jump to thread (key): 2")))
        (should-not (overlays-in (point-min) (point-max)))
        ;; A second key that completes no label signals and cleans up.
        (setq keys (list ?1 ?9))
        (should-error (t3-shell-sidebar-jump-by-key) :type 'user-error)
        (should-not (overlays-in (point-min) (point-max)))))))

(defun t3-shell-sidebar-unit--with-jump-key (check key)
  "Run `t3-shell-sidebar-jump-by-key', calling CHECK while it reads, then press KEY.
Return the id of the thread it opened."
  (let (opened)
    (cl-letf (((symbol-function 't3-shell-sidebar--open-entry)
               (lambda (entry &rest _) (setq opened (alist-get 'id (cdr entry)))))
              ((symbol-function 'read-key) (lambda (&rest _) (funcall check) (if (eq key 'quit) (signal 'quit nil) key))))
      (condition-case nil (t3-shell-sidebar-jump-by-key) (quit (setq opened 'quit))))
    opened))

(defun t3-shell-sidebar-unit--dimmed (buffer)
  "Overlays that dim BUFFER."
  (with-current-buffer buffer
    (seq-filter (lambda (o) (eq 't3-shell-sidebar-jump-dimmed (overlay-get o 'face)))
                (overlays-in (point-min) (point-max)))))

;; As in agent-shell-vertico: you stay where you are while the key is read, the rest of the
;; frame is dimmed, and a sidebar shown only for the jump goes again.
(ert-deftest t3-shell-sidebar-jump-by-key-stays-in-your-window ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second"))
    (let ((t3-shell-sidebar--current nil)
          (t3-shell-sidebar--buffer-name " *t3 sidebar unit*")
          (t3-shell-sidebar-jump-keys '(?1 ?2))
          (window-selection-change-functions nil) (window-buffer-change-functions nil)
          (t3-shell-client-state-functions nil)
          (file (generate-new-buffer "file")))
      (unwind-protect
          (save-window-excursion
            (delete-other-windows)
            (switch-to-buffer file)
            ;; More than a window of text: showing the sidebar can scroll it after it is dimmed.
            (dotimes (_ 200) (insert "some text\n"))
            (let* ((home (selected-window))
                   (shown (lambda () (get-buffer-window t3-shell-sidebar--buffer-name)))
                   (check (lambda ()
                            (should (eq home (selected-window)))
                            (should (eq file (window-buffer home)))
                            (should (funcall shown))
                            (should (equal '("1" "2")
                                           (with-current-buffer t3-shell-sidebar--buffer-name
                                             (mapcar #'car (t3-shell-sidebar-unit--label-displays)))))
                            (let ((dimmed (t3-shell-sidebar-unit--dimmed file)))
                              (should (= 1 (length dimmed)))
                              (should (eq home (overlay-get (car dimmed) 'window)))
                              (with-current-buffer file
                                (should (= (point-min) (overlay-start (car dimmed))))
                                (should (= (point-max) (overlay-end (car dimmed))))
                                ;; Output that arrives meanwhile is dimmed too.
                                (goto-char (point-max))
                                (insert "more\n")
                                (should (= (point-max) (overlay-end (car dimmed))))))
                            ;; Both rows have a key, so neither is dimmed.
                            (should-not (t3-shell-sidebar-unit--dimmed t3-shell-sidebar--buffer-name))))
                   (after (lambda (visible)
                            (should (eq home (selected-window)))
                            (should (eq visible (and (funcall shown) t)))
                            (should-not (t3-shell-sidebar-unit--dimmed file)))))
              (should (equal "b" (t3-shell-sidebar-unit--with-jump-key check ?2)))
              (funcall after nil)
              (should (eq 'quit (t3-shell-sidebar-unit--with-jump-key check 'quit)))
              (funcall after nil)
              ;; A sidebar that was open stays, with its point where it was.
              (t3-shell-sidebar)
              (t3-shell-sidebar--goto-key '("unit" . "b"))
              (let ((point (point)))
                (select-window home)
                (should (equal "a" (t3-shell-sidebar-unit--with-jump-key check ?1)))
                (funcall after t)
                (should (= point (window-point (funcall shown)))))
              (let ((t3-shell-sidebar-jump-dim-others nil))
                (t3-shell-sidebar-unit--with-jump-key
                 (lambda () (should-not (t3-shell-sidebar-unit--dimmed file))) ?1))))
        (kill-buffer file)
        (when (get-buffer t3-shell-sidebar--buffer-name) (kill-buffer t3-shell-sidebar--buffer-name))))))

;; Workspace packages save layouts with `window-state-get', which drops the
;; window parameter that `preserve-size' sets.
(ert-deftest t3-shell-sidebar-keeps-its-width-in-a-restored-layout ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First"))
    (let ((t3-shell-sidebar--buffer-name " *t3 sidebar width*")
          (t3-shell-sidebar-side 'left) (t3-shell-sidebar-width 25)
          (window-combination-resize t)
          (window-selection-change-functions nil) (window-buffer-change-functions nil)
          (t3-shell-client-state-functions nil)
          (popup (generate-new-buffer "popup")))
      (unwind-protect
          (save-window-excursion
            (let* ((width (lambda () (window-total-width (get-buffer-window t3-shell-sidebar--buffer-name))))
                   (open (lambda ()
                           (let ((ignore-window-parameters t)) (delete-other-windows))
                           (switch-to-buffer "*scratch*")
                           (when (get-buffer t3-shell-sidebar--buffer-name)
                             (kill-buffer t3-shell-sidebar--buffer-name))
                           (t3-shell-sidebar--show)
                           (window-state-put (window-state-get (frame-root-window) t) (frame-root-window) t)
                           (should (= 25 (funcall width)))))
                   (popup-and-close (lambda ()
                                      (delete-window (display-buffer-in-side-window
                                                      popup '((side . right) (window-width . 20)))))))
              (funcall open)
              (dotimes (_ 3) (funcall popup-and-close))
              (should (= 25 (funcall width)))
              (balance-windows)
              (should (= 25 (funcall width)))
              ;; Without the lock you can resize it, and so can Emacs.
              (let ((t3-shell-sidebar-lock-width nil))
                (funcall open)
                (window-resize (get-buffer-window t3-shell-sidebar--buffer-name) 5 t)
                (should (= 30 (funcall width))))))
        (kill-buffer popup)
        (when (get-buffer t3-shell-sidebar--buffer-name) (kill-buffer t3-shell-sidebar--buffer-name))))))

(ert-deftest t3-shell-sidebar-jump-restores-another-side-window ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First"))
    (let ((t3-shell-sidebar--buffer-name " *t3 sidebar jump*")
          (t3-shell-sidebar-jump-keys '(?1 ?2))
          (t3-shell-sidebar-side 'left)
          (window-selection-change-functions nil) (window-buffer-change-functions nil)
          (t3-shell-client-state-functions nil)
          (file (generate-new-buffer "file")) (tree (generate-new-buffer "tree")))
      (unwind-protect
          (save-window-excursion
            (delete-other-windows)
            (switch-to-buffer file)
            (with-current-buffer tree (insert "one\ntwo\n"))
            (let* ((side (display-buffer-in-side-window tree '((side . left) (slot . 0) (window-width . 25))))
                   (width (window-total-width side))
                   (keep (window-parameter side 'no-delete-other-windows)))
              (set-window-point side 5)
              (dolist (key '(quit ?1))
                (should (equal (if (eq key 'quit) 'quit "a")
                               (t3-shell-sidebar-unit--with-jump-key
                                (lambda () (should (get-buffer-window t3-shell-sidebar--buffer-name))) key)))
                (should (eq file (current-buffer)))
                (should (eq side (get-buffer-window tree)))
                (should (= width (window-total-width side)))
                (should (eq keep (window-parameter side 'no-delete-other-windows)))
                (should (= 5 (window-point side)))
                (should-not (get-buffer-window t3-shell-sidebar--buffer-name)))))
        (kill-buffer tree)
        (kill-buffer file)
        (when (get-buffer t3-shell-sidebar--buffer-name) (kill-buffer t3-shell-sidebar--buffer-name))))))

;; A key takes the status glyph's cell, which a marked row's star takes too.
(ert-deftest t3-shell-sidebar-jump-keys-line-up-on-the-status-glyph ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Plain")
            (t3-shell-sidebar-unit--row "b" "Parent")
            (t3-shell-sidebar-unit--row "c" "Child" 'lineage '((sideChat . t) (parentThreadId . "b")))
            (t3-shell-sidebar-unit--row "d" "Marked"))
    (setq t3-shell-sidebar--marks '(("unit" . "d")) t3-shell-sidebar--expanded '(("unit" . "b")))
    (t3-shell-sidebar-render)
    (let* ((drawn (lambda ()
                    ;; (KEY FACE COLUMN-OF-LAST-KEY COLUMN-OF-TITLE), top first.
                    (mapcar (lambda (o)
                              (goto-char (overlay-start o))
                              (let* ((start (current-column)) (display (overlay-get o 'display)))
                                (list display (overlay-get o 'face)
                                      (+ start -1 (length display))
                                      (- (+ start (length display) (progn (re-search-forward "Plain\\|Parent\\|Child\\|Marked")
                                                                          (- (match-beginning 0) (overlay-end o))))
                                         0))))
                            (sort (seq-filter (lambda (o) (overlay-get o 't3-shell-sidebar-jump-key))
                                              (overlays-in (point-min) (point-max)))
                                  :key #'overlay-start))))
           (key 't3-shell-sidebar-jump-key)
           seen)
      (let ((t3-shell-sidebar-jump-keys '(?1 ?2 ?3 ?4)))
        (t3-shell-sidebar-unit--with-jump-key (lambda () (setq seen (funcall drawn))) ?1)
        (should (equal `(("1" ,key 0 2) ("2" ,key 0 2) ("3" ,key 2 4) ("4" ,key 0 2)) seen)))
      ;; Two keys move every title by one.
      (let ((t3-shell-sidebar-jump-keys '(?1 ?2)))
        (t3-shell-sidebar-unit--with-jump-key (lambda () (unless seen (setq seen (funcall drawn)))) (progn (setq seen nil) ?1))
        (should (equal `(("11" ,key 1 3) ("12" ,key 1 3) ("21" ,key 3 5) ("22" ,key 1 3)) seen))))))

(ert-deftest t3-shell-sidebar-jump-dims-rows-without-a-key ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "One") (t3-shell-sidebar-unit--row "b" "Two" 'lastError "why" 'status "failed"))
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (current-buffer))
      (t3-shell-sidebar-render)
      (let ((t3-shell-sidebar-jump-keys '(?1)) (buffer (current-buffer)) seen)
        (t3-shell-sidebar-unit--with-jump-key
         (lambda () (setq seen (mapcar (lambda (o) (buffer-substring-no-properties (overlay-start o) (overlay-end o)))
                                       (t3-shell-sidebar-unit--dimmed buffer))))
         ?1)
        (should (= 1 (length seen)))
        ;; The whole row, its detail lines too.
        (should (string-match-p "\\`.*Two.*\n\\(?:.*\n\\)+\\'" (car seen)))
        (should-not (string-search "One" (car seen)))
        (should-not (t3-shell-sidebar-unit--dimmed buffer))))))

(ert-deftest t3-shell-sidebar-dispatch-launches-without-a-buffer ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Here" 'projectId "p1"))
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (let (sent (buffers (length (buffer-list))))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env method params &optional callback &rest _)
                   (push (cons method params) sent) (when callback (funcall callback '((threadId . "new")) nil)))))
        (t3-shell-sidebar-dispatch "Do the thing"))
      (should (equal '(("launch" (projectId . "p1") (text . "Do the thing"))) sent))
      (should (= buffers (length (buffer-list)))))))

;; The peek is driven from the sidebar's window; closing it must not close that window.
(ert-deftest t3-shell-sidebar-peek-quit-keeps-the-selected-window ()
  (save-window-excursion
    (delete-other-windows)
    (let* ((sidebar (display-buffer-in-side-window (get-buffer-create " unit sidebar") '((side . left) (slot . 0))))
           (peek (get-buffer-create " unit peek")))
      (display-buffer-in-side-window peek '((side . left) (slot . 1)))
      (select-window sidebar)
      (with-current-buffer peek
        (t3-shell-sidebar-peek-mode)
        (t3-shell-sidebar-peek-quit))
      (should (window-live-p sidebar))
      (should-not (buffer-live-p peek)))))

(defun t3-shell-sidebar-unit--peek-session (env id projection)
  (let ((session (t3-shell-make-session env id)))
    (setf (t3-shell-session-opened session) t (t3-shell-session-projection session) projection)
    session))

(ert-deftest t3-shell-sidebar-peek-refuses-a-reply-after-the-target-changes ()
  (dolist (change '(thread server))
    (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second"))
      (setf (t3-shell-env-id env) "old")
      (t3-shell-sidebar-unit--peek-session env "a" nil)
      (t3-shell-sidebar-unit--peek-session env "b" nil)
      (with-temp-buffer
        (t3-shell-sidebar-peek-mode)
        (setq t3-shell-sidebar--peek (cons env "a"))
        (let ((kill-ring nil) (interprogram-cut-function nil) calls)
          (cl-letf (((symbol-function 'read-string)
                     (lambda (&rest _)
                       (if (eq change 'thread) (setq t3-shell-sidebar--peek (cons env "b"))
                         (setf (t3-shell-env-id env) "new"))
                       "For the first thread"))
                    ((symbol-function 't3-shell-thread-call) (lambda (&rest args) (push args calls))))
            (t3-shell-sidebar-peek-reply)
            (should-not calls)
            (should (equal '("For the first thread") kill-ring))))))))

(ert-deftest t3-shell-sidebar-peek-rechecks-the-question-after-reading-a-number ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First"))
    (let* ((form (lambda (id)
                   `((runtimeRequests . (((id . ,id) (status . "pending") (kind . "user_input"))))
                     (visibleTurnItems . (((item (requestId . ,id) (questions . (((id . "q") (options . (((label . "Yes"))))))))))))))
           (session (t3-shell-sidebar-unit--peek-session env "a" (funcall form "first"))) calls)
      (with-temp-buffer
        (t3-shell-sidebar-peek-mode)
        (setq t3-shell-sidebar--peek (cons env "a"))
        (cl-letf (((symbol-function 'read-number)
                   (lambda (&rest _) (setf (t3-shell-session-projection session) (funcall form "second")) 1))
                  ((symbol-function 't3-shell-thread-call) (lambda (&rest args) (push args calls))))
          (should-error (call-interactively #'t3-shell-sidebar-peek-answer) :type 'user-error)
          (should-not calls))))))

(ert-deftest t3-shell-sidebar-peek-answers-without-opening ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Asks" 'pendingRuntimeRequest '((id . "r1") (kind . "user_input"))
                                        'latestVisibleMessage '((text . "Pick one")))
            (t3-shell-sidebar-unit--row "b" "Allows" 'pendingRuntimeRequest '((id . "r2") (kind . "command_approval"))))
    (t3-shell-sidebar-unit--peek-session
     env "a" '((runtimeRequests . [((id . "r1") (status . "pending") (kind . "user_input"))])
               (visibleTurnItems . [((item . ((requestId . "r1")
                                               (questions . [((id . "q1") (header . "Fixture") (question . "Which fixture?")
                                                              (options . (((label . "Fixture Alpha")) ((label . "Fixture Beta")))))]))))])))
    (t3-shell-sidebar-unit--peek-session
     env "b" '((runtimeRequests . [((id . "r2") (status . "pending") (kind . "command_approval"))])
               ;; Stock rows often carry no latestVisibleMessage; the open transcript has it.
               (visibleTurnItems . [((item . ((type . "assistant_message") (text . "Earlier\nreply"))))
                                    ((item . ((requestId . "r2") (requestKind . "command") (prompt . "printf gamma"))))])))
    (t3-shell-sidebar-render)
    (let ((sidebar (current-buffer)) shown)
      (cl-letf (((symbol-function 't3-shell-open-thread) (lambda (&rest _) (setq shown t) (get-buffer-create " unit shell")))
                ((symbol-function 'display-buffer-in-side-window) (lambda (buffer &rest _) buffer)))
        (t3-shell-sidebar-unit--first-row)
        (let* ((peek (t3-shell-sidebar-peek))
               (text (with-current-buffer peek (buffer-string))))
          (should (eq sidebar (current-buffer)))
          ;; The peek opens (subscribes) the thread without showing it.
          (should shown)
          (dolist (needle '("Asks" "Input" "Which fixture?" "1. Fixture Alpha" "2. Fixture Beta" "Pick one"))
            (should (string-search needle text)))
          (let ((calls (t3-shell-sidebar-unit--calls
                        (with-current-buffer peek
                          (t3-shell-sidebar-peek-answer 2)
                          (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Thanks")))
                            (t3-shell-sidebar-peek-reply))))))
            (should (equal (reverse calls)
                           '(("a" "answer-questions" ((requestId . "r1") (answers . ((q1 . "Fixture Beta")))))
                             ("a" "send" ((text . "Thanks") (mode . "steer")))))))
          (with-current-buffer sidebar
            (t3-shell-sidebar-next-row)
            (t3-shell-sidebar-peek))
          (should (string-search "Run command: printf gamma" (with-current-buffer peek (buffer-string))))
          (should (string-search "Earlier reply" (with-current-buffer peek (buffer-string))))
          (let ((calls (t3-shell-sidebar-unit--calls
                        (with-current-buffer peek
                          (t3-shell-sidebar-peek-allow)
                          (t3-shell-sidebar-peek-allow-always)
                          (t3-shell-sidebar-peek-reject)))))
            (should (equal (mapcar (lambda (c) (alist-get 'decision (nth 2 c))) (reverse calls))
                           '("accept" "acceptForSession" "decline"))))
          (kill-buffer peek))))))

(ert-deftest t3-shell-sidebar-peek-redraws-once-per-streamed-batch ()
  "Item chunks do not redraw the peek; streamed projections redraw it once per batch."
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "b" "Streams"))
    (let ((session (t3-shell-sidebar-unit--peek-session
                    env "b" '((visibleTurnItems . [((item . ((type . "assistant_message") (text . "Hello"))))]))))
          (t3-shell-render-synchronously nil)
          (t3-shell-render-delay 30)
          (draws 0))
      (t3-shell-sidebar-render)
      (cl-letf (((symbol-function 't3-shell-open-thread) (lambda (&rest _) (get-buffer-create " unit shell")))
                ((symbol-function 'display-buffer-in-side-window) (lambda (buffer &rest _) buffer)))
        (t3-shell-sidebar-unit--first-row)
        (let* ((peek (t3-shell-sidebar-peek))
               (refresh (symbol-function 't3-shell-sidebar-peek-refresh)))
          (unwind-protect
              (cl-letf (((symbol-function 't3-shell-sidebar-peek-refresh)
                         (lambda () (cl-incf draws) (funcall refresh))))
                (dotimes (_ 3)
                  (t3-shell--emit "agent-message-chunk" session '(:first nil))
                  (t3-shell--emit "projection" session))
                (should (= 0 draws))
                (with-current-buffer peek
                  (let ((timer t3-shell--render-timer))
                    (cancel-timer timer)
                    (apply (timer--function timer) (timer--args timer))))
                (should (= 1 draws))
                ;; Other events redraw at once.
                (t3-shell--emit "state-changed" session nil)
                (should (= 2 draws)))
            (kill-buffer peek)))))))

(ert-deftest t3-shell-sidebar-new-selects-exact-host-with-identical-checkout ()
  (let* ((t3-shell--projects (make-hash-table :test #'equal))
         (t3-shell--environments (make-hash-table :test #'equal))
         (one (t3-shell-env--make :url "https://laptop.test" :name "Laptop" :state 'connected))
         (two (t3-shell-env--make :url "https://builder.test" :name "Build" :state 'connected))
         (t3-shell-sidebar--scope (mapcar (lambda (env) (cons (t3-shell-env-url env) "p1")) (list one two))))
    (dolist (env (list one two))
      (puthash (t3-shell-env-url env) env t3-shell--environments)
      (puthash (t3-shell-env-url env) '(((id . "p1") (title . "repo") (workspaceRoot . "/work/repo")))
               t3-shell--projects))
    (dolist (nickname '("Build" "Laptop"))
      (setf (t3-shell-env-name two) nickname)
      (let (launched)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt table &rest _)
                     (let ((choices (all-completions "" table)))
                       (should (length= choices 2))
                       (should-not (equal (car choices) (cadr choices)))
                       (should (string-match-p nickname (cadr choices)))
                       (cadr choices))))
                  ((symbol-function 't3-shell-new)
                   (lambda (env project &rest _) (setq launched (cons env project)))))
          (with-temp-buffer
            (t3-shell-sidebar-mode)
            (t3-shell-sidebar-new))
          (should (eq (car launched) two))
          (should (equal (cdr launched) "p1")))))))

(ert-deftest t3-shell-sidebar-new-uses-the-row-at-point ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "One" 'projectId "p2"))
    (t3-shell-sidebar-render)
    (let (opened asked)
      (cl-letf (((symbol-function 't3-shell-new) (lambda (e id &rest _) (push (cons e id) opened)))
                ((symbol-function 't3-shell-sidebar--main-window) #'selected-window)
                ((symbol-function 't3-shell--new-here) (lambda (&optional choose) (push choose asked))))
        (goto-char (point-min))
        (search-forward "One")
        (save-current-buffer (t3-shell-sidebar-new))
        (should (equal (list (cons env "p2")) opened))
        (should-not asked)
        ;; Off a row, and with C-u, it is `t3-shell-new-thread'.
        (save-current-buffer (t3-shell-sidebar-new '(4)))
        (goto-char (point-max))
        (save-current-buffer (t3-shell-sidebar-new))
        (should (equal '(nil (4)) asked))
        (should (length= opened 1))))))

;; Rows move while a prompt is typed; the project must be the one shown when it began.
(ert-deftest t3-shell-sidebar-dispatch-settles-the-project-before-the-prompt ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Here" 'projectId "p1")
            (t3-shell-sidebar-unit--row "b" "There" 'projectId "p2"))
    (puthash "unit" '(((id . "p1") (title . "alpha")) ((id . "p2") (title . "beta"))) t3-shell--projects)
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (let ((project (alist-get 'projectId (cdr (t3-shell-sidebar--entry-at-point)))) sent prompt)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (p &rest _) (setq prompt p) (t3-shell-sidebar-next-row) "Do it"))
                ((symbol-function 't3-shell-request)
                 (lambda (_env method params &rest _) (push (cons method params) sent))))
        (call-interactively #'t3-shell-sidebar-dispatch))
      (should-not (equal project (alist-get 'projectId (cdr (t3-shell-sidebar--entry-at-point)))))
      (should (equal project (alist-get 'projectId (cdar sent))))
      ;; The prompt says where it will run.
      (should (string-search (t3-shell-project-name env project) prompt)))))

(ert-deftest t3-shell-sidebar-dispatch-keeps-text-if-the-server-changes ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "Here"))
    (setf (t3-shell-env-id env) "original")
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (let (kill-ring sent)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (&rest _) (setf (t3-shell-env-id env) "replacement") "keep this"))
                ((symbol-function 't3-shell-request) (lambda (&rest args) (push args sent))))
        (call-interactively #'t3-shell-sidebar-dispatch))
      (should-not sent)
      (should (equal '("keep this") kill-ring)))))

(ert-deftest t3-shell-sidebar-rendered-rows-match-their-place-in-the-navigator ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "Delegator" 'attention "approval"))
    (setf (t3-shell-env-id env) "first")
    (let ((t3-shell-sidebar-layout 'sections))
      (t3-shell-sidebar-render)
      (t3-shell-sidebar-unit--first-row)
      (let* ((shown (t3-shell-sidebar--entry-at-point))
             (place (assoc shown (t3-shell-sidebar--display-places))))
        (should (eq 'attention (cadr place)))
        (should (equal "first" (alist-get 'serverId (cdar place))))))))

(ert-deftest t3-shell-sidebar-stale-rows-do-not-target-a-replacement-server ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First"))
    (setf (t3-shell-env-id env) "old")
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (let ((entry (t3-shell-sidebar--entry-at-point)) calls)
      ;; The sidebar may not have redrawn yet, especially while reading jump keys.
      (setf (t3-shell-env-id env) "new")
      (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "a" "New")))
      (cl-letf (((symbol-function 't3-shell-thread-call) (lambda (&rest args) (push args calls)))
                ((symbol-function 't3-shell-open-thread) (lambda (&rest args) (push args calls) (current-buffer))))
        (should-error (t3-shell-sidebar-archive) :type 'user-error)
        (should-error (t3-shell-sidebar--open-entry entry) :type 'user-error)
        (should-not calls)
        (t3-shell-sidebar-render)
        (t3-shell-sidebar-unit--first-row)
        (t3-shell-sidebar-archive)
        (should (equal "archive" (alist-get 'action (nth 3 (car calls)))))))))

(ert-deftest t3-shell-sidebar-no-new-project-or-marks-from-a-stale-row ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First"))
    (setf (t3-shell-env-id env) "old")
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (setf (t3-shell-env-id env) "new")
    (let (calls)
      (cl-letf (((symbol-function 't3-shell-request) (lambda (&rest args) (push args calls)))
                ((symbol-function 't3-shell-new) (lambda (&rest args) (push args calls))))
        (should-error (t3-shell-sidebar-dispatch "private draft") :type 'user-error)
        (should-error (t3-shell-sidebar-new) :type 'user-error)
        (should-error (t3-shell-sidebar-toggle-marks) :type 'user-error)
        (should-not t3-shell-sidebar--marks)
        (should-not calls)))))

(ert-deftest t3-shell-sidebar-marks-survive-only-the-same-server ()
  (dolist (mark '(t3-shell-sidebar-mark t3-shell-sidebar-toggle-marks))
    (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second"))
      (setf (t3-shell-env-id env) "old")
      (t3-shell-sidebar-render)
      (t3-shell-sidebar-unit--first-row)
      (funcall mark)
      (setf (t3-shell-env-state env) 'disconnected)
      (t3-shell-sidebar-render)
      (setf (t3-shell-env-state env) 'connected)
      (t3-shell-sidebar-render)
      (should (member '("unit" . "a") t3-shell-sidebar--marks))
      ;; With the sidebar hidden, a new server may finish loading before a draw.
      (setf (t3-shell-env-id env) "new")
      (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "a" "New")))
      (let (calls)
        (cl-letf (((symbol-function 't3-shell-thread-call) (lambda (&rest args) (push args calls))))
          (should-error (t3-shell-sidebar-archive) :type 'user-error)
          (should-not calls)))
      (t3-shell-sidebar-render)
      (should-not t3-shell-sidebar--marks))))

(ert-deftest t3-shell-sidebar-search-checks-the-server-before-and-after-the-request ()
  (dolist (at '(prompt reply))
    (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First"))
      (setf (t3-shell-env-id env) "old")
      (t3-shell-sidebar-render)
      (t3-shell-sidebar-unit--first-row)
      (let (asked opened)
        (cl-letf (((symbol-function 'read-string)
                   (lambda (&rest _) (when (eq at 'prompt) (setf (t3-shell-env-id env) "new")) "words"))
                  ((symbol-function 't3-shell-request-sync)
                   (lambda (_env _method params &rest _)
                     (setq asked (alist-get 'query params))
                     (setf (t3-shell-env-id env) "new")
                     '((matches ((threadId . "a") (messageId . "m"))))))
                  ((symbol-function 't3-shell-recall-open) (lambda (&rest args) (setq opened args))))
          (should-error (call-interactively #'t3-shell-sidebar-find) :type 'user-error)
          (should (equal (and (eq at 'reply) "words") asked))
          (should-not opened))))))

(ert-deftest t3-shell-sidebar-marks-survive-a-lost-connection ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second"))
    (let ((other (t3-shell-env--make :url "other" :name "box" :state 'connected)))
      (puthash "other" other t3-shell--environments)
      (t3-shell--apply-rows other (list (t3-shell-sidebar-unit--row "c" "Third")))
      (setq t3-shell-sidebar--marks '(("unit" . "a") ("other" . "c")))
      (setf (t3-shell-env-state other) 'connecting)
      (t3-shell-sidebar-render)
      (should (equal '(("unit" . "a") ("other" . "c")) t3-shell-sidebar--marks))
      ;; Meanwhile the header says what the next command leaves out.
      (should (string-search "1 marked, 1 more offline" header-line-format))
      (should (equal '("a") (mapcar (lambda (e) (alist-get 'id (cdr e))) (t3-shell-sidebar--targets))))
      (setq t3-shell-sidebar--marks '(("other" . "c")))
      (should-error (t3-shell-sidebar--targets) :type 'user-error)
      (setf (t3-shell-env-state other) 'connected)
      (t3-shell-sidebar-render)
      (should (equal '(("other" . "c")) t3-shell-sidebar--marks))
      ;; A thread that went away while its server is connected loses its mark.
      (t3-shell--apply-rows other nil)
      (t3-shell-sidebar-render)
      (should-not t3-shell-sidebar--marks))))

(ert-deftest t3-shell-sidebar-scoped-keeps-namesakes-apart ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second" 'projectId "p2"))
    (let (buffers)
      (unwind-protect
          (let ((one (t3-shell-sidebar-scoped "api" '(("unit" . "p1")))))
            (push one buffers)
            (let ((two (t3-shell-sidebar-scoped "api" '(("unit" . "p2")))))
              (push two buffers)
              (should-not (eq one two))
              (should (string-search "First" (with-current-buffer one (buffer-string))))
              (should (string-search "Second" (with-current-buffer two (buffer-string))))
              ;; Opened again, each project gets its own list back, also with a checkout more.
              (should (eq one (t3-shell-sidebar-scoped "api" '(("unit" . "p1")))))
              (should (eq two (t3-shell-sidebar-scoped "api" '(("unit" . "p2") ("else" . "p9")))))))
        (mapc #'kill-buffer buffers)))))

(provide 't3-shell-sidebar-unit)
;;; t3-shell-sidebar-unit.el ends here

(ert-deftest t3-shell-sidebar-copy-path ()
  ;; Stock's thread menu Copy path: the thread's worktree, else its project's root.
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "In worktree" 'worktreePath "/srv/wt")
            (t3-shell-sidebar-unit--row "b" "In root"))
    (puthash "unit" '(((id . "p1") (title . "alpha") (workspaceRoot . "/srv/alpha"))) t3-shell--projects)
    (t3-shell-sidebar-render)
    (let ((kill-ring nil))
      (goto-char (point-min)) (search-forward "In worktree")
      (call-interactively (key-binding (kbd "w")))
      (should (equal "/srv/wt" (car kill-ring)))
      (goto-char (point-min)) (search-forward "In root")
      (call-interactively (key-binding (kbd "w")))
      (should (equal "/srv/alpha" (car kill-ring))))))

;;;; Nested subagent and delegated attention

(ert-deftest t3-shell-sidebar-child-inputs-title-follows-stock ()
  ;; Stock childThreadInputsTitle: kind by lineage (side chat, subagent, mixed), need by request.
  (let ((sub (lambda (kind) `((pendingRuntimeRequest . ((kind . ,kind))) (lineage . ((relationshipToParent . "subagent"))))))
        (side (lambda (kind) `((pendingRuntimeRequest . ((kind . ,kind))) (lineage . ((sideChat . t)))))))
    (should (equal "Subagent needs approval" (t3-shell-child-inputs-title (list (funcall sub "command")))))
    (should (equal "Subagent needs input" (t3-shell-child-inputs-title (list (funcall sub "user_input")))))
    (should (equal "Side chat needs approval" (t3-shell-child-inputs-title (list (funcall side "file_change")))))
    (should (equal "Side chat needs input" (t3-shell-child-inputs-title (list (funcall side "user_input")))))
    (should (equal "2 subagents need you" (t3-shell-child-inputs-title (list (funcall sub "command") (funcall sub "user_input")))))
    (should (equal "2 side chats need approval" (t3-shell-child-inputs-title (list (funcall side "command") (funcall side "command")))))
    (should (equal "2 threads need input" (t3-shell-child-inputs-title (list (funcall side "user_input") (funcall sub "user_input")))))))

(ert-deftest t3-shell-sidebar-nested-subagents-sit-under-their-root ()
  ;; T3's delegate_task chain: parent > Child A > Child B, whose approval the helper rolls up.
  (let ((running '(activityRunStatus "running" status "running")))
    (t3-shell-sidebar-unit--with-rows
        (list (t3-shell-sidebar-unit--row "p" "Parent" 'attention "approval")
              (t3-shell-sidebar-unit--row "a" "Child A" 'attention "approval" 'creationSource "mcp"
                                          'lineage '((parentThreadId . "p") (relationshipToParent . "subagent")))
              (apply #'t3-shell-sidebar-unit--row "b" "Child B" 'attention "approval" 'creationSource "mcp"
                     'pendingRuntimeRequest '((kind . "command") (blocking . t))
                     'lineage '((parentThreadId . "a") (relationshipToParent . "subagent")) running)
              (t3-shell-sidebar-unit--row "o" "Other"))
      (t3-shell-sidebar-render)
      (should-not (string-search "Child A" (buffer-string)))
      (search-forward "Parent")
      (call-interactively (key-binding (kbd "<tab>")))
      (should (string-search "Child A" (buffer-string)))
      (should-not (string-search "Child B" (buffer-string)))
      (search-forward "Child A")
      (t3-shell-sidebar-toggle-group)
      (t3-shell-sidebar-render)
      (let ((lines (t3-shell-sidebar-unit--lines))
            (text (buffer-string)))
        ;; Stock wording by lineage, not "A side chat needs approval".
        (should-not (string-search "side chat" text))
        (should (= 2 (1- (length (split-string text "Subagent needs approval")))))
        ;; Children follow their parent, indented a level deeper each.
        (let ((p (seq-position lines "Parent" (lambda (s l) (string-search l s))))
              (a (seq-position lines "Child A" (lambda (s l) (string-search l s))))
              (b (seq-position lines "Child B" (lambda (s l) (string-search l s))))
              (o (seq-position lines "Other" (lambda (s l) (string-search l s)))))
          (should (< p a b))
          (should (< (string-search "Child A" (nth a lines)) (string-search "Child B" (nth b lines))))
          ;; The next inbox thread follows the whole family.
          (should (< b o)))
        ;; Stock lists only the parent, so the family needs you once.
        (should (string-search "1 need you" header-line-format))
        (should (= 1 (t3-shell-sidebar-need-you-count)))))))

(ert-deftest t3-shell-sidebar-nested-question-does-not-flag-or-count ()
  ;; A grandchild's ordinary question goes to its coordinator: no parent flag, no count, and the
  ;; grandchild stays with its family on the parent's shelf.
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "p" "Parent" 'shelf "working" 'activityRunStatus "running")
            (t3-shell-sidebar-unit--row "a" "Child QA" 'shelf "working" 'creationSource "mcp"
                                        'lineage '((parentThreadId . "p") (relationshipToParent . "subagent")))
            (t3-shell-sidebar-unit--row "b" "Child QB" 'attention "user_input" 'creationSource "mcp" 'activityRunStatus "running"
                                        'pendingRuntimeRequest '((kind . "user_input") (blocking . t))
                                        'lineage '((parentThreadId . "a") (relationshipToParent . "subagent"))))
    (t3-shell-sidebar-render)
    (should (= 0 (t3-shell-sidebar-need-you-count)))
    (should-not (string-search "need you" header-line-format))
    ;; Stock counts the family once on the Working shelf.
    (should (string-search "1 working" header-line-format))
    (should-not (string-search "Needs input" (buffer-string)))
    (should (eq 'working (t3-shell-sidebar-section (t3-shell-row env "p"))))
    ;; The parent's thread view lists the grandchild's question, as stock's "Subagent needs input".
    (should (equal '("b") (mapcar (lambda (e) (alist-get 'id (cdr e))) (t3-shell-child-inputs env "p"))))
    (should (equal "Subagent needs input" (t3-shell-child-inputs-title (mapcar #'cdr (t3-shell-child-inputs env "p")))))))

(ert-deftest t3-shell-sidebar-provider-native-subagent-does-not-count ()
  ;; Claude's own Agent tool children ask on their parent (stock isProviderNativeSubagentThread).
  (let ((row (t3-shell-sidebar-unit--row "b" "Native" 'creationSource "provider" 'activityRunStatus "running"
                                         'pendingRuntimeRequest '((kind . "command"))
                                         'lineage '((parentThreadId . "a") (relationshipToParent . "subagent")))))
    (should-not (t3-shell-child-request row))
    (should (equal "approval" (t3-shell-child-request (cons '(creationSource . "mcp") row))))
    ;; A subagent whose run ended no longer counts.
    (should-not (t3-shell-child-request `((creationSource . "mcp") (activityRunStatus) ,@row)))))

(ert-deftest t3-shell-sidebar-stale-page-cannot-replace-new-scope ()
  (t3-shell-sidebar-unit--with-rows nil
    (let (replies)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env _method _params cb) (push cb replies))))
        (setq t3-shell-sidebar--scope '(("unit" . "old")))
        (t3-shell-sidebar--fetch-older)
        (setq t3-shell-sidebar--scope '(("unit" . "new")))
        (t3-shell-sidebar--fetch-older)
        (t3-shell-sidebar-load-older)
        (funcall (nth 0 replies) '((threads . [((id . "new-page") (projectId . "new"))])) nil)
        (funcall (nth 1 replies) '((threads . [((id . "first-page") (projectId . "new"))])) nil)
        (funcall (nth 2 replies) '((threads . [((id . "old-scope") (projectId . "old"))])) nil)
        (should (equal '("new-page")
                       (mapcar (lambda (e) (alist-get 'id (cdr e))) (t3-shell-sidebar--entries))))))))

(defmacro t3-shell-sidebar-unit--with-two (main peer &rest body)
  "Run BODY with servers `main' (env id m) holding MAIN rows and `peer' (env id q) holding PEER rows."
  (declare (indent 2))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell--sessions nil)
          (t3-shell-rows-changed-hook nil)
          (main (t3-shell-env--make :url "main" :name "main" :id "m" :state 'connected))
          (peer (t3-shell-env--make :url "peer" :name "peer" :id "q" :state 'connected)))
     (puthash "main" main t3-shell--environments)
     (puthash "peer" peer t3-shell--environments)
     (puthash "main" '(((id . "p1") (title . "alpha"))) t3-shell--projects)
     (puthash "peer" '(((id . "p1") (title . "beta"))) t3-shell--projects)
     (t3-shell--apply-rows main ,main)
     (t3-shell--apply-rows peer ,peer)
     (with-temp-buffer
       (t3-shell-sidebar-mode)
       ;; Every row is drawn, unless a test folds something.
       (setq t3-shell-sidebar--folded nil)
       ,@body)))

(ert-deftest t3-shell-sidebar-hides-moved-copies-only-when-the-destination-is-listed ()
  (t3-shell-sidebar-unit--with-two
      (list (t3-shell-sidebar-unit--row "source" "Old copy" 'handoff '((state . "departed") (environmentId . "q") (threadId . "dest")))
            (t3-shell-sidebar-unit--row "dest" "Same ID on source"))
      (list (t3-shell-sidebar-unit--row "dest" "Continuation" 'shelf "settled"))
    (t3-shell-sidebar-render)
    (should (string-search "Continuation" (buffer-string)))
    (should (string-search "Same ID on source" (buffer-string)))
    (should-not (string-search "Old copy" (buffer-string)))
    (setq t3-shell-sidebar--scope '(("main" . "p1")))
    (t3-shell-sidebar-render)
    (should (string-search "Old copy" (buffer-string)))
    (setq t3-shell-sidebar--scope nil)
    (setf (t3-shell-env-state peer) 'disconnected)
    (t3-shell-sidebar-render)
    (should (string-search "Old copy" (buffer-string)))))

(ert-deftest t3-shell-sidebar-missing-parent-does-not-inflate-settled-or-hide-a-delegation ()
  (t3-shell-sidebar-unit--with-two
      (list (t3-shell-sidebar-unit--row "a" "Standalone" 'shelf "settled")
            (t3-shell-sidebar-unit--row "b" "Orphan" 'shelf "settled"
                                        'lineage '((relationshipToParent . "subagent") (parentThreadId . "missing")))
            (t3-shell-sidebar-unit--row "c" "Nested" 'shelf "settled" 'lineage '((sideChat . t) (parentThreadId . "b")))
            (t3-shell-sidebar-unit--row "d" "Step" 'shelf "settled" 'lineage '((workflowStep . t))))
      (list (t3-shell-sidebar-unit--row "remote" "Delegated" 'shelf "settled"
                                        'delegatedFrom '((environmentId . "m") (threadId . "unavailable"))))
    (t3-shell-sidebar-render)
    (should (string-search "Settled · 2" (buffer-string)))
    (should (string-search "Delegated" (buffer-string)))
    (should-not (string-match-p "Orphan\\|Nested\\|Step" (buffer-string)))
    ;; Explicit search remains a path to a child whose parent isn't loaded.
    (t3-shell-sidebar-filter "name:Orphan")
    (should (string-search "Orphan" (buffer-string)))
    (setq t3-shell-sidebar--older (list (cons main (t3-shell-sidebar-unit--row "missing" "Ancestor" 'shelf "settled"))))
    (t3-shell-sidebar-filter "")
    (should (string-search "Settled · 3" (buffer-string)))
    (should-not (string-search "Orphan" (buffer-string)))
    (goto-char (point-min)) (search-forward "Ancestor")
    (call-interactively (key-binding (kbd "TAB")))
    (should (string-search "Orphan" (buffer-string)))
    (should-not (string-search "Nested" (buffer-string)))))

(ert-deftest t3-shell-sidebar-inbox-groups-fold-independently-of-sections ()
  (t3-shell-sidebar-unit--with-two
      (list (t3-shell-sidebar-unit--row "p" "Pinned one" 'shelf "pinned" 'group '((id . "g") (name . "Review")))
            (t3-shell-sidebar-unit--row "a" "Ungrouped")
            (t3-shell-sidebar-unit--row "b" "Attention" 'attention "approval"))
      (list (t3-shell-sidebar-unit--row "q" "Running member" 'shelf "working" 'group '((id . "g") (name . "Review")))
            (t3-shell-sidebar-unit--row "s" "Settled member" 'shelf "settled" 'group '((id . "g") (name . "Review"))))
    (t3-shell-sidebar-render)
    (should-not (string-search "Working ·" (buffer-string)))
    (search-forward "Review · 2")
    (t3-shell-sidebar-toggle-group)
    (should (string-search "Review" (thing-at-point 'line)))
    (should-not (string-search "Running member" (buffer-string)))
    (t3-shell-sidebar-toggle-group)
    (should (search-forward "Running member" nil t))
    (should (< (point) (save-excursion (search-forward "Ungrouped"))))
    (should-not (string-search "Settled member" (buffer-string)))
    (search-forward "Review · 1")
    (t3-shell-sidebar-toggle-group)
    (should (string-search "Settled member" (buffer-string)))
    (t3-shell-sidebar-cycle-all)
    (t3-shell-sidebar-cycle-all)
    (should (string-search "Running member" (buffer-string)))
    (should (string-search "Settled member" (buffer-string)))))

(ert-deftest t3-shell-sidebar-disabled-working-keeps-runs-in-inbox ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "r" "Run" 'activityRunStatus "running"))
    (let ((t3-shell-working-shelf nil))
      (t3-shell-sidebar-render)
      (should (string-match-p "\\`◔ Run +Working$" (buffer-string)))
      (should-not (string-search "Working ·" (buffer-string))))))

(ert-deftest t3-shell-sidebar-group-change-carries-preconditions ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "One" 'canGroup t 'group '((id . "A") (name . "Same")))
            (t3-shell-sidebar-unit--row "b" "Two" 'canGroup t))
    (setq t3-shell-sidebar--marks '(("unit" . "a") ("unit" . "b")))
    (let* ((new '((id . "B") (name . "Same")))
           (calls (t3-shell-sidebar-unit--calls
                   (t3-shell-sidebar--set-thread-group (t3-shell-sidebar--targets) new))))
      (should (equal new (alist-get 'group (nth 2 (assoc "b" calls)))))
      (should (eq :null (alist-get 'expectedGroup (nth 2 (assoc "b" calls)))))
      (should (equal "A" (t3-shell-get (nth 2 (assoc "a" calls)) 'expectedGroup 'id))))))

(ert-deftest t3-shell-sidebar-settled-paginates-roots-and-keeps-marks ()
  (t3-shell-sidebar-unit--with-rows
      (cl-loop for i from 1 to 38 collect
               (t3-shell-sidebar-unit--row (format "%02d" i) (format "Thread %02d" i)
                                           'shelf "settled" 'settledAt "2026-12-01T00:00:00Z"))
    (t3-shell-sidebar-render)
    (should (= 10 (length (t3-shell-sidebar--row-starts))))
    (should (string-search "Settled · 38" (buffer-string)))
    (search-forward "Thread 09")
    (t3-shell-sidebar-mark)
    (t3-shell-sidebar-next-row)
    (should (looking-at-p " *Show 25 more"))
    (t3-shell-sidebar-activate)
    (should (= 35 (length (t3-shell-sidebar--row-starts))))
    (should (string-search "Show 3 more" (buffer-string)))
    (t3-shell-sidebar-load-older)
    (should (= 38 (length (t3-shell-sidebar--row-starts))))
    (should (equal '("09") (mapcar (lambda (entry) (alist-get 'id (cdr entry))) (t3-shell-sidebar--targets))))
    (should-not (string-search "Show " (buffer-string)))))

(ert-deftest t3-shell-sidebar-pages-merge-after-reversed-replies ()
  (t3-shell-sidebar-unit--with-two nil nil
    (let (replies)
      (dolist (env (list main peer))
        (puthash env '((before . "2026-12-01T00:00:00Z") (counts . (((projectId . "p1") (count . 1)))))
                 t3-shell--older-settled))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (env _method params fn)
                   (should-not (assq 'projectId params))
                   (push (cons env fn) replies))))
        (t3-shell-sidebar-render)
        (should (string-search "Settled · 2" (buffer-string)))
        (funcall (alist-get peer replies) `((threads . (,(t3-shell-sidebar-unit--row "b" "Newer" 'shelf "settled" 'settledAt "2026-11-02T00:00:00Z")))) nil)
        (funcall (alist-get main replies) `((threads . (,(t3-shell-sidebar-unit--row "a" "Older" 'shelf "settled" 'settledAt "2026-11-01T00:00:00Z")))) nil)
        (should (< (string-search "Newer" (buffer-string)) (string-search "Older" (buffer-string))))
        (should-not t3-shell-sidebar--more)))))

(ert-deftest t3-shell-sidebar-counts-unloaded-once-in-each-scope ()
  (t3-shell-sidebar-unit--with-two
      (list (t3-shell-sidebar-unit--row "a" "Recent" 'shelf "settled")
            (t3-shell-sidebar-unit--row "s" "Child" 'shelf "settled" 'lineage '((parentThreadId . "a") (sideChat . t))))
      nil
    (puthash main '((counts . (((projectId . "p1") (count . 40)) ((projectId . "p2") (count . 4))))) t3-shell--older-settled)
    (puthash peer '((counts . (((projectId . "p1") (count . 20))))) t3-shell--older-settled)
    (setq t3-shell-sidebar--older (list (cons main (t3-shell-sidebar-unit--row "old" "Prior" 'shelf "settled"))))
    (t3-shell-sidebar-render)
    (should (string-search "Settled · 65" (buffer-string)))
    (setq t3-shell-sidebar--scope '(("main" . "p1")))
    (t3-shell-sidebar-render)
    (should (string-search "Settled · 41" (buffer-string)))
    (t3-shell-sidebar-filter "Recent")
    (should (string-match-p "^Settled · 1$" (buffer-string)))
    (setq t3-shell-sidebar--scope '(("peer" . "p1")))
    (t3-shell-sidebar-filter "")
    (should (string-search "Settled · 20" (buffer-string)))))

(ert-deftest t3-shell-sidebar-settled-interleaves-servers-and-pages ()
  (t3-shell-sidebar-unit--with-two
      (list (t3-shell-sidebar-unit--row "z" "First host" 'shelf "settled" 'settledAt "2026-10-02T00:00:00.001Z")
            (t3-shell-sidebar-unit--row "l" "Last" 'shelf "settled" 'settledAt "2026-10-01T00:00:00Z"))
      (list (t3-shell-sidebar-unit--row "n" "Newest" 'shelf "settled" 'settledAt "2026-10-02T00:00:00.002Z")
            (t3-shell-sidebar-unit--row "a" "Same time" 'shelf "settled" 'settledAt "2026-10-02T00:00:00.001Z"))
    (setq t3-shell-sidebar--older
          (list (cons peer (t3-shell-sidebar-unit--row "o" "Older" 'shelf "settled"
                                                     'latestUserMessageAt "2026-10-01T01:00:00Z"
                                                     'latestRunCompletedAt "2026-10-02T00:00:00Z"))))
    (t3-shell-sidebar-render)
    (should (equal '("n" "a" "z" "o" "l")
                   (mapcar (lambda (p) (alist-get 'id (cdr (get-text-property p 't3-shell-sidebar-row))))
                           (t3-shell-sidebar--row-starts))))))

(defun t3-shell-sidebar-unit--task (request &rest fields)
  "A peer row delegated from main's thread P, asking REQUEST (a pendingRuntimeRequest or nil)."
  (apply #'t3-shell-sidebar-unit--row "t" "Peer task"
         (append fields (list 'activityRunStatus "running" 'status "running"
                              'pendingRuntimeRequest request
                              'attention (and request (if (equal (alist-get 'kind request) "user_input") "user_input" "approval"))
                              'delegatedFrom '((environmentId . "m") (threadId . "p") (title . "Parent"))))))

(ert-deftest t3-shell-sidebar-delegated-approval-flags-its-delegator ()
  (t3-shell-sidebar-unit--with-two
      (list (t3-shell-sidebar-unit--row "r" "Root")
            (t3-shell-sidebar-unit--row "p" "Parent" 'creationSource "mcp" 'shelf "working"
                                        'lineage '((parentThreadId . "r") (relationshipToParent . "subagent"))))
      (list (t3-shell-sidebar-unit--task '((kind . "command") (blocking . t))))
    ;; The task's approval flags its delegator and climbs the delegator's subagent chain.
    (should (equal "approval" (alist-get 'attention (t3-shell-row main "p"))))
    (should (equal "approval" (alist-get 'attention (t3-shell-row main "r"))))
    (should (equal '(main "p" "Parent")
                   (pcase (t3-shell-row-delegator peer (t3-shell-row peer "t"))
                     (`(,env ,id ,title) (list (and (eq env main) 'main) id title)))))
    (t3-shell-sidebar-render)
    (dolist (title '("Root" "Parent"))
      (search-forward title)
      (t3-shell-sidebar-toggle-group))
    (let ((lines (t3-shell-sidebar-unit--lines)))
      ;; The task sits under its delegator in the root's section; the family needs you once.
      (let ((r (seq-position lines "Root" (lambda (s l) (string-search l s))))
            (p (seq-position lines "Parent" (lambda (s l) (string-search l s))))
            (q (seq-position lines "Peer task" (lambda (s l) (string-search l s)))))
        (should (< r p q)))
      (should (string-search "Subagent needs approval" (buffer-string)))
      (should (string-search "1 need you" header-line-format)))
    ;; The task settles on the peer: the flag goes with the next refresh.
    (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--task nil)))
    (should-not (alist-get 'attention (t3-shell-row main "p")))
    (should-not (alist-get 'attention (t3-shell-row main "r")))
    ;; The peer disconnects: nothing flags main.
    (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--task '((kind . "command")))))
    (should (alist-get 'attention (t3-shell-row main "p")))
    (setf (t3-shell-env-state peer) 'disconnected)
    (t3-shell--on-state peer)
    (should-not (alist-get 'attention (t3-shell-row main "p")))))

(ert-deftest t3-shell-sidebar-delegated-questions-follow-stock ()
  (let ((question '((kind . "user_input") (blocking . t))))
    ;; An ordinary question goes to the coordinator; a user-only one flags the delegator.
    (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "p" "Parent"))
        (list (t3-shell-sidebar-unit--task question))
      (should-not (alist-get 'attention (t3-shell-row main "p")))
      (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--task (cons '(userOnly . t) question))))
      (should (equal "user_input" (alist-get 'attention (t3-shell-row main "p"))))
      ;; A subagent of the task asks for approval: the helper's roll-up on the task flags main too.
      (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--task nil 'attention "approval")))
      (should (equal "approval" (alist-get 'attention (t3-shell-row main "p"))))
      ;; A task delegated within one environment, or whose run ended, flags nothing across.
      (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--task '((kind . "command")) 'activityRunStatus nil)))
      (should-not (alist-get 'attention (t3-shell-row main "p"))))
    (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "p" "Parent"))
        (list (t3-shell-sidebar-unit--row "t" "Same env" 'activityRunStatus "running" 'pendingRuntimeRequest '((kind . "command"))
                                          'delegatedFrom '((environmentId . "q") (threadId . "p") (title . "Parent"))))
      (should-not (alist-get 'attention (t3-shell-row main "p"))))))

(ert-deftest t3-shell-sidebar-open-parent-follows-the-delegator ()
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "p" "Parent"))
      (list (t3-shell-sidebar-unit--task nil))
    (t3-shell-sidebar-render)
    (let (opened)
      (cl-letf (((symbol-function 't3-shell-sidebar--open-entry) (lambda (entry) (setq opened entry))))
        (goto-char (point-min)) (search-forward "Parent")
        (t3-shell-sidebar-toggle-group)
        (search-forward "Peer task")
        (call-interactively (key-binding (kbd "^"))))
      (should (eq main (car opened)))
      (should (equal "p" (alist-get 'id (cdr opened)))))))

(ert-deftest t3-shell-sidebar-delegation-chains-settle-across-hops ()
  ;; main P delegates T to the peer; T delegates U back to main; U asks approval: T and P flag.
  (t3-shell-sidebar-unit--with-two
      (list (t3-shell-sidebar-unit--row "p" "Parent")
            (t3-shell-sidebar-unit--row "u" "Back task" 'activityRunStatus "running" 'attention "approval"
                                        'pendingRuntimeRequest '((kind . "command"))
                                        'delegatedFrom '((environmentId . "q") (threadId . "t") (title . "Peer task"))))
      (list (t3-shell-sidebar-unit--task nil))
    (should (equal "approval" (alist-get 'attention (t3-shell-row peer "t"))))
    (should (equal "approval" (alist-get 'attention (t3-shell-row main "p"))))
    ;; U settles: both flags go.
    (t3-shell--apply-rows main (list (t3-shell-sidebar-unit--row "p" "Parent")
                                     (t3-shell-sidebar-unit--row "u" "Back task"
                                                                 'delegatedFrom '((environmentId . "q") (threadId . "t") (title . "Peer task")))))
    (should-not (alist-get 'attention (t3-shell-row peer "t")))
    (should-not (alist-get 'attention (t3-shell-row main "p")))))

(ert-deftest t3-shell-sidebar-delegator-title-is-live ()
  ;; Stock DelegatedFromRow: the parent's title now, else the one it had at delegation.
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "p" "Renamed parent"))
      (list (t3-shell-sidebar-unit--task nil))
    (should (equal "Renamed parent" (nth 2 (t3-shell-row-delegator peer (t3-shell-row peer "t")))))
    (setf (t3-shell-env-state main) 'disconnected)
    (should (equal "Parent" (nth 2 (t3-shell-row-delegator peer (t3-shell-row peer "t")))))
    (should-not (car (t3-shell-row-delegator peer (t3-shell-row peer "t"))))))

(ert-deftest t3-shell-sidebar-own-async-question-keeps-the-last-message ()
  ;; A thread's own non-blocking question is not a child's: its detail stays its last message.
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Asks async" 'attention "user_input"
                                        'pendingRuntimeRequest '((kind . "user_input") (blocking . :false))
                                        'latestVisibleMessage '((text . "Which color?")))
            (t3-shell-sidebar-unit--row "f" "Flagged" 'attention "approval"))
    (should (equal "Which color?" (t3-shell-sidebar-detail (t3-shell-row env "a") env)))
    (should (equal "Subagent needs approval" (t3-shell-sidebar-detail (t3-shell-row env "f") env)))))

(ert-deftest t3-shell-sidebar-row-shows-its-pull-request ()
  ;; Stock's row badge: the newest linked pull request, never a dismissed stack link.
  (let ((row '((branch . "t3code/pr-7/pr-head")
               (pullRequests . [((number . 5) (source . "stack-dismissed") (linkedAt . "2026-11-25T03:00:00Z") (snapshot))
                                ((number . 6) (source . "prompt-link") (linkedAt . "2026-11-24T01:00:00Z") (snapshot))
                                ((number . 7) (source . "prompt-link") (linkedAt . "2026-11-24T02:00:00Z")
                                 (snapshot . ((updatedAt . "2026-11-24T02:30:00Z"))))]))))
    (cl-letf (((symbol-function 't3-shell-sidebar--project-label) (lambda (_env _row) "fixture")))
      (should (equal "fixture · t3code/pr-7/pr-head · #7" (t3-shell-sidebar--project-line nil row)))
      (should (equal "fixture · main" (t3-shell-sidebar--project-line nil '((branch . "main"))))))))

;;;; Child approvals answered from the parent (stock ChildThreadApprovals)

(defun t3-shell-sidebar-unit--child-projection (request-id kind prompt)
  `((thread . ((id . "t")))
    (runtimeRequests . [((id . ,request-id) (kind . ,kind) (status . "pending")
                         (responseCapability . ((type . "live"))))])
    (visibleTurnItems . [((item . ((type . "approval_request") (id . "i1") (requestId . ,request-id)
                                   (requestKind . ,kind) (prompt . ,prompt))))])))

(ert-deftest t3-shell-sidebar-child-approval-card-answers-the-child ()
  ;; A delegated task on the peer waits on approval: its parent's shell shows stock's card and
  ;; y answers the child's request on the child's server.
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "p" "Parent"))
      (list (t3-shell-sidebar-unit--task '((kind . "command") (id . "req1"))))
    (let* ((parent (t3-shell-session--make :env main :thread-id "p" :projection '((thread . ((id . "p"))))))
           (child (t3-shell-session--make :env peer :thread-id "t"
                                          :projection (t3-shell-sidebar-unit--child-projection "req1" "command" "touch delegated-file")))
           (t3-shell--sessions (list parent child))
           calls)
      (should (equal '("req1") (mapcar (lambda (a) (alist-get 'id (nth 2 a))) (t3-shell-child-approvals main "p"))))
      (let* ((blocks (t3-shell-ui-blocks (t3-shell-session-projection parent) nil))
             (card (cdr (seq-find (lambda (b) (string-prefix-p "child:" (car b))) blocks))))
        (should card)
        (should (string-search "Approval needed from Peer task" card))
        (should (string-search "touch delegated-file" card))
        (should (string-search "[ Allow (y) ]" card))
        (should (string-search "[ Open thread (o) ]" card))
        (should (eq 'child-permission (get-text-property 0 't3-shell-request-kind card)))
        (cl-letf (((symbol-function 't3-shell-thread-call)
                   (lambda (env id method params &rest _) (push (list env id method params) calls))))
          (call-interactively (lookup-key (get-text-property 0 'keymap card) (kbd "y"))))
        (should (equal `((,peer "t" "respond" ((requestId . "req1") (decision . "accept")))) calls)))
      ;; A question is answered in the child's own thread: no card.
      (setf (t3-shell-session-projection child)
            '((runtimeRequests . [((id . "q1") (kind . "user_input") (status . "pending"))])))
      (should-not (t3-shell-child-approvals main "p")))))

(ert-deftest t3-shell-sidebar-child-details-open-and-close-with-the-request ()
  ;; Stock subscribes to a waiting child's detail; T3 Shell opens it while a shown parent needs it.
  (let (requests)
    (cl-letf (((symbol-function 't3-shell-request)
               (lambda (env method params &rest _) (push (list (t3-shell-env-url env) method (alist-get 'threadId params)) requests)))
              ((symbol-function 't3-shell-session-live-p)
               (lambda (session) (equal "p" (t3-shell-session-thread-id session)))))
      (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "p" "Parent")) nil
        (let ((t3-shell--child-detail-sessions nil)
              (parent (t3-shell-make-session main "p")))
          (ignore parent)
          (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--task '((kind . "command") (id . "req1")))))
          (should (member '("peer" "open" "t") requests))
          (should (t3-shell-find-session peer "t"))
          (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--task nil)))
          (should (member '("peer" "close" "t") requests))
          (should-not (t3-shell-find-session peer "t")))))))

(ert-deftest t3-shell-sidebar-delegated-flag-shows-in-the-project-index ()
  ;; Stock's projectActivity reads the roll-up: the delegator's project shows Attention.
  (require 't3-shell-projects)
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "p" "Parent" 'projectActivity 1))
      (list (t3-shell-sidebar-unit--task '((kind . "command"))))
    (should (= 4 (alist-get 'projectActivity (t3-shell-row main "p"))))
    (should (= 4 (cdr (t3-shell-projects--thread-stats (list (cons main '((id . "p1"))))))))
    (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--task nil)))
    (should (= 1 (alist-get 'projectActivity (t3-shell-row main "p"))))))

(ert-deftest t3-shell-sidebar-dispatch-sends-project-id ()
  (let ((env (t3-shell-env--make :url "http://127.0.0.1:1" :name "local" :state 'connected :id "e1"))
        calls)
    (cl-letf (((symbol-function 't3-shell-read-checkout) (lambda (&rest _) (cons env "proj-42")))
              ((symbol-function 't3-shell-connected-environments) (lambda () (list env)))
              ((symbol-function 't3-shell-project-name) (lambda (_e id) id))
              ((symbol-function 't3-shell-request)
               (lambda (_e method params &optional cb _timeout)
                 (push (cons method params) calls)
                 (when cb (funcall cb nil nil)))))
      (with-temp-buffer
        (t3-shell-sidebar-mode)
        (t3-shell-sidebar-dispatch "hello")
        (let ((launch (cdr (assoc "launch" calls))))
          (should (equal "proj-42" (alist-get 'projectId launch)))
          (should (equal "hello" (alist-get 'text launch))))))))

(ert-deftest t3-shell-sidebar-peek-closes-only-owned-hidden-shell ()
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "t1" "One")
                                         (t3-shell-sidebar-unit--row "t2" "Two"))
      nil
    (let* ((open-buf (t3-shell--session-buffer (t3-shell-make-session main "t2")))
           (orig-close (symbol-function 't3-shell-close-session))
           closed)
      (t3-shell-sidebar-render)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-request) (lambda (&rest _) nil))
                    ((symbol-function 't3-shell-close-session)
                     (lambda (s)
                       (push (t3-shell-session-thread-id s) closed)
                       (funcall orig-close s))))
            ;; Peek t1 (not open beforehand): quit must kill hidden shell and close session.
            (goto-char (point-min))
            (search-forward "One")
            (let ((peek (t3-shell-sidebar-peek)))
              (should (t3-shell-find-session main "t1"))
              (with-current-buffer peek (t3-shell-sidebar-peek-quit))
              (should-not (t3-shell-find-session main "t1"))
              (should (member "t1" closed)))
            ;; Peek t2 (already open beforehand): quit must keep open-buf alive.
            (setq closed nil)
            (goto-char (point-min))
            (search-forward "Two")
            (let ((peek (t3-shell-sidebar-peek)))
              (with-current-buffer peek (t3-shell-sidebar-peek-quit))
              (should (buffer-live-p open-buf))
              (should-not (member "t2" closed))))
        (when (buffer-live-p open-buf) (kill-buffer open-buf))))))

(ert-deftest t3-shell-sidebar-delete-handles-bufferless-session ()
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "t1" "Child")) nil
    (let ((session (t3-shell-make-session main "t1"))
          calls)
      (ignore session)
      (t3-shell-sidebar-render)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                ((symbol-function 't3-shell-thread-call)
                 (lambda (_e id method params cb)
                   (push (list id method params) calls)
                   (when cb (funcall cb nil nil)))))
        (goto-char (point-min))
        (search-forward "Child")
        (t3-shell-sidebar-delete)
        (should (assoc "t1" calls))))))

(ert-deftest t3-shell-sidebar-bulk-undo-spans-multiple-servers ()
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "t1" "MainOne"))
      (list (t3-shell-sidebar-unit--row "t2" "PeerTwo"))
    (let (undone-envs)
      (t3-shell-sidebar-render)
      (cl-letf (((symbol-function 't3-shell-thread-call)
                 (lambda (_e _id _m _p cb) (when cb (funcall cb nil nil))))
                ((symbol-function 't3-shell-request)
                 (lambda (env method _p &optional cb _t)
                   (when (equal method "thread-undo")
                     (push env undone-envs)
                     (when cb (funcall cb '((action . "settle") (count . 1) (undone . 1) (failures)) nil))))))
        (goto-char (point-min)) (search-forward "MainOne") (t3-shell-sidebar-mark)
        (goto-char (point-min)) (search-forward "PeerTwo") (t3-shell-sidebar-mark)
        (t3-shell-sidebar-settle)
        (t3-shell-sidebar-undo)
        (should (memq main undone-envs))
        (should (memq peer undone-envs))))))

(ert-deftest t3-shell-sidebar-search-keeps-duplicate-labels ()
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "t1" "Same")
                                         (t3-shell-sidebar-unit--row "t2" "Same"))
      nil
    (let (offered opened)
      (t3-shell-sidebar-render)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (env _method _params callback &rest _)
                   (funcall callback
                            (when (eq env main)
                              '((titleIds . [])
                                (threads . [((id . "t1") (title . "Same") (projectId . "p1"))
                                            ((id . "t2") (title . "Same") (projectId . "p1"))])
                                (matches . [((threadId . "t1") (projectId . "p1") (snippet . "hit") (messageId . "m1"))
                                            ((threadId . "t2") (projectId . "p1") (snippet . "hit") (messageId . "m2"))])))
                            nil)))
                ((symbol-function 'completing-read)
                 (lambda (_p table &rest _)
                   (setq offered (all-completions "" table))
                   (nth 1 offered)))
                ((symbol-function 't3-shell-recall-open)
                 (lambda (_env id msg _q) (setq opened (list id msg)))))
        (t3-shell-sidebar-search "hit")
        (should (= 2 (length offered)))
        (should (equal '("t2" "m2") opened))))))

(ert-deftest t3-shell-sidebar-mode-line-caches-until-rows-change ()
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "t1" "Needs" 'attention "approval"))
      nil
    (let ((t3-shell-sidebar--mode-line-cache nil)
          (count-calls 0)
          (orig-count (symbol-function 't3-shell-sidebar-need-you-count)))
      (cl-letf (((symbol-function 't3-shell-sidebar-need-you-count)
                 (lambda () (cl-incf count-calls) (funcall orig-count))))
        (let ((first (t3-shell-sidebar--mode-line-text))
              (second (t3-shell-sidebar--mode-line-text)))
          (should (equal " T3: 1 need you" (substring-no-properties first)))
          (should (equal first second))
          (should (= 1 count-calls)))
        (t3-shell--apply-rows main (list (t3-shell-sidebar-unit--row "t1" "Done")))
        (should (equal "" (t3-shell-sidebar--mode-line-text)))
        (should (= 2 count-calls))))))

(ert-deftest t3-shell-sidebar-working-heading-keeps-the-window-background ()
  (require 'ansi-color)
  ;; Batch frames lack theme colors.  Reproduce a theme with solid ANSI swatches.
  (let ((face (t3-shell-sidebar--section-face 'working))
        (blue-fg (face-attribute 'ansi-color-blue :foreground))
        (blue-bg (face-attribute 'ansi-color-blue :background))
        (link-fg (face-attribute 'link :foreground)))
    (unwind-protect
        (progn
          (set-face-attribute 'ansi-color-blue nil :foreground "blue" :background "blue")
          (set-face-attribute 'link nil :foreground "blue")
          (should (face-foreground face nil t))
          (should-not (face-background face nil t)))
      (set-face-attribute 'ansi-color-blue nil :foreground blue-fg :background blue-bg)
      (set-face-attribute 'link nil :foreground link-fg))))

(ert-deftest t3-shell-sidebar-backtab-cycles-visible-groups ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "p" "Kept" 'shelf "pinned")
            (t3-shell-sidebar-unit--row "a" "First thread" 'shelf "snoozed")
            (t3-shell-sidebar-unit--row "b" "Second thread" 'shelf "settled"))
    (setq t3-shell-sidebar--folded '(snoozed))
    (t3-shell-sidebar-render)
    (search-forward "Second thread")
    (let ((cycle (key-binding (kbd "<backtab>"))))
      (call-interactively cycle)
      (should (looking-at "Settled"))
      (should-not (string-search "thread" (buffer-string)))
      ;; Threads without a heading stay.
      (should (string-search "Kept" (buffer-string)))
      (t3-shell-sidebar-toggle-view)
      (should (string-search "First thread" (buffer-string)))
      (call-interactively cycle)
      (should-not (string-search "thread" (buffer-string)))
      (t3-shell-sidebar-toggle-view)
      (should-not (string-search "thread" (buffer-string)))
      ;; Also from a row under no heading.
      (t3-shell-sidebar-unit--first-row)
      (call-interactively cycle)
      (should (string-search "First thread" (buffer-string)))
      (should (string-search "Second thread" (buffer-string))))))

(ert-deftest t3-shell-sidebar-tab-keeps-point-on-the-same-header ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Parked" 'shelf "settled")
            (t3-shell-sidebar-unit--row "b" "Complete"))
    (t3-shell-sidebar-render)
    (search-forward "Settled")
    (dotimes (_ 2)
      (t3-shell-sidebar-toggle-group)
      (should (eq 'settled (get-text-property (point) 't3-shell-sidebar-group))))
    (should-not (member 'settled t3-shell-sidebar--folded))
    ;; The Inbox has no heading: TAB says so and stays.
    (search-backward "Complete")
    (let ((point (point)))
      (should (equal '(user-error "Nothing to fold here") (should-error (t3-shell-sidebar-toggle-group))))
      (should (= point (point))))))

;; j/k used to hop between thread rows only, so a folded section (a header with no
;; rows) was unreachable and, with one other row, the cursor looked stuck.
(ert-deftest t3-shell-sidebar-row-motion-reaches-folded-section-headers ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Active")
            (t3-shell-sidebar-unit--row "b" "Later" 'shelf "snoozed")
            (t3-shell-sidebar-unit--row "c" "Parked" 'shelf "settled"))
    (setq t3-shell-sidebar--folded '(snoozed settled))
    (t3-shell-sidebar-render)
    (goto-char (point-min))
    (let ((line (lambda () (buffer-substring-no-properties (line-beginning-position) (line-end-position)))))
      (t3-shell-sidebar-next-row)
      (should (equal "Snoozed · 1 ⋯" (funcall line)))
      (t3-shell-sidebar-next-row)
      (should (equal "Settled · 1 ⋯" (funcall line)))
      ;; Backwards reaches them too, and TAB unfolds the section from its header.
      (t3-shell-sidebar-previous-row 2)
      (should (string-search "Active" (funcall line)))
      (t3-shell-sidebar-next-row 2)
      (t3-shell-sidebar-toggle-group)
      (should (string-search "Parked" (buffer-string)))
      (should-not (string-search "Later" (buffer-string))))))

;; As stock lists them: the pinned threads first, marked with a pin and under no heading, then
;; the active ones; Snoozed and Settled are closed until you open them.
(ert-deftest t3-shell-sidebar-opens-as-stock-lists-threads ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Kept" 'shelf "pinned")
            (t3-shell-sidebar-unit--row "b" "Active")
            (t3-shell-sidebar-unit--row "r" "Runs" 'shelf "working" 'activityRunStatus "running")
            (t3-shell-sidebar-unit--row "c" "Later" 'shelf "snoozed")
            (t3-shell-sidebar-unit--row "d" "Parked" 'shelf "settled"))
    (t3-shell-sidebar-mode)
    (t3-shell-sidebar-render)
    (should (string-match-p (concat "\\`✓ Kept +⚲ [0-9]+m\n  alpha\n✓ Active +[0-9]+m\n  alpha\n\n"
                                    "Working · 1\n◔ Runs +Working\n  alpha\n\nSnoozed · 1 ⋯\n\nSettled · 1 ⋯\n+\\'")
                            (buffer-string)))
    ;; A filter shows what it matches there too, and folds nothing.
    (t3-shell-sidebar-filter "parked")
    (should (string-match-p "\\`Settled · 1\n✓ Parked" (buffer-string)))
    (goto-char (point-min))
    (dolist (command (list #'t3-shell-sidebar-toggle-group #'t3-shell-sidebar-cycle-all))
      (should-error (funcall command) :type 'user-error))
    (t3-shell-sidebar-filter "")
    (should-not (string-search "Parked" (buffer-string)))
    ;; Folding never changes the setting itself.
    (t3-shell-sidebar-cycle-all)
    (t3-shell-sidebar-cycle-all)
    (should (string-search "Parked" (buffer-string)))
    (should (equal '(snoozed settled) t3-shell-sidebar-folded-sections))))

;;;; Hosts that are not Ready while another server is connected

(defmacro t3-shell-sidebar-unit--with-offline-peer (&rest body)
  "Run BODY with `main' connected (one thread that needs you) and `peer' reconnecting."
  (declare (indent 0))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell--sessions nil) (t3-shell-servers nil)
          (t3-shell-rows-changed-hook nil) (t3-shell-client-state-functions nil)
          (t3-shell-sidebar--mode-line-cache nil)
          (main (t3-shell-env--make :url "https://main.example" :name "Main" :id "m" :state 'connected))
          (peer (t3-shell-env--make :url "https://peer.example" :name "Peer" :id "q" :state 'connected)))
     (puthash "https://main.example" main t3-shell--environments)
     (puthash "https://peer.example" peer t3-shell--environments)
     (t3-shell--apply-rows main (list (t3-shell-sidebar-unit--row "a" "Main asks" 'attention "approval")))
     (t3-shell--apply-rows peer (list (t3-shell-sidebar-unit--row "b" "Peer asks" 'attention "approval")))
     (setf (t3-shell-env-state peer) 'disconnected (t3-shell-env-wanted peer) t)
     ,@body))

(ert-deftest t3-shell-sidebar-lists-a-host-that-is-not-ready-while-another-is-connected ()
  (t3-shell-sidebar-unit--with-offline-peer
    (with-temp-buffer
      (t3-shell-sidebar-mode)
      (t3-shell-sidebar-render)
      (let ((lines (t3-shell-sidebar-unit--lines)))
        (should (string-match-p "Peer · Retrying" (car lines)))
        (should-not (seq-some (lambda (line) (string-search "Main ·" line)) lines)))
      (should (string-search "Main asks" (buffer-string)))
      (should (string-search "1 need you" header-line-format))
      (should (string-search "1 offline" header-line-format))
      ;; RET on the host row offers the same actions as the no-server view.
      (let (offered reconnected)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt choices &rest _) (setq offered choices) "Retry"))
                  ((symbol-function 't3-shell-reconnect-now) (lambda (env) (setq reconnected env))))
          (goto-char (point-min))
          (call-interactively (key-binding (kbd "RET"))))
        (should (member "Retry" offered))
        (should (eq reconnected peer)))
      ;; A scope on Main alone does not list Peer.
      (setq t3-shell-sidebar--scope '(("https://main.example" . "p1")))
      (t3-shell-sidebar-render)
      (should-not (string-search "Peer" (buffer-string)))
      (should-not (string-search "offline" header-line-format))
      ;; Every host Ready: no host rows, no offline segment.
      (setq t3-shell-sidebar--scope nil)
      (setf (t3-shell-env-state peer) 'connected)
      (t3-shell-sidebar-render)
      (should-not (string-search "Retrying" (buffer-string)))
      (should-not (string-search "· Ready" (buffer-string)))
      (should (string-search "Peer asks" (buffer-string)))
      (should-not (string-search "offline" header-line-format))
      (should (string-search "2 need you" header-line-format))
      ;; No server connected: the existing view, unchanged.
      (setf (t3-shell-env-state peer) 'disconnected (t3-shell-env-state main) 'disconnected)
      (t3-shell-sidebar-render)
      (should (string-search "No connected server" (buffer-string)))
      (should (string-search "Connect or pair" (buffer-string))))))

(ert-deftest t3-shell-sidebar-mode-line-says-when-servers-are-offline ()
  (t3-shell-sidebar-unit--with-offline-peer
    (should (equal " T3: 1 need you · 1 offline" (substring-no-properties (t3-shell-sidebar--mode-line-text))))
    (t3-shell--apply-rows main (list (t3-shell-sidebar-unit--row "a" "Done")))
    (should (equal " T3: 1 offline" (substring-no-properties (t3-shell-sidebar--mode-line-text))))
    (unwind-protect
        (progn
          (t3-shell-sidebar-mode-line-mode 1)
          ;; Peer comes back without its rows changing: the count follows the state.
          (setf (t3-shell-env-state peer) 'connected)
          (run-hook-with-args 't3-shell-client-state-functions peer)
          (should (equal " T3: 1 need you" (substring-no-properties (t3-shell-sidebar--mode-line-text)))))
      (t3-shell-sidebar-mode-line-mode -1))))

;; A server left disconnected on purpose is listed in the sidebar, but no count nags about it.
(ert-deftest t3-shell-sidebar-counts-ignore-a-server-left-offline ()
  (t3-shell-sidebar-unit--with-offline-peer
    (setf (t3-shell-env-wanted peer) nil)
    (should (equal " T3: 1 need you" (substring-no-properties (t3-shell-sidebar--mode-line-text))))
    (with-temp-buffer
      (t3-shell-sidebar-mode)
      (t3-shell-sidebar-render)
      (should (string-search "Peer · Offline" (buffer-string)))
      (should-not (string-search "offline" header-line-format)))
    ;; Nor about a configured one that was never connected.
    (let ((t3-shell-servers '((:url "https://unused.example" :name "Unused"))) (t3-shell-sidebar--mode-line-cache nil))
      (should (equal " T3: 1 need you" (substring-no-properties (t3-shell-sidebar--mode-line-text))))
      (with-temp-buffer
        (t3-shell-sidebar-mode)
        (t3-shell-sidebar-render)
        (should (string-search "Unused · Offline" (buffer-string)))
        (should-not (string-search "offline" header-line-format))))
    ;; One that refused the credential is not off on purpose.
    (setf (t3-shell-env-auth-failed peer) t)
    (setq t3-shell-sidebar--mode-line-cache nil)
    (should (equal " T3: 1 need you · 1 offline" (substring-no-properties (t3-shell-sidebar--mode-line-text))))))

(ert-deftest t3-shell-sidebar-redraws-when-a-host-state-changes ()
  (t3-shell-sidebar-unit--with-offline-peer
    (let ((t3-shell-sidebar--buffer-name "*T3 fixture offline sidebar*") sidebar)
      (unwind-protect
          (save-window-excursion
            (setf (t3-shell-env-state peer) 'connected (t3-shell-env-handshake-in-flight peer) t)
            (t3-shell-sidebar)
            (setq sidebar (get-buffer t3-shell-sidebar--buffer-name))
            (with-current-buffer sidebar
              (should (string-search "Peer · Loading" (buffer-string)))
              (should (string-search "1 offline" header-line-format)))
            ;; The handshake finishes; no rows change, only the state hook runs.
            (setf (t3-shell-env-handshake-in-flight peer) nil)
            (run-hook-with-args 't3-shell-client-state-functions peer)
            (with-current-buffer sidebar
              (should-not (string-search "Loading" (buffer-string)))
              (should-not (string-search "offline" header-line-format))))
        (when (buffer-live-p sidebar) (kill-buffer sidebar))))))

(ert-deftest t3-shell-sidebar-jump-to-attention-skips-by-server-and-thread ()
  ;; The same thread id on another server is another thread: skipping the one in view keeps it.
  (t3-shell-sidebar-unit--with-two
      (list (t3-shell-sidebar-unit--row "w" "Waits here" 'attention "approval"))
      (list (t3-shell-sidebar-unit--row "w" "Waits there" 'attention "approval"))
    (let (opened)
      (cl-letf (((symbol-function 't3-shell-sidebar--open-entry)
                 (lambda (entry &rest _) (push (car entry) opened))))
        (with-temp-buffer
          (set-window-buffer (selected-window) (current-buffer))
          (setq-local t3-shell--session (t3-shell-session--make :env main :thread-id "w"))
          (t3-shell-sidebar-jump-to-attention)
          (setq-local t3-shell--session (t3-shell-session--make :env peer :thread-id "w"))
          (t3-shell-sidebar-jump-to-attention)
          (should (equal (list main peer) opened)))))))

(ert-deftest t3-shell-sidebar-jump-to-attention-passes-over-parked-unread ()
  ;; Unread threads on the Snoozed or Settled shelf are parked, not waiting.
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "s" "Snoozed unread" 'shelf "snoozed" 'unread t)
            (t3-shell-sidebar-unit--row "q" "Settled unread" 'shelf "settled" 'unread t)
            (t3-shell-sidebar-unit--row "r" "Read"))
    (cl-letf (((symbol-function 't3-shell-sidebar--open-entry) (lambda (&rest _) (ert-fail "Opened a parked thread"))))
      (should (equal "No thread needs you"
                     (cadr (should-error (t3-shell-sidebar-jump-to-attention) :type 'user-error)))))))

;;;; Redraws leave the windows alone

(defun t3-shell-sidebar-unit--many (n)
  (cl-loop for i below n collect (t3-shell-sidebar-unit--row (format "t%d" i) (format "Thread %d." i))))

(ert-deftest t3-shell-sidebar-redraw-keeps-every-window-in-place ()
  "A refresh, which runs on any row change, neither scrolls the list nor moves point off its column."
  (t3-shell-sidebar-unit--with-rows (t3-shell-sidebar-unit--many 60)
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (current-buffer))
      (t3-shell-sidebar-render)
      (let ((window (selected-window)) (list (current-buffer)))
        (goto-char (point-min))
        (search-forward "Thread 30.")
        (set-window-start window (save-excursion (forward-line -4) (point)) t)
        (set-window-point window (point))
        (let ((start (window-start window)) (point (point)))
          (t3-shell-sidebar--changed)
          (should (= start (window-start window)))
          (should (= point (window-point window)))
          ;; The usual case: the reader is in another window.
          (select-window (split-window))
          (switch-to-buffer "*scratch*")
          (with-current-buffer list (goto-char (point-min)))
          (t3-shell-sidebar--changed)
          (should (= start (window-start window)))
          (should (= point (window-point window))))))))

(ert-deftest t3-shell-sidebar-peek-keeps-the-reading-position ()
  "A streamed update leaves the peek where it is read; peeking another thread starts at its top."
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Alpha" 'latestVisibleMessage '((text . "One")))
            (t3-shell-sidebar-unit--row "b" "Beta" 'latestVisibleMessage '((text . "Two"))))
    (t3-shell-sidebar-render)
    (let (peek)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-open-thread) (lambda (&rest _) nil))
                    ((symbol-function 'display-buffer-in-side-window) (lambda (buffer &rest _) buffer)))
            (goto-char (point-min))
            (search-forward "Alpha")
            (setq peek (t3-shell-sidebar-peek))
            (with-current-buffer peek
              (goto-char (point-min))
              (search-forward "Last message")
              (let ((point (point)))
                (t3-shell-sidebar-peek-refresh)
                (should (= point (point)))))
            (search-forward "Beta")
            (t3-shell-sidebar-peek)
            (with-current-buffer peek (should (bobp))))
        (when peek (kill-buffer peek))))))

;;;; Row commands act on the row they asked about

(ert-deftest t3-shell-sidebar-peek-lets-go-of-a-shell-the-user-saw ()
  "A shell opened by the peek and then shown elsewhere is the user's: closing the peek keeps it."
  (t3-shell-sidebar-unit--with-two (list (t3-shell-sidebar-unit--row "t1" "One")
                                         (t3-shell-sidebar-unit--row "t2" "Two"))
      nil
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (current-buffer))
      (t3-shell-sidebar-render)
      (cl-letf (((symbol-function 't3-shell-request) (lambda (&rest _) nil))
                ((symbol-function 'display-buffer-in-side-window) (lambda (buffer &rest _) buffer)))
        (unwind-protect
            (let ((list (current-buffer)) shell)
              (search-forward "One")
              (t3-shell-sidebar-peek)
              ;; Shown by any route, here the sidebar's RET, then buried with a draft in it.
              (save-window-excursion
                (t3-shell-sidebar-activate)
                (setq shell (current-buffer))
                (goto-char (point-max))
                (insert "half a prompt"))
              (should-not (get-buffer-window shell t))
              (with-current-buffer list
                (goto-char (point-min))
                (search-forward "Two")
                (t3-shell-sidebar-peek))
              (should (buffer-live-p shell))
              ;; Never shown, but written to: also kept.
              (with-current-buffer (t3-shell-session-buffer (t3-shell-find-session main "t2"))
                (setq shell (current-buffer))
                (goto-char (point-max))
                (insert "another draft"))
              (with-current-buffer "*T3 Peek*" (t3-shell-sidebar-peek-quit))
              (should (buffer-live-p shell)))
          (when (get-buffer "*T3 Peek*") (kill-buffer "*T3 Peek*"))
          (mapc #'kill-buffer (t3-shell-buffers)))))))

(ert-deftest t3-shell-sidebar-prompting-commands-keep-their-row ()
  "Rename and find act on the row they named even when a refresh removes it meanwhile."
  (dolist (case '((t3-shell-sidebar-rename . "a") (t3-shell-sidebar-find . "a")))
    (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second"))
      (t3-shell-sidebar-render)
      (goto-char (point-min))
      (search-forward "First")
      (let (acted)
        (cl-letf (((symbol-function 'read-string)
                   (lambda (prompt &rest _)
                     (should (string-match-p "Title\\|Search this thread" prompt))
                     (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "b" "Second")))
                     (t3-shell-sidebar-render)
                     "words"))
                  ((symbol-function 't3-shell-thread-call) (lambda (_env id &rest _) (push id acted)))
                  ((symbol-function 't3-shell-request-sync)
                   (lambda (&rest _) '((matches ((threadId . "a") (messageId . "m")) ((threadId . "b") (messageId . "m"))))))
                  ((symbol-function 't3-shell-recall-open) (lambda (_env id &rest _) (push id acted))))
          (call-interactively (car case)))
        (should (equal (list (cdr case)) acted))))))

(ert-deftest t3-shell-sidebar-empty-choice-does-nothing ()
  "RET on an empty prompt, which default completion allows, is not an answer."
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "One" 'canGroup t 'canSnooze t 'group '((id . "g1") (name . "Batch"))))
    (t3-shell-sidebar-render)
    (goto-char (point-min))
    (search-forward "One")
    (let ((t3-shell-sidebar--scope (list (cons "unit" "p1") (cons "unit" "p2"))) sent)
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) ""))
                ((symbol-function 't3-shell-thread-call) (lambda (&rest args) (push args sent)))
                ((symbol-function 't3-shell-new) (lambda (&rest args) (push args sent)))
                ((symbol-function 't3-shell-request-sync) (lambda (&rest _) nil))
                ((symbol-function 't3-shell-recall--query)
                 (lambda (&rest _) (list (list (list :env env :thread "a" :title "One" :project "p1")))))
                ((symbol-function 't3-shell-recall-open) (lambda (&rest args) (push args sent))))
        (dolist (command (list #'t3-shell-sidebar-group-threads #'t3-shell-sidebar-group-menu #'t3-shell-sidebar-menu
                               #'t3-shell-sidebar-snooze
                               (lambda () (t3-shell-sidebar-search "query"))))
          (should (equal (list command "Nothing chosen")
                         (list command (cadr (should-error (funcall command) :type 'user-error))))))
        (should-not sent)))))

(ert-deftest t3-shell-sidebar-filter-prompt-edits-the-filter ()
  "The current filter is the text to edit, so emptying the prompt clears it."
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second"))
    (t3-shell-sidebar-filter "first")
    (cl-letf (((symbol-function 'read-string)
               (lambda (_prompt &optional initial history default &rest _)
                 (should (equal "first" initial))
                 (should (eq history 't3-shell-sidebar-filter-history))
                 (or default ""))))
      (call-interactively #'t3-shell-sidebar-filter))
    (should-not t3-shell-sidebar--filter)))

(ert-deftest t3-shell-sidebar-filter-shows-matching-children ()
  "A child the filter matches is listed even though its parent is collapsed."
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Needle parent")
            (t3-shell-sidebar-unit--row "b" "Needle child"
                                        'lineage '((parentThreadId . "a") (relationshipToParent . "subagent"))))
    (t3-shell-sidebar-render)
    (should-not (string-search "Needle child" (buffer-string)))
    (t3-shell-sidebar-filter "needle")
    (should (string-search "Needle child" (buffer-string)))
    (should (string-search "▾" (buffer-string)))
    ;; Nothing is folded while filtering, so TAB says so instead of changing what is seen later.
    (goto-char (point-min))
    (search-forward "Needle parent")
    (should-error (t3-shell-sidebar-toggle-group) :type 'user-error)
    (should-not t3-shell-sidebar--expanded)))

(ert-deftest t3-shell-sidebar-group-pin-pins-until-all-are-pinned ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "One" 'canGroup t 'shelf "pinned" 'group '((id . "g1") (name . "Batch")))
            (t3-shell-sidebar-unit--row "b" "Two" 'canGroup t 'group '((id . "g1") (name . "Batch"))))
    (t3-shell-sidebar-render)
    (goto-char (point-min))
    (search-forward "Two")
    (let (offered calls)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt choices &rest _) (setq offered choices) (seq-find (lambda (c) (string-search "in group" c)) choices)))
                ((symbol-function 't3-shell-thread-call) (lambda (_env id _m params &rest _) (push (cons id params) calls)))
                ((symbol-function 't3-shell-sidebar--new-in-group) #'ignore))
        (t3-shell-sidebar-group-menu)
        (should (member "Pin group" offered))
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Pin group"))) (t3-shell-sidebar-group-menu))
        (should (equal '(("b" (action . "pin"))) calls))))))

(ert-deftest t3-shell-sidebar-actions-unmark-only-what-succeeded ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "First") (t3-shell-sidebar-unit--row "b" "Second")
            (t3-shell-sidebar-unit--row "c" "Third"))
    (t3-shell-sidebar-render)
    (cl-letf (((symbol-function 't3-shell-thread-call)
               (lambda (_env id _method _params callback) (funcall callback nil (and (equal id "b") "no")))))
      ;; A command on the row at point leaves marks elsewhere alone.
      (setq t3-shell-sidebar--marks '(("unit" . "a") ("unit" . "b")))
      (goto-char (point-min))
      (search-forward "Third")
      (t3-shell-sidebar-rename "New")
      (should (equal '(("unit" . "a") ("unit" . "b")) t3-shell-sidebar--marks))
      ;; A bulk action keeps the threads it failed on marked, to try again.
      (t3-shell-sidebar-mark-unread)
      (should (equal '(("unit" . "b")) t3-shell-sidebar--marks)))))

(ert-deftest t3-shell-sidebar-bulk-delete-asks-everything-first ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Alone" 'worktreePath "/wt/a")
            (t3-shell-sidebar-unit--row "b" "Shares" 'worktreePath "/wt/s")
            (t3-shell-sidebar-unit--row "c" "Shares too" 'worktreePath "/wt/s")
            (t3-shell-sidebar-unit--row "d" "Fails"))
    (t3-shell-sidebar-render)
    (let ((marks (mapcar (lambda (id) (cons "unit" id)) '("a" "b" "c" "d"))) (asked 0) quit-at deleted)
      (cl-letf (((symbol-function 't3-shell-env-ready-p) #'always)
                ((symbol-function 't3-shell-request-sync)
                 (lambda (_env method params &rest _)
                   (should (equal "thread-delete-worktree" method))
                   (and (equal "a" (alist-get 'threadId params)) "/wt/a")))
                ((symbol-function 'yes-or-no-p)
                 (lambda (_prompt)
                   ;; Nothing is deleted while there is still something to ask.
                   (should-not deleted)
                   (when (eql (cl-incf asked) quit-at) (signal 'quit nil))
                   t))
                ((symbol-function 't3-shell-thread-call)
                 (lambda (_env id _method params callback)
                   (push (list id (alist-get 'worktreePath params)) deleted)
                   (funcall callback nil (and (equal id "d") "no")))))
        ;; C-g at a worktree question deletes nothing and keeps the marks.
        (setq t3-shell-sidebar--marks marks quit-at 3)
        (should (eq 'quit (condition-case nil (t3-shell-sidebar-delete) (quit 'quit))))
        (should-not deleted)
        (should (equal marks t3-shell-sidebar--marks))
        (setq quit-at nil asked 0)
        (t3-shell-sidebar-delete)
        (should (= 3 asked))
        ;; The worktree two of them share goes with the last one.
        (should (equal '(("a" "/wt/a") ("b" nil) ("c" "/wt/s") ("d" nil)) (nreverse deleted)))
        (should (equal '(("unit" . "d")) t3-shell-sidebar--marks))
        ;; Never offer the project's own folder.
        (puthash "unit" '(((id . "p1") (title . "alpha") (workspaceRoot . "/wt/s"))) t3-shell--projects)
        (setq t3-shell-sidebar--marks '(("unit" . "b") ("unit" . "c")) asked 0 deleted nil)
        (t3-shell-sidebar-delete)
        (should (= 1 asked))
        (should (equal '(("b" nil) ("c" nil)) (nreverse deleted)))))))

(ert-deftest t3-shell-sidebar-next-attention-unfolds-the-waiting-thread ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Asks" 'attention "approval")
            (t3-shell-sidebar-unit--row "p" "Pinned" 'shelf "pinned")
            (t3-shell-sidebar-unit--row "g" "Grouped asks" 'attention "input" 'group '((id . "g1") (name . "Batch"))))
    (setq t3-shell-sidebar--layout 'sections
          t3-shell-sidebar--folded '(attention pinned)
          t3-shell-sidebar--group-toggles '((attention . "g1")))
    (t3-shell-sidebar-render)
    (goto-char (point-min))
    (let ((at (lambda () (alist-get 'id (cdr (t3-shell-sidebar--entry-at-point)))))
          (seen nil))
      (dotimes (_ 3)
        (t3-shell-sidebar-next-attention)
        (push (funcall at) seen))
      (should (equal '("g" "a" "g") seen))
      ;; Only what hid them opened.
      (should (equal '(pinned) t3-shell-sidebar--folded))
      ;; The filter hides them: say how many wait elsewhere.
      (t3-shell-sidebar-filter "pinned")
      (should (equal "No thread here needs you; 2 are hidden" (t3-shell-sidebar-next-attention))))))

(ert-deftest t3-shell-sidebar-jump-to-attention-cycles-through-every-thread ()
  "Repeating the jump reaches each waiting thread, also those the sidebar's filter or scope hides."
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "One" 'attention "approval")
            (t3-shell-sidebar-unit--row "b" "Two" 'attention "approval")
            (t3-shell-sidebar-unit--row "c" "Three" 'attention "approval"))
    (setq t3-shell-sidebar--filter "nothing" t3-shell-sidebar--scope '(("unit" . "other")))
    (let ((sidebar (current-buffer)) opened)
      (cl-letf (((symbol-function 't3-shell-sidebar--open-entry)
                 (lambda (entry &rest _) (push (alist-get 'id (cdr entry)) opened))))
        (with-temp-buffer
          (set-window-buffer (selected-window) (current-buffer))
          (dotimes (_ 4)
            (with-current-buffer sidebar (t3-shell-sidebar-jump-to-attention))
            (setq-local t3-shell--session (t3-shell-session--make :env env :thread-id (car opened)))))
        (should (equal '("a" "b" "c" "a") (nreverse opened)))))))

;;;; When lists are drawn

(defmacro t3-shell-sidebar-unit--counting-draws (draws &rest body)
  "Run BODY with DRAWS counting sidebar draws and no timer or throttle left from other tests."
  (declare (indent 1))
  `(let ((,draws 0) (draw (symbol-function 't3-shell-sidebar--draw))
         (t3-shell-sidebar--redraw-interval 0) (t3-shell-sidebar--redraw-timer nil)
         (t3-shell-sidebar--age-timer nil) (t3-shell-sidebar--wake-timer nil))
     (unwind-protect
         (cl-letf (((symbol-function 't3-shell-sidebar--draw) (lambda () (cl-incf ,draws) (funcall draw))))
           ,@body)
       (mapc (lambda (timer) (when (timerp timer) (cancel-timer timer)))
             (list t3-shell-sidebar--redraw-timer t3-shell-sidebar--age-timer t3-shell-sidebar--wake-timer)))))

(ert-deftest t3-shell-sidebar-hidden-lists-are-drawn-when-shown ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "Before"))
    (save-window-excursion
      (set-window-buffer (selected-window) "*scratch*")
      (t3-shell-sidebar-render)
      (t3-shell-sidebar-unit--counting-draws draws
        (t3-shell--apply-rows
         env (list (t3-shell-sidebar-unit--row "a" "After")
                   (t3-shell-sidebar-unit--row "z" "Asleep" 'shelf "snoozed" 'snoozedUntil "2999-01-01T00:00:00Z")))
        (t3-shell-sidebar--on-rows-changed)
        (should (= 0 draws))
        ;; A snoozed thread still wakes on time.
        (should (timerp t3-shell-sidebar--wake-timer))
        (set-window-buffer (selected-window) (current-buffer))
        ;; Redisplay runs this; batch Emacs has none.
        (run-hook-with-args 'window-buffer-change-functions (selected-window))
        (should (= 1 draws))
        (should (string-search "After" (buffer-string)))
        ;; Nothing changed since: showing it again draws nothing.
        (run-hook-with-args 'window-buffer-change-functions (selected-window))
        (should (= 1 draws))))))

(ert-deftest t3-shell-sidebar-bursts-are-drawn-once ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "One"))
    (save-window-excursion
      (switch-to-buffer (current-buffer))
      (t3-shell-sidebar-unit--counting-draws draws
        (setq t3-shell-sidebar--redraw-interval 100 t3-shell-sidebar--redrawn-at 0)
        ;; The first change shows at once; the rest wait for one more draw.
        (dotimes (_ 5) (t3-shell-sidebar--on-state env))
        (should (= 1 draws))
        (should (timerp t3-shell-sidebar--redraw-timer))
        (t3-shell-sidebar--redraw-stale)
        (should (= 2 draws))
        (should-not t3-shell-sidebar--redraw-timer)))))

(ert-deftest t3-shell-sidebar-jump-labels-survive-a-refresh ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "One") (t3-shell-sidebar-unit--row "b" "Two"))
    (save-window-excursion
      (switch-to-buffer (current-buffer))
      (t3-shell-sidebar-render)
      (t3-shell-sidebar-unit--counting-draws draws
        (let (labels)
          (cl-letf (((symbol-function 't3-shell-sidebar--open-entry) #'ignore)
                    ((symbol-function 'read-key)
                     (lambda (&rest _)
                       (t3-shell--apply-rows env (list (t3-shell-sidebar-unit--row "a" "Renamed") (t3-shell-sidebar-unit--row "b" "Two")))
                       (t3-shell-sidebar--on-rows-changed)
                       ;; An erased buffer leaves empty overlays.
                       (setq labels (seq-filter (lambda (o) (< (overlay-start o) (overlay-end o)))
                                                (overlays-in (point-min) (point-max))))
                       (car t3-shell-sidebar-jump-keys))))
            (t3-shell-sidebar-jump-by-key))
          (should (= 2 (length labels)))
          ;; The change it held back shows once the labels are gone.
          (should (= 1 draws))
          (should (string-search "Renamed" (buffer-string))))))))

(ert-deftest t3-shell-sidebar-ages-move-while-shown ()
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "One" 'updatedAt (format-time-string "%FT%TZ" (time-add nil -300) t)))
    (save-window-excursion
      (switch-to-buffer (current-buffer))
      (t3-shell-sidebar-unit--counting-draws draws
        (t3-shell-sidebar-render)
        (should (timerp t3-shell-sidebar--age-timer))
        (should (string-match-p "5m$" (buffer-string)))
        (cl-letf (((symbol-function 't3-shell-sidebar--age) (lambda (&rest _) "6m")))
          (funcall (timer--function t3-shell-sidebar--age-timer))
          (should (string-match-p "6m$" (buffer-string)))
          (should (= 2 draws))
          ;; Hidden, it stops; shown again after a while, it is brought up to date.
          (cancel-timer t3-shell-sidebar--age-timer)
          (let ((tick (timer--function t3-shell-sidebar--age-timer)))
            (set-window-buffer (selected-window) "*scratch*")
            (funcall tick))
          (should-not t3-shell-sidebar--age-timer)
          (should (= 2 draws)))))))

(ert-deftest t3-shell-sidebar-render-names-each-project-once ()
  (t3-shell-sidebar-unit--with-rows (t3-shell-sidebar-unit--many 20)
    (let ((label (symbol-function 't3-shell-sidebar-group-label)) (calls 0))
      (cl-letf (((symbol-function 't3-shell-sidebar-group-label)
                 (lambda (&rest args) (cl-incf calls) (apply label args))))
        (setq t3-shell-sidebar--filter "a")
        (t3-shell-sidebar-render)
        (should (= 1 calls))
        ;; A later render sees a new name.
        (puthash "unit" '(((id . "p1") (title . "renamed"))) t3-shell--projects)
        (setq t3-shell-sidebar--filter nil)
        (t3-shell-sidebar-render)
        (should (string-search "renamed" (buffer-string)))))))

(ert-deftest t3-shell-sidebar-header-shows-marks-and-filter-in-a-narrow-window ()
  "What changes the meaning of the next command stays on screen; the Actions hint goes first."
  (t3-shell-sidebar-unit--with-rows
      (list (t3-shell-sidebar-unit--row "a" "Asks" 'attention "approval")
            (t3-shell-sidebar-unit--row "b" "Runs" 'shelf "working" 'status "running")
            (t3-shell-sidebar-unit--row "c" "Runs too" 'shelf "working" 'status "running"))
    (let ((width 200))
      (cl-letf (((symbol-function 't3-shell-sidebar--width) (lambda () width)))
        (t3-shell-sidebar-render)
        (should (string-search "Actions" header-line-format))
        (setq t3-shell-sidebar--marks '(("unit" . "a")) width 41)
        (t3-shell-sidebar-filter "s:in")
        (let ((shown (truncate-string-to-width header-line-format width)))
          (should (string-search "1 marked" shown))
          (should (string-search "/s:in" shown))
          (should-not (string-search "Actions" header-line-format)))))))

(ert-deftest t3-shell-sidebar-failed-prompts-go-to-the-kill-ring ()
  "A reply or dispatched prompt T3 did not take is not lost."
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "Here"))
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-unit--first-row)
    (let ((kill-ring nil) (interprogram-cut-function nil) said)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env _method _params &optional callback &rest _) (funcall callback nil "socket closed")))
                ((symbol-function 'message) (lambda (format &rest args) (setq said (and format (apply #'format format args)))))
                ((symbol-function 'read-string) (lambda (&rest _) "My long reply")))
        (t3-shell-sidebar-dispatch "Do the thing")
        (should (equal "Do the thing" (car kill-ring)))
        (should (string-match-p "socket closed.*kill ring" said))
        (t3-shell-make-session env "a")
        (with-temp-buffer
          (t3-shell-sidebar-peek-mode)
          (setq t3-shell-sidebar--peek (cons env "a"))
          (t3-shell-sidebar-peek-reply)
          (should (equal "My long reply" (car kill-ring)))
          (should (string-match-p "socket closed.*kill ring" said)))))))

(ert-deftest t3-shell-sidebar-opens-in-the-window-used-last ()
  (t3-shell-sidebar-unit--with-rows (list (t3-shell-sidebar-unit--row "a" "One"))
    (save-window-excursion
      (delete-other-windows)
      (let* ((first (selected-window)) (last (split-window)) (dedicated (split-window last))
             (side (display-buffer-in-side-window (current-buffer) '((side . left)))))
        (unwind-protect
            (progn
              (select-window last)
              (select-window dedicated)
              (set-window-dedicated-p dedicated t)
              (select-window side)
              (should (eq last (t3-shell-sidebar--main-window)))
              (select-window first)
              (select-window side)
              (should (eq first (t3-shell-sidebar--main-window))))
          (set-window-dedicated-p dedicated nil)
          (delete-window side))))))

(ert-deftest t3-shell-sidebar-search-needs-two-characters ()
  (t3-shell-sidebar-unit--with-rows nil
    (cl-letf (((symbol-function 't3-shell-recall--query) (lambda (&rest _) (ert-fail "Searched"))))
      (should (equal "Type at least two characters"
                     (cadr (should-error (t3-shell-sidebar-search " x ") :type 'user-error)))))))

(ert-deftest t3-shell-sidebar-evil-panels-keep-their-keys ()
  "In Evil, a list's own keys work in normal state and moving stays Evil's."
  (require 't3-shell-projects)
  (let ((features (copy-sequence features)) bound)
    (cl-letf (((symbol-function 'evil-define-key*)
               (lambda (states map &rest bindings)
                 (when (equal states '(normal motion))
                   (cl-loop for (key command) on bindings by #'cddr
                            do (push (cons (cons map (key-description key)) command) bound))))))
      (provide 'evil))
    (pcase-dolist (`(,map . ,keys)
                   `((,t3-shell-sidebar-mode-map "RET" "TAB" "m" "u" "t" "P" "e" "z" "A" "D" "r" "." "f" "q")
                     (,t3-shell-projects-mode-map "RET" "TAB" "c" "f" "P" "A" "D" "S" "q")
                     (,t3-shell-projects-clones-mode-map "c" "r" "q")
                     (,t3-shell-sidebar-peek-mode-map "RET" "y" "n" "!" "r" "1" "9" "q")
                     (,t3-shell-recall-reader-mode-map "RET" "TAB" "c" "m" "q")))
      (dolist (key keys)
        (let ((command (alist-get (cons map key) bound nil nil #'equal)))
          (should command)
          (should (eq command (or (lookup-key map (kbd key)) 'quit-window)))))
      ;; Commands whose key Evil keeps are under g.
      (when (eq map t3-shell-sidebar-mode-map)
        (dolist (key '("G" "V" "w"))
          (should-not (alist-get (cons map key) bound nil nil #'equal))
          (should (eq (lookup-key map key) (alist-get (cons map (concat "g " key)) bound nil nil #'equal)))))
      (dolist (key (append '("j" "k" "h" "l" "/" "G" "v") (unless (eq map t3-shell-sidebar-peek-mode-map) '("y"))))
        (should-not (alist-get (cons map key) bound nil nil #'equal))))))

(ert-deftest t3-shell-sidebar-toggle-leaves-the-only-window ()
  "Hiding a sidebar that fills the frame shows another buffer instead of failing."
  (save-window-excursion
    (let ((ignore-window-parameters t)) (delete-other-windows))
    (let ((buffer (get-buffer-create t3-shell-sidebar--buffer-name)))
      (unwind-protect
          (progn (switch-to-buffer buffer)
                 (t3-shell-sidebar)
                 (should (= 1 (length (window-list))))
                 (should-not (eq buffer (window-buffer))))
        (kill-buffer buffer)))))

(ert-deftest t3-shell-sidebar-shows-the-time-of-a-long-step ()
  (let* ((ago (lambda (seconds) (format-time-string "%FT%T.000Z" (time-subtract nil seconds) t)))
         (label (lambda (seconds &rest fields)
                  (t3-shell-sidebar-status-label
                   `(,@fields (id . "t") (status . "running") (latestRunId . "r") (activityRunStatus . "running")
                     (updatedAt . ,(funcall ago seconds)))))))
    (should (equal "Working" (funcall label 60)))
    (should (equal "Working 16m" (funcall label 970)))
    (should (eq 'warning (t3-shell-sidebar--label-face "Working 16m")))
    ;; Its subagents or another thread do the work meanwhile.
    (should (equal "Working" (funcall label 970 '(runningSubagentCount . 1))))
    (should (equal "Working" (funcall label 970 '(blockedOnThreadWait . t))))
    (should (equal "Input" (funcall label 970 '(pendingRuntimeRequest . ((kind . "user_input"))))))
    (let ((t3-shell-long-step-after nil)) (should (equal "Working" (funcall label 970))))))

(ert-deftest t3-shell-sidebar-dates-a-snooze-more-than-six-days-away ()
  (let ((until (time-add nil (* 86400 20))))
    (should (string-search (format-time-string "Wakes %F %H:" until)
                           (t3-shell-sidebar-detail
                            (t3-shell-sidebar-unit--row "a" "Alpha" 'shelf "snoozed"
                                                        'snoozedUntil (format-time-string "%FT%TZ" until t)))))))
