;;; t3-shell-switch-unit.el --- Unit tests for the T3 Shell switcher -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-switch-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell-switch)

(defun t3-shell-switch-unit--row (id title &rest fields)
  ;; FIELDS come first, so they win over the defaults in `alist-get'.
  `(,@(cl-loop for (k v) on fields by #'cddr collect (cons k v))
    (id . ,id) (title . ,title) (projectId . "p1") (latestRunId . "r1") (status . "completed")
    (shelf . "active") (updatedAt . ,(format-time-string "%FT%TZ" (time-subtract nil 300) t))))

(defmacro t3-shell-switch-unit--with-rows (rows &rest body)
  "Run BODY with one connected server `env' holding ROWS; helper requests are recorded in `requests'.
Shell buffers made in BODY are killed afterwards."
  (declare (indent 1))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell--sessions nil)
          (t3-shell-rows-changed-hook nil)
          (t3-shell-switch--jump-history nil)
          (t3-shell-switch--jump-position nil)
          (t3-shell-switch--jump-current nil)
          (t3-shell-switch-group-by nil)
          (requests nil)
          (env (t3-shell-env--make :url "unit" :state 'connected)))
     (puthash "unit" env t3-shell--environments)
     (puthash "unit" '(((id . "p1") (title . "alpha")) ((id . "p2") (title . "beta"))) t3-shell--projects)
     (t3-shell--apply-rows env ,rows)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &rest _) (push (cons method params) requests))))
       (unwind-protect (progn ,@body)
         (mapc #'kill-buffer (t3-shell-buffers))))))

(defun t3-shell-switch-unit--shell (env id)
  "A shell buffer for thread ID of ENV, as `t3-shell-open-thread' makes one."
  (t3-shell--session-buffer (t3-shell-make-session env id)))

(defun t3-shell-switch-unit--titles (targets)
  (mapcar (lambda (target) (substring-no-properties (t3-shell-switch--title (t3-shell-switch--info target)))) targets))

(defun t3-shell-switch-unit--candidate (table title)
  "The candidate of TABLE whose visible text is TITLE."
  (or (seq-find (lambda (c) (string-prefix-p title c)) (all-completions "" table))
      (error "No candidate %S" title)))

(ert-deftest t3-shell-switch-offers-open-shells-then-bufferless-threads ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Alpha")
            (t3-shell-switch-unit--row "b" "Beta")
            (t3-shell-switch-unit--row "c" "Gone" 'shelf "archive")
            (t3-shell-switch-unit--row "d" "Alpha"))
    (t3-shell-switch-unit--shell env "b")
    (let ((targets (t3-shell-switch--targets)))
      ;; The open shell first, then T3's order; archived threads are not offered.
      (should (equal '(("unit" . "b") ("unit" . "a") ("unit" . "d")) targets))
      (should (equal '("Beta" "Alpha" "Alpha") (t3-shell-switch-unit--titles targets)))
      ;; Equal titles stay two candidates, and each resolves to its own thread.
      (let ((candidates (mapcar #'t3-shell-switch--candidate targets)))
        (should (= 3 (length (delete-dups (copy-sequence candidates)))))
        (should (equal targets (mapcar (lambda (c) (t3-shell-switch--candidate-target (substring-no-properties c)))
                                       candidates)))
        (should (string-prefix-p "Beta" (car candidates)))))))

(ert-deftest t3-shell-switch-puts-the-origin-shell-last ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Alpha") (t3-shell-switch-unit--row "b" "Beta"))
    (let ((alpha (t3-shell-switch-unit--shell env "a"))
          (beta (t3-shell-switch-unit--shell env "b"))
          offered)
      (switch-to-buffer beta)
      (switch-to-buffer alpha)
      ;; The table is queried with the minibuffer selected, not the shell the command ran in.
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt table &rest _)
                   (with-selected-window (minibuffer-window)
                     (setq offered (mapcar #'t3-shell-switch--candidate-target (all-completions "" table))))
                   (t3-shell-switch-unit--candidate table "Beta"))))
        (call-interactively #'t3-shell-switch))
      (should (equal '(("unit" . "b") ("unit" . "a")) offered))
      (should (eq beta (window-buffer))))))

(ert-deftest t3-shell-switch-offers-drafts-by-buffer ()
  (t3-shell-switch-unit--with-rows (list (t3-shell-switch-unit--row "a" "Alpha"))
    (let ((draft (t3-shell--session-buffer (t3-shell-make-session env nil '(:project-id "p1")))))
      (should (memq draft (t3-shell-switch--targets)))
      (should (eq draft (t3-shell-switch--open draft)))
      (should (string-prefix-p "New thread" (t3-shell-switch--candidate draft))))))

(ert-deftest t3-shell-switch-table-metadata-and-annotations ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Asks" 'pendingRuntimeRequest '((kind . "command_approval")))
            (t3-shell-switch-unit--row "b" "Runs" 'status "running" 'projectId "p2"))
    (let* ((shell (t3-shell-switch-unit--shell env "b"))
           (table (t3-shell-switch--table #'t3-shell-switch--targets))
           (metadata (cdr (funcall table "" nil 'metadata)))
           (annotate (alist-get 'annotation-function metadata)))
      (setf (t3-shell-session-projection (t3-shell-switch--buffer-session shell))
            '((thread . ((id . "b") (modelSelection . ((instanceId . "claudeAgent") (model . "claude-sonnet-4-6")))))))
      (should (eq 't3-shell-thread (alist-get 'category metadata)))
      (should (eq #'identity (alist-get 'display-sort-function metadata)))
      (should-not (alist-get 'group-function metadata))
      (let ((asks (substring-no-properties (funcall annotate (t3-shell-switch-unit--candidate table "Asks"))))
            (runs (substring-no-properties (funcall annotate (t3-shell-switch-unit--candidate table "Runs")))))
        (should (string-match-p "⚠ Approval · alpha · 5m\\'" asks))
        ;; An open shell's own selection wins over its row's.
        (should (string-match-p "◔ Working · claude-sonnet-4-6 · beta · 5m\\'" runs)))
      ;; A second connected server adds the server label.
      (let ((other (t3-shell-env--make :url "http://other:1" :name "box" :state 'connected)))
        (puthash "http://other:1" other t3-shell--environments)
        (should (string-search " · alpha · unit · 5m"
                               (substring-no-properties (funcall annotate (t3-shell-switch-unit--candidate table "Asks"))))))
      ;; Grouping is metadata, by status or project.
      (let ((t3-shell-switch-group-by 'status))
        (let ((group (alist-get 'group-function (cdr (funcall table "" nil 'metadata)))))
          (should (equal "Approval" (funcall group (t3-shell-switch-unit--candidate table "Asks") nil)))
          (should (equal "Working" (funcall group (t3-shell-switch-unit--candidate table "Runs") nil)))))
      (let ((t3-shell-switch-group-by 'project))
        (should (string-prefix-p "beta @ " (t3-shell-switch--group (t3-shell-switch-unit--candidate table "Runs") nil)))))))

(ert-deftest t3-shell-switch-annotates-the-model-of-a-bufferless-thread ()
  ;; T3 rows carry the thread's model selection, so a thread with no shell shows its model too.
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Asks" 'modelSelection '((instanceId . "claudeAgent") (model . "claude-opus-5-5"))))
    (let* ((table (t3-shell-switch--table #'t3-shell-switch--targets))
           (annotate (alist-get 'annotation-function (cdr (funcall table "" nil 'metadata)))))
      (should (string-match-p "✓ Ready · claude-opus-5-5 · alpha · 5m\\'"
                              (substring-no-properties (funcall annotate (t3-shell-switch-unit--candidate table "Asks"))))))))

(ert-deftest t3-shell-switch-labels-an-open-unlisted-thread ()
  ;; An open shell on a thread T3 lists no row for (an archived one) is not a new thread.
  (t3-shell-switch-unit--with-rows (list (t3-shell-switch-unit--row "a" "Alpha"))
    (t3-shell-switch-unit--shell env "gone")
    (let* ((table (t3-shell-switch--table #'t3-shell-switch--targets))
           (annotate (alist-get 'annotation-function (cdr (funcall table "" nil 'metadata)))))
      (should (string-prefix-p "▫ Not listed" (string-trim (substring-no-properties
                                                            (funcall annotate (t3-shell-switch-unit--candidate table "Untitled")))))))))

(ert-deftest t3-shell-switch-previews-live-shells-only ()
  ;; Under Consult the reader gets a preview state.  It shows a candidate's live shell, and for a
  ;; thread with no buffer it shows nothing new: no thread opens, no buffer or viewport is made,
  ;; the jump history is untouched, and choosing still displays once, through the switcher.
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Alpha") (t3-shell-switch-unit--row "b" "Beta"))
    (let ((alpha (t3-shell-switch-unit--shell env "a"))
          (other (get-buffer-create "*switch-origin*"))
          (previewed nil) (displayed nil) state-arg)
      (switch-to-buffer other)
      (cl-letf (((symbol-function 'consult--buffer-preview)
                 (lambda () (lambda (action cand) (push (cons action cand) previewed))))
                ((symbol-function 'consult--read)
                 (lambda (table &rest options)
                   (setq state-arg (plist-get options :state))
                   (let ((buffers (buffer-list))
                         (history (copy-sequence t3-shell-switch--jump-history)))
                     (funcall state-arg 'setup nil)
                     (funcall state-arg 'preview (t3-shell-switch-unit--candidate table "Alpha"))
                     (funcall state-arg 'preview (t3-shell-switch-unit--candidate table "Beta"))
                     (funcall state-arg 'preview nil)
                     (should (equal buffers (buffer-list)))
                     (should (equal history t3-shell-switch--jump-history))
                     (should-not (t3-shell-find-session env "b"))
                     (should-not requests)
                     (funcall state-arg 'exit nil)
                     (funcall state-arg 'return (t3-shell-switch-unit--candidate table "Alpha"))
                     (t3-shell-switch-unit--candidate table "Alpha"))))
                ((symbol-function 'consult--buffer-action) (lambda (&rest args) (push args displayed))))
        (provide 'consult)
        (unwind-protect (call-interactively #'t3-shell-switch)
          (setq features (delq 'consult features))))
      (should (functionp state-arg))
      ;; Alpha previews its shell; Beta (no buffer) and nil preview the original buffer (nil).
      (should (equal (list (cons 'preview alpha) (cons 'preview nil) (cons 'preview nil))
                     (seq-filter (lambda (e) (eq (car e) 'preview)) (reverse previewed))))
      ;; Exit and return reach Consult's preview (it restores windows and buffer lists) ...
      (should (assq 'exit previewed))
      (should (assq 'return previewed))
      ;; ... but the switch itself displays, once.
      (should-not displayed)
      (should (eq alpha (window-buffer)))
      (kill-buffer other))))

(ert-deftest t3-shell-switch-previews-what-ret-opens ()
  (require 't3-shell-viewport)
  (t3-shell-switch-unit--with-rows (list (t3-shell-switch-unit--row "a" "Alpha"))
    (let* ((shell (t3-shell-switch-unit--shell env "a")) (viewport (t3-shell-viewport-buffer shell))
           (candidate (t3-shell-switch--candidate (t3-shell-switch--buffer-target shell))))
      (should (eq shell (t3-shell-switch--open (t3-shell-switch--candidate-target candidate))))
      (should (eq shell (t3-shell-switch--preview-buffer candidate)))
      (kill-buffer viewport))))

(ert-deftest t3-shell-switch-opens-a-bufferless-thread ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Alpha") (t3-shell-switch-unit--row "b" "Beta"))
    (let ((alpha (t3-shell-switch-unit--shell env "a")))
      (switch-to-buffer alpha)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt table &rest _) (t3-shell-switch-unit--candidate table "Beta"))))
        (call-interactively #'t3-shell-switch))
      (let ((session (t3-shell-switch--buffer-session (window-buffer))))
        (should session)
        (should (equal "b" (t3-shell-session-thread-id session))))
      ;; It was opened through T3's thread subscription.
      (should (equal "b" (alist-get 'threadId (cdr (assoc "open" requests)))))
      ;; The switch recorded the shell it left.
      (should (equal (list alpha) t3-shell-switch--jump-history)))))

(ert-deftest t3-shell-switch-project-scope ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Alpha") (t3-shell-switch-unit--row "b" "Beta" 'projectId "p2"))
    (with-current-buffer (t3-shell-switch-unit--shell env "a")
      (should (equal (cons env "p1") (t3-shell-switch--current-project)))
      (should (equal '(("unit" . "a")) (t3-shell-switch--targets (t3-shell-switch--current-project)))))
    (with-temp-buffer
      (setq default-directory "/")
      (should-error (call-interactively #'t3-shell-switch-project) :type 'user-error))
    ;; Outside a shell, the project whose workspace holds the directory.
    (let* ((root (make-temp-file "t3-switch-root" t))
           (sub (expand-file-name "src/" root)))
      (unwind-protect
          (progn
            (make-directory sub)
            (puthash "unit" `(((id . "p1") (title . "alpha") (workspaceRoot . "/nonexistent-elsewhere"))
                              ((id . "p2") (title . "beta") (workspaceRoot . ,root)))
                     t3-shell--projects)
            (with-temp-buffer
              (setq default-directory sub)
              (should (equal (cons env "p2") (t3-shell-switch--current-project)))
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (_prompt table &rest _)
                           (should (equal '("Beta") (mapcar (lambda (c) (substring c 0 4)) (all-completions "" table))))
                           (t3-shell-switch-unit--candidate table "Beta"))))
                (call-interactively #'t3-shell-switch-project))
              (should (equal "b" (t3-shell-session-thread-id (t3-shell-switch--buffer-session (window-buffer)))))))
        (delete-directory root t)))))

(ert-deftest t3-shell-switch-narrowing-predicate ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Asks" 'pendingRuntimeRequest '((kind . "user_input")))
            (t3-shell-switch-unit--row "b" "Runs" 'activityRunStatus "running")
            (t3-shell-switch-unit--row "c" "Done" 'unread t 'projectId "p2")
            (t3-shell-switch-unit--row "d" "Broke" 'status "failed"))
    (t3-shell-switch-unit--shell env "a")
    (let* ((table (t3-shell-switch--table #'t3-shell-switch--targets))
           (all (all-completions "" table))
           (keep (lambda (key context)
                   (mapcar (lambda (c) (concat (seq-take-while (lambda (ch) (< ch t3-shell-switch--key-char)) c)))
                           (seq-filter (lambda (c) (t3-shell-switch--narrow-p key c context)) all)))))
      (should (= 4 (length (funcall keep nil nil))))
      (should (equal '("Asks") (funcall keep ?! nil)))
      (should (equal '("Runs") (funcall keep ?w nil)))
      (should (equal '("Done") (funcall keep ?r nil)))
      (should (equal '("Done") (funcall keep ?u nil)))
      (should (equal '("Broke") (funcall keep ?f nil)))
      (should (equal '("Asks") (funcall keep ?o nil)))
      (should (equal '("Runs" "Done" "Broke") (funcall keep ?b nil)))
      (should (equal '("Done") (funcall keep ?p (cons env "p2"))))
      (should-not (funcall keep ?p nil))
      ;; The predicate reaches the candidates through the table, as Consult passes it.
      (should (equal 1 (length (all-completions "" table (lambda (c) (t3-shell-switch--narrow-p ?! c nil)))))))))

(ert-deftest t3-shell-switch-jump-history-vim-order ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "A") (t3-shell-switch-unit--row "b" "B") (t3-shell-switch-unit--row "c" "C"))
    (let ((a (t3-shell-switch-unit--shell env "a"))
          (b (t3-shell-switch-unit--shell env "b"))
          (c (t3-shell-switch-unit--shell env "c"))
          ;; Batch Emacs never redisplays, so the window hooks run by hand after each move.
          (visit (lambda (buffer) (switch-to-buffer buffer) (t3-shell-switch--jump-track))))
      (funcall visit a) (funcall visit b) (funcall visit c)
      (should (equal (list b a) t3-shell-switch--jump-history))
      (t3-shell-jump-back) (t3-shell-switch--jump-track)
      (should (eq b (window-buffer)))
      (t3-shell-jump-back) (t3-shell-switch--jump-track)
      (should (eq a (window-buffer)))
      (should-error (t3-shell-jump-back) :type 'user-error)
      ;; Retracing did not rewrite the history.
      (should (equal (list c b a) t3-shell-switch--jump-history))
      (t3-shell-jump-forward) (t3-shell-switch--jump-track)
      (should (eq b (window-buffer)))
      (t3-shell-jump-forward) (t3-shell-switch--jump-track)
      (should (eq c (window-buffer)))
      (should-error (t3-shell-jump-forward) :type 'user-error)
      ;; A move of the reader's own ends the retrace: back starts from where they are.
      (t3-shell-jump-back) (t3-shell-switch--jump-track)
      (funcall visit a)
      (should (equal (list b c a) (seq-take t3-shell-switch--jump-history 3)))
      (should-error (t3-shell-jump-forward) :type 'user-error)
      (t3-shell-jump-back)
      (should (eq b (window-buffer)))
      ;; A killed shell drops out.
      (funcall visit c)
      (kill-buffer b)
      (t3-shell-switch--jump-track)
      (should-not (memq b (t3-shell-switch--jump-entries)))
      (t3-shell-jump-back)
      (should (eq a (window-buffer))))))

(ert-deftest t3-shell-switch-jump-back-from-a-non-shell-and-history-reader ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "A") (t3-shell-switch-unit--row "b" "B") (t3-shell-switch-unit--row "c" "C"))
    (let ((a (t3-shell-switch-unit--shell env "a"))
          (b (t3-shell-switch-unit--shell env "b"))
          (c (t3-shell-switch-unit--shell env "c"))
          (visit (lambda (buffer) (switch-to-buffer buffer) (t3-shell-switch--jump-track))))
      (funcall visit a) (funcall visit b) (funcall visit c)
      ;; :jumps offers every other shell, most recently left first.
      (let (offered)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt table &rest _)
                     (setq offered (mapcar (lambda (cand) (t3-shell-switch--target-buffer (t3-shell-switch--candidate-target cand)))
                                           (all-completions "" table)))
                     (t3-shell-switch-unit--candidate table "A"))))
          (t3-shell-jump-history))
        (should (equal (list b a) offered))
        (should (eq a (window-buffer))))
      (t3-shell-jump-forward)
      (should (eq b (window-buffer)))
      ;; From a buffer that is no shell, back returns to the shell last left.
      (funcall visit (get-buffer-create "*scratch*"))
      (t3-shell-jump-back)
      (should (eq b (window-buffer))))))

(ert-deftest t3-shell-switch-candidates-belong-to-the-server-that-offered-them ()
  (t3-shell-switch-unit--with-rows (list (t3-shell-switch-unit--row "a" "Alpha"))
    (setf (t3-shell-env-id env) "first")
    (let* ((table (t3-shell-switch--table #'t3-shell-switch--targets))
           (candidate (substring-no-properties (t3-shell-switch-unit--candidate table "Alpha"))))
      ;; The same title and thread ID can turn up again on a replacement server.
      (setf (t3-shell-env-id env) "second")
      (let ((fresh (t3-shell-switch-unit--candidate table "Alpha")))
        (dolist (command '(t3-shell-switch-archive-thread t3-shell-switch-settle-thread t3-shell-switch))
          (should-error (funcall command candidate) :type 'user-error))
        (should-error (t3-shell-switch-rename-thread candidate "New title") :type 'user-error)
        (should-not requests)
        (t3-shell-switch-archive-thread fresh)
        (should (equal '(("thread-organize" (threadId . "a") (action . "archive"))) requests))))))

(ert-deftest t3-shell-switch-default-uses-the-open-shells-server-even-after-a-reconnect ()
  (t3-shell-switch-unit--with-rows (list (t3-shell-switch-unit--row "a" "Alpha"))
    (setf (t3-shell-env-id env) "first")
    (with-current-buffer (t3-shell-switch-unit--shell env "a")
      (setf (t3-shell-env-id env) "second")
      (should-error (t3-shell-switch-settle-thread (t3-shell-switch--origin-candidate)) :type 'user-error)
      (should-not requests))))

(ert-deftest t3-shell-switch-thread-actions-call-t3 ()
  (t3-shell-switch-unit--with-rows (list (t3-shell-switch-unit--row "a" "Alpha" 'shelf "settled"))
    (let ((candidate (t3-shell-switch--candidate '("unit" . "a"))) calls)
      (cl-letf (((symbol-function 't3-shell-thread-call)
                 (lambda (_env id method params _callback) (push (list id method params) calls))))
        (t3-shell-switch-archive-thread candidate)
        (t3-shell-switch-settle-thread candidate)
        (t3-shell-switch-rename-thread candidate "New name"))
      (should (equal '(("a" "thread-organize" ((action . "rename") (title . "New name")))
                       ("a" "thread-organize" ((action . "unsettle")))
                       ("a" "thread-organize" ((action . "archive"))))
                     calls)))))

;;;; Glyphs and ages shared by the sidebar, the switcher, the shell, recall and resume

(require 't3-shell-sidebar)
(require 't3-shell-recall)

(defun t3-shell-switch-unit--faced (string)
  "STRING and the face of each character, to compare propertized text."
  (cons (substring-no-properties string)
        (mapcar (lambda (i) (get-text-property i 'face string)) (number-sequence 0 (1- (length string))))))

(ert-deftest t3-shell-switch-glyphs-match-across-modules ()
  (let ((table '((working nil nil "◔" t3-shell-running) (blocked nil nil "⚠" warning)
                 (blocked question nil "?" warning) (failed nil nil "✗" t3-shell-failed)
                 (limited nil nil "⏸" t3-shell-failed) (stopped nil nil "⏹" t3-shell-dim)
                 (background nil nil "◑" t3-shell-running) (new nil nil "○" t3-shell-dim)
                 (unlisted nil nil "▫" t3-shell-dim) (done nil nil "✓" t3-shell-ok)
                 (done nil t "●" t3-shell-ok))))
    (pcase-dolist (`(,status ,kind ,unread ,glyph ,face) table)
      (should (equal (list glyph face) (t3-shell-switch-unit--faced (t3-shell-status-glyph status kind unread))))
      ;; The sidebar reads the same table from a row, except for its own failure and quiet rules.
      (unless (memq status '(unlisted failed))
        (cl-letf (((symbol-function 't3-shell-row-status) (lambda (_row) (cons status kind))))
          (should (equal (list glyph face)
                         (t3-shell-switch-unit--faced
                          (t3-shell-sidebar--glyph `((unread . ,unread) (shelf . "active"))))))))))
  ;; A failure seen since it happened, and an unread thread on a quiet shelf, show a plain check.
  (cl-letf (((symbol-function 't3-shell-row-status) (lambda (_row) '(failed))))
    (should (equal '("✗" t3-shell-failed) (t3-shell-switch-unit--faced (t3-shell-sidebar--glyph '((shelf . "active"))))))
    (should (equal '("✓" t3-shell-ok)
                   (t3-shell-switch-unit--faced
                    (t3-shell-sidebar--glyph '((shelf . "active") (latestRunCompletedAt . "2026-01-01T00:00:00Z")
                                               (lastVisitedAt . "2026-01-02T00:00:00Z")))))))
  (cl-letf (((symbol-function 't3-shell-row-status) (lambda (_row) '(done))))
    (should (equal '("✓" t3-shell-ok)
                   (t3-shell-switch-unit--faced (t3-shell-sidebar--glyph '((shelf . "settled") (unread . t)))))))
  ;; The shell's header: glyph and label in one face; any other status reads as new.
  (pcase-dolist (`(,status ,text ,face)
                 '((working "◔ working" t3-shell-running) (blocked "⚠ needs you" warning)
                   (failed "✗ failed" t3-shell-failed) (limited "⏸ limited" t3-shell-failed)
                   (stopped "⏹ stopped" t3-shell-dim) (background "◑ background" t3-shell-running)
                   (done "✓ ready" t3-shell-ok) (new "○ new" t3-shell-dim) (other "○ new" t3-shell-dim)))
    (should (equal (cons text (make-list (length text) face))
                   (t3-shell-switch-unit--faced (t3-shell--status-icon status))))))

(ert-deftest t3-shell-switch-ages-match-across-modules ()
  (let ((now (current-time)))
    (pcase-dolist (`(,ago ,age) '((30 "now") (300 "5m") (10800 "3h") (172800 "2d") (-100 "now")))
      (let ((stamp (format-time-string "%FT%T.%3NZ" (time-subtract now ago) t)))
        (should (equal age (t3-shell-age stamp now)))
        (should (equal age (t3-shell-sidebar--age `((updatedAt . ,stamp)) now)))
        (should (equal age (t3-shell-switch--age `(:row ((updatedAt . ,stamp))) now)))
        ;; Recall counts from the current time; these ages are far from a boundary.
        (should (equal age (t3-shell-recall--age stamp)))))
    ;; The latest user message wins over the last update.
    (should (equal "5m" (t3-shell-sidebar--age `((latestUserMessageAt . ,(format-time-string "%FT%TZ" (time-subtract now 300) t))
                                                 (updatedAt . ,(format-time-string "%FT%TZ" now t)))
                                               now)))
    (should-not (t3-shell-age nil))
    (should-not (t3-shell-age "not a time"))
    (should-not (t3-shell-sidebar--age nil))
    (should-not (t3-shell-switch--age '(:row ((id . "a")))))
    (should (equal "" (t3-shell-recall--age nil)))))

(ert-deftest t3-shell-project-for-directory-across-servers ()
  (t3-shell-switch-unit--with-rows nil
    (let* ((root (file-name-as-directory (file-truename (make-temp-file "t3-project-root" t))))
           (sub (expand-file-name "sub/" root))
           (two (t3-shell-env--make :url "two" :state 'connected))
           (off (t3-shell-env--make :url "off" :state 'disconnected)))
      (unwind-protect
          (progn
            (make-directory (expand-file-name "deep/" sub) t)
            (make-directory (expand-file-name "other/" root))
            (puthash "two" two t3-shell--environments)
            (puthash "off" off t3-shell--environments)
            (puthash "unit" `(((id . "p1") (workspaceRoot . ,root)) ((id . "p0") (workspaceRoot . "/nonexistent-elsewhere")))
                     t3-shell--projects)
            (puthash "two" `(((id . "p2") (workspaceRoot . ,root)) ((id . "p3") (workspaceRoot . ,(directory-file-name sub))))
                     t3-shell--projects)
            (puthash "off" `(((id . "p4") (workspaceRoot . ,(expand-file-name "deep/" sub)))) t3-shell--projects)
            (let ((hit (lambda (dir &optional e)
                         (when-let* ((found (t3-shell-project-for-directory dir e)))
                           (cons (t3-shell-env-url (car found)) (alist-get 'id (cdr found)))))))
              ;; The deepest root wins, across servers; a disconnected server is not asked.
              (should (equal '("two" . "p3") (funcall hit (expand-file-name "deep/" sub))))
              (should (equal '("two" . "p3") (funcall hit sub)))
              ;; Equal roots: the first server in connected order.
              (should (equal '("unit" . "p1") (funcall hit (expand-file-name "other/" root))))
              ;; ENV limits the search to that server, connected or not.
              (should (equal '("unit" . "p1") (funcall hit sub env)))
              (should (equal '("off" . "p4") (funcall hit (expand-file-name "deep/" sub) off)))
              (should-not (funcall hit temporary-file-directory))
              ;; A remote directory is in no project, and asking its host could hang.
              (let ((file-name-handler-alist
                     (list (cons "\\`/t3test:" (lambda (operation &rest args)
                                                (pcase operation
                                                  ('file-remote-p "/t3test:box:")
                                                  ('file-name-as-directory (car args))
                                                  (_ (error "Contacted the host for %s" operation))))))))
                (should-not (funcall hit "/t3test:box:/srv/app/")))
              ;; Both callers use it: the shell's environment lookup and the switcher's project scope.
              (with-temp-buffer
                (setq default-directory (expand-file-name "other/" root))
                (should (equal (cons env "p1") (t3-shell-switch--current-project))))
              (cl-letf (((symbol-function 't3-shell-read-environment) (lambda (&rest _) 'asked)))
                (should (eq 'asked (t3-shell--environment-for-directory sub)))
                (remhash "unit" t3-shell--projects)
                (should (eq two (t3-shell--environment-for-directory sub))))))
        (delete-directory root t)))))

(ert-deftest t3-shell-launch-options-reply-after-the-shell-closed ()
  ;; Closing a shell while its launch options are in flight drops the reply quietly.
  (t3-shell-switch-unit--with-rows (list (t3-shell-switch-unit--row "a" "Alpha"))
    (let ((shell (t3-shell-switch-unit--shell env "a")) reply called)
      (with-current-buffer shell
        (setq t3-shell--launch-options nil)
        (cl-letf (((symbol-function 't3-shell-request)
                   (lambda (_env method _params callback &rest _) (when (equal method "launch-options") (setq reply callback)))))
          (t3-shell--options (lambda (_) (setq called t)))))
      (should reply)
      (kill-buffer shell)
      (funcall reply '((models)) nil)
      (should-not called))))

(ert-deftest t3-shell-switch-thread-actions-refuse-drafts-and-blank-titles ()
  (t3-shell-switch-unit--with-rows (list (t3-shell-switch-unit--row "a" "Alpha"))
    (let ((candidate (t3-shell-switch--candidate '("unit" . "a")))
          (draft (t3-shell-switch--candidate
                  (t3-shell--session-buffer (t3-shell-make-session env nil '(:project-id "p1")))))
          calls)
      (cl-letf (((symbol-function 't3-shell-thread-call)
                 (lambda (_env id _method params _callback) (push (cons id params) calls))))
        ;; An active thread settles (the settled direction is in `t3-shell-switch-thread-actions-call-t3').
        (t3-shell-switch-settle-thread candidate)
        (should (equal '(("a" (action . "settle"))) calls))
        (should-error (t3-shell-switch-rename-thread candidate "  ") :type 'user-error)
        (should (equal "This shell has no thread yet"
                       (cadr (should-error (t3-shell-switch-archive-thread draft) :type 'user-error))))
        (should (= 1 (length calls)))))))

(ert-deftest t3-shell-switch-jump-history-keeps-the-newest-entries ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "A") (t3-shell-switch-unit--row "b" "B") (t3-shell-switch-unit--row "c" "C"))
    (let ((t3-shell-jump-history-size 2)
          (a (t3-shell-switch-unit--shell env "a"))
          (b (t3-shell-switch-unit--shell env "b"))
          (c (t3-shell-switch-unit--shell env "c")))
      (dolist (buffer (list a b c a)) (switch-to-buffer buffer) (t3-shell-switch--jump-track))
      (should (equal (list c b) t3-shell-switch--jump-history)))))

;; From a shell, the thread commands offer its own thread as the default.
(ert-deftest t3-shell-switch-thread-actions-default-to-the-current-shell ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Alpha") (t3-shell-switch-unit--row "b" "Beta"))
    (let (calls prompts)
      (cl-letf (((symbol-function 't3-shell-thread-call)
                 (lambda (_env id _method params _callback) (push (cons id params) calls)))
                ((symbol-function 'completing-read)
                 (lambda (prompt _table _pred _req _init _hist def) (push prompt prompts) def))
                ((symbol-function 'read-string) (lambda (&rest _) "Renamed")))
        (with-current-buffer (t3-shell-switch-unit--shell env "a")
          (call-interactively #'t3-shell-switch-archive-thread)
          (call-interactively #'t3-shell-switch-settle-thread)
          (call-interactively #'t3-shell-switch-rename-thread))
        (should (equal '(("a" (action . "rename") (title . "Renamed"))
                         ("a" (action . "settle"))
                         ("a" (action . "archive")))
                       calls))
        (should (member "Archive T3 thread (default Alpha): " prompts))
        ;; Outside a shell there is no default.
        (setq prompts nil)
        (with-temp-buffer
          (should-error (call-interactively #'t3-shell-switch-archive-thread)))
        (should (equal '("Archive T3 thread: ") prompts))))))

;; C-u on the switch commands displays the thread in another window.
(ert-deftest t3-shell-switch-prefix-means-other-window ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "Alpha") (t3-shell-switch-unit--row "b" "Beta"))
    (let ((alpha (t3-shell-switch-unit--shell env "a")) shown)
      (t3-shell-switch-unit--shell env "b")
      (switch-to-buffer alpha)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt table &rest _) (t3-shell-switch-unit--candidate table "Beta")))
                ((symbol-function 't3-shell--display-buffer)
                 (lambda (buffer &optional other-window) (push (cons (buffer-name buffer) other-window) shown))))
        (let ((current-prefix-arg '(4)))
          (call-interactively #'t3-shell-switch)
          (call-interactively #'t3-shell-switch-project))
        (call-interactively #'t3-shell-switch)
        (should (equal '(nil t t) (mapcar #'cdr shown)))))))

(ert-deftest t3-shell-switch-empty-choice-says-so ()
  (should (equal "Nothing chosen" (cadr (should-error (t3-shell-switch "") :type 'user-error)))))

(ert-deftest t3-shell-switch-embark-renames-with-the-sidebar-key ()
  (should (eq #'t3-shell-switch-rename-thread (lookup-key t3-shell-switch-embark-map "r")))
  (should-not (lookup-key t3-shell-switch-embark-map "C")))

(ert-deftest t3-shell-switch-viewport-counts-as-its-shell ()
  (t3-shell-switch-unit--with-rows
      (list (t3-shell-switch-unit--row "a" "A") (t3-shell-switch-unit--row "b" "B"))
    (let ((a (t3-shell-switch-unit--shell env "a"))
          (b (t3-shell-switch-unit--shell env "b"))
          (visit (lambda (buffer) (switch-to-buffer buffer) (t3-shell-switch--jump-track)))
          (default-directory temporary-file-directory)
          viewport)
      (unwind-protect
          (progn
            (funcall visit a)
            (funcall visit b)
            (setq viewport (generate-new-buffer "viewport"))
            (with-current-buffer viewport
              ;; A viewport's own mode and links, without drawing its pages.
              (setq major-mode 't3-shell-viewport-view-mode
                    t3-shell-viewport--shell b
                    t3-shell-viewport--session (buffer-local-value 't3-shell--session b)))
            (funcall visit viewport)
            ;; The thread in view is offered last.
            (should (equal (mapcar #'t3-shell-switch--buffer-target (list a b))
                           (seq-take (t3-shell-switch--targets) 2)))
            (with-current-buffer viewport
              (should (equal (cons env "p1") (t3-shell-switch--current-project))))
            (t3-shell-jump-back)
            (should (eq a (window-buffer))))
        (when viewport (kill-buffer viewport))))))

(ert-deftest t3-shell-switch-project-refuses-plainly-once-connected ()
  "A refusal after the wait for a server reads like one before it."
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:3773" :state 'connecting))
         (t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell-client-state-functions nil) (t3-shell--row-refresh-finished-hook nil)
         (default-directory temporary-file-directory)
         messages)
    (puthash (t3-shell-env-url env) env t3-shell--environments)
    (cl-letf (((symbol-function 'message)
               (lambda (format-string &rest args) (when format-string (push (apply #'format format-string args) messages)))))
      (with-temp-buffer
        (t3-shell-switch-project)
        (should-not messages)
        (setf (t3-shell-env-state env) 'disconnected)
        (run-hook-with-args 't3-shell-client-state-functions env)
        (sleep-for 0.05)
        (should (equal '("Not in a T3 project") messages))))))

;; A title is cut for display only: its last words still find the thread.
(ert-deftest t3-shell-switch-long-titles-match-past-the-cut ()
  (let ((title "Rewrite the importer so that it streams rows and never runs out of memory"))
    (t3-shell-switch-unit--with-rows
        (list (t3-shell-switch-unit--row "a" title) (t3-shell-switch-unit--row "b" "Short"))
      (let* ((table (t3-shell-switch--table #'t3-shell-switch--targets))
             (completion-styles '(substring))
             (found (completion-all-completions "out of memory" table nil 13)))
        (when (consp found) (setcdr (last found) nil))
        (should (= 1 (length found)))
        (should (equal '("unit" . "a") (t3-shell-switch--candidate-target (car found))))
        ;; It is still drawn no wider than the column.
        (with-temp-buffer
          (insert (car found))
          (let* ((cut (next-single-property-change (point-min) 'display)))
            (should (equal "…" (get-text-property cut 'display)))
            (should (< (1- cut) t3-shell-switch--title-max-width))))))))

(ert-deftest t3-shell-switch-uses-the-sidebars-status-words ()
  (let ((t3-shell-long-step-after 600))
    (pcase-dolist (`(,word ,group . ,fields)
                   '(("Input" "Input" pendingRuntimeRequest ((kind . "user_input")))
                     ("Waiting" "Waiting" pendingBackgroundTasks t)
                     ("Done" "Done" unread t)
                     ("Limited" "Limited" status "failed" lastErrorClass "usage_limit")
                     ("Working 1h" "Working" status "running" updatedAt "1h")
                     ("Ready" "Ready")))
      (when (equal "1h" (plist-get fields 'updatedAt))
        (setq fields (plist-put (copy-sequence fields) 'updatedAt (format-time-string "%FT%TZ" (time-subtract nil 3700) t))))
      (t3-shell-switch-unit--with-rows (list (apply #'t3-shell-switch-unit--row "a" "Alpha" fields))
        (let ((candidate (t3-shell-switch-unit--candidate (t3-shell-switch--table #'t3-shell-switch--targets) "Alpha"))
              (t3-shell-switch-group-by 'status))
          (should (string-match-p (format "\\` *[^ ] %s ·" word)
                                  (substring-no-properties (t3-shell-switch--annotate candidate))))
          (should (equal group (t3-shell-switch--group candidate nil))))))))
