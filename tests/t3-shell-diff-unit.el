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
