;;; t3-shell-composer-items-unit.el --- What @ and # name besides files -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-links)

(defconst t3-items-test--thread
  '((kind . "thread") (label . "Fix login") (detail . "")
    (text . "[Fix login](t3-context://v1/thread/thread-b)")
    (records ((kind . "thread") (version . 1) (contextId . "thread-b") (label . "Fix login")
              (title . "Fix login") (environmentId . "env1") (threadId . "b")))))
(defconst t3-items-test--pull
  '((kind . "pull-request") (label . "#9 Cache the list") (detail . "open")
    (text . "[#9](t3-context://v1/review-comment/pr-9)")
    (records ((kind . "review-comment") (contextId . "pr-9") (label . "#9")
              (pullRequest . ((number . 9) (title . "Cache the list") (url . "https://github.com/o/r/pull/9")))))))

(defmacro t3-items-test--with (answers &rest body)
  "Run BODY in a thread's shell whose helper answers with ANSWERS.
ANSWERS maps a method to a function of the parameters.  `calls' collects
\(ENV-ID METHOD PARAMS), newest first."
  (declare (indent 1))
  `(let* ((t3-shell--sessions nil) (t3-shell--environments (make-hash-table :test #'equal))
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :name "Home" :state 'connected))
          (attic (t3-shell-env--make :url "https://b.invalid" :id "env2" :name "Attic" :state 'connected))
          (session (t3-shell-make-session env "t1"))
          (shell (t3-shell--session-buffer session))
          (answers ,answers) calls)
     (puthash (t3-shell-env-url env) env t3-shell--environments)
     (puthash (t3-shell-env-url attic) attic t3-shell--environments)
     (cl-letf (((symbol-function 't3-shell-request-sync)
                (lambda (env method &optional params _timeout)
                  (push (list (t3-shell-env-id env) method params) calls)
                  (when-let* ((answer (cdr (assoc method answers)))) (funcall answer params)))))
       (unwind-protect (with-current-buffer shell ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-items-test--candidates (text)
  "What completion offers for TEXT typed in the prompt."
  (t3-shell--set-input text)
  (goto-char (point-max))
  (pcase-let ((`(,start ,end ,table . ,_) (t3-shell-compose-completion-at-point)))
    (all-completions (buffer-substring-no-properties start end) table)))

(defun t3-items-test--choose (text name)
  "Type TEXT in the prompt and complete it to NAME."
  (t3-shell--set-input text)
  (goto-char (point-max))
  (pcase-let ((`(,start ,end ,table . ,extra) (t3-shell-compose-completion-at-point)))
    (should (member name (all-completions (buffer-substring-no-properties start end) table)))
    (delete-region start end)
    (goto-char start)
    (insert name)
    (funcall (plist-get extra :exit-function) name 'finished)))

(ert-deftest t3-shell-composer-items-triggers ()
  (t3-items-test--with nil
    (cl-flet ((at (text) (t3-shell--set-input text) (goto-char (point-max))
                (when-let* ((trigger (t3-shell-compose-trigger)))
                  (list (car trigger) (- (nth 1 trigger) t3-shell--input-start) (nth 2 trigger)))))
      (should (equal '(pull-request 4 "12") (at "see #12")))
      (should (equal '(pull-request 0 "") (at "#")))
      (should (equal '(pull-request 1 "cache") (at "(#cache")))
      (should-not (at "issue#12"))
      (should-not (at "##")))))

(ert-deftest t3-shell-composer-items-mention-a-thread ()
  (t3-items-test--with
      `(("draft-search-files" . ,(lambda (_) '((cwd . "/w") (paths "login.ts") (truncated . :false))))
        ("composer-mentions" . ,(lambda (_) `((items ,t3-items-test--thread) (linked ((environmentId . "env2") (label . "Attic"))))))
        ("composer-linked-threads"
         . ,(lambda (_) '((items ((kind . "thread") (label . "Fix login") (detail . "on Attic") (text . "x") (records)))))))
    (should (equal '("Fix login" "Fix login (2)" "login.ts") (t3-items-test--candidates "@login")))
    (should (equal '("login.ts" "Fix login" "Fix login (2)") (t3-items-test--candidates "@login.")))
    ;; The linked machine is asked for its own threads, by the name used here.
    (should (seq-find (lambda (call) (equal (list (car call) (cadr call)) '("env2" "composer-linked-threads"))) calls))
    (should (seq-find (lambda (call) (equal "env1" (alist-get 'home (nth 2 call)))) calls))
    (let ((before (length calls)))
      (t3-items-test--candidates "@login")
      (should (= before (length calls))))
    (t3-items-test--choose "after @login" "Fix login")
    (should (equal "after [Fix login](t3-context://v1/thread/thread-b)" (string-trim (t3-shell--input))))
    (should (eq (point) (point-max)))
    (should (equal "@Fix login" (get-text-property (+ t3-shell--input-start 6) 'display)))
    (should (equal '["b"] (vconcat (mapcar (lambda (record) (alist-get 'threadId record))
                                           (alist-get 'threadReferences (t3-shell-compose-params (t3-shell-compose-take)))))))))

(ert-deftest t3-shell-composer-items-mention-without-a-project ()
  "A draft without a project has no files, but names threads."
  (t3-items-test--with `(("composer-mentions" . ,(lambda (_) `((items ,t3-items-test--thread)))))
    (setf (t3-shell-session-thread-id session) nil (t3-shell-session-draft session) '(:scratch t))
    (should (equal '("Fix login") (t3-items-test--candidates "@login")))
    (should-not (seq-find (lambda (call) (equal "draft-search-files" (cadr call))) calls))))

(ert-deftest t3-shell-composer-items-reference-a-pull-request ()
  (t3-items-test--with `(("composer-pull-requests" . ,(lambda (params) (if (equal "cac" (alist-get 'query params))
                                                                           '((items) (superseded . t))
                                                                         `((items ,t3-items-test--pull))))))
    (t3-items-test--candidates "#cac")
    (t3-items-test--candidates "#cac")
    (should (= 2 (length calls)))
    (t3-items-test--choose "Review (#cache" "#9 Cache the list")
    (should (equal "Review ([#9](t3-context://v1/review-comment/pr-9)" (string-trim (t3-shell--input))))
    (should (equal "#9 Cache the list" (get-text-property (+ t3-shell--input-start 8) 'display)))
    ;; The sent prompt shows the same chip, which opens the page.
    (let ((sent (t3-shell-links--prompt-chips "See [#9](t3-context://v1/review-comment/pr-9) now" (alist-get 'records t3-items-test--pull)))
          opened)
      (should (equal "See #9 Cache the list now" (substring-no-properties sent)))
      (cl-letf (((symbol-function 'browse-url) (lambda (url &rest _) (setq opened url))))
        (t3-shell-links-open-reference (get-text-property 4 't3-shell-links-record sent)))
      (should (equal "https://github.com/o/r/pull/9" opened)))))

;; The default completion UI, not only one that lists every match.
(ert-deftest t3-shell-composer-items-a-sole-match-completes ()
  (t3-items-test--with
      `(("draft-search-files" . ,(lambda (_) '((cwd . "/w") (paths) (truncated . :false))))
        ("composer-mentions" . ,(lambda (params)
                                  (when (equal "login" (alist-get 'query params)) `((items ,t3-items-test--thread) (linked)))))
        ("composer-pull-requests" . ,(lambda (params)
                                       (when (equal "cach" (alist-get 'query params)) `((items ,t3-items-test--pull))))))
    (dolist (case '(("See @login" . "See [Fix login](t3-context://v1/thread/thread-b) ")
                    ("See #cach" . "See [#9](t3-context://v1/review-comment/pr-9) ")))
      (t3-shell--set-input (car case))
      (goto-char (point-max))
      (completion-at-point)
      (should (equal (cdr case) (t3-shell--input))))))

(ert-deftest t3-shell-composer-items-follow-the-thread ()
  "A thread that moved to another project or server is asked again."
  (t3-items-test--with `(("composer-pull-requests" . ,(lambda (_) `((items ,t3-items-test--pull)))))
    (cl-flet ((place (project) (setf (t3-shell-session-projection session)
                                     `((thread . ((id . "t1") (projectId . ,project)))))))
      (place "p1")
      (t3-items-test--candidates "#9")
      (place "p2")
      (t3-items-test--candidates "#9")
      (should (= 2 (length calls)))
      (setf (t3-shell-env-id env) "env9")
      (t3-items-test--candidates "#9")
      (should (= 3 (length calls))))))

(ert-deftest t3-shell-composer-items-late-answer-of-the-old-place ()
  "An answer that arrives after the thread moved is not kept for the new place."
  (let (moved)
    (t3-items-test--with
        `(("composer-pull-requests"
           . ,(lambda (_)
                (unless moved
                  (setq moved t)
                  (setf (t3-shell-session-projection t3-shell--session) '((thread . ((id . "t1") (projectId . "p2")))))
                  (t3-shell-compose--sync-cache-checkout t3-shell--session))
                `((items ,t3-items-test--pull)))))
      (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (projectId . "p1")))))
      (t3-items-test--candidates "#9")
      (t3-items-test--candidates "#9")
      (should (= 2 (length calls))))))

(ert-deftest t3-shell-composer-items-late-choice-leaves-another-draft ()
  "A completion that ends after the prompt or its thread changed inserts nothing."
  (t3-items-test--with
      `(("draft-search-files" . ,(lambda (_) '((cwd . "/w") (paths) (truncated . :false))))
        ("composer-mentions" . ,(lambda (_) `((items ,t3-items-test--thread) (linked))))
        ("composer-pull-requests" . ,(lambda (_) `((items ,t3-items-test--pull))))
        ("composer-commands" . ,(lambda (_) '((slashCommands ((name . "review") (description . "R")))
                                              (skills ((name . "tidy") (description . "T")))))))
    (setf (t3-shell-session-projection session)
          '((thread . ((id . "t1") (projectId . "p1") (modelSelection . ((instanceId . "codex") (model . "m")))))))
    (dolist (case '(("@login" . "Fix login") ("#cache" . "#9 Cache the list") ("/rev" . "review") ("$ti" . "tidy")))
      (let ((other "An unrelated draft that is long enough"))
        (t3-shell--set-input (car case))
        (goto-char (point-max))
        (pcase-let ((`(,start ,end ,table . ,extra) (t3-shell-compose-completion-at-point)))
          (should (member (cdr case) (all-completions (buffer-substring-no-properties start end) table)))
          (t3-shell--set-input other)
          (funcall (plist-get extra :exit-function) (cdr case) 'finished)
          (should (equal other (t3-shell--input))))
        (t3-shell--set-input (car case))
        (goto-char (point-max))
        (pcase-let ((`(,start ,end ,table . ,extra) (t3-shell-compose-completion-at-point)))
          (all-completions (buffer-substring-no-properties start end) table)
          (delete-region start end) (goto-char start) (insert (cdr case))
          (let ((typed (t3-shell--input)))
            (setf (t3-shell-env-id env) "other")
            (funcall (plist-get extra :exit-function) (cdr case) 'finished)
            (setf (t3-shell-env-id env) "env1")
            (should (equal typed (t3-shell--input)))))))))

(ert-deftest t3-shell-composer-items-one-budget ()
  "One completion waits `t3-shell-completion-timeout' in all, not once per question."
  (let ((now 1000.0) waits)
    (t3-items-test--with nil
      (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (projectId . "p1")))))
      (cl-letf (((symbol-function 'float-time) (lambda (&rest _) now))
                ((symbol-function 't3-shell-request-sync)
                 (lambda (_env method &optional _params timeout)
                   (push timeout waits)
                   (if (equal method "draft-search-files")
                       (progn (setq now (+ now 1)) '((cwd . "/w") (paths "login.ts") (truncated . :false)))
                     (setq now (+ now timeout))
                     (user-error "T3 did not answer")))))
        (t3-shell--set-input "@login")
        (goto-char (point-max))
        (pcase-let ((`(,start ,end ,table . ,_) (t3-shell-compose-completion-at-point)))
          (let ((word (buffer-substring-no-properties start end)))
            (should (equal '("login.ts") (all-completions word table)))
            (should (equal '(2.0 3.0) (mapcar #'float waits)))
            ;; The same keystroke looks at the table again.
            (try-completion word table)
            (should (= 2 (length waits)))))))))

(ert-deftest t3-shell-composer-items-input-ends-the-attempt ()
  "After a key interrupts one question, the others are not asked."
  (t3-items-test--with nil
    (setf (t3-shell-session-projection session) '((thread . ((id . "t1") (projectId . "p1")))))
    (let ((non-essential t))
      (cl-letf (((symbol-function 't3-shell-request-sync)
                 (lambda (_env method &rest _) (push method calls) (throw throw-on-input t))))
        (t3-items-test--candidates "@login")
        (should (equal '("draft-search-files") calls))))))
