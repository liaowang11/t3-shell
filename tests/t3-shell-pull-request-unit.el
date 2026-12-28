;;; t3-shell-pull-request-unit.el --- Reviewing and changing a pull request -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-pull-request-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell-pull-request)

(defconst t3-pull-unit--patch
  "diff --git a/src/a.ts b/src/a.ts
--- a/src/a.ts
+++ b/src/a.ts
@@ -10,4 +10,5 @@ function a()
 ten
-old eleven
+new eleven
+new twelve
 twelve
 thirteen
@@ -40,2 +41,1 @@
 forty
-gone
diff --git a/old.ts b/new.ts
similarity index 90%
rename from old.ts
rename to new.ts
--- a/old.ts
+++ b/new.ts
@@ -1 +1 @@
-before
+after
")

(defconst t3-pull-unit--ref '((projectId . "p") (host . "h") (repository . "o/r") (number . 7)))

(defconst t3-pull-unit--can
  '((actions "close" "draft") (mergeMethods "squash") (updateMethods "merge")
    (verdicts "comment" "approve" "request-changes") (edit . t) (labels . t) (reviewers . t)))

(defconst t3-pull-unit--detail
  ;; T3's details do not name the host; the page knows it from the row or link it came from.
  `((projectId . "p") (repository . "o/r") (number . 7) (title . "Fix 100%") (url . "https://h.invalid/o/r/pull/7") (state . "open") (body . "What")
    (viewer . "bo") (headSha . "abc") (headBranch . "pr-head") (baseBranch . "main") (additions . 1) (deletions . 1)
    (mergeability . "mergeable") (updatedAt . "2026-12-01T00:00:00Z") (createdAt . "2026-12-01T00:00:00Z")
    (author (login . "ann")) (can ,@t3-pull-unit--can) (capabilities (diff . t))
    (reviewThreads ((id . "t1") (path . "src/a.ts") (line . 12) (side . "right") (canReply . t) (canResolve . t)
                    (comments ((id . "r1") (body . "Why?")))))))

(defvar t3-pull-unit--requests nil "Requests held, as (METHOD PARAMS CALLBACK), newest first.")

(defun t3-pull-unit--answer (result &optional failure method)
  "Answer the newest request, or the newest of METHOD, with RESULT or FAILURE."
  (let ((request (if method (assoc method t3-pull-unit--requests) (car t3-pull-unit--requests))))
    (should request)
    (setq t3-pull-unit--requests (delq request t3-pull-unit--requests))
    (funcall (nth 2 request) result failure)))

(defmacro t3-pull-unit--with-page (&rest body)
  "Run BODY on the shown page of a pull request; `env' and `page' are bound."
  (declare (indent 0))
  `(save-window-excursion
     (let* ((directory (make-temp-file "t3-pull-unit-" t))
            (t3-shell-pull-request-file (expand-file-name "reviews.eld" directory))
            (t3-shell-pull-request--reviews 'unread)
            (t3-pull-unit--requests nil) (before (buffer-list)) page
            (env (t3-shell-env--make :url "https://h.invalid" :name "Host" :id "one" :state 'connected)))
       (cl-letf (((symbol-function 't3-shell-request)
                  (lambda (_ method params &optional callback &rest _) (push (list method params callback) t3-pull-unit--requests)))
                 ((symbol-function 't3-shell-markdown-render) #'identity)
                 ((symbol-function 'yes-or-no-p) (lambda (_) t))
                 ((symbol-function 'message) #'ignore))
         (unwind-protect
             (progn
               (t3-shell-forge-open-pull-request env "p" t3-pull-unit--ref)
               (setq page (current-buffer))
               (t3-pull-unit--answer (copy-tree t3-pull-unit--detail))
               ,@body)
           (dolist (buffer (seq-difference (buffer-list) before))
             (with-current-buffer buffer (set-buffer-modified-p nil) (let (kill-buffer-query-functions) (kill-buffer))))
           (delete-directory directory t))))))

(defun t3-pull-unit--show-diff (&optional text more)
  "Open the changes from the page and answer with TEXT and MORE."
  (call-interactively (key-binding "d"))
  (t3-pull-unit--answer-diff text more))

(defun t3-pull-unit--answer-diff (&optional text more)
  "Answer the diff asked for with TEXT and MORE."
  (t3-pull-unit--answer
   `(,@more (patch . ,(or text t3-pull-unit--patch)) (headSha . "abc") (title . "Fix 100%") (url . "https://h.invalid/o/r/pull/7")
     (viewer . "bo") (workspaceRoot . "/srv/checkout") (truncated . :false) (omitted)
     (can (verdicts "comment" "approve" "request-changes") (comment . t) (range . t)))
   nil "pr-diff"))

