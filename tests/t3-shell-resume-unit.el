;;; t3-shell-resume-unit.el --- Unit tests for the T3 Shell thread picker annotations -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-resume-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell-resume)

(defun t3-shell-resume-unit--row (id title &rest fields)
  `(,@(cl-loop for (k v) on fields by #'cddr collect (cons k v))
    (id . ,id) (title . ,title) (projectId . "p1") (status . "completed") (shelf . "active") (location . "active")
    (providerInstanceId . "claudeAgent")
    (modelSelection (instanceId . "claudeAgent") (model . "claude-opus-5-5"))
    (updatedAt . ,(format-time-string "%FT%TZ" (time-subtract nil 300) t))))

(defun t3-shell-resume-unit--transcript (id first)
  "A `thread-transcript' answer for ID whose first prompt is FIRST."
  (concat (json-encode `((title . "t") (threadId . ,id))) "\n"
          (json-encode `((position . 0) (item . ((type . "command_execution") (input . "Preparing workspace"))))) "\n"
          (json-encode `((position . 1) (item . ((type . "user_message") (text . ,first))))) "\n"
          (json-encode `((position . 2) (item . ((type . "user_message") (text . "a later prompt"))))) "\n"))

(defmacro t3-shell-resume-unit--with (rows &rest body)
  "BODY with one connected server `env' holding ROWS.  Helper requests are logged in
`requests' and answered by `answer', a function of (METHOD PARAMS) returning (RESULT . FAILURE)."
  (declare (indent 1))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell--sessions nil)
          (t3-shell-rows-changed-hook nil)
          (t3-shell-resume--first-messages (make-hash-table :test #'equal))
          (requests nil)
          (answer (lambda (_method _params) nil))
          (env (t3-shell-env--make :url "unit" :state 'connected)))
     (puthash "unit" env t3-shell--environments)
     (puthash "unit" '(((id . "p1") (title . "alpha")) ((id . "p2") (title . "beta"))) t3-shell--projects)
     (t3-shell--apply-rows env ,rows)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional callback &rest _)
                  (push (cons method params) requests)
                  (let ((reply (funcall answer method params)))
                    (when callback (funcall callback (car reply) (cdr reply)))))))
       (unwind-protect (progn ,@body)
         (mapc #'kill-buffer (t3-shell-buffers))))))

(defun t3-shell-resume-unit--read (env head &rest answers)
  "Run `t3-shell-resume-read' answering each read with the next of ANSWERS (a prefix).
Returns (RESULT OFFERED) where OFFERED lists each read's (CANDIDATE ANNOTATION) pairs."
  (let (offered)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (let* ((annotate (alist-get 'annotation-function (cdr (funcall table "" nil 'metadata))))
                        (candidates (all-completions "" table))
                        (prefix (pop answers)))
                   (push (mapcar (lambda (c) (list (t3-shell-resume-unit--strip c)
                                                   (substring-no-properties (or (funcall annotate c) ""))))
                                 candidates)
                         offered)
                   (or (seq-find (lambda (c) (string-prefix-p prefix c)) candidates)
                       (error "No candidate %S in %S" prefix (car offered)))))))
      (list (t3-shell-resume-read env "p1" head) (nreverse offered)))))

