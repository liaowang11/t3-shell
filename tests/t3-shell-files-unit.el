;;; t3-shell-files-unit.el --- Files of a checkout on a server -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-files-unit.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)
(require 'project)
(require 't3-shell)
(require 't3-shell-files)
(require 't3-shell-projects)
(require 't3-shell-actions)

(defvar t3-files-test--calls nil "Requests so far, newest first, as (METHOD . PARAMS).")
(defvar t3-files-test--files nil "The server's files: alist of path and text.")
(defvar t3-files-test--answer nil "Function of METHOD and PARAMS that answers instead, or returns nil.
It returns (RESULT FAILURE CODE), or `later' to answer from `t3-files-test--reply'.")
(defvar t3-files-test--reply nil)

(defun t3-files-test--serve (env method params callback)
  "Answer METHOD with PARAMS for ENV as the helper does, through CALLBACK."
  (push (cons method params) t3-files-test--calls)
  (let* ((path (alist-get 'path params))
         (file (assoc path t3-files-test--files))
         (reply (lambda (result &optional failure code)
                  (setf (t3-shell-env-last-error-code env) code)
                  (when callback (funcall callback result failure))))
         (answer (and t3-files-test--answer (funcall t3-files-test--answer method params))))
    (cond
     ((eq answer 'later) (setq t3-files-test--reply reply))
     (answer (apply reply answer))
     ((equal method "file-read")
      (if file (funcall reply `((contents . ,(cdr file)) (truncated . :false) (revision . ,(sha1 (cdr file))) (refusal)))
        (funcall reply nil "T3 could not read this file.")))
     ((equal method "file-write")
      (if (and (alist-get 'revision params) (not (equal (alist-get 'revision params) (sha1 (cdr file)))))
          (funcall reply nil "This file changed on the server after you opened it." "changed_on_disk")
        (setf (alist-get path t3-files-test--files nil nil #'equal) (alist-get 'contents params))
        (funcall reply `((revision . ,(sha1 (alist-get 'contents params)))))))
     ((equal method "close"))
     (t (error "Unexpected request %s" method)))))

(defmacro t3-files-test--with (files &rest body)
  "Run BODY with a remote server `env' whose checkout /ws has FILES.
Later work runs at once; every buffer BODY makes is killed."
  (declare (indent 1))
  `(let* ((before (buffer-list)) (t3-shell--sessions nil)
          (t3-files-test--calls nil) (t3-files-test--reply nil) (t3-files-test--answer nil)
          (t3-files-test--files (copy-tree ,files))
          (t3-shell-remote-file-name-function nil)
          (env (t3-shell-env--make :url "https://builder.invalid" :id "env1" :name "Builder" :state 'connected
                                   :helper-info '((helperCapabilities . ((remoteFileAccess . t)))))))
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (env method params &optional callback _timeout) (t3-files-test--serve env method params callback)))
               ((symbol-function 't3-shell--continue-later) (lambda (function &rest args) (apply function args))))
       (save-window-excursion
         (unwind-protect (progn ,@body)
           (dolist (buffer (buffer-list))
             (unless (memq buffer before)
               (with-current-buffer buffer (set-buffer-modified-p nil) (let (kill-buffer-query-functions) (kill-buffer))))))))))

(defun t3-files-test--open (env path &optional line)
  "Open PATH of the checkout /ws on ENV at LINE, and return its buffer."
  (t3-shell-file--view-remote env "env1" "t1" "/ws" path path t "" line nil nil)
  (window-buffer))

(defun t3-files-test--writes ()
  "The saves that reached the server, oldest first."
  (nreverse (mapcar #'cdr (seq-filter (lambda (call) (equal "file-write" (car call))) t3-files-test--calls))))

(defun t3-files-test--edit (buffer text)
  "Start editing BUFFER by its key, and put TEXT at its start."
  (with-current-buffer buffer
    (call-interactively (key-binding (kbd "e")))
    (goto-char (point-min))
    (insert text)))

;;;; Editing

(ert-deftest t3-shell-files-edits-and-saves-a-server-file ()
  (t3-files-test--with '(("src/a.el" . "(one)\n"))
    (let ((buffer (t3-files-test--open env "src/a.el")))
      (with-current-buffer buffer
        (should buffer-read-only)
        (should (derived-mode-p 'emacs-lisp-mode))
        (t3-files-test--edit buffer "(new)\n")
        ;; Letters are text now, and the file is still no local one.
        (should (eq #'self-insert-command (key-binding (kbd "e"))))
        (should-not buffer-file-name)
        (save-buffer)
        (should-not (buffer-modified-p))
        (should (equal "(new)\n(one)\n" (cdr (assoc "src/a.el" t3-files-test--files))))
        (should (equal (sha1 "(one)\n") (alist-get 'revision (car (t3-files-test--writes)))))
        (insert ";; more\n")
        (save-buffer)
        (should-not (buffer-modified-p))
        (should (equal 2 (length (t3-files-test--writes))))
        ;; Back to reading.
        (call-interactively (key-binding (kbd "C-x C-q")))
        (should buffer-read-only)
        (should (eq #'t3-shell-remote-file-edit (key-binding (kbd "e"))))))))

(ert-deftest t3-shell-files-undo-does-not-empty-the-file ()
  (t3-files-test--with '(("a.txt" . "one\n"))
    (with-current-buffer (t3-files-test--open env "a.txt")
      (t3-files-test--edit (current-buffer) "x")
      (undo-boundary)
      (ignore-errors (undo) (undo-more 5))
      (should (equal "one\n" (buffer-string))))))

(ert-deftest t3-shell-files-says-why-a-file-cannot-be-edited ()
  (t3-files-test--with nil
    (setq t3-files-test--answer (lambda (_ _) '(((contents . "x") (truncated . t) (revision . "r") (refusal . "This file is too large to edit here.")))))
    (with-current-buffer (t3-files-test--open env "big.log")
      (should (string-search "[truncated]" header-line-format))
      (should (string-search "too large" (cadr (should-error (call-interactively (key-binding (kbd "e"))) :type 'user-error))))
      (should buffer-read-only))
    ;; A helper from before saving existed.
    (setq t3-files-test--answer (lambda (_ _) '(((contents . "x") (truncated . :false)))))
    (with-current-buffer (t3-files-test--open env "old.txt")
      (should-error (call-interactively (key-binding (kbd "e"))) :type 'user-error))))

(ert-deftest t3-shell-files-keeps-line-endings ()
  (t3-files-test--with '(("dos.txt" . "one\r\ntwo\r\n") ("mixed.txt" . "one\r\ntwo\n"))
    (let ((buffer (t3-files-test--open env "dos.txt")))
      (with-current-buffer buffer
        (should (equal "one\ntwo\n" (buffer-string)))
        (t3-files-test--edit buffer "zero\n")
        (save-buffer)
        (should (equal "zero\r\none\r\ntwo\r\n" (cdr (assoc "dos.txt" t3-files-test--files))))))
    (let ((buffer (t3-files-test--open env "mixed.txt")))
      (with-current-buffer buffer
        (t3-files-test--edit buffer "zero\n")
        (save-buffer)
        (should (equal "zero\none\r\ntwo\n" (cdr (assoc "mixed.txt" t3-files-test--files))))))))

(ert-deftest t3-shell-files-typing-during-a-save-stays-unsaved ()
  (t3-files-test--with '(("a.txt" . "one\n"))
    (let ((buffer (t3-files-test--open env "a.txt")))
      (with-current-buffer buffer
        (t3-files-test--edit buffer "x")
        (setq t3-files-test--answer (lambda (method _) (and (equal method "file-write") 'later)))
        (save-buffer)
        ;; Nothing is safe before the server says so.
        (should (buffer-modified-p))
        (insert "y")
        (save-buffer)
        (should (= 1 (length (t3-files-test--writes))))
        (funcall t3-files-test--reply '((revision . "r2")))
        (should (buffer-modified-p))
        (setq t3-files-test--answer (lambda (method _) (and (equal method "file-write") '(((revision . "r3"))))))
        (save-buffer)
        (should-not (buffer-modified-p))
        (should (equal '("r2" "xyone\n") (let ((last (car (last (t3-files-test--writes))))) (list (alist-get 'revision last) (alist-get 'contents last)))))))))

(ert-deftest t3-shell-files-a-failed-save-loses-nothing ()
  (t3-files-test--with '(("a.txt" . "one\n"))
    (let ((buffer (t3-files-test--open env "a.txt")))
      (with-current-buffer buffer
        (t3-files-test--edit buffer "mine ")
        (setq t3-files-test--answer (lambda (method _) (and (equal method "file-write") '(nil "The T3 helper stopped"))))
        (save-buffer)
        (should (buffer-modified-p))
        ;; Disconnected: refused before anything is sent.
        (setf (t3-shell-env-state env) 'disconnected)
        (should-error (save-buffer) :type 'user-error)
        (should (= 1 (length (t3-files-test--writes))))
        (setf (t3-shell-env-state env) 'connected)
        ;; A link to the same file shows the edited text at its line, and reads nothing.
        (let ((requests (length t3-files-test--calls)))
          (should (eq buffer (t3-files-test--open env "a.txt" 1)))
          (should (= requests (length t3-files-test--calls))))
        (should (equal "mine one\n" (buffer-string)))
        ;; Reading again and killing ask first.
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (revert-buffer)
          (should (equal "mine one\n" (buffer-string)))
          (kill-buffer buffer)
          (should (buffer-live-p buffer)))
        (should-error (call-interactively (key-binding (kbd "C-x C-q"))) :type 'user-error)
        (setq t3-files-test--answer nil)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))) (revert-buffer))
        (should (equal "one\n" (buffer-string)))
        (should-not (buffer-modified-p))))))

(ert-deftest t3-shell-files-another-server-gets-no-save ()
  (t3-files-test--with '(("a.txt" . "one\n"))
    (let ((buffer (t3-files-test--open env "a.txt")))
      (with-current-buffer buffer
        (t3-files-test--edit buffer "mine ")
        (setf (t3-shell-env-id env) "env2")
        (should-error (save-buffer) :type 'user-error)
        (should-not (t3-files-test--writes))))))

(ert-deftest t3-shell-files-asks-before-replacing-a-change-on-the-server ()
  (dolist (choice '("Save my text over it" "Show the difference" "Read the server's text and drop mine" "Decide later"))
    (t3-files-test--with '(("a.txt" . "one\n"))
      (let ((buffer (t3-files-test--open env "a.txt")) offered)
        (with-current-buffer buffer
          (t3-files-test--edit buffer "mine ")
          (setf (cdr (assoc "a.txt" t3-files-test--files)) "theirs\n")
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_ choices &rest _) (setq offered (all-completions "" choices)) choice)))
            (save-buffer))
          (should (member choice offered))
          (pcase choice
            ("Save my text over it"
             (should (equal "mine one\n" (cdr (assoc "a.txt" t3-files-test--files))))
             (should-not (buffer-modified-p)))
            ("Read the server's text and drop mine"
             (should (equal "theirs\n" (buffer-string)))
             (should-not (buffer-modified-p)))
            (_ (should (equal "theirs\n" (cdr (assoc "a.txt" t3-files-test--files))))
               (should (equal "mine one\n" (buffer-string)))
               (should (buffer-modified-p))
               (when (equal choice "Show the difference")
                 (with-current-buffer "*Diff*"
                   (should (string-search "-theirs" (buffer-string)))
                   (should (string-search "+mine one" (buffer-string))))))))))))

;;;; Comments and downloads

(ert-deftest t3-shell-files-comment-goes-to-the-threads-draft ()
  (t3-files-test--with '(("src/a.el" . "(one)\n(two)\n(three)\n"))
    (let* ((session (t3-shell-make-session env "t1"))
           (shell (t3-shell--session-buffer session)))
      (setf (t3-shell-session-env-id session) "env1")
      (with-current-buffer (t3-files-test--open env "src/a.el")
        (goto-char (point-min))
        (forward-line 1)
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Why two?")))
          (call-interactively (key-binding (kbd "c")))
          (push-mark (point-min) t t)
          (setq transient-mark-mode t)
          (goto-char (point-max))
          (call-interactively (key-binding (kbd "c")))))
      (should (equal "@src/a.el:L2\n```elisp\n(two)\n```\nWhy two?\n@src/a.el:L1-L3\n```elisp\n(one)\n(two)\n(three)\n```\nWhy two?\n"
                     (with-current-buffer shell (substring-no-properties (t3-shell--input))))))))

(ert-deftest t3-shell-files-comment-without-a-thread-asks-for-one-of-the-checkout ()
  (t3-files-test--with '(("a.txt" . "one\n"))
    (t3-shell-file--view-remote env "env1" nil "/ws" "a.txt" "a.txt" t "" nil nil nil)
    (with-current-buffer (window-buffer)
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Why?")))
        (should (string-search "thread" (cadr (should-error (call-interactively (key-binding (kbd "c"))) :type 'user-error))))))))

(ert-deftest t3-shell-files-download-asks-before-replacing-a-local-file ()
  (t3-files-test--with '(("a.txt" . "one\n"))
    (let ((target (make-temp-file "t3-download")))
      (unwind-protect
          (with-current-buffer (t3-files-test--open env "a.txt")
            (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) target)))
              (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil))) (call-interactively (key-binding (kbd "d"))))
              (should-not (assoc "file-download" t3-files-test--calls))
              (setq t3-files-test--answer (lambda (_ _) `(((path . ,target)))))
              (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))) (call-interactively (key-binding (kbd "d")))))
            (let ((params (cdr (assoc "file-download" t3-files-test--calls))))
              (should (equal target (alist-get 'destination params)))
              (should (equal "t1" (alist-get 'threadId params)))))
        (delete-file target)))))

;;;; Finding

(defmacro t3-files-test--in-shell (&rest body)
  "Run BODY in the shell of thread t1 of `env', whose checkout is /ws."
  (declare (indent 0))
  `(let ((session (t3-shell-make-session env "t1")))
     (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (title . "Fix it") (worktreePath . "/ws") (projectId . "p1"))))
           (t3-shell-session-env-id session) "env1")
     (with-current-buffer (t3-shell--session-buffer session) ,@body)))

(ert-deftest t3-shell-files-find-loads-matches-as-you-type-and-enters-folders ()
  (t3-files-test--with '(("src/deep/a.txt" . "one\n"))
    (t3-files-test--in-shell
      (let (queries (prompts 0))
        (cl-letf (((symbol-function 't3-shell-request-sync)
                   (lambda (_env method params &rest _)
                     (should (equal "files-find" method))
                     (should (equal "/ws" (alist-get 'cwd params)))
                     (push (alist-get 'query params) queries)
                     '((paths . ("src/deep/" "x/unlike-the-query.txt")) (truncated . :false))))
                  ((symbol-function 'completing-read)
                   (lambda (_ table _ _ initial &rest _)
                     (should (equal '("src/deep/" "x/unlike-the-query.txt") (all-completions "dp" table)))
                     (all-completions "dp" table)
                     (if (= 1 (cl-incf prompts)) "src/deep/"
                       (should (equal "src/deep/" initial))
                       "src/deep/a.txt"))))
          (call-interactively #'t3-shell-find-file))
        ;; The same text is not asked for twice.
        (should (equal '("dp") queries)))
      (with-current-buffer (window-buffer)
        (should (equal "one\n" (buffer-string)))
        (should (equal "t1" (plist-get t3-shell-file--remote-context :source)))))))

(ert-deftest t3-shell-files-find-uses-emacs-where-the-checkout-can-be-reached ()
  (t3-files-test--with nil
    (let* ((dir (file-name-as-directory (file-truename (make-temp-file "t3-mapped" t))))
           ;; Emacs remembers the project; keep that out of the user's own list.
           (project-list-file (expand-file-name "projects.eld" dir)) (project--list 'unset))
      (unwind-protect
          (t3-files-test--in-shell
            (with-temp-file (expand-file-name "here.txt" dir) (insert "needle here\n"))
            (setq t3-shell-remote-file-name-function (lambda (_ workspace path) (and (equal "/ws" workspace) (expand-file-name path dir))))
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_ table &rest _) (car (all-completions "here.txt" table)))))
              (call-interactively #'t3-shell-find-file))
            (should (equal (expand-file-name "here.txt" dir) (buffer-file-name (window-buffer))))
            (cl-letf (((symbol-function 'read-regexp) (lambda (&rest _) "needle")))
              (with-current-buffer (t3-shell-session-buffer session) (call-interactively #'t3-shell-search-files)))
            (should (with-current-buffer "*xref*" (string-search "needle here" (buffer-string))))
            (should-not t3-files-test--calls))
        (delete-directory dir t)))))

(ert-deftest t3-shell-files-search-lists-matches-for-next-error ()
  (t3-files-test--with '(("a.txt" . "one\nneedle\n") ("b/c.txt" . "x\ny\nneedle z\n"))
    (setq t3-files-test--answer
          (lambda (method params)
            (when (equal method "files-search")
              (should (equal '("needle" t) (list (alist-get 'query params) (alist-get 'regexp params))))
              '(((matches . (((path . "a.txt") (line . 2) (text . "needle") (ranges . ((0 6))))
                             ((path . "b/c.txt") (line . 3) (text . "needle z") (ranges . ((0 6))))))
                 (truncated . t) (literal))))))
    (t3-files-test--in-shell
      (let ((current-prefix-arg '(4)))
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "needle"))) (call-interactively #'t3-shell-search-files))))
    (let ((results (window-buffer)))
      (with-current-buffer results
        (should (string-search "a.txt:2: needle" (buffer-string)))
        (should (string-search "first 2" (buffer-string)))
        (goto-char (point-min)) (search-forward "needle z")
        (should (eq 'match (get-text-property (- (point) 3) 'face))))
      (with-current-buffer results (goto-char (point-min)))
      (let ((next-error-last-buffer results))
        (next-error)
        (with-current-buffer (window-buffer) (should (looking-at-p "needle$")))
        (next-error)
        (with-current-buffer (window-buffer) (should (looking-at-p "needle z")))
        (should-error (next-error) :type 'user-error)
        (previous-error)
        (with-current-buffer (window-buffer) (should (looking-at-p "needle$"))))
      ;; Its commands stay with this checkout.
      (with-current-buffer results
        (should (equal "/ws" (plist-get (t3-shell-files--checkout) :workspace)))))))

(ert-deftest t3-shell-files-exit-asks-about-unsaved-server-files ()
  (t3-files-test--with '(("a.txt" . "one\n"))
    (with-current-buffer (t3-files-test--open env "a.txt")
      (t3-shell-remote-file-edit)
      (should (memq #'t3-shell-file--may-exit-p kill-emacs-query-functions))
      (should (t3-shell-file--may-exit-p))
      (insert "zero\n")
      (let (asked)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (setq asked prompt) nil)))
          (should-not (t3-shell-file--may-exit-p)))
        (should (string-search "a.txt" asked)))
      (should (assoc "Finish editing this file" (t3-shell-actions--choices)))
      (should (assoc "Find a file in this checkout" (t3-shell-actions--choices))))))

(ert-deftest t3-shell-files-offered-for-threads-and-projects ()
  (t3-files-test--with nil
    (t3-files-test--in-shell
      (should (assoc "Find a file in this checkout" (t3-shell-actions--choices)))
      (should (assoc "Search the files of this checkout" (t3-shell-actions--choices))))))
