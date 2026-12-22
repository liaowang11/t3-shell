;;; t3-shell-performance-unit.el --- Stream and render regressions -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)

(ert-deftest t3-shell-framer-buffers-chunks-not-prefix-copies ()
  (let ((env (t3-shell-env--make)) frames)
    (cl-letf (((symbol-function 'process-get) (lambda (&rest _) env))
              ((symbol-function 't3-shell--dispatch) (lambda (_ frame) (push frame frames))))
      (t3-shell--filter 'stub "{\"id\":")
      (let ((saved (t3-shell-env-fragments env)))
        (dotimes (_ 200) (t3-shell--filter 'stub " "))
        (should (eq saved (nthcdr 200 (t3-shell-env-fragments env)))))
      (t3-shell--filter 'stub "1}\ninvalid\n{\"id\":2}\n{\"id")
      (should (equal (nreverse frames) '(((id . 1)) ((id . 2)))))
      (setq frames nil)
      (t3-shell--filter 'stub "\":3}\n")
      (should (equal frames '(((id . 3)))))
      (should-not (t3-shell-env-fragments env)))))

;; One failing event handler must not lose the frames after it in the same chunk: a reply
;; there would otherwise only time out.  The failure is still reported.
(ert-deftest t3-shell-framer-survives-a-failing-event-handler ()
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:1" :name "unit"))
         (debug-on-error nil)
         (t3-shell-client-event-functions
          (list (lambda (_env frame)
                  (when (equal (alist-get 'event frame) "bad") (error "Handler broke")))))
         answered messages)
    (puthash 7 (cons (run-at-time 60 nil #'ignore) (lambda (result _failure) (setq answered result)))
             (t3-shell-env-pending env))
    (cl-letf (((symbol-function 'process-get) (lambda (&rest _) env))
              ((symbol-function 'message)
               (lambda (format &rest args) (push (apply #'format-message format args) messages))))
      (t3-shell--filter 'stub "{\"event\":\"bad\"}\n{\"id\":7,\"result\":\"ok\"}\n"))
    (should (equal "ok" answered))
    (should (seq-some (lambda (text) (string-match-p "Handler broke" text)) messages))))

(ert-deftest t3-shell-framer-preserves-split-utf8 ()
  ;; Use Emacs's real streaming decoder on a local echo pipe. Break a character
  ;; in half on the wire, not after decoding into Emacs characters.
  (skip-unless (executable-find "cat"))
  (let* ((env (t3-shell-env--make))
         (proc (make-process :name "t3-framer-test" :buffer nil :noquery t
                             :command '("cat") :connection-type 'pipe
                             :coding '(utf-8-unix . no-conversion)
                             :filter #'t3-shell--filter :sentinel #'ignore))
         (payload (encode-coding-string "{\"event\":\"test\",\"text\":\"你好🌿\"}\n" 'utf-8-unix))
         frames)
    (unwind-protect
        (let ((t3-shell-client-event-functions (list (lambda (_env frame) (push frame frames)))))
          (process-put proc 't3-shell-env env)
          (dotimes (i (length payload))
            (process-send-string proc (substring payload i (1+ i)))
            (accept-process-output proc 0.01))
          (let ((end (+ (float-time) 3)))
            (while (and (not frames) (< (float-time) end)) (accept-process-output proc 0.02)))
          (should (equal (alist-get 'text (car frames)) "你好🌿")))
      (delete-process proc))))

(defun t3-shell-perf--row (id text)
  `((sourceItemId . ,id) (item . ((id . ,id) (type . "assistant_message") (text . ,text)))))

(ert-deftest t3-shell-render-reuses-markdown-not-interaction-state ()
  (with-temp-buffer
    (let* ((n 0) (label "old title")
           (t3-shell-markdown-link-label-function (lambda (&rest _) label))
           (renderer (symbol-function 't3-shell-markdown-render))
           (proj `((visibleTurnItems . (,(t3-shell-perf--row "1" "[thing](https://example.org)")
                                        ,(t3-shell-perf--row "2" "**abc**"))))))
      (cl-letf (((symbol-function 't3-shell-markdown-render)
                 (lambda (text) (cl-incf n) (funcall renderer text))))
        (should (string-match-p "old title" (cdar (t3-shell-ui-blocks proj nil))))
        (should (= n 2))
        ;; A new JSON decode creates fresh objects. Changed text may be the same length.
        (setq proj (copy-tree proj))
        (setf (alist-get 'text (alist-get 'item (cadr (alist-get 'visibleTurnItems proj)))) "**xyz**")
        (let ((blocks (t3-shell-ui-blocks proj nil)))
          (should (string-match-p "xyz" (cdr (assoc "2" blocks))))
          (should (= n 3)))
        (setq label "new title")
        (should (string-match-p "new title" (cdar (t3-shell-ui-blocks proj nil))))
        (should (= n 4))
        ;; The actual current projection still owns the row metadata when text is reused.
        (setf (alist-get 'status (alist-get 'item (car (alist-get 'visibleTurnItems proj)))) "completed")
        (let ((row (get-text-property 0 't3-shell-row (cdar (t3-shell-ui-blocks proj nil)))))
          (should (equal "completed" (alist-get 'status (alist-get 'item row)))))
        (should (= n 4))
        (setf (alist-get 'visibleTurnItems proj) (cdr (alist-get 'visibleTurnItems proj)))
        (t3-shell-ui-blocks proj nil)
        (should (= 1 (hash-table-count t3-shell-ui--markdown-cache)))))))

;;;; Turn cache

(defun t3-shell-perf--item (id type &rest props)
  `((sourceItemId . ,(concat "s" id)) (item . ((id . ,id) (type . ,type) ,@props))))

(defun t3-shell-perf--time (seconds)
  (format-time-string "%Y-%m-%dT%H:%M:%SZ" (+ 1797000000 seconds) t))

(defun t3-shell-perf--turn (n &optional status)
  "Rows of turn N in run rN: a prompt, two commands and an answer."
  (let ((run (format "r%d" n)) (at (* n 100)))
    (list (t3-shell-perf--item (format "u%d" n) "user_message" `(text . ,(format "prompt %d" n)) `(runId . ,run))
          (t3-shell-perf--item (format "c%d" n) "command_execution" '(input . "ls") '(output . "x")
                               `(status . ,(or status "completed")) `(runId . ,run)
                               `(startedAt . ,(t3-shell-perf--time at)) `(completedAt . ,(t3-shell-perf--time (+ at 2))))
          (t3-shell-perf--item (format "d%d" n) "command_execution" '(input . "pwd") '(output . "/")
                               `(status . ,(or status "completed")) `(runId . ,run)
                               `(startedAt . ,(t3-shell-perf--time (+ at 3))) `(completedAt . ,(t3-shell-perf--time (+ at 4))))
          (t3-shell-perf--item (format "a%d" n) "assistant_message"
                               `(text . ,(format "Answer %d with [a link](notes-%d.md) and `code`." n n))
                               `(runId . ,run) `(updatedAt . ,(t3-shell-perf--time (+ at 9)))))))

(defun t3-shell-perf--run (n status)
  "Run rN; a finished run took longer than its items show."
  `((id . ,(format "r%d" n)) (status . ,status) (startedAt . ,(t3-shell-perf--time (* n 100)))
    ,@(unless (equal status "running") `((completedAt . ,(t3-shell-perf--time (+ (* n 100) 30)))))))

(defun t3-shell-perf--thread (turns)
  "A projection of TURNS turns; the newest run is still running.
Turn 2's commands failed."
  `((runs . ,(cl-loop for n from 1 to turns collect (t3-shell-perf--run n (if (= n turns) "running" "completed"))))
    (visibleTurnItems . ,(cl-loop for n from 1 to turns append (t3-shell-perf--turn n (and (= n 2) "failed"))))))

(defun t3-shell-perf--fresh-blocks (projection &optional working)
  "PROJECTION's blocks rendered without any cached Markdown or turn."
  (let ((t3-shell-ui--turn-cache nil) (t3-shell-ui--markdown-cache nil) (t3-shell-ui--markdown-style nil))
    (t3-shell-ui-blocks projection nil working)))

(defun t3-shell-perf--answer (projection text)
  "A fresh copy of PROJECTION whose newest answer reads TEXT."
  (let ((copy (copy-tree projection t)))
    (setf (alist-get 'text (alist-get 'item (car (last (alist-get 'visibleTurnItems copy))))) text)
    copy))

(ert-deftest t3-shell-render-rebuilds-only-changed-turns ()
  "Streaming into the newest answer leaves the other turns' blocks alone.
The newest turn's own prompt, which can be a long paste, is not redone either."
  (with-temp-buffer
    (let* ((proj (t3-shell-perf--thread 5)) (prompts 0) (turns 0)
           (user-block (symbol-function 't3-shell-ui--user-block))
           (turn-blocks (symbol-function 't3-shell-ui--turn-blocks)))
      (cl-letf (((symbol-function 't3-shell-ui--user-block)
                 (lambda (item) (cl-incf prompts) (funcall user-block item)))
                ((symbol-function 't3-shell-ui--turn-blocks)
                 (lambda (&rest args) (cl-incf turns) (apply turn-blocks args))))
        (let ((first (t3-shell-ui-blocks proj nil t)))
          (should (= 5 prompts turns))
          (dotimes (i 10)
            (setq proj (t3-shell-perf--answer proj (format "Streaming %s" (make-string i ?x))))
            (let ((blocks (t3-shell-ui-blocks proj nil t)))
              (should (string-match-p (format "Streaming %s$" (make-string i ?x)) (cdr (car (last blocks)))))
              ;; Unchanged turns reuse their very strings.
              (should (eq (cdr (assoc "u1" first)) (cdr (assoc "u1" blocks))))))
          (should (= 5 prompts))
          (should (= 15 turns))
          ;; Editing it does redo it.
          (setf (alist-get 'text (alist-get 'item (nth 16 (alist-get 'visibleTurnItems proj)))) "edited in place")
          (should (string-search "edited in place" (cdr (assoc "u5" (t3-shell-ui-blocks proj nil t)))))
          (should (= 6 prompts)))))))

(ert-deftest t3-shell-render-width-redoes-only-what-has-a-width ()
  "A new width, or none while hidden, redraws tables and boxes and nothing else."
  (with-temp-buffer
    (let* ((n 0) (width 60) (renderer (symbol-function 't3-shell-markdown-render))
           (table "| a | b |\n|---|---|\n| one two three four five six seven | x |")
           (proj `((visibleTurnItems . (,(t3-shell-perf--row "1" "prose") ,(t3-shell-perf--row "2" table)
                                        ,(t3-shell-perf--row "3" (concat "<details>\n\n" table "\n</details>")))))))
      (cl-letf (((symbol-function 't3-shell-markdown-render)
                 (lambda (text) (cl-incf n) (funcall renderer text)))
                ((symbol-function 'get-buffer-window-list) (lambda (&rest _) (and width '(window))))
                ((symbol-function 'window-body-width) (lambda (&rest _) width)))
        (t3-shell-ui-blocks proj nil)
        (should (= 3 n))
        (setq width nil)
        (t3-shell-ui-blocks proj nil)
        (should (= 3 n))
        (setq width 30)
        (let ((blocks (t3-shell-ui-blocks proj nil)))
          (should (= 5 n))
          (should (equal (t3-shell-perf--fresh-blocks proj) blocks)))))))

(ert-deftest t3-shell-render-turn-cache-matches-a-fresh-render ()
  "After each kind of change, cached blocks equal a render from scratch.
Each step changes one input, so a cache that misses it shows a stale turn."
  (with-temp-buffer
    (setq-local t3-shell-ui--folds (make-hash-table :test #'equal))
    (let* ((label "old title") (sub-label "old agent")
           (t3-shell-markdown-link-label-function
            (lambda (_dest text) (pcase text ("a link" label) ("sub link" sub-label) (_ text))))
           (proj (t3-shell-perf--thread 3))
           (working t)
           (steps 0))
      (cl-labels ((check (description)
                    (cl-incf steps)
                    (let ((cached (t3-shell-ui-blocks proj nil working))
                          (fresh (t3-shell-perf--fresh-blocks proj working)))
                      (should (equal (list description fresh) (list description cached)))))
                  (rows () (alist-get 'visibleTurnItems proj))
                  (item (id) (alist-get 'item (seq-find (lambda (row) (equal id (alist-get 'id (alist-get 'item row))))
                                                        (rows))))
                  (set-field (id key value)
                    ;; In place: the item is shared with the projection.
                    (let* ((alist (item id)) (cell (assq key alist)))
                      (if cell (setcdr cell value) (nconc alist (list (cons key value))))))
                  (edit (fn) (setq proj (copy-tree proj t)) (funcall fn)))
        ;; A subagent's result renders its links outside the Markdown cache.
        (edit (lambda ()
                (setf (alist-get 'visibleTurnItems proj)
                      (append (seq-take (rows) 3)
                              (list (t3-shell-perf--item "sa" "subagent" '(status . "completed") '(runId . "r1")
                                                         '(prompt . "look") '(result . "See [sub link](x.md).")))
                              (nthcdr 3 (rows))))))
        (puthash "i:sa" 'open t3-shell-ui--folds)
        (check "initial")
        (setq proj (t3-shell-perf--answer proj "Streaming [a link](notes-3.md)"))
        (check "streamed answer")
        ;; A steer: the running run continues on a new page with more work.
        (edit (lambda ()
                (setf (alist-get 'visibleTurnItems proj)
                      (append (rows)
                              (list (t3-shell-perf--item "u3s" "user_message" '(text . "steer") '(runId . "r3")
                                                         '(inputIntent . "steer"))
                                    (t3-shell-perf--item "c3s" "command_execution" '(input . "make")
                                                         '(status . "running") '(runId . "r3")))))))
        (check "steer mid-run")
        (edit (lambda () (set-field "c3s" 'status "completed")))
        (check "command finished")
        (edit (lambda ()
                (setf (alist-get 'runs proj) (append (butlast (alist-get 'runs proj))
                                                     (list (t3-shell-perf--run 3 "completed"))))))
        (check "run finished")
        ;; A new run starts: r3 is no longer the latest, so its time comes from its items.
        (edit (lambda ()
                (setf (alist-get 'runs proj) (append (alist-get 'runs proj) (list (t3-shell-perf--run 4 "running")))
                      (alist-get 'visibleTurnItems proj) (append (rows) (t3-shell-perf--turn 4)))))
        (check "new run")
        ;; Work on the steer's page lengthens the time shown on the page before it.
        (edit (lambda ()
                (set-field "c3s" 'startedAt (t3-shell-perf--time 310))
                (set-field "c3s" 'completedAt (t3-shell-perf--time 360))))
        (check "later work in the same run")
        ;; A notice ends a page, so the next page's prompt gets a blank line.
        (edit (lambda ()
                (setf (alist-get 'visibleTurnItems proj)
                      (append (rows)
                              (list (t3-shell-perf--item "n4" "run_interrupt_result" '(message . "Stopped")
                                                         '(runId . "r4")))
                              ;; Still running its commands, no answer yet.
                              (butlast (t3-shell-perf--turn 5 "running"))))))
        (check "notice before a prompt")
        ;; A request arrives on an earlier page, then settles.
        (edit (lambda ()
                (setf (alist-get 'visibleTurnItems proj)
                      (append (seq-take (rows) 4)
                              (list (t3-shell-perf--item "q1" "approval_request" '(requestId . "q1")
                                                         '(requestKind . "command") '(prompt . "rm -rf build")
                                                         '(runId . "r1")))
                              (nthcdr 4 (rows)))
                      (alist-get 'runtimeRequests proj) '(((id . "q1") (status . "pending"))))))
        (check "pending request")
        (edit (lambda () (setf (alist-get 'runtimeRequests proj) '(((id . "q1") (status . "resolved"))))))
        (check "settled request")
        ;; The newest turn's running group folds once the session stops working.
        (setq working nil)
        (check "session idle")
        (dolist (mode '(hide-successful zen hide-all show-all))
          (setq-local t3-shell-ui-tool-visibility mode)
          (check (format "visibility %s" mode)))
        (puthash "t:r1" 'open t3-shell-ui--folds)
        (check "timing fold opened")
        (puthash "g:c1" 'open t3-shell-ui--folds)
        (check "group fold opened")
        (setq label "new title")
        (check "link label changed")
        (setq sub-label "new agent")
        (check "tool link label changed")
        ;; Callers may edit a projection in place.
        (set-field "c1" 'input "ls -la")
        (check "edited in place")
        (should (= steps 20))))))

(ert-deftest t3-shell-render-all-open-reuses-markdown-and-leaves-caches ()
  "A search's all-open render reuses plain Markdown and does not replace the caches."
  (with-temp-buffer
    (let* ((proj (t3-shell-perf--thread 3)) (n 0)
           (renderer (symbol-function 't3-shell-markdown-render)))
      (cl-letf (((symbol-function 't3-shell-markdown-render)
                 (lambda (text) (cl-incf n) (funcall renderer text))))
        (t3-shell-ui-blocks proj nil t)
        (let ((rendered n) (cache t3-shell-ui--markdown-cache) (turns t3-shell-ui--turn-cache))
          (let ((t3-shell-ui-all-open t))
            (should (string-match-p "pwd" (mapconcat #'cdr (t3-shell-ui-blocks proj nil t) ""))))
          (should (= rendered n))
          (should (eq cache t3-shell-ui--markdown-cache))
          (should (eq turns t3-shell-ui--turn-cache)))))))

(ert-deftest t3-shell-tool-source-ids-are-data-not-symbols ()
  (with-temp-buffer
    (let* ((id (format "t3-perf-%s" (random most-positive-fixnum)))
           (row `((sourceItemId . ,id)
                  (item . ((type . "dynamic_tool") (id . "1") (runId . "r")
                           (toolName . "demo") (status . "completed"))))))
      (should-not (intern-soft id))
      (t3-shell-ui-blocks `((visibleTurnItems . (,row))) nil)
      (should-not (intern-soft id))
      ;; Handle maps supplied by clients with string keys, too.
      (should (string-match-p "hello"
                              (cdar (t3-shell-ui-blocks `((visibleTurnItems . (,row))
                                                          (sentMessages . ((,id . "hello")))) nil))))
      (should-not (intern-soft id)))))

(ert-deftest t3-shell-children-cache-invalidates-and-targets-ancestors ()
  (let* ((url "unit")
         (env (t3-shell-env--make :url url :state 'connected))
         (p (t3-shell-session--make :env env :thread-id "p"))
         (q (t3-shell-session--make :env env :thread-id "q"))
         (child '((id . "c") (status . "running") (lineage . ((parentThreadId . "p")
                                                                   (relationshipToParent . "subagent")))
                  (pendingRuntimeRequest . ((kind . "command_approval")))))
         (t3-shell--rows (make-hash-table :test #'equal))
         (t3-shell--rows-version 0) (t3-shell--child-index-cache nil)
         (t3-shell--child-approval-keys (make-hash-table :test #'eq))
         (scans 0) checked)
    (puthash "c" child (t3-shell-rows env))
    (cl-letf (((symbol-function 't3-shell-all-rows)
               (lambda () (cl-incf scans) (list (cons env child))))
              ((symbol-function 't3-shell--parent-sessions) (lambda () (list p q))))
      (should (equal (list (cons env child)) (t3-shell-child-inputs env "p")))
      (should-not (t3-shell-child-inputs env "q"))
      (should (= 1 scans))
      (cl-letf (((symbol-function 't3-shell-child-approvals)
                 (lambda (_ id) (push id checked) nil)))
        (t3-shell--notify-parents env "c"))
      (should (equal checked '("p")))
      (setq child (copy-tree child))
      (setf (alist-get 'parentThreadId (alist-get 'lineage child)) "q")
      (puthash "c" child (t3-shell-rows env))
      (cl-incf t3-shell--rows-version)
      (should-not (t3-shell-child-inputs env "p"))
      (should (t3-shell-child-inputs env "q"))
      (should (= 2 scans)))))

(ert-deftest t3-shell-age-rejects-invalid-wire-times-in-all-time-zones ()
  (let ((previous (getenv "TZ")))
    (unwind-protect
        (dolist (zone '("UTC" "America/Los_Angeles" "Asia/Shanghai"))
          (set-time-zone-rule zone)
          (should-not (t3-shell-age "not a time"))
          (should-not (t3-shell-time ""))
          (should (equal "5m" (t3-shell-age "2026-12-08T00:00:00.125Z"
                                            (t3-shell-time "2026-12-08T00:05:00.125Z")))))
      (set-time-zone-rule previous))))

(provide 't3-shell-performance-unit)
;;; t3-shell-performance-unit.el ends here
