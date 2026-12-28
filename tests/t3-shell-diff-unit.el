;;; t3-shell-diff-unit.el --- Reading and commenting on changes -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-diff-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)
(require 't3-shell-review)

(defconst t3-shell-diff-unit--patch
  "diff --git a/src/one file.el b/src/one file.el
--- a/src/one file.el
+++ b/src/one file.el
@@ -10,4 +10,5 @@ (defun a ()
 ten
-old eleven
+new eleven
+new twelve
 twelve
 thirteen
@@ -40,2 +41,1 @@
 forty
-gone
diff --git a/two.md b/two.md
--- a/two.md
+++ b/two.md
@@ -1 +1 @@
-```a
+```b
")

(defmacro t3-shell-diff-unit--with-diff (&rest body)
  "Run BODY in the diff `diff' of the checkout of the thread shell `shell'.
Requests are held in `requests' as (METHOD PARAMS CALLBACK), newest first."
  (declare (indent 0))
  `(save-window-excursion
     (let* ((t3-shell--sessions nil) (requests nil) diff
            (env (t3-shell-env--make :url "https://h.invalid" :name "Host" :state 'connected :id "h"))
            (session (t3-shell-make-session env "th"))
            (shell (t3-shell--session-buffer session)))
       (setf (t3-shell-session-projection session)
             '((thread . ((id . "th") (projectId . "p") (title . "Fix 100%") (worktreePath . "/srv/checkout")))))
       (cl-letf (((symbol-function 't3-shell-request)
                  (lambda (_ method params &optional callback &rest _)
                    (unless (equal method "close") (push (list method params callback) requests))))
                 ((symbol-function 'message) #'ignore))
         (unwind-protect
             (progn
               (switch-to-buffer shell)
               (t3-shell-review--checkout-diff session "Host" "/srv/checkout")
               (setq diff (current-buffer))
               ,@body)
           (when (buffer-live-p diff) (kill-buffer diff))
           (when (buffer-live-p shell) (kill-buffer shell)))))))

(defun t3-shell-diff-unit--reply (requests &optional text)
  "Answer the newest of REQUESTS with TEXT."
  (funcall (nth 2 (car requests)) `((diff . ,(or text t3-shell-diff-unit--patch))) nil))

(ert-deftest t3-shell-diff-shows-at-once-in-one-buffer-and-never-takes-focus ()
  (t3-shell-diff-unit--with-diff
    (should (derived-mode-p 't3-shell-diff-mode))
    (should (string-search "Loading" header-line-format))
    (switch-to-buffer shell)
    (t3-shell-diff-unit--reply requests)
    (should (eq shell (window-buffer)))
    (with-current-buffer diff (should (string-search "new eleven" (buffer-string))))
    ;; The next look at the same checkout uses the same buffer.
    (t3-shell-review--checkout-diff session "Host" "/srv/checkout")
    (should (eq diff (current-buffer)))
    ;; Refreshing stays on the file and line being read.
    (goto-char (point-min)) (search-forward "+```b")
    (revert-buffer)
    (t3-shell-diff-unit--reply requests (concat "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-1\n+2\n" t3-shell-diff-unit--patch))
    (should (looking-back "^[+]```b" (pos-bol)))
    ;; A failed refresh keeps the text.
    (revert-buffer)
    (funcall (nth 2 (car requests)) nil "Offline")
    (should (string-search "new eleven" (buffer-string)))))

(ert-deftest t3-shell-diff-has-diff-modes-reading-keys-and-no-patching ()
  (t3-shell-diff-unit--with-diff
    (t3-shell-diff-unit--reply requests)
    (cl-flet ((key (k) (let ((command (key-binding (kbd k)))) (or (command-remapping command) command))))
      (should (eq 'diff-hunk-next (key "n")))
      (should (eq 'diff-hunk-prev (key "p")))
      (should (eq 'diff-file-next (key "N")))
      (should (eq 'diff-file-prev (key "P")))
      (should (eq 'diff-hunk-kill (key "k")))
      (should (eq 't3-shell-diff-goto-source (key "RET")))
      (should (eq 't3-shell-diff-comment (key "c")))
      (should (eq 'revert-buffer (key "g")))
      (should (eq 'quit-window (key "q")))
      (should (eq 't3-shell-diff-goto-file (key "M-g f")))
      (dolist (k '("u" "@" "v" "A" "C-c C-a" "C-c C-t" "C-c C-e"))
        (should (memq (key k) '(t3-shell-diff-refuse undefined nil)))))
    ;; The keys work in the read-only buffer, and files are found after hiding a hunk.
    (goto-char (point-min))
    (call-interactively (key-binding (kbd "n")))
    (call-interactively (key-binding (kbd "k")))
    (should-not (string-search "new eleven" (buffer-string)))
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "two.md")))
      (call-interactively (key-binding (kbd "M-g f"))))
    (should (looking-at "diff --git a/two.md"))))

(ert-deftest t3-shell-diff-ret-opens-the-changed-line ()
  (t3-shell-diff-unit--with-diff
    (t3-shell-diff-unit--reply requests)
    (let (opened)
      (cl-letf (((symbol-function 't3-shell--follow-source-link)
                 (lambda (dest _env owner source own) (push (list dest owner source own) opened))))
        (dolist (case '(("^[+]new twelve" . "src/one%20file.el:12") ("^-old eleven" . "src/one%20file.el:11")
                        ("^ thirteen" . "src/one%20file.el:14") ("^-gone" . "src/one%20file.el:42")
                        ("^[+][+][+] b/two" . "two.md") ("^[+]```b" . "two.md:1")))
          (goto-char (point-min)) (re-search-forward (car case))
          (call-interactively #'t3-shell-diff-goto-source)
          (should (equal (list (cdr case) "h" "th" session) (car opened))))))))

;; Git names files from the repository's root, links from the checkout.
(ert-deftest t3-shell-diff-ret-in-a-subfolder-project ()
  (t3-shell-diff-unit--with-diff
    (funcall (nth 2 (car requests)) `((diff . ,t3-shell-diff-unit--patch) (folder . "src")) nil)
    (let (opened)
      (cl-letf (((symbol-function 't3-shell--follow-source-link) (lambda (dest &rest _) (setq opened dest))))
        (dolist (case '(("^[+]new twelve" . "one%20file.el:12") ("^[+]```b" . "../two.md:1")))
          (goto-char (point-min)) (re-search-forward (car case))
          (call-interactively #'t3-shell-diff-goto-source)
          (should (equal (cdr case) opened)))))
    ;; The agent works in the checkout too, so a comment names the file from there.
    (goto-char (point-min)) (search-forward "+new twelve")
    (should (equal "@one file.el:L12" (car (t3-shell-diff--range (pos-bol) (1+ (pos-eol))))))))

(ert-deftest t3-shell-diff-comment-joins-the-draft-being-composed ()
  "Returning from the diff to compose and sending includes the comment."
  (require 't3-shell-viewport)
  (t3-shell-diff-unit--with-diff
    (t3-shell-diff-unit--reply requests)
    (let ((view (t3-shell-viewport-buffer shell)) sent)
      (unwind-protect
          (progn
            (with-current-buffer view
              (t3-shell-viewport--enter-compose)
              (insert "Please fix this"))
            (goto-char (point-min)) (search-forward "+new eleven")
            (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Use a constant")))
              (call-interactively #'t3-shell-diff-comment))
            (should (eq diff (current-buffer)))
            (with-current-buffer view
              (cl-letf (((symbol-function 't3-shell-send-input)
                         (lambda (&rest _) (setq sent (t3-shell--input)) (t3-shell--set-input ""))))
                (t3-shell-viewport-compose-submit)))
            (should (equal "Please fix this\n@src/one file.el:L11\n```diff\n+new eleven\n```\nUse a constant\n" sent))
            (should (string-empty-p (with-current-buffer shell (t3-shell--input)))))
        (kill-buffer view)))))

(ert-deftest t3-shell-diff-comments-gather-in-the-threads-draft ()
  "Comments name the file and lines, quote the diff, and send nothing."
  (t3-shell-diff-unit--with-diff
    (t3-shell-diff-unit--reply requests)
    (setq requests nil)
    (let ((comment "Use a constant") (windows (current-window-configuration)))
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) comment)))
        (cl-flet ((draft () (with-current-buffer shell (t3-shell--input))))
          (goto-char (point-min)) (search-forward "+new eleven")
          (call-interactively (key-binding (kbd "c")))
          (should (equal "@src/one file.el:L11\n```diff\n+new eleven\n```\nUse a constant" (string-trim (draft))))
          (should (compare-window-configurations windows (current-window-configuration)))
          ;; A region covers whole lines; the last one only if the region reaches into it.
          (goto-char (point-min)) (search-forward "old el")
          (set-mark (point)) (activate-mark) (search-forward "\n twelve\n")
          (setq comment "Why?")
          (let ((transient-mark-mode t)) (call-interactively #'t3-shell-diff-comment))
          (should (string-search "Use a constant\n@src/one file.el:L11-L13\n```diff\n-old eleven\n+new eleven\n+new twelve\n twelve\n```\nWhy?" (draft)))
          ;; Removed lines have no new number, and a fence in the text gets a longer one.
          (goto-char (point-min)) (search-forward "-gone")
          (call-interactively #'t3-shell-diff-comment)
          (should (string-search "@src/one file.el:L41 (removed)\n" (draft)))
          (goto-char (point-min)) (search-forward "+```b")
          (call-interactively #'t3-shell-diff-comment)
          (should (string-search "@two.md:L1\n````diff\n+```b\n````\nWhy?" (draft)))
          (let ((before (draft)))
            (setq comment " ")
            (should-error (call-interactively #'t3-shell-diff-comment) :type 'user-error)
            (goto-char (point-min))     ; a header is not a changed line
            (should-error (call-interactively #'t3-shell-diff-comment) :type 'user-error)
            (should-error (t3-shell-diff-comment (point-min) (point-max)) :type 'user-error)
            (should (equal before (draft))))
          (should-not requests)
          ;; Without the shell, say so before a comment is typed.
          (kill-buffer shell)
          (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Asked first"))))
            (goto-char (point-min)) (search-forward "+new eleven")
            (should-error (call-interactively #'t3-shell-diff-comment) :type 'user-error)))))))

;; Git quotes such names, and these sections have no --- and +++ lines.
(ert-deftest t3-shell-diff-indexes-quoted-names-without-hunks ()
  (with-temp-buffer
    (insert t3-shell-diff-unit--patch
            "diff --git \"a/\\345\\233\\276 1.png\" \"b/\\345\\233\\276 1.png\"\nindex 1..2 100644\nBinary files differ\n"
            "diff --git \"a/say \\\"hi\\\".sh\" \"b/say \\\"hi\\\".sh\"\nold mode 100644\nnew mode 100755\n")
    (should (equal '("src/one file.el" "two.md" "图 1.png" "say \"hi\".sh") (mapcar #'car (t3-shell-diff-index))))))

(ert-deftest t3-shell-diff-range-of-many-lines-takes-one-pass ()
  (with-temp-buffer
    (insert "diff --git a/big b/big\n--- a/big\n+++ b/big\n@@ -1,3000 +1,6000 @@\n")
    (dotimes (n 3000) (insert (format " same %d\n+new %d\n" n n)))
    (insert "@@ -4000 +7000,2 @@\n last\n+tail\n")
    (t3-shell-diff--mark-files)
    (let ((lines 0) (line (symbol-function 't3-shell-diff--line)))
      (cl-letf (((symbol-function 't3-shell-diff--line) (lambda (position) (cl-incf lines) (funcall line position))))
        (goto-char (point-min))
        (search-forward "+new 1\n")
        (should (equal "@big:L4-L7001" (car (t3-shell-diff--range (match-beginning 0) (point-max)))))
        (should (< lines 10))))))

(ert-deftest t3-shell-diff-asks-for-commits-and-branches-from-the-reading-page ()
  "The shell is current then, but its page is shown."
  (t3-shell-diff-unit--with-diff
    (dolist (stay '(t nil))
      (with-temp-buffer
        (let ((page (current-buffer)) asked)
          (switch-to-buffer page)
          (with-current-buffer shell (t3-shell-review--ask session "/srv/checkout" "review-commits" nil (lambda (_) (setq asked t))))
          (unless stay (switch-to-buffer shell))
          (cl-letf (((symbol-function 't3-shell--continue-later) #'funcall))
            (funcall (nth 2 (car requests)) nil nil))
          (should (eq stay asked)))))))

(ert-deftest t3-shell-diff-header-ends-with-the-checkout ()
  (t3-shell-diff-unit--with-diff
    (setf (plist-get t3-shell-diff--context :whitespace-hidden) t)
    (t3-shell-diff--show t3-shell-diff-unit--patch "Since main · Fix 100%\nCheckout: /a/long%path")
    (should (string-match-p "\\` Since main · Fix 100%% · whitespace changes hidden   .*c comment.*refresh   Checkout: /a/long%%path\\'"
                            header-line-format))))

(provide 't3-shell-diff-unit)
;;; t3-shell-diff-unit.el ends here

(ert-deftest t3-shell-diff-unit-first-read-says-why-it-failed ()
  (let (buffer said)
    (unwind-protect
        (cl-letf (((symbol-function 'message) (lambda (format &rest args) (push (apply #'format format args) said))))
          (save-window-excursion
            (setq buffer (t3-shell-diff-open 'unreadable "*unreadable*" nil nil (lambda (show) (funcall show nil nil "It is too large.")))))
          (should (equal '("T3: It is too large.") said)))
      (when buffer (kill-buffer buffer)))))

(defun t3-shell-diff-unit--file (path)
  "A change of PATH."
  (format "diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -1 +1 @@\n-old\n+new\n" path path path path))

(ert-deftest t3-shell-diff-hides-whitespace-changes-in-every-diff-until-shown ()
  (let ((t3-shell-diff-hide-whitespace nil))
    (t3-shell-diff-unit--with-diff
      (should-not (assq 'ignoreWhitespace (nth 1 (car requests))))
      (t3-shell-diff-unit--reply requests)
      (should-not (string-search "hidden" header-line-format))
      (call-interactively (key-binding "i"))
      (should (eq t (alist-get 'ignoreWhitespace (nth 1 (car requests)))))
      ;; The header is about the text below it, so it waits for the reply.
      (should-not (string-search "hidden" header-line-format))
      (t3-shell-diff-unit--reply requests)
      (should (string-search "whitespace changes hidden" header-line-format))
      ;; The next diff starts that way, also one of another kind.
      (t3-shell-review--checkout-diff session "Host" "/srv/checkout" nil t)
      (let ((branch (current-buffer)))
        (unwind-protect
            (progn
              (should (alist-get 'base (nth 1 (car requests))))
              (should (eq t (alist-get 'ignoreWhitespace (nth 1 (car requests)))))
              (t3-shell-diff-unit--reply requests)
              (call-interactively (key-binding "i"))
              (should-not (assq 'ignoreWhitespace (nth 1 (car requests)))))
          (kill-buffer branch)))
      (should-not t3-shell-diff-hide-whitespace))))

(ert-deftest t3-shell-diff-checkpoint-prefix-hides-whitespace-in-that-diff ()
  (let ((t3-shell-diff-hide-whitespace nil))
    (t3-shell-diff-unit--with-diff
      (t3-shell-lifecycle--checkpoint-diff session "th" "run" t)
      (let ((checkpoint (current-buffer)))
        (unwind-protect
            (progn
              (should (eq t (alist-get 'ignoreWhitespace (nth 1 (car requests)))))
              (t3-shell-diff-unit--reply requests)
              (should-not t3-shell-diff-hide-whitespace)
              (call-interactively (key-binding "i"))
              (should-not (assq 'ignoreWhitespace (nth 1 (car requests)))))
          (kill-buffer checkpoint))))))

(ert-deftest t3-shell-diff-hides-test-files-without-reading-again ()
  (let ((t3-shell-diff-hide-tests nil) (text (concat (t3-shell-diff-unit--file "a.ts") (t3-shell-diff-unit--file "a.test.ts") (t3-shell-diff-unit--file "b.ts"))))
    (t3-shell-diff-unit--with-diff
      (cl-flet ((reply (text tests) (funcall (nth 2 (car requests)) `((diff . ,text) (tests . ,tests)) nil))
                (files () (mapcar #'car t3-shell-diff-files)))
        (reply text '("a.test.ts"))
        (should (equal '("a.ts" "a.test.ts" "b.ts") (files)))
        (goto-char (point-max)) (forward-line -1)
        (let ((count (length requests)))
          (call-interactively (key-binding "t"))
          (should (= count (length requests))))
        (should (equal '("a.ts" "b.ts") (files)))
        (should-not (string-search "a.test.ts" (buffer-string)))
        (should (equal "b.ts" (t3-shell-diff--path)))
        (should (string-search "1 test file hidden" header-line-format))
        (revert-buffer)
        (reply (t3-shell-diff-unit--file "a.test.ts") '("a.test.ts"))
        (should (string-search "Only test files changed" (buffer-string)))
        ;; One that was asked for by name is shown.
        (t3-shell-review--checkout-diff session "Host" "/srv/checkout" "a.test.ts")
        (reply text '("a.test.ts"))
        (should (equal '("a.ts" "a.test.ts" "b.ts") (files)))
        (should-not (string-search "hidden" header-line-format))
        ;; It is the only one, so there is nothing to hide.
        (should-not (string-search "tests" header-line-format))
        (should-not (assoc "Hide test files" (t3-shell-diff-choices)))
        (should-error (t3-shell-diff-toggle-tests) :type 'user-error)
        (t3-shell-review--checkout-diff session "Host" "/srv/checkout")
        (reply text '("a.test.ts"))
        (call-interactively (key-binding "t"))
        (should (equal '("a.ts" "a.test.ts" "b.ts") (files)))
        ;; Another diff hides them; this one still shows them, and says so.
        (setq t3-shell-diff-hide-tests t)
        (should (assoc "Hide test files" (t3-shell-diff-choices)))
        (call-interactively (key-binding "t"))
        (should (equal '("a.ts" "b.ts") (files)))))))

(ert-deftest t3-shell-diff-toggles-are-in-actions-where-they-work ()
  (let ((t3-shell-diff-hide-whitespace nil) (t3-shell-diff-hide-tests nil))
    (t3-shell-diff-unit--with-diff
      (funcall (nth 2 (car requests)) `((diff . ,(t3-shell-diff-unit--file "a.test.ts")) (tests "a.test.ts")) nil)
      (should (equal '("Hide whitespace changes" "Hide test files") (mapcar #'car (t3-shell-diff-choices))))
      (call-interactively (key-binding "t"))
      (should (assoc "Show test files" (t3-shell-diff-choices)))
      (should-error (call-interactively (key-binding "B")) :type 'user-error)
      (let ((other (t3-shell-diff-open 'other "*other*" nil nil (lambda (show) (funcall show "text" "Other" nil)))))
        (unwind-protect
            (with-current-buffer other
              (should-not (t3-shell-diff-choices))
              (should-error (t3-shell-diff-toggle-whitespace) :type 'user-error))
          (kill-buffer other))))))

(ert-deftest t3-shell-diff-base-is-chosen-and-kept-for-the-thread ()
  (t3-shell-diff-unit--with-diff
    (t3-shell-diff-unit--reply requests)
    (t3-shell-review--checkout-diff session "Host" "/srv/checkout" nil t)
    (let ((branch (current-buffer)) offered)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell--continue-later) #'funcall)
                    ((symbol-function 'completing-read)
                     (lambda (_ table &rest _) (setq offered (all-completions "" table)) (seq-find (lambda (choice) (string-prefix-p "dev" choice)) offered))))
            (funcall (nth 2 (car requests)) `((diff . "") (base . "origin/main")) nil)
            (should (string-search "Since origin/main" header-line-format))
            (call-interactively (key-binding "B"))
            (should (equal '("thread-list-refs" ((threadId . "th") (checkout . "/srv/checkout"))) (seq-take (car requests) 2)))
            (funcall (nth 2 (car requests)) '(((name . "topic") (current . t)) ((name . "dev")) ((name . "origin/main") (isRemote . t))) nil)
            (should (equal "Automatic" (car offered)))
            (should-not (seq-some (lambda (choice) (string-prefix-p "topic" choice)) offered))
            (should (equal "dev" (alist-get 'baseRef (nth 1 (car requests)))))
            (cl-letf (((symbol-function 'completing-read) (lambda (_ table &rest _) (cadr (all-completions "" table)))))
              (call-interactively (key-binding "B"))
              (funcall (nth 2 (car requests)) '(((name . "Automatic")) ((name . "dev"))) nil)
              (should (equal "Automatic" (alist-get 'baseRef (nth 1 (car requests))))))
            (call-interactively (key-binding "B"))
            (funcall (nth 2 (car requests)) '(((name . "dev"))) nil)
            ;; The commits offered are those since that base.
            (switch-to-buffer shell)
            (t3-shell-review--commits session "Host" "/srv/checkout")
            (should (equal '("review-commits" ((threadId . "th") (checkout . "/srv/checkout") (baseRef . "dev"))) (seq-take (car requests) 2)))
            ;; Another checkout has its own base.
            (should-not (t3-shell-review--base session "/srv/other")))
        (kill-buffer branch)))))

(ert-deftest t3-shell-diff-shows-one-commit-of-the-branch ()
  (t3-shell-diff-unit--with-diff
    (switch-to-buffer shell)
    (let ((commits '((commits ((sha . "abc1234def5678") (subject . "Fix it") (committedAt . "2026-12-01T00:00:00Z"))
                              ((sha . "0123456789abcd") (subject . "Fix it") (committedAt . "2026-12-01T00:00:00Z")))
                     (truncated . t)))
          view said)
      (cl-letf (((symbol-function 't3-shell--continue-later) #'funcall)
                ((symbol-function 'message) (lambda (format &rest args) (push (apply #'format format args) said)))
                ((symbol-function 'completing-read)
                 (lambda (prompt table &rest _)
                   (should (string-search "newest 2" prompt))
                   (seq-find (lambda (choice) (string-prefix-p "0123456" choice)) (all-completions "" table)))))
        (t3-shell-review--commits session "Host" "/srv/checkout")
        (funcall (nth 2 (car requests)) commits nil)
        (setq view (current-buffer))
        (unwind-protect
            (progn
              (should (equal "0123456789abcd" (alist-get 'commit (nth 1 (car requests)))))
              (funcall (nth 2 (car requests)) `((diff . ,t3-shell-diff-unit--patch) (commit . "Fix it")) nil)
              (should (string-search "Commit 0123456 Fix it" header-line-format)))
          (kill-buffer view))
        (switch-to-buffer shell)
        (t3-shell-review--commits session "Host" "/srv/checkout")
        (funcall (nth 2 (car requests)) '((commits) (truncated . :false)) nil)
        (should (string-search "No commits" (car said)))
        ;; Two that look the same.
        (let (offered)
          (cl-letf (((symbol-function 'completing-read) (lambda (_ table &rest _) (setq offered (all-completions "" table)) (nth 1 offered))))
            (t3-shell-review--commits session "Host" "/srv/checkout")
            (funcall (nth 2 (car requests)) '((commits ((sha . "abc1234aaaa") (subject . "Same")) ((sha . "abc1234bbbb") (subject . "Same")))) nil))
          (should (equal "abc1234bbbb" (alist-get 'commit (nth 1 (car requests)))))
          (kill-buffer))
        ;; The thread works elsewhere by the time of the answer.
        (switch-to-buffer shell)
        (t3-shell-review--commits session "Host" "/srv/checkout")
        (let ((count (length requests)))
          (setf (alist-get 'worktreePath (alist-get 'thread (t3-shell-session-projection session))) "/srv/moved")
          (should-error (funcall (nth 2 (car requests)) commits nil) :type 'user-error)
          (should (= count (length requests))))))))
