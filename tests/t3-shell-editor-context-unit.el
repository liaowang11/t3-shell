;;; t3-shell-editor-context-unit.el --- Editor to thread routing tests -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)

(defmacro t3-shell-context-test--with-buffers (&rest body)
  (declare (indent 0))
  `(let ((t3-shell--sessions nil)
         (t3-shell--projects (make-hash-table :test #'equal))
         (t3-shell--rows (make-hash-table :test #'equal)))
     (unwind-protect
         (cl-letf (((symbol-function 't3-shell--display-buffer) #'ignore)
                   ((symbol-function 't3-shell-request)
                    (lambda (&rest _) (ert-fail "Unexpected request"))))
           ,@body)
       (dolist (s (copy-sequence t3-shell--sessions))
         (when-let* ((b (t3-shell-session-buffer s)) ((buffer-live-p b)))
           (with-current-buffer b
             ;; Do not request a remote close from a synthetic environment.
             (setf (t3-shell-env-state (t3-shell-session-env s)) 'disconnected)
             (let ((kill-buffer-query-functions nil)) (kill-buffer b))))))))

(defun t3-shell-context-test--buffer (host thread root &optional worktree)
  (let* ((env (t3-shell-env--make :url (concat "http://" host ":3773") :name host :state 'connected))
         (session (t3-shell-make-session env thread)))
    (puthash (t3-shell-env-url env) `(((id . "p") (title . "demo") (workspaceRoot . ,root))) t3-shell--projects)
    (setf (t3-shell-session-projection session)
          `((thread . ((id . ,thread) (projectId . "p") (title . ,thread)
                       ,@(and worktree `((branch . "feature") (worktreePath . ,worktree)))))))
    (t3-shell--session-buffer session)))

(ert-deftest t3-shell-context-stage-prompts-for-identical-paths-on-different-machines ()
  (t3-shell-context-test--with-buffers
    (let* ((root (make-temp-file "t3-context-" t))
           (local (t3-shell-context-test--buffer "127.0.0.1" "local-review" root))
           (other (t3-shell-context-test--buffer "pn50" "remote-review" root))
           (file (expand-file-name "example.el" root))
           picked)
      (unwind-protect
          (progn
            (with-current-buffer local (t3-shell--set-input "unrelated PRIVATE draft"))
            (with-current-buffer other (t3-shell--set-input "notes"))
            (with-temp-buffer
              (emacs-lisp-mode)
              (setq default-directory (file-name-as-directory root) buffer-file-name file)
              (insert "one\ntwo\nthree")
              (goto-char 9)
              (setq-local transient-mark-mode t)
              (set-mark 5)
              (activate-mark)
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (_prompt choices &rest _)
                           (setq picked (car (rassq other choices)))
                           (should (equal "remote-review · demo · pn50" picked))
                           (should (rassq local choices))
                           picked)))
                (call-interactively #'t3-shell-stage-region)))
            (should (equal "unrelated PRIVATE draft" (with-current-buffer local (t3-shell--input))))
            (should (equal "notes\n@example.el:L2\n```elisp\ntwo\n```\n"
                           (with-current-buffer other (t3-shell--input))))
            (should picked))
        (delete-directory root t)))))