(defun t3-pull-unit--comment (text)
  "Comment TEXT on the line at point or the region and keep it."
  (call-interactively (key-binding "c"))
  (should (derived-mode-p 't3-shell-dashboard-compose-mode))
  (erase-buffer)
  (insert text)
  (t3-shell-dashboard-send))

(defun t3-pull-unit--region (from to)
  "Select the text from FROM to TO, as a user would."
  (goto-char (point-min)) (search-forward from) (goto-char (pos-bol))
  (push-mark (point) t t)
  (search-forward to) (goto-char (min (point-max) (1+ (pos-eol))))
  (setq transient-mark-mode t mark-active t))

(defun t3-pull-unit--shown ()
  "The text of this buffer's overlays."
  (mapconcat (lambda (o) (or (overlay-get o 'after-string) "")) (overlays-in (point-min) (point-max)) ""))

(defun t3-pull-unit--header ()
  "The header line's text; batch Emacs does not format one."
  (mapconcat (lambda (part) (pcase part (`(:eval ,form) (eval form t)) (_ part))) (ensure-list header-line-format) ""))

(ert-deftest t3-pull-request-shows-the-changes-and-goes-to-a-thread ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff)
    (should (derived-mode-p 't3-shell-pull-diff-mode))
    (should (string-search "new eleven" (buffer-string)))
    (should (string-search "Fix 100%%" (t3-pull-unit--header)))
    (should (string-search "2 files" (t3-pull-unit--header)))
    ;; RET on a review thread of the page opens its line.
    (switch-to-buffer page)
    (goto-char (point-min)) (search-forward "src/a.ts:12")
    (call-interactively (key-binding (kbd "RET")))
    (t3-pull-unit--answer-diff)
    (should (equal "+new twelve" (buffer-substring-no-properties (pos-bol) (pos-eol))))
    ;; What the host left out is said, not hidden.
    (revert-buffer)
    (t3-pull-unit--answer-diff nil '((omitted "big.json" "b.lock")))
    (should (string-search "2 files not shown" (t3-pull-unit--header)))
    (should-not (string-search "cut short" (t3-pull-unit--header)))
    (revert-buffer)
    (t3-pull-unit--answer-diff nil '((omitted "big.json") (truncated . t)))
    (should (string-search "1 file not shown · cut short" (t3-pull-unit--header)))))

(ert-deftest t3-pull-request-review-is-sent-whole-and-pinned ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff)
    (let ((diff (current-buffer)))
      (goto-char (point-min)) (search-forward "-old eleven")
      (t3-pull-unit--comment "Why drop it?")
      ;; Nothing is sent, and the comment shows below its line.
      (should-not t3-pull-unit--requests)
      (switch-to-buffer diff)
      (should (string-search "Why drop it?" (t3-pull-unit--shown)))
      (t3-pull-unit--region "+new eleven" "\n twelve")
      (t3-pull-unit--comment "Both lines\n\nand why")
      (switch-to-buffer diff)
      (goto-char (point-min)) (search-forward "+after")
      (t3-pull-unit--comment "Renamed")
      (switch-to-buffer diff)
      (should (string-search "3 pending" (t3-pull-unit--header)))
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Approve")))
        (call-interactively (key-binding (kbd "C-c C-c"))))
      (let ((draft (current-buffer)))
        ;; An approval needs no summary.
        (t3-shell-dashboard-send)
        (pcase-let ((`(,method ,params ,_) (car t3-pull-unit--requests)))
          (should (equal "pr-review" method))
          (should (equal "approve" (alist-get 'verdict params)))
          (should (equal "abc" (alist-get 'expectedHeadSha params)))
          (should (equal "" (alist-get 'body params)))
          (should (equal 7 (alist-get 'number params)))
          (should (equal
                   '[((path . "src/a.ts") (position (kind . "deleted") (oldLine . 11)) (body . "Why drop it?"))
                     ((path . "src/a.ts") (startPosition (kind . "added") (newLine . 11))
                      (position (kind . "context") (oldLine . 12) (newLine . 13) (side . "right")) (body . "Both lines\n\nand why"))
                     ((path . "new.ts") (oldPath . "old.ts") (position (kind . "added") (newLine . 1)) (body . "Renamed"))]
                   (alist-get 'comments params))))
        ;; Refused: nothing is lost.
        (t3-pull-unit--answer nil "The pull request has new commits.")
        (should (buffer-live-p draft))
        (should (= 3 (length (t3-shell-pull-request--pending env t3-pull-unit--ref))))
        (with-current-buffer draft (insert "Looks good") (t3-shell-dashboard-send))
        (should (equal "Looks good" (alist-get 'body (nth 1 (car t3-pull-unit--requests)))))
        (t3-pull-unit--answer nil)
        (should-not (buffer-live-p draft))
        (should-not (t3-shell-pull-request--pending env t3-pull-unit--ref))
        (with-current-buffer diff (should-not (string-search "Why drop it?" (t3-pull-unit--shown))))
        ;; The page is read again.
        (should (assoc "pr-detail" t3-pull-unit--requests))))))

(ert-deftest t3-pull-request-pending-comments-outlive-buffers-and-emacs ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff)
    (search-forward "+new twelve")
    (t3-pull-unit--comment "Keep me")
    (mapc #'kill-buffer (seq-filter (lambda (b) (with-current-buffer b (derived-mode-p 't3-shell-pull-diff-mode))) (buffer-list)))
    ;; As after a restart.
    (setq t3-shell-pull-request--reviews 'unread)
    (switch-to-buffer page)
    (t3-shell-dashboard-refresh)
    (t3-pull-unit--answer (copy-tree t3-pull-unit--detail))
    (should (string-search "1 comment not submitted" (buffer-string)))
    (t3-pull-unit--show-diff)
    (should (string-search "Keep me" (t3-pull-unit--shown)))
    ;; `c' on its line edits it, `x' takes it away.
    (goto-char (point-min)) (search-forward "+new twelve")
    (let ((diff (current-buffer)))
      (call-interactively (key-binding "c"))
      (should (equal "Keep me" (buffer-string)))
      (goto-char (point-max)) (insert ", please")
      (t3-shell-dashboard-send)
      (switch-to-buffer diff)
      (should (= 1 (length (t3-shell-pull-request--pending env t3-pull-unit--ref))))
      (should (string-search "Keep me, please" (t3-pull-unit--shown)))
      (call-interactively (key-binding "x"))
      (should (equal "Keep me, please" (current-kill 0)))
      (should-not (t3-shell-pull-request--pending env t3-pull-unit--ref))
      (should (equal "" (t3-pull-unit--shown)))
      (should-error (call-interactively (key-binding "x")) :type 'user-error))))

(ert-deftest t3-pull-request-comment-refuses-what-a-host-cannot-take ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff)
    ;; Outside a hunk, and over two hunks.
    (goto-char (point-min))
    (should-error (call-interactively (key-binding "c")) :type 'user-error)
    (t3-pull-unit--region "+new twelve" " forty")
    (should-error (call-interactively (key-binding "c")) :type 'user-error)
    (deactivate-mark)
    ;; A host without ranges takes single lines.
    (revert-buffer)
    (t3-pull-unit--answer-diff nil '((can (verdicts "comment") (comment . t) (range . :false))))
    (t3-pull-unit--region "+new eleven" "+new twelve")
    (should-error (call-interactively (key-binding "c")) :type 'user-error)
    (deactivate-mark)
    (revert-buffer)
    (t3-pull-unit--answer-diff nil '((can (verdicts) (comment . :false))))
    (goto-char (point-min)) (search-forward "+new twelve")
    (should-error (call-interactively (key-binding "c")) :type 'user-error)
    (should-error (call-interactively (key-binding (kbd "C-c C-c"))) :type 'user-error)))

(ert-deftest t3-pull-request-review-says-when-the-code-moved-on ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff)
    (search-forward "+new twelve")
    (let ((diff (current-buffer)) asked)
      (t3-pull-unit--comment "Old remark")
      (switch-to-buffer diff)
      (revert-buffer)
      (t3-pull-unit--answer-diff nil '((headSha . "def")))
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Comment"))
                ((symbol-function 'yes-or-no-p) (lambda (text) (setq asked text) t)))
        (call-interactively (key-binding (kbd "C-c C-c")))
        (t3-shell-dashboard-send))
      (should (string-search "older version" asked))
      (should (equal "def" (alist-get 'expectedHeadSha (nth 1 (car t3-pull-unit--requests))))))))

(defun t3-pull-unit--review (verdict)
  "Start a review with VERDICT here and send it as it is."
  (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) verdict)))
    (call-interactively (key-binding (kbd "C-c C-c"))))
  (t3-shell-dashboard-send))

(ert-deftest t3-pull-request-late-answer-does-not-replace-a-newer-one ()
  (t3-pull-unit--with-page
    (call-interactively (key-binding "d"))
    (let ((slow (pop t3-pull-unit--requests)))
      (revert-buffer)
      (t3-pull-unit--answer-diff nil '((headSha . "new")))
      (funcall (nth 2 slow) `((patch . ,t3-pull-unit--patch) (headSha . "old") (title . "Old")) nil))
    (should (equal "new" (alist-get 'headSha (plist-get t3-shell-diff--context :result))))
    ;; Another server at the address gets no request.
    (setf (t3-shell-env-id env) "two")
    (setq t3-pull-unit--requests nil)
    (revert-buffer)
    (should-not t3-pull-unit--requests)
    (should (string-search "new eleven" (buffer-string)))))

(ert-deftest t3-pull-request-range-that-ends-on-a-removed-line ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff "diff --git a/a b/a
--- a/a
+++ b/a
@@ -1,3 +1,3 @@
+zero
 one
-two
 three
")
    (let ((diff (current-buffer)))
      (t3-pull-unit--region " one" "-two")
      (t3-pull-unit--comment "Both")
      (switch-to-buffer diff)
      (t3-pull-unit--region "+zero" "-two")
      (should-error (call-interactively (key-binding "c")) :type 'user-error)
      (deactivate-mark)
      (t3-pull-unit--review "Comment"))
    (should (equal '((startPosition (kind . "context") (oldLine . 1) (newLine . 2) (side . "left")) (position (kind . "deleted") (oldLine . 2)))
                   (seq-filter (lambda (field) (memq (car field) '(startPosition position)))
                               (aref (alist-get 'comments (nth 1 (car t3-pull-unit--requests))) 0))))))

(ert-deftest t3-pull-request-comment-whose-line-is-gone-is-shown-and-removable ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff)
    (search-forward "+after")
    (let ((diff (current-buffer)))
      (t3-pull-unit--comment "Lost remark")
      (switch-to-buffer diff)
      (revert-buffer)
      (t3-pull-unit--answer-diff "diff --git a/z b/z\n--- a/z\n+++ b/z\n@@ -1 +1 @@\n-a\n+b\n" '((headSha . "def")))
      (let ((shown (mapconcat (lambda (o) (or (overlay-get o 'before-string) "")) (overlays-in (point-min) (point-max)) "")))
        (should (string-search "new.ts:1" shown))
        (should (string-search "Lost remark" shown)))
      (cl-letf (((symbol-function 'completing-read) (lambda (_ table &rest _) (car (all-completions "" table)))))
        ;; From the page too.
        (switch-to-buffer page)
        (should (equal "This pull request" (t3-shell-actions--group (assoc "Remove a comment not submitted" (t3-shell-actions--choices)))))
        (call-interactively #'t3-shell-pull-diff-remove-comment)
        (should (equal "Lost remark" (current-kill 0)))
        (should-not (t3-shell-pull-request--pending env t3-pull-unit--ref))
        (should-error (call-interactively #'t3-shell-pull-diff-remove-comment) :type 'user-error)))))

(ert-deftest t3-pull-request-refused-review-goes-out-again-for-the-new-head ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff)
    (let ((diff (current-buffer)) draft)
      (t3-pull-unit--review "Approve")
      (setq draft (current-buffer))
      (t3-pull-unit--answer nil "The pull request has new commits.")
      (switch-to-buffer diff)
      (revert-buffer)
      (t3-pull-unit--answer-diff nil '((headSha . "def")))
      (switch-to-buffer draft)
      (t3-shell-dashboard-send)
      (should (equal "def" (alist-get 'expectedHeadSha (nth 1 (car t3-pull-unit--requests))))))))

(ert-deftest t3-pull-request-review-that-says-nothing-is-not-sent ()
  (t3-pull-unit--with-page
    (should-error (t3-pull-unit--review "Request changes") :type 'user-error)
    (should-not t3-pull-unit--requests)
    ;; Some hosts want a summary even with comments.
    (switch-to-buffer page)
    (t3-pull-unit--show-diff nil '((can (verdicts "request-changes") (summaryRequired "request-changes") (comment . t))))
    (search-forward "+after")
    (let ((diff (current-buffer)))
      (t3-pull-unit--comment "No")
      (switch-to-buffer diff)
      (should-error (t3-pull-unit--review "Request changes") :type 'user-error)
      (should-not t3-pull-unit--requests))))

(ert-deftest t3-pull-request-review-stays-with-its-server ()
  (t3-pull-unit--with-page
    (cl-letf (((symbol-function 't3-shell-read-choice)
               ;; Another server answers there while the menu is open.
               (lambda (&rest _) (setf (t3-shell-env-id env) "two") "Comment")))
      (should-error (t3-shell-pull-request-review) :type 'user-error)
      (should-not (derived-mode-p 't3-shell-dashboard-compose-mode)))))

(ert-deftest t3-pull-request-comment-of-another-emacs-survives-a-review ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff)
    (search-forward "+after")
    (let ((diff (current-buffer)))
      (t3-pull-unit--comment "Mine")
      (switch-to-buffer diff)
      (t3-pull-unit--review "Comment")
      (let ((t3-shell-pull-request--reviews 'unread))
        (t3-shell-pull-request--keep env t3-pull-unit--ref
                                     (lambda (all) (append all '((:path "new.ts" :end (?+ 1 1) :body "Theirs" :head "abc"))))))
      (t3-pull-unit--answer nil)
      (should (equal '("Theirs") (mapcar (lambda (comment) (plist-get comment :body))
                                         (t3-shell-pull-request--pending env t3-pull-unit--ref)))))))

(ert-deftest t3-pull-request-return-follows-a-button-of-a-thread ()
  (t3-pull-unit--with-page
    (let ((detail (copy-tree t3-pull-unit--detail)))
      (setf (alist-get 'isResolved (car (alist-get 'reviewThreads detail))) t)
      (t3-shell-dashboard-refresh)
      (t3-pull-unit--answer detail))
    (goto-char (point-min)) (search-forward "Show 1") (backward-char)
    ;; Evil runs the command itself, not the button's own key.
    (call-interactively #'t3-shell-forge-visit)
    (should (eq page (current-buffer)))
    (should (string-search "Why?" (buffer-string)))
    ;; A link in what someone wrote is no button.
    (let ((inhibit-read-only t) followed)
      (goto-char (point-max))
      (insert (propertize "docs" 't3-shell-link "https://docs.invalid" 't3-shell-forge-thread '((id . "x"))))
      (backward-char)
      (cl-letf (((symbol-function 't3-shell-markdown-follow-link) (lambda (&rest _) (setq followed t))))
        (call-interactively #'t3-shell-forge-visit))
      (should followed))))

(ert-deftest t3-pull-request-source-in-a-subfolder-project ()
  (t3-pull-unit--with-page
    (let* ((root (file-name-as-directory directory)) (file (expand-file-name "src/a.ts" root)))
      (make-directory (file-name-directory file) t)
      (with-temp-file file (insert "x\n"))
      (setf (t3-shell-env-url env) "http://127.0.0.1:1")
      (t3-pull-unit--show-diff nil `((workspaceRoot . ,(expand-file-name "app" root)) (folder . "app")))
      (search-forward "+new twelve")
      (call-interactively (key-binding (kbd "RET")))
      (should (equal (file-truename file) (file-truename buffer-file-name))))))

(ert-deftest t3-pull-request-source-opens-in-the-checkout-on-this-machine ()
  (t3-pull-unit--with-page
    (let* ((root (file-name-as-directory directory)) (file (expand-file-name "src/a.ts" root)))
      (make-directory (file-name-directory file) t)
      (with-temp-file file (dotimes (n 20) (insert (format "line %d\n" (1+ n)))))
      (setf (t3-shell-env-url env) "http://127.0.0.1:1")
      (t3-pull-unit--show-diff nil `((workspaceRoot . ,root)))
      (search-forward "+new twelve")
      (call-interactively (key-binding (kbd "RET")))
      (should (equal (file-truename file) (file-truename buffer-file-name)))
      (should (equal "line 12" (buffer-substring (pos-bol) (pos-eol))))
      ;; Without one here, say so; never open a namesake.
      (setf (t3-shell-env-url env) "https://h.invalid")
      (switch-to-buffer (seq-find (lambda (b) (with-current-buffer b (derived-mode-p 't3-shell-pull-diff-mode))) (buffer-list)))
      (should-error (call-interactively (key-binding (kbd "RET"))) :type 'user-error)
      (let ((t3-shell-remote-file-name-function (lambda (_env workspace path) (expand-file-name path workspace))))
        (call-interactively (key-binding (kbd "RET")))
        (should (equal (file-truename file) (file-truename buffer-file-name)))))))

(defun t3-pull-unit--act (label &rest answers)
  "Choose LABEL in Actions here, then give ANSWERS to the questions that follow."
  (let ((asked nil) (answers (cons label answers)))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (prompt table &rest _)
                 (push (cons prompt (all-completions "" table)) asked)
                 (let ((answer (pop answers)))
                   (should (or (null answer) (member answer (cdar asked))))
                   (or answer (error "Asked more than expected: %s" prompt)))))
              ((symbol-function 't3-shell--continue-later) #'funcall))
      (call-interactively (key-binding (kbd "C-c ."))))
    (should-not answers)
    (nreverse asked)))

(ert-deftest t3-pull-request-work-lands-in-an-unsent-draft ()
  (t3-pull-unit--with-page
    (let ((places (cdadr (t3-pull-unit--act "Fix failing checks and review comments" "New thread in its own worktree"))))
      (should (member "New thread in the project's own checkout" places)))
    (let ((request (assoc "pr-work" t3-pull-unit--requests)))
      (should (equal `(,@t3-pull-unit--ref (task . "fix") (checkout . "worktree")) (nth 1 request))))
    (cl-letf (((symbol-function 't3-shell--continue-later) #'funcall))
      (t3-pull-unit--answer '((prompt . "Fix it.\n> bo: Why?") (url . "https://h.invalid/o/r/pull/7") (offHead . :false)
                              (workspaceStrategy (type . "existing_worktree") (branch . "pr-head") (worktreePath . "/srv/w")))
                            nil "pr-work"))
    (should (derived-mode-p 't3-shell-mode))
    (should (equal "Fix it.\n> bo: Why?\n" (t3-shell--input)))
    (let ((draft (t3-shell-session-draft t3-shell--session)))
      (should (equal "p" (plist-get draft :project-id)))
      (should (equal "https://h.invalid/o/r/pull/7" (plist-get draft :pull-request-url)))
      (should (equal "/srv/w" (t3-shell-get (plist-get draft :workspace-strategy) 'worktreePath))))
    (should-not (assoc "launch" t3-pull-unit--requests))))

(ert-deftest t3-pull-request-work-stays-with-its-server ()
  (t3-pull-unit--with-page
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (setf (t3-shell-env-id env) "two") t)))
      (should-error (t3-pull-unit--act "Check out this pull request" "New thread in the project's own checkout") :type 'user-error))
    (should-not (assoc "pr-work" t3-pull-unit--requests))
    (setf (t3-shell-env-id env) "one")
    (switch-to-buffer page)
    (t3-pull-unit--act "Ask an agent about this pull request")
    (setf (t3-shell-env-id env) "two")
    (cl-letf (((symbol-function 't3-shell--continue-later) #'funcall)
              ((symbol-function 't3-shell-new) (lambda (&rest _) (ert-fail "A draft on another server"))))
      (should-error (t3-pull-unit--answer '((prompt . "About #7.") (url . "u")) nil "pr-work") :type 'user-error))))

(ert-deftest t3-pull-request-conflicts-are-offered-from-its-changes-too ()
  (t3-pull-unit--with-page
    (t3-pull-unit--show-diff nil '((state . "open") (mergeability . "conflicting") (headBranch . "pr-head")))
    (t3-pull-unit--act "Resolve conflicts with the base branch" "New thread in its own worktree")
    (should (equal "conflicts" (alist-get 'task (nth 1 (assoc "pr-work" t3-pull-unit--requests)))))
    (revert-buffer)
    (t3-pull-unit--answer-diff nil '((state . "merged") (mergeability . "unknown")))
    (let ((labels (mapcar #'car (t3-shell-pull-request-choices))))
      (should-not (member "Fix failing checks and review comments" labels))
      (should-not (member "Resolve conflicts with the base branch" labels)))))

(ert-deftest t3-pull-request-work-can-go-on-in-a-thread-of-it ()
  (t3-pull-unit--with-page
    (cl-letf* ((link '((host . "h") (repository . "o/r") (number . 7)))
               ((symbol-function 't3-shell-row-list)
                (lambda (_) `(((id . "a") (title . "Its thread") (pullRequests ,link))
                              ((id . "b") (title . "Put away") (archivedAt . "2026-12-01T00:00:00Z") (pullRequests ,link))
                              ((id . "c") (title . "Dismissed") (pullRequests ((source . "stack-dismissed") ,@link)))
                              ((id . "d") (title . "Other") (pullRequests ((number . 8) ,@link))))))
               (opened nil) (shell (generate-new-buffer "shell"))
               ((symbol-function 't3-shell-open-thread) (lambda (_ id &rest _) (setq opened id) shell))
               ((symbol-function 't3-shell--stage-text) (lambda (buffer text &rest _) (with-current-buffer buffer (insert text)))))
      ;; A question changes no checkout, so there is one kind of new thread.
      (should (equal '("New thread" "In thread: Its thread")
                     (cdadr (t3-pull-unit--act "Ask an agent about this pull request" "In thread: Its thread"))))
      (should (equal `(,@t3-pull-unit--ref (task . "ask")) (nth 1 (assoc "pr-work" t3-pull-unit--requests))))
      (cl-letf (((symbol-function 't3-shell--continue-later) #'funcall))
        (t3-pull-unit--answer '((prompt . "About #7.") (url . "u")) nil "pr-work"))
      (should (equal "a" opened))
      (should (equal "About #7." (with-current-buffer shell (buffer-string)))))))

(ert-deftest t3-pull-request-checkout-here-asks-and-says-why-it-failed ()
  (t3-pull-unit--with-page
    (let (said asked)
      (cl-letf (((symbol-function 'message) (lambda (format &rest args) (push (apply #'format format args) said)))
                ((symbol-function 'yes-or-no-p) (lambda (prompt) (push prompt asked) nil)))
        (should-error (t3-pull-unit--act "Check out this pull request" "New thread in the project's own checkout") :type 'user-error)
        (should (string-search "pr-head" (car asked)))
        (should-not (assoc "pr-work" t3-pull-unit--requests))
        (t3-pull-unit--act "Check out this pull request" "New thread in its own worktree")
        (t3-pull-unit--answer nil "The branch is gone." "pr-work")
        (should (equal "T3: The branch is gone." (car said)))
        (should (eq page (current-buffer)))))))

(ert-deftest t3-pull-request-edits-its-texts-and-own-comments ()
  (t3-pull-unit--with-page
    (let ((detail (copy-tree t3-pull-unit--detail)))
      (setf (alist-get 'comments detail) '(((id . "c1") (kind . "issue-comment") (body . "My wors") (canEdit . t) (author (login . "bo")))
                                           ((id . "c2") (kind . "issue-comment") (body . "Theirs") (canEdit . :false) (author (login . "ann")))))
      (t3-shell-dashboard-refresh)
      (t3-pull-unit--answer detail))
    (goto-char (point-min)) (search-forward "My wors")
    (call-interactively (key-binding "e"))
    (should (equal "My wors" (buffer-string)))
    (goto-char (point-max)) (insert "e")
    (let ((editor (current-buffer)))
      (t3-shell-dashboard-send)
      (should (equal `(,@t3-pull-unit--ref (commentId . "c1") (kind . "issue-comment") (body . "My worse"))
                     (nth 1 (assoc "pr-update-comment" t3-pull-unit--requests))))
      (t3-pull-unit--answer nil "No." "pr-update-comment")
      (should (equal "My worse" (with-current-buffer editor (buffer-string)))))
    ;; Anywhere else: the title or the description.
    (switch-to-buffer page)
    (goto-char (point-min)) (search-forward "Theirs")
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Title"))) (call-interactively (key-binding "e")))
    (should (equal "Fix 100%" (buffer-string)))
    (goto-char (point-max)) (insert "\nof it")
    (t3-shell-dashboard-send)
    (should (equal `(,@t3-pull-unit--ref (title . "Fix 100% of it") (was (title . "Fix 100%"))) (nth 1 (assoc "pr-update" t3-pull-unit--requests))))
    (switch-to-buffer page)
    (goto-char (point-min))
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Description"))) (call-interactively (key-binding "e")))
    (should (equal "What" (buffer-string)))
    (erase-buffer)
    (t3-shell-dashboard-send)
    (should (equal `(,@t3-pull-unit--ref (body . "") (was (body . "What"))) (nth 1 (assoc "pr-update" t3-pull-unit--requests))))))

(ert-deftest t3-pull-request-people-and-labels-are-edited-as-a-list ()
  (t3-pull-unit--with-page
    (let (initial)
      (cl-letf (((symbol-function 't3-shell--continue-later) #'funcall)
                ((symbol-function 'completing-read-multiple)
                 (lambda (_prompt _table _predicate _require text &rest _) (setq initial text) '("ann" "new"))))
        (call-interactively #'t3-shell-pull-request-set-reviewers)
        (t3-pull-unit--answer '((names "ann" "cy" "dee") (current "ann" "cy")) nil "pr-reviewers")
        (should (equal "ann,cy," initial))
        (should (equal `(,@t3-pull-unit--ref (add . ["new"]) (remove . ["cy"])) (nth 1 (assoc "pr-set-reviewers" t3-pull-unit--requests))))
        ;; A name the prompt cannot show, for its comma, is left alone.
        (switch-to-buffer page)
        (setq t3-pull-unit--requests nil)
        (with-current-buffer page (setq t3-shell-forge--writing nil))
        (call-interactively #'t3-shell-pull-request-set-labels)
        (t3-pull-unit--answer '((names "a,b" "ann" "new") (current "a,b" "ann" "new")) nil "pr-labels")
        (should (equal "ann,new," initial))
        ;; Nothing changed, so nothing is sent.
        (should-not (assoc "pr-set-labels" t3-pull-unit--requests))))))

(defmacro t3-pull-unit--with-thread (links row &rest body)
  "Run BODY in the shell of a thread with LINKS and ROW's other properties."
  (declare (indent 2))
  `(let* ((env (t3-shell-env--make :url "https://h.invalid" :name "Host" :id "one" :state 'connected
                                   :capabilities '((threadPullRequestWatch . t))))
          (session (t3-shell-make-session env "thread"))
          (row (append ,row `((id . "thread") (projectId . "p") (pullRequests ,@,links)))) requests)
     (with-temp-buffer
       (setq-local t3-shell--session session major-mode 't3-shell-mode)
       (setf (t3-shell-session-buffer session) (current-buffer))
       (cl-letf (((symbol-function 't3-shell-session-row) (lambda (_) row))
                 ((symbol-function 't3-shell-request)
                  (lambda (_ method params &optional callback &rest _) (push (cons method params) requests) (when callback (funcall callback nil nil)))))
         ,@body))))

(ert-deftest t3-pull-request-thread-links-are-listed-watched-and-unlinked ()
  (let ((open '((host . "h") (repository . "o/r") (number . 7) (url . "https://h/7") (source . "manual") (snapshot (title . "First") (state . "open"))))
        (watched '((host . "h") (repository . "o/r") (number . 8) (url . "https://h/8") (watch (startedAt . "x")) (snapshot (title . "Second") (state . "open"))))
        (gone '((host . "h") (repository . "o/r") (number . 9) (url . "https://h/9") (source . "stack-dismissed"))))
    (t3-pull-unit--with-thread (list open watched gone) nil
      (cl-flet ((act (&rest answers)
                  (let (asked)
                    (cl-letf (((symbol-function 'completing-read)
                               (lambda (_ table &rest _) (push (all-completions "" table) asked) (pop answers))))
                      (call-interactively #'t3-shell-thread-pull-requests))
                    (nreverse asked))))
        (should (equal '(("#7: First · Open" "#8: Second · Open · Watched" "Link another pull request")
                         ("Read it here" "Open it in the browser" "Watch it for changes" "Unlink it from this thread"))
                       (act "#7: First · Open" "Watch it for changes")))
        (should (equal '("thread-pr-watch" (threadId . "thread") (host . "h") (repository . "o/r") (number . 7) (watching . t)) (car requests)))
        (should (member "Stop watching it" (nth 1 (act "#8: Second · Open · Watched" "Stop watching it"))))
        (should (equal :false (alist-get 'watching (cdar requests))))
        (act "#7: First · Open" "Unlink it from this thread")
        (should (equal '("thread-pr-unlink" (threadId . "thread") (host . "h") (repository . "o/r") (number . 7)) (car requests)))
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) " #12 "))) (act "Link another pull request"))
        (should (equal '("thread-pr-link" (threadId . "thread") (reference . "#12")) (car requests)))))))

(ert-deftest t3-pull-request-watching-needs-a-server-and-a-thread-that-can ()
  (let ((links '(((host . "h") (repository . "o/r") (number . 7) (url . "https://h/7") (snapshot (title . "First") (state . "open"))))) offered)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_ table &rest _) (setq offered (all-completions "" table)) (if (member "Read it here" offered) "" (car offered)))))
      (dolist (row '(((shelf . "settled")) ((archivedAt . "2026-12-01T00:00:00Z")) ((lineage (relationshipToParent . "subagent")))))
        (t3-pull-unit--with-thread links row
          (ignore-error user-error (t3-shell-thread-pull-requests))
          (should (member "Unlink it from this thread" offered))
          (should-not (member "Watch it for changes" offered))))
      (t3-pull-unit--with-thread links nil
        (setf (t3-shell-env-capabilities env) nil)
        (ignore-error user-error (t3-shell-thread-pull-requests))
        (should-not (member "Watch it for changes" offered))))))

(ert-deftest t3-pull-request-unlinked-one-does-not-come-back-from-its-branch ()
  (let ((branch '((repository . "O/r") (number . 9) (title . "Mine") (url . "https://h/9") (state . "open")))
        (dismissed '((host . "h") (repository . "o/r") (number . 9) (url . "https://h/9") (source . "stack-dismissed"))))
    (cl-letf (((symbol-function 't3-shell-session-thread) (lambda (_) `((pullRequests ,dismissed) (branchPullRequest . ,branch)))))
      (t3-pull-unit--with-thread nil nil (should-not (t3-shell--pull-request session))))
    (cl-letf (((symbol-function 't3-shell-session-thread) (lambda (_) `((branchPullRequest . ,branch)))))
      (t3-pull-unit--with-thread nil nil (should (equal 9 (alist-get 'number (t3-shell--pull-request session))))))))