(defun t3-shell-resume-unit--strip (candidate)
  (substring-no-properties (concat (seq-take-while (lambda (ch) (< ch #x100000)) candidate))))

(ert-deftest t3-shell-resume-annotates-live-and-resumable-threads ()
  (t3-shell-resume-unit--with
      (list (t3-shell-resume-unit--row "a" "Alpha")
            (t3-shell-resume-unit--row "b" "Beta" 'updatedAt (format-time-string "%FT%TZ" (time-subtract nil 350) t)
                                       'providerInstanceId "codex"
                                       'modelSelection '((instanceId . "codex") (model . "gpt-5-codex")))
            (t3-shell-resume-unit--row "c" "Other project" 'projectId "p2"))
    (setq answer (lambda (method params)
                   (when (equal method "thread-transcript")
                     (cons (t3-shell-resume-unit--transcript (alist-get 'threadId params)
                                                             (format "first prompt of %s" (alist-get 'threadId params)))
                           nil))))
    (t3-shell--session-buffer (t3-shell-make-session env "a"))
    (pcase-let ((`(,result ,offered) (t3-shell-resume-unit--read env '(("New thread" . :new)) "Beta")))
      (should (equal "b" (alist-get 'id result)))
      (let ((read (car offered)))
        ;; Actions first, then the project's threads, then the archive entry; other projects are left out.
        (should (equal '("New thread" "Alpha" "Beta" "Show archived threads…") (mapcar #'car read)))
        (should (equal "" (cadr (assoc "New thread" read))))
        (should (string-match-p "\\`Live · claudeAgent · claude-opus-5-5 · first prompt of a · 5m\\'"
                                (string-trim (cadr (assoc "Alpha" read)))))
        (should (string-match-p "\\`Resumable · codex · gpt-5-codex · first prompt of b · 5m\\'"
                                (string-trim (cadr (assoc "Beta" read)))))))
    ;; First messages come from T3's transcript, once per thread; a second read uses the cache.
    (should (= 2 (length (seq-filter (lambda (r) (equal "thread-transcript" (car r))) requests))))
    (setq requests nil)
    (t3-shell-resume-unit--read env nil "Alpha")
    (should-not (assoc "thread-transcript" requests))))

;; A picker must not wait for transcripts, nor read a long one to its end.
(ert-deftest t3-shell-resume-opens-without-waiting-for-first-prompts ()
  (t3-shell-resume-unit--with
      (cl-loop for n below 30 collect (t3-shell-resume-unit--row (format "t%d" n) (format "Thread %d" n)))
    (let (replies)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env _method params callback &rest _) (push (cons (alist-get 'threadId params) callback) replies)))
                ((symbol-function 'accept-process-output) (lambda (&rest _) (ert-fail "The picker waited"))))
        (t3-shell-resume-unit--read env nil "Thread"))
      (should (= 5 (length replies)))
      (funcall (cdar replies)
               (concat (t3-shell-resume-unit--transcript (caar replies) "the first prompt")
                       (mapconcat (lambda (_) "{\"item\": {\"type\": \"command_execution\"}}\n") (number-sequence 1 50) ""))
               nil)
      (should (equal "the first prompt" (t3-shell-resume--first-message env (t3-shell-row env (caar replies)))))
      (let ((parsed 0) (parse (symbol-function 'json-parse-string)))
        (cl-letf (((symbol-function 'json-parse-string) (lambda (&rest args) (cl-incf parsed) (apply parse args))))
          (should (equal "first" (t3-shell-resume--first-in-transcript
                                  (concat (t3-shell-resume-unit--transcript "a" "first") "{}\n{}\n")))))
        (should (= 2 parsed))))))

(ert-deftest t3-shell-resume-shows-archived-threads-on-request ()
  (t3-shell-resume-unit--with (list (t3-shell-resume-unit--row "a" "Alpha"))
    (setq answer (lambda (method _params)
                   (pcase method
                     ("threads" (cons (vector (t3-shell-resume-unit--row "z" "Zed" 'location "archive" 'shelf "archive")
                                              (t3-shell-resume-unit--row "a" "Alpha"))
                                      nil))
                     ("thread-transcript" (cons nil "no transcript")))))
    (pcase-let ((`(,result ,offered) (t3-shell-resume-unit--read env nil "Show archived" "Zed")))
      (should (equal "z" (alist-get 'id result)))
      ;; The archive is read from T3 for this project only, with no older settled pages.
      (let ((call (cdr (assoc "threads" requests))))
        (should (equal "p1" (alist-get 'projectId call)))
        (should (equal 0 (alist-get 'olderPages call)))
        (should-not (assq 'archived call)))
      (let ((second (cadr offered)))
        (should (equal '("Alpha" "Zed") (mapcar #'car second)))
        (should (string-match-p "\\`Resumable · claudeAgent · claude-opus-5-5 · archived · 5m\\'"
                                (string-trim (cadr (assoc "Zed" second))))))
      ;; The archive never enters the shared row cache.
      (should-not (t3-shell-row env "z")))))

(ert-deftest t3-shell-resume-keeps-equal-titles-apart ()
  (t3-shell-resume-unit--with (list (t3-shell-resume-unit--row "a" "Same") (t3-shell-resume-unit--row "b" "Same"))
    (let ((candidates (t3-shell-resume--candidates env "p1" nil nil)))
      (should (= 3 (length (delete-dups (copy-sequence candidates)))))
      (should (equal '("a" "b") (sort (mapcar (lambda (c) (alist-get 'id (t3-shell-resume--value (substring-no-properties c))))
                                              (seq-take candidates 2))
                                      #'string<))))))

(ert-deftest t3-shell-resume-first-message-of-a-fully-loaded-shell ()
  ;; An open shell whose history starts at the beginning needs no transcript request.
  (t3-shell-resume-unit--with (list (t3-shell-resume-unit--row "a" "Alpha"))
    (let ((session (t3-shell-make-session env "a")))
      (t3-shell--session-buffer session)
      (setf (t3-shell-session-projection session)
            '((visibleTurnItems ((item (type . "user_message") (text . "loaded first\nsecond line")))
                                ((item (type . "user_message") (text . "loaded second"))))))
      (should (equal "loaded first second line" (t3-shell-resume--first-message env (t3-shell-row env "a"))))
      (should-not requests))))

(ert-deftest t3-shell-resume-narrowing ()
  (t3-shell-resume-unit--with
      (list (t3-shell-resume-unit--row "a" "Alpha") (t3-shell-resume-unit--row "b" "Beta"))
    (t3-shell--session-buffer (t3-shell-make-session env "a"))
    (let* ((candidates (t3-shell-resume--candidates env "p1" nil '(("New" . :new))))
           (pick (lambda (key) (mapcar #'t3-shell-resume-unit--strip
                                       (seq-filter (lambda (c) (t3-shell-resume--narrow-p key c)) candidates)))))
      (should (equal '("Alpha") (funcall pick ?l)))
      (should (equal '("Beta") (funcall pick ?r)))
      (should (equal nil (funcall pick ?a)))
      (should (= (length candidates) (length (funcall pick nil)))))))

(ert-deftest t3-shell-resume-retries-failed-first-prompt-read ()
  (t3-shell-resume-unit--with (list (t3-shell-resume-unit--row "a" "Alpha"))
    (setq answer (lambda (_method _params) '(nil . "connection closed")))
    (t3-shell-resume-unit--read env nil "Alpha")
    (setq answer (lambda (_method _params) (cons (t3-shell-resume-unit--transcript "a" "recovered") nil)))
    (t3-shell-resume-unit--read env nil "Alpha")
    (should (equal "recovered" (t3-shell-resume--first-message env (t3-shell-row env "a"))))))

(ert-deftest t3-shell-resume-caches-empty-first-prompt-only-until-row-changes ()
  (t3-shell-resume-unit--with (list (t3-shell-resume-unit--row "a" "Alpha"))
    (setq answer (lambda (_method _params) (cons "{\"title\":\"Alpha\"}" nil)))
    (t3-shell-resume-unit--read env nil "Alpha")
    (t3-shell-resume-unit--read env nil "Alpha")
    (should (= 1 (length requests)))
    (setf (alist-get 'updatedAt (t3-shell-row env "a")) "2030-02-03T00:00:00Z")
    (setq answer (lambda (_method _params) (cons (t3-shell-resume-unit--transcript "a" "first") nil)))
    (t3-shell-resume-unit--read env nil "Alpha")
    (should (equal "first" (t3-shell-resume--first-message env (t3-shell-row env "a"))))))

(provide 't3-shell-resume-unit)