(ert-deftest t3-shell-context-unique-worktree-not-root-or-inherited-directory ()
  (t3-shell-context-test--with-buffers
    (let* ((root (make-temp-file "t3-ctx-main-" t))
           (wt (make-temp-file "t3-ctx-wt-" t))
           (main (t3-shell-context-test--buffer "127.0.0.1" "main" root))
           (feature (t3-shell-context-test--buffer "127.0.0.1" "review" root wt)))
      (unwind-protect
          (with-temp-buffer
            (setq default-directory (file-name-as-directory wt)
                  buffer-file-name (expand-file-name "x.el" wt))
            (insert "one two")
            ;; Identical shell default directories are not a workspace match.
            (with-current-buffer main (setq default-directory (file-name-as-directory wt)))
            ;; These synthetic checkout directories may live inside a host Git repo.
            (cl-letf (((symbol-function 'project-current) (lambda (&rest _) nil))
                      ((symbol-function 'completing-read)
                       (lambda (&rest _) (ert-fail "Unique exact checkout should not prompt"))))
              (should (eq feature (t3-shell-stage-region 5 8))))
            (should (string-suffix-p "two\n```\n" (with-current-buffer feature (t3-shell--input))))
            (should (equal "" (with-current-buffer main (t3-shell--input)))))
        (delete-directory root t) (delete-directory wt t)))))

(ert-deftest t3-shell-context-even-one-unrelated-or-remote-shell-requires-selection ()
  (t3-shell-context-test--with-buffers
    (let* ((root (make-temp-file "t3-ctx-choice-" t))
           (calls 0))
      (unwind-protect
          (dolist (spec '(("127.0.0.1" "elsewhere") ("pn50" ".")))
            (let ((b (t3-shell-context-test--buffer (car spec) "review" root)))
              (with-temp-buffer
                (setq default-directory (file-name-as-directory (expand-file-name (cadr spec) root)))
                (insert "new")
                (cl-letf (((symbol-function 'completing-read)
                           (lambda (_ choices &rest _)
                             (cl-incf calls)
                             (car (rassq b choices)))))
                  (t3-shell-stage-region 1 4)))
              (setf (t3-shell-env-state (t3-shell-session-env (t3-shell-buffer-session b))) 'disconnected)
              (kill-buffer b)))
        (delete-directory root t))
      (should (= 2 calls)))))

(ert-deftest t3-shell-context-unresolved-new-worktree-not-inferred-as-root ()
  (t3-shell-context-test--with-buffers
    (let* ((root (make-temp-file "t3-ctx-plan-" t))
           (b (t3-shell-context-test--buffer "127.0.0.1" "root" root))
           (s (t3-shell-buffer-session b)))
      (unwind-protect
          (with-temp-buffer
            (setq default-directory (file-name-as-directory root))
            (insert "file")
            (setf (t3-shell-session-thread-id s) nil
                  (t3-shell-session-projection s) nil
                  (t3-shell-session-draft s)
                  '(:project-id "p" :workspace-strategy ((type . "worktree") (baseRef . "main"))))
            (let (prompted)
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (_ choices &rest _)
                           (setq prompted (caar choices)))))
                (t3-shell-stage-region 1 5))
              (should (string-match-p "new worktree from main" prompted))))
        (delete-directory root t)))))

(ert-deftest t3-shell-context-explicit-send-refuses-to-consume-existing-composition ()
  (t3-shell-context-test--with-buffers
    (let ((b (t3-shell-context-test--buffer "127.0.0.1" "review" temporary-file-directory)))
      (with-temp-buffer
        (insert "selection")
        (dolist (case '(("keep" nil nil nil) (" " nil nil nil)
                        ("" ((:path "attached")) nil nil)
                        ("" nil (:id "queued") nil) ("" nil nil "opening")))
          (pcase-let ((`(,text ,files ,editing ,opening) case))
            (with-current-buffer b (t3-shell--set-input text)
                                 (setq t3-shell-compose--files files t3-shell-compose--editing editing
                                       t3-shell-compose--opening-edit opening))
            (should-error (t3-shell-send-region 1 10 "Explain" b) :type 'user-error)
            (with-current-buffer b
              (should (equal text (t3-shell--input)))
              (should (equal files t3-shell-compose--files))
              (should (equal editing t3-shell-compose--editing))
              (should (equal opening t3-shell-compose--opening-edit))))))
      (with-current-buffer b (setq t3-shell-compose--opening-edit nil)))))

(ert-deftest t3-shell-context-choices-name-only-what-differs ()
  "The host shows when there are several, the buffer only between equal threads."
  (t3-shell-context-test--with-buffers
    (let* ((root temporary-file-directory)
           (one (t3-shell-context-test--buffer "pn50" "review" root))
           (tree (t3-shell-context-test--buffer "pn50" "fix" root "/trees/fix")))
      (should (equal (list (cons "review · demo" one) (cons "fix · demo · ⑂ feature" tree))
                     (t3-shell--context-choices (list one tree))))
      (let ((labels (mapcar #'car (t3-shell--context-choices (list one one)))))
        (should (equal (format "review · demo  [%s]" (buffer-name one)) (car labels)))))))

(ert-deftest t3-shell-context-stage-appends-to-active-and-parked-draft ()
  "The shell shown after staging has the entire draft, ready to send."
  (t3-shell-context-test--with-buffers
    (let* ((shell (t3-shell-context-test--buffer "127.0.0.1" "review" temporary-file-directory))
           (view (t3-shell-viewport-buffer shell))
           (files '((:path "image.png"))))
      (unwind-protect
          (dolist (park '(nil t))
            (with-current-buffer view
              (t3-shell-viewport--enter-compose)
              (insert "Explain")
              (setq t3-shell-compose--files files)
              (when park (t3-shell-viewport-previous-page)))
            (with-temp-buffer
              (insert "selection")
              (should (eq shell (t3-shell-stage-region (point-min) (point-max) shell))))
            (with-current-buffer shell
              (should (string-prefix-p "Explain\n" (t3-shell--input)))
              (should (string-suffix-p "\nselection\n```\n" (t3-shell--input)))
              (should (equal files t3-shell-compose--files))
              (setq t3-shell-compose--files nil)
              (t3-shell--set-input ""))
            (should-not (t3-shell--context-viewport-draft-p shell)))
        (kill-buffer view)))))

(ert-deftest t3-shell-context-explicit-send-preserves-active-and-parked-viewport ()
  (t3-shell-context-test--with-buffers
    (let* ((b (t3-shell-context-test--buffer "127.0.0.1" "review" temporary-file-directory))
           (v (t3-shell-viewport-buffer b)))
      (unwind-protect
          (with-temp-buffer
            (insert "selected")
            (with-current-buffer v (t3-shell-viewport--enter-compose) (insert "viewport draft"))
            (should-error (t3-shell-send-region 1 9 nil b) :type 'user-error)
            (with-current-buffer v
              (should (equal "viewport draft" (buffer-string)))
              (t3-shell-viewport--park-draft)
              (t3-shell-viewport-view-mode))
            (should-error (t3-shell-send-region 1 9 nil b) :type 'user-error)
            (should (equal "" (with-current-buffer b (t3-shell--input))))
            (should (equal "viewport draft"
                           (plist-get (buffer-local-value 't3-shell-viewport--compose-snapshot v) :string))))
        (kill-buffer v)))))

(ert-deftest t3-shell-context-explicit-send-dispatches-only-selected-text ()
  (t3-shell-context-test--with-buffers
    (let* ((b (t3-shell-context-test--buffer "127.0.0.1" "review" temporary-file-directory))
           calls)
      (with-temp-buffer
        (insert "private\npublic\nprivate")
        (cl-letf (((symbol-function 't3-shell-request)
                   (lambda (_env method params reply)
                     (push (list method params) calls)
                     (funcall reply nil nil))))
          ;; Noninteractive bounds must work even with transient-mark-mode off.
          (t3-shell-send-region 9 15 "Review" b)))
      (should (= 1 (length calls)))
      (pcase-let ((`((,method ,params)) calls))
        (should (equal method "send"))
        (should (equal "review" (alist-get 'threadId params)))
        ;; A buffer without a file is quoted; its name is no path for the agent to open.
        (should (string-prefix-p "Review\nFrom the Emacs buffer" (alist-get 'text params)))
        (should (string-suffix-p "\npublic\n```" (alist-get 'text params)))
        (should-not (string-match-p "private" (alist-get 'text params))))
      (should (string-empty-p (with-current-buffer b (t3-shell--input)))))))
;; A region sent explicitly must never answer a pending approval, and a shell left from an
;; earlier server at the same URL must not take new context; staging still works for the first.
(ert-deftest t3-shell-context-send-refuses-pending-approval-and-stale-environment ()
  (t3-shell-context-test--with-buffers
    (let* ((b (t3-shell-context-test--buffer "127.0.0.1" "review" temporary-file-directory))
           (session (buffer-local-value 't3-shell--session b)))
      (with-temp-buffer
        (insert "selection")
        (setf (alist-get 'runtimeRequests (t3-shell-session-projection session))
              '(((id . "r1") (status . "pending") (kind . "command")
                 (responseCapability . ((type . "live"))))))
        (should-error (t3-shell-send-region 1 10 "Explain" b) :type 'user-error)
        (should (equal "" (with-current-buffer b (t3-shell--input))))
        (t3-shell-stage-region 1 10 b)
        (should (string-suffix-p "\nselection\n```\n" (with-current-buffer b (t3-shell--input))))
        (with-current-buffer b (t3-shell--set-input ""))
        (setf (alist-get 'runtimeRequests (t3-shell-session-projection session)) nil)
        (setf (t3-shell-session-env-id session) "old-server"
              (t3-shell-env-id (t3-shell-session-env session)) "new-server")
        (should-error (t3-shell-stage-region 1 10 b) :type 'user-error)
        (should-error (t3-shell-send-region 1 10 nil b) :type 'user-error)
        (should (equal "" (with-current-buffer b (t3-shell--input))))))))

(ert-deftest t3-shell-context-point-line-range-and-lost-server ()
  (t3-shell-context-test--with-buffers
    (let* ((b (t3-shell-context-test--buffer "127.0.0.1" "review" temporary-file-directory))
           (env (t3-shell-session-env (t3-shell-buffer-session b))))
      (save-window-excursion
        (switch-to-buffer b)
        (set-window-point (selected-window) (point-min))
        (with-temp-buffer
          (setq buffer-file-name (expand-file-name "three.txt" temporary-file-directory))
          (insert "one\ntwo\nthree\n")
          ;; Two whole lines: the region ends at the start of line 3.
          (t3-shell-stage-region 1 9 b)
          (should (string-search ":L1-L2\n" (with-current-buffer b (t3-shell--input))))
          ;; Typing goes on below the fence, in the window that shows the shell.
          (should (= (window-point (selected-window)) (with-current-buffer b (point-max))))
          (should (with-current-buffer b (save-excursion (goto-char (point-max)) (bolp))))
          (with-current-buffer b (t3-shell--set-input ""))
          ;; Without a connection nothing is sent, and nothing is left in the prompt.
          (setf (t3-shell-env-state env) 'disconnected)
          (should-error (t3-shell-send-region 1 9 "Explain" b) :type 'user-error)
          (should (equal "" (with-current-buffer b (t3-shell--input)))))))))

;;;; What the editor shows

(defmacro t3-shell-context-test--in-file (text &rest body)
  "Run BODY in a buffer visiting src/a.el of checkout /repo, holding TEXT."
  (declare (indent 1))
  `(with-temp-buffer
     (emacs-lisp-mode)
     (setq buffer-file-name "/repo/src/a.el")
     (insert ,text)
     (goto-char (point-min))
     (prog1 (progn ,@body) (setq buffer-file-name nil))))

(ert-deftest t3-shell-context-sources-give-region-error-then-line ()
  (require 'flymake)
  (t3-shell-context-test--in-file "(foo)\n(bar)\n"
    (forward-line 1)
    (should (equal "@src/a.el:L2" (t3-shell-context "/repo")))
    ;; The checkout may be elsewhere, or not known yet.
    (should (equal "@/repo/src/a.el:L2" (t3-shell-context "/repo-two")))
    (should (equal "@/repo/src/a.el:L2" (t3-shell-context nil)))
    (setq-local flymake-mode t)
    (cl-letf (((symbol-function 'flymake-diagnostics)
               (lambda (&optional beg _end)
                 (list (flymake-make-diagnostic (current-buffer) (1+ beg) (+ beg 4) 'eglot-warning "bar is obsolete")))))
      (should (equal "@src/a.el:L2:2 warning: bar is obsolete" (t3-shell-context "/repo")))
      (setq-local transient-mark-mode t)
      (set-mark (point))
      (end-of-line)
      (activate-mark)
      (should (equal "@src/a.el:L2\n```elisp\n(bar)\n```" (t3-shell-context "/repo")))
      (let ((t3-shell-context-sources (list (lambda (root) (format "in %s" root)) 'region)))
        (should (equal "in /repo" (t3-shell-context "/repo")))))))

(ert-deftest t3-shell-context-names-marked-dired-files ()
  (let ((dir (file-name-as-directory (make-temp-file "t3-ctx-dired-" t))))
    (unwind-protect
        (progn
          (dolist (name '("a.txt" "b.txt" "c.txt")) (write-region "" nil (expand-file-name name dir) nil 'silent))
          (let ((buffer (dired-noselect dir)))
            (unwind-protect
                (with-current-buffer buffer
                  (dired-goto-file (expand-file-name "c.txt" dir))
                  (should (equal "@c.txt" (t3-shell-context dir)))
                  (dolist (name '("a.txt" "b.txt"))
                    (dired-goto-file (expand-file-name name dir))
                    (dired-mark 1))
                  (should (equal "@a.txt @b.txt" (t3-shell-context dir)))
                  ;; A line that names no file.
                  (dired-unmark-all-marks)
                  (goto-char (point-min))
                  (should-not (string-search "@" (or (t3-shell-context dir) ""))))
              (kill-buffer buffer))))
      (delete-directory dir t))))

(ert-deftest t3-shell-context-quotes-a-buffer-without-a-file ()
  (with-temp-buffer
    (rename-buffer "*t3 compile*")
    (insert "make: *** [all] ```Error``` 2\n\n")
    (goto-char (point-min))
    (should (equal "From the Emacs buffer *t3 compile*:\n````\nmake: *** [all] ```Error``` 2\n````"
                   (t3-shell-context "/repo")))
    (goto-char (point-max))
    (should-not (t3-shell-context "/repo"))))

(ert-deftest t3-shell-context-starts-a-draft-when-no-shell-is-open ()
  (t3-shell-context-test--with-buffers
    (let* ((root (file-name-as-directory (make-temp-file "t3-ctx-draft-" t)))
           (env (t3-shell-env--make :url "http://127.0.0.1:3773" :name "here" :state 'connected :id "env"))
           (t3-shell--environments (list env)))
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-connected-environments) (lambda () (list env)))
                    ((symbol-function 't3-shell--load-draft-defaults) #'ignore)
                    ((symbol-function 'project-current) (lambda (&rest _) nil)))
            (with-temp-buffer
              (setq default-directory root buffer-file-name (expand-file-name "x.el" root))
              (insert "one")
              (should-error (t3-shell-insert-context) :type 'user-error)
              (puthash (t3-shell-env-url env) `(((id . "p") (title . "demo") (workspaceRoot . ,root))) t3-shell--projects)
              ;; Sending starts no thread by itself.
              (should-error (t3-shell-send-region 1 4) :type 'user-error)
              (should-not t3-shell--sessions)
              (let* ((shell (t3-shell-insert-context)) (session (t3-shell-buffer-session shell)))
                (should (equal "p" (t3-shell-session-project-id session)))
                (should-not (t3-shell-session-thread-id session))
                (should (equal "@x.el:L1 " (with-current-buffer shell (t3-shell--input))))
                ;; With two shells of this checkout the last used comes first, and a new one last.
                (let ((second (t3-shell-new env "p")) offered)
                  (cl-letf (((symbol-function 'completing-read)
                             (lambda (_prompt choices _p _r _i _h default)
                               (setq offered choices)
                               default)))
                    (bury-buffer shell)
                    (should (eq second (t3-shell-insert-context)))
                    (should (equal (list second shell) (mapcar #'cdr (seq-take offered 2))))
                    (should (string-prefix-p "New thread · " (car (nth 2 offered)))))))
              (setq buffer-file-name nil)))
        (delete-directory root t)))))
(ert-deftest t3-shell-context-target-is-found-below-home-and-through-a-link ()
  (t3-shell-context-test--with-buffers
    (let* ((home (file-truename (make-temp-file "t3-ctx-home-" t)))
           (process-environment (cons (concat "HOME=" home) process-environment))
           (root (expand-file-name "repo" home)) (link (expand-file-name "link" home))
           (shell (t3-shell-context-test--buffer "127.0.0.1" "one" "/main" root)))
      (make-directory root)
      (make-symbolic-link root link)
      (t3-shell-context-test--buffer "127.0.0.1" "two" "/main")
      (unwind-protect
          (dolist (named (list "~/repo/" (file-name-as-directory link)))
            (cl-letf (((symbol-function 'project-current) (lambda (&rest _) (cons 'transient named)))
                      ((symbol-function 'completing-read) (lambda (&rest _) (ert-fail (list "Asked for" named)))))
              (with-temp-buffer
                (setq default-directory (file-name-as-directory root))
                (should (eq shell (t3-shell--target-shell))))))
        (delete-directory home t)))))

(ert-deftest t3-shell-context-counts-lines-of-the-whole-file ()
  (require 'flymake)
  (t3-shell-context-test--in-file (mapconcat (lambda (n) (format "line %d\n" n)) (number-sequence 1 20))
    (forward-line 9)
    (narrow-to-region (point) (progn (forward-line 3) (point)))
    (goto-char (point-min))
    (should (equal "@src/a.el:L10" (t3-shell-context "/repo")))
    (should (string-prefix-p "@src/a.el:L10-L11\n" (t3-shell-context-region (point) (pos-bol 3) "/repo")))
    (setq-local flymake-mode t)
    (cl-letf (((symbol-function 'flymake-diagnostics)
               (lambda (&optional beg _end) (list (flymake-make-diagnostic (current-buffer) beg (1+ beg) :error "bad")))))
      (should (equal "@src/a.el:L10:1 error: bad" (t3-shell-context "/repo"))))))

(ert-deftest t3-shell-context-names-a-mapped-file-as-the-agent-does ()
  (t3-shell-context-test--with-buffers
    (let* ((share (file-name-as-directory (file-truename (make-temp-file "t3-share-" t)))) (file (expand-file-name "src/a.el" share))
           (shell (t3-shell-context-test--buffer "pn50" "review" "/home/me/app"))
           (t3-shell-remote-file-name-function (lambda (_env _workspace path) (expand-file-name path share))))
      (unwind-protect
          (progn
            (setf (t3-shell-env-id (t3-shell-session-env (t3-shell-buffer-session shell))) "e")
            (make-directory (file-name-directory file))
            (with-temp-file file (insert "one\n"))
            (with-current-buffer (find-file-noselect file)
              (t3-shell-insert-context shell)
              (kill-buffer))
            (should (equal "@src/a.el:L1 " (with-current-buffer shell (t3-shell--input)))))
        (delete-directory share t)))))

;;; t3-shell-editor-context-unit.el ends here
