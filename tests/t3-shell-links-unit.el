;;; t3-shell-links-unit.el --- Unit tests for T3 Shell links, copy and quote -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-links-unit.el -f ert-run-tests-batch-and-exit
;; Only the helper transport (`t3-shell-request'), minibuffer reads and `browse-url' are stubbed.
(require 'ert)
(require 't3-shell-links)

(defvar t3-shell-links-unit--answers nil
  "Alist METHOD -> function of PARAMS returning (RESULT . FAILURE), or (RESULT . FAILURE) itself.")

(defmacro t3-shell-links-unit--with-envs (&rest body)
  "Run BODY with connected servers `env' (id e1) and `env2' (id e2).
Helper requests are recorded in `requests' as (ENV METHOD . PARAMS) and answered from
`t3-shell-links-unit--answers'; methods with no answer get (nil . nil)."
  (declare (indent 0))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell--sessions nil)
          (t3-shell-rows-changed-hook nil)
          (kill-ring nil) (kill-ring-yank-pointer nil)
          (interprogram-cut-function nil) (interprogram-paste-function nil)
          (requests nil)
          (env (t3-shell-env--make :url "u1" :id "e1" :state 'connected))
          (env2 (t3-shell-env--make :url "u2" :id "e2" :state 'connected)))
     (puthash "u1" env t3-shell--environments)
     (puthash "u2" env2 t3-shell--environments)
     (puthash "u1" '(((id . "p1") (title . "alpha"))) t3-shell--projects)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (e method params &optional callback _timeout)
                  (push (cons e (cons method params)) requests)
                  (let* ((answer (alist-get method t3-shell-links-unit--answers nil nil #'equal))
                         (answer (if (functionp answer) (funcall answer e params) answer)))
                    (when callback (funcall callback (car answer) (cdr answer))))
                  (length requests))))
       (unwind-protect (progn ,@body)
         (mapc #'kill-buffer (t3-shell-buffers))))))

(defun t3-shell-links-unit--request (requests method)
  "The params of the latest METHOD request in REQUESTS."
  (cddr (seq-find (lambda (r) (equal method (cadr r))) requests)))

(defun t3-shell-links-unit--projection (&rest items)
  "A projection showing ITEMS, each (ID TYPE . FIELDS); FIELDS win over the defaults."
  `((thread . ((id . "t1") (title . "Links")))
    (visibleTurnItems
     . ,(mapcar (lambda (spec)
                  `((sourceThreadId . "t1") (sourceItemId . ,(concat "src-" (car spec)))
                    (item . (,@(cddr spec) (id . ,(car spec)) (type . ,(cadr spec)) (status . "completed")))))
                items))))

(defun t3-shell-links-unit--shell (env id &optional projection)
  "An opened shell for thread ID of ENV rendering PROJECTION."
  (let* ((session (t3-shell-make-session env id))
         (buffer (t3-shell--session-buffer session)))
    (setf (t3-shell-session-projection session) projection
          (t3-shell-session-opened session) t
          (t3-shell-session-status session) 'done)
    (with-current-buffer buffer (t3-shell-rerender))
    buffer))

(defun t3-shell-links-unit--goto (buffer text)
  (with-current-buffer buffer
    (goto-char (point-min))
    (unless (search-forward text nil t) (error "%S is not shown" text))
    (goto-char (match-beginning 0))))

(defun t3-shell-links-unit--input (buffer)
  (with-current-buffer buffer (buffer-substring-no-properties t3-shell--input-start (point-max))))

(defun t3-shell-links-unit--spin (predicate)
  "Run timers until PREDICATE holds (deferred callbacks), at most 2 s."
  (let ((deadline (+ (float-time) 2)))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.02)))
  (funcall predicate))

(defun t3-shell-links-unit--html (text)
  "The text/html flavor `selection-converter-alist' gives for kill TEXT."
  (let ((converter (cddr (assq 'text/html selection-converter-alist))))
    (cdr (funcall converter 'CLIPBOARD 'text/html text))))

;;;; Link kinds and JSON

(ert-deftest t3-shell-links-classifies-links ()
  (should (eq 'citation (t3-shell-links-link-kind "t3-citation://v1/abc")))
  (should (eq 'prompt (t3-shell-links-link-kind "https://app.t3.codes/new?prompt=Hi")))
  (should (eq 'prompt (t3-shell-links-link-kind "t3code://new?prompt=Hi")))
  (should (eq 'thread (t3-shell-links-link-kind "https://app.t3.codes/threads/e1/t1")))
  (should (eq 'thread (t3-shell-links-link-kind "t3code://threads/e1/t1?prompt=x")))
  (should (eq 'thread (t3-shell-links-link-kind "t3-thread://v1/t1")))
  (should (eq 'thread (t3-shell-links-link-kind "t3-thread://v2/e1/t1")))
  (should-not (t3-shell-links-link-kind "https://example.com/threads/x"))
  (should-not (t3-shell-links-link-kind "src/main.rs:3")))

(ert-deftest t3-shell-links-json-keeps-arrays-arrays ()
  ;; A record parsed with :array-type list must serialize back with its arrays intact.
  (let ((record '((kind . "response") (contextId . "c1")
                  (subagents ((threadId . "a") (title . "A")) ((threadId . "b") (title . "B")))
                  (citation (environmentId . "e1") (threadId . "t1")) (title))))
    (should (equal (json-parse-string (json-serialize (t3-shell-json-ready record)) :object-type 'alist)
                   '((kind . "response") (contextId . "c1")
                     (subagents . [((threadId . "a") (title . "A")) ((threadId . "b") (title . "B"))])
                     (citation (environmentId . "e1") (threadId . "t1")) (title . :null))))))

;;;; Copy

(ert-deftest t3-shell-links-copies-thread-link-with-reference ()
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers
           '(("thread-link" . (((text . "https://app.t3.codes/threads/e1/t1") (html . "<a data-t3-context-fragment=\"x\">")))))))
      (with-current-buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))
        (call-interactively #'t3-shell-links-copy-thread-link))
      (should (equal "t1" (alist-get 'threadId (t3-shell-links-unit--request requests "thread-link"))))
      (should (equal "https://app.t3.codes/threads/e1/t1" (substring-no-properties (current-kill 0 t))))
      (should (equal "<a data-t3-context-fragment=\"x\">" (decode-coding-string (t3-shell-links-unit--html (current-kill 0 t)) 'utf-8))))))

(ert-deftest t3-shell-links-copies-transcript ()
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers '(("thread-transcript" . ("{\"title\":\"Links\"}\n{}\n"))))
          (buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection '("u1" "user_message" (text . "hi"))))))
      (with-current-buffer buffer
        (let ((before (buffer-string)) (point (point)))
          (t3-shell-links-copy-transcript)
          (should (equal before (buffer-string)))
          (should (= point (point)))))
      (should (equal "{\"title\":\"Links\"}\n{}\n" (current-kill 0 t))))))

(ert-deftest t3-shell-links-copies-the-message-at-point ()
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers
            '(("copy-user-message" . (((text . "read @file") (html . "<html-fragment>"))))))
           (buffer (t3-shell-links-unit--shell
                    env "t1" (t3-shell-links-unit--projection
                              '("u1" "user_message" (text . "read the file"))
                              '("a1" "assistant_message" (messageId . "m1") (text . "**Done** with `x`."))))))
      ;; A user message goes through T3, which adds its context to the HTML flavor.
      (t3-shell-links-unit--goto buffer "read the file")
      (with-current-buffer buffer (t3-shell-links-copy-message))
      (should (equal '((threadId . "t1") (openThreadId . "t1") (itemId . "u1"))
                     (t3-shell-links-unit--request requests "copy-user-message")))
      (should (equal "read @file" (substring-no-properties (current-kill 0 t))))
      (should (equal "<html-fragment>" (t3-shell-links-unit--html (current-kill 0 t))))
      ;; A response is copied as its Markdown source, not the rendered text.
      (t3-shell-links-unit--goto buffer "Done")
      (with-current-buffer buffer (t3-shell-links-copy-message))
      (should (equal "**Done** with `x`." (current-kill 0 t))))))

(ert-deftest t3-shell-links-copies-a-prompt-link ()
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers '(("build-prompt-link" . ("https://app.t3.codes/new?prompt=read"))))
           (buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection '("u1" "user_message" (text . "read"))))))
      (t3-shell-links-unit--goto buffer "read")
      (with-current-buffer buffer (t3-shell-links-copy-prompt-link))
      (should (equal '((text . "read")) (t3-shell-links-unit--request requests "build-prompt-link")))
      (should (equal "https://app.t3.codes/new?prompt=read" (current-kill 0 t))))))

;;;; References in the prompt reach the send

(ert-deftest t3-shell-links-yank-carries-references-into-the-send ()
  (t3-shell-links-unit--with-envs
    (let* ((record '((kind . "thread") (contextId . "c1") (environmentId . "e1") (threadId . "src") (title . "Source")))
           (t3-shell-links-unit--answers
            `(("paste-thread-context" . (((text . "[Source](t3-context://v1/thread/c1)") (records ,record))))))
           (buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))))
      (t3-shell-links--kill "https://app.t3.codes/threads/e1/src" "<fragment>")
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert "See ")
        (t3-shell-links-yank)
        (should (equal "See [Source](t3-context://v1/thread/c1)" (t3-shell-links-unit--input buffer)))
        ;; The pasted kill's HTML flavor went to T3.
        (should (equal '((text . "https://app.t3.codes/threads/e1/src") (html . "<fragment>"))
                       (t3-shell-links-unit--request requests "paste-thread-context")))
        ;; Nothing was sent by pasting.
        (should-not (t3-shell-links-unit--request requests "send"))
        (t3-shell-send-input))
      (let ((send (t3-shell-links-unit--request requests "send")))
        (should (equal "See [Source](t3-context://v1/thread/c1)" (alist-get 'text send)))
        (should (equal (vector (t3-shell-json-ready record)) (alist-get 'threadReferences send)))))))

(ert-deftest t3-shell-links-plain-sends-carry-no-references ()
  (t3-shell-links-unit--with-envs
    (let ((buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))))
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert "plain")
        (t3-shell-send-input))
      (should-not (assq 'threadReferences (t3-shell-links-unit--request requests "send"))))))

(ert-deftest t3-shell-links-reference-reaches-a-draft-launch ()
  (t3-shell-links-unit--with-envs
    (let* ((record '((kind . "thread") (contextId . "c1") (environmentId . "e1") (threadId . "src")))
           (t3-shell-links-unit--answers `(("paste-thread-context" . (((text . "[S](t3-context://v1/thread/c1)") (records ,record))))
                                           ("launch" . (nil . "stop here"))))
           (buffer (t3-shell-new env "p1" nil)))
      (kill-new "link")
      (with-current-buffer buffer
        (goto-char (point-max))
        (t3-shell-links-yank)
        (t3-shell-send-input))
      (should (equal (vector (t3-shell-json-ready record))
                     (alist-get 'threadReferences (t3-shell-links-unit--request requests "launch"))))
      (should-not (t3-shell-links-unit--request requests "send")))))

(ert-deftest t3-shell-links-reply-puts-the-response-reference-first ()
  (t3-shell-links-unit--with-envs
    (let* ((record '((kind . "response") (contextId . "r1") (label . "FIRST-ANSWER")
                     (citation (environmentId . "e1") (threadId . "t1") (messageId . "m1"))))
           (t3-shell-links-unit--answers
            `(("build-response-record" . (((record . ,record) (reference . "[FIRST-ANSWER](t3-context://v1/response/r1)"))))))
           (buffer (t3-shell-links-unit--shell
                    env "t1" (t3-shell-links-unit--projection
                              '("a1" "assistant_message" (messageId . "m1") (text . "FIRST-ANSWER opening"))))))
      (with-current-buffer buffer (goto-char (point-max)) (insert "why?"))
      (t3-shell-links-unit--goto buffer "FIRST-ANSWER opening")
      (with-current-buffer buffer
        (t3-shell-links-reply)
        (should (equal '((threadId . "t1") (openThreadId . "t1") (itemId . "src-a1") (messageId . "m1")
                         (text . "FIRST-ANSWER opening"))
                       (t3-shell-links-unit--request requests "build-response-record")))
        (should (equal "[FIRST-ANSWER](t3-context://v1/response/r1) why?" (t3-shell-links-unit--input buffer)))
        (t3-shell-send-input))
      (should (equal (vector (t3-shell-json-ready record))
                     (alist-get 'threadReferences (t3-shell-links-unit--request requests "send")))))))

(ert-deftest t3-shell-links-quote-maps-the-rendered-selection-to-the-source ()
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers '(("build-assistant-citation" . ("[Assistant quote](t3-citation://v1/q)"))))
           (buffer (t3-shell-links-unit--shell
                    env "t1" (t3-shell-links-unit--projection
                              '("a1" "assistant_message" (messageId . "m1") (text . "**Bold** é amber-01 tail"))))))
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert "Look:")
        (let* ((start (progn (t3-shell-links-unit--goto buffer "amber-01") (point))))
          (t3-shell-links-quote start (+ start 8))))
      (let ((params (t3-shell-links-unit--request requests "build-assistant-citation")))
        ;; Offsets count UTF-16 units in the Markdown source.
        (should (equal '(11 . 19) (cons (alist-get 'start params) (alist-get 'end params))))
        (should (equal "m1" (alist-get 'messageId params))))
      (should (equal "Look:\n[Assistant quote](t3-citation://v1/q)" (t3-shell-links-unit--input buffer)))
      ;; A selection across hidden markup cannot be placed in the source.
      (setq requests nil)
      (let (failure)
        (with-current-buffer buffer
          (let ((start (progn (t3-shell-links-unit--goto buffer "Bold") (point))))
            (t3-shell-links-quote start (+ start 7) nil (lambda (_ f) (setq failure f)))))
        (should (string-match-p "Markdown markup" failure))
        (should-not requests)))))

;;;; Opening links

(ert-deftest t3-shell-links-thread-link-opens-on-its-own-server ()
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers
            `(("resolve-thread-link" . ,(lambda (e _params)
                                          (if (eq e env) '(((environmentId . "e2")))
                                            '(((environmentId . "e2") (threadId . "t2") (prompt (text . "Cross draft")))))))))
           (here (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection)))
           result)
      (with-current-buffer here
        (t3-shell-links-open "https://app.t3.codes/threads/e2/t2?prompt=Cross+draft" (lambda (b f) (setq result (or b f)))))
      (should (t3-shell-links-unit--spin (lambda () result)))
      (should (bufferp result))
      (let ((session (t3-shell-buffer-session result)))
        (should (eq env2 (t3-shell-session-env session)))
        (should (equal "t2" (t3-shell-session-thread-id session))))
      (should (equal "Cross draft" (t3-shell-links-unit--input result)))
      ;; The thread was opened on the second server only.
      (should (equal '(env2) (mapcar (lambda (r) (if (eq (car r) env2) 'env2 'env))
                                     (seq-filter (lambda (r) (equal "open" (cadr r))) requests))))
      ;; Opening again with other unsent text asks first; declining keeps it.
      (with-current-buffer result (goto-char (point-max)) (insert " edited"))
      (setq result nil)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
        (with-current-buffer here
          (t3-shell-links-open "https://app.t3.codes/threads/e2/t2?prompt=Cross+draft" (lambda (b f) (setq result (or b f)))))
        (should (t3-shell-links-unit--spin (lambda () result))))
      (should (equal "Cross draft edited" (t3-shell-links-unit--input result))))))

(ert-deftest t3-shell-links-thread-link-on-a-disconnected-server-fails ()
  (t3-shell-links-unit--with-envs
    (setf (t3-shell-env-state env2) 'disconnected)
    (let ((t3-shell-links-unit--answers '(("resolve-thread-link" . (((environmentId . "e2"))))))
          failure)
      (with-current-buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))
        (t3-shell-links-open "https://app.t3.codes/threads/e2/t2" (lambda (_ f) (setq failure f))))
      (should (t3-shell-links-unit--spin (lambda () failure)))
      (should (equal "u2 is not connected.  M-x t3-shell-connections shows why and reconnects" failure))
      (should (= 1 (length (t3-shell-buffers)))))))

(ert-deftest t3-shell-links-prompt-link-opens-an-unsent-draft ()
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers
           '(("prepare-prompt-link" . (((prompt (text . "Review this\nsecond line") (hiddenCharacters . 1))
                                         (project) (options (defaults (modelSelection (instanceId . "claudeAgent")))))))))
          result)
      ;; Two servers are connected: the current buffer's server is the one asked.
      (with-temp-buffer
        (setq-local t3-shell-context-environment-function (lambda () env))
        (t3-shell-links-open "t3code://new?prompt=Review+%E2%80%8Bthis%0D%0Asecond+line" (lambda (b f) (setq result (or b f)))))
      (should (t3-shell-links-unit--spin (lambda () result)))
      (should (bufferp result))
      (let ((session (t3-shell-buffer-session result)))
        (should-not (t3-shell-session-thread-id session))
        (should-not (t3-shell-session-project-id session))
        (should (equal '((instanceId . "claudeAgent")) (plist-get (t3-shell-session-draft session) :model-selection))))
      (should (equal "Review this\nsecond line" (t3-shell-links-unit--input result)))
      (should-not (seq-find (lambda (r) (member (cadr r) '("launch" "send"))) requests)))))

(ert-deftest t3-shell-links-goto-message-pages-older-history-in ()
  (t3-shell-links-unit--with-envs
    (let* ((buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection
                                                       '("a9" "assistant_message" (messageId . "m9") (text . "recent")))))
           (session (t3-shell-buffer-session buffer))
           (t3-shell-links-unit--answers
            `(("history" . ,(lambda (_e _params)
                              ;; The helper publishes the paged projection before it answers.
                              (setf (t3-shell-session-projection session)
                                    (t3-shell-links-unit--projection
                                     '("a1" "assistant_message" (messageId . "m1") (text . "older amber-01 reply"))
                                     '("a9" "assistant_message" (messageId . "m9") (text . "recent"))))
                              (with-current-buffer buffer (t3-shell-rerender))
                              '(((found . t)))))))
           result)
      (should-not (t3-shell-links--message-position session "m1"))
      (t3-shell-links-goto-message buffer "m1" (lambda (pos f) (setq result (or pos f))))
      (should (t3-shell-links-unit--spin (lambda () result)))
      (should (equal '((threadId . "t1") (throughEntryId . "m1")) (t3-shell-links-unit--request requests "history")))
      (should (integerp result))
      (with-current-buffer buffer
        (should (= result (point)))
        (should (looking-at-p "older amber-01"))))))

(ert-deftest t3-shell-links-citation-lands-on-the-quote ()
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers
           '(("resolve-assistant-citation" . (((environmentId . "e2") (threadId . "t2") (messageId . "m1") (text . "amber-01"))))))
          (target nil) result)
      (setq target (t3-shell-links-unit--shell env2 "t2" (t3-shell-links-unit--projection
                                                         '("a1" "assistant_message" (messageId . "m1") (text . "The amber-01 token")))))
      (with-current-buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))
        (t3-shell-links-open "t3-citation://v1/abc" (lambda (pos f) (setq result (or pos f)))))
      (should (t3-shell-links-unit--spin (lambda () result)))
      (should (integerp result))
      (with-current-buffer target (should (looking-at-p "amber-01 token")))
      ;; With its server gone, the quote reports that instead of opening anything.
      (setf (t3-shell-env-state env2) 'disconnected)
      (setq result nil)
      (t3-shell-links-open "t3-citation://v1/abc" (lambda (pos f) (setq result (or pos f))))
      (should (t3-shell-links-unit--spin (lambda () result)))
      (should (equal "u2 is not connected.  M-x t3-shell-connections shows why and reconnects" result)))))

(ert-deftest t3-shell-links-open-at-point-follows-a-sent-reference ()
  (t3-shell-links-unit--with-envs
    (let* ((buffer (t3-shell-links-unit--shell
                    env "t1" (t3-shell-links-unit--projection
                              '("u1" "user_message" (text . "See [Source](t3-context://v1/thread/c1)")
                                (context (records ((kind . "thread") (contextId . "c1") (label . "Source")
                                                   (environmentId . "e2") (threadId . "t2"))))))))
           result)
      (t3-shell-links-unit--goto buffer "See")
      (with-current-buffer buffer (t3-shell-links-open-at-point (lambda (b f) (setq result (or b f)))))
      (should (bufferp result))
      (should (eq env2 (t3-shell-session-env (t3-shell-buffer-session result))))
      (should (equal "t2" (t3-shell-session-thread-id (t3-shell-buffer-session result)))))))

(ert-deftest t3-shell-links-viewport-menu-resolves-an-unscoped-link-on-its-own-server ()
  (require 't3-shell-viewport)
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers
            `(("resolve-thread-link" . ,(lambda (e _params)
                                          (list `((environmentId . ,(t3-shell-env-id e)) (threadId . "other")))))))
           (shell (t3-shell-links-unit--shell
                   env2 "t1" (t3-shell-links-unit--projection
                              '("a1" "assistant_message" (text . "See [related](t3-thread://v1/other)")))))
           (view (with-current-buffer shell (t3-shell-viewport-view))))
      (t3-shell-links-unit--goto view "related")
      (with-current-buffer view
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Open link or reference at point")))
          (call-interactively (key-binding (kbd "C-c C-w")))))
      (let ((opened (t3-shell-links-unit--spin (lambda () (or (t3-shell-find-session env "other")
                                                             (t3-shell-find-session env2 "other"))))))
        (should opened)
        (should (eq env2 (t3-shell-session-env opened)))))))

(ert-deftest t3-shell-links-viewport-menu-opens-the-prompts-sent-reference ()
  (require 't3-shell-viewport)
  (t3-shell-links-unit--with-envs
    (let* ((shell (t3-shell-links-unit--shell
                   env "t1" (t3-shell-links-unit--projection
                             '("u1" "user_message" (text . "See [Source](t3-context://v1/thread/c1)")
                               (context (records ((kind . "thread") (contextId . "c1") (label . "Source")
                                                  (environmentId . "e2") (threadId . "t2"))))))))
           (view (with-current-buffer shell (t3-shell-viewport-view))))
      (t3-shell-links-unit--goto view "See")
      (with-current-buffer view
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Open link or reference at point")))
          (call-interactively (key-binding (kbd "C-c C-w")))))
      (should (t3-shell-find-session env2 "t2")))))

(ert-deftest t3-shell-links-open-at-point-reads-a-written-link ()
  (with-temp-buffer
    (insert "quote: [Assistant quote](t3-citation://v1/abc) and https://example.com")
    (goto-char 10)
    (should (equal "t3-citation://v1/abc" (t3-shell-links--link-at-point)))))

(ert-deftest t3-shell-links-markdown-links-open-t3-links-in-emacs ()
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers '(("resolve-thread-link" . (((environmentId . "e1") (threadId . "t9")))))))
      (with-current-buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))
        (should (eq t3-shell-markdown-link-function #'t3-shell-links--follow))
        (let (browsed)
          (cl-letf (((symbol-function 'browse-url) (lambda (url &rest _) (setq browsed url))))
            (funcall t3-shell-markdown-link-function "https://app.t3.codes/threads/e1/t9")
            (should (t3-shell-links-unit--spin (lambda () (t3-shell-find-session env "t9"))))
            (should-not browsed)
            (funcall t3-shell-markdown-link-function "https://example.com/"))
          (should (equal "https://example.com/" browsed)))))))

(ert-deftest t3-shell-links-unload-restores-sends-and-links ()
  (t3-shell-links-unit--with-envs
    (let ((buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection)))
          (t3-shell-compose-params-functions t3-shell-compose-params-functions)
          (t3-shell-mode-hook t3-shell-mode-hook)
          (t3-shell-ui-prompt-chips-function t3-shell-ui-prompt-chips-function)
          (t3-shell-markdown-link-label-function t3-shell-markdown-link-label-function)
          (selection-converter-alist selection-converter-alist))
      (cl-progv '(org-link-parameters) (list (and (boundp 'org-link-parameters)
                                                  (copy-sequence org-link-parameters)))
        (t3-shell-links-unload-function))
      (should-not (memq #'t3-shell-links--references-params t3-shell-compose-params-functions))
      (should-not (memq #'t3-shell-links--install-follow t3-shell-mode-hook))
      (should (eq t3-shell-ui-prompt-chips-function #'t3-shell-ui--context-chips))
      (with-current-buffer buffer
        (should (eq t3-shell-markdown-link-function #'t3-shell--follow-link))))))

(ert-deftest t3-shell-links-refuses-unfinished-responses-and-ambiguous-quotes ()
  (t3-shell-links-unit--with-envs
    (let* ((buffer (t3-shell-links-unit--shell
                    env "t1" (t3-shell-links-unit--projection
                              '("a1" "assistant_message" (messageId . "m1") (text . "twice twice") (status . "streaming"))
                              '("a2" "assistant_message" (messageId . "m2") (text . "again and again")))))
           failure)
      (t3-shell-links-unit--goto buffer "twice")
      (with-current-buffer buffer
        (should-error (t3-shell-links-reply) :type 'user-error)
        (should-error (t3-shell-links-copy-message) :type 'user-error))
      (t3-shell-links-unit--goto buffer "again")
      (with-current-buffer buffer
        (t3-shell-links-quote (point) (+ (point) 5) nil (lambda (_ f) (setq failure f))))
      (should (string-match-p "more than once" failure))
      (should-not (t3-shell-links-unit--request requests "build-assistant-citation")))))

(ert-deftest t3-shell-links-prompt-link-without-its-repository ()
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers
           `(("prepare-prompt-link" . ,(lambda (_e params)
                                         (if (alist-get 'withoutProject params)
                                             '(((prompt (text . "Review this repository")) (project) (options)))
                                           '(((missingRepository . "example/fixture") (cloneDestination . "/x")))))))))
      (let (offered result)
        ;; Two servers and no shell: the context server (here, `env') answers.
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (setq offered prompt) t)))
          (with-temp-buffer
            (setq-local t3-shell-context-environment-function (lambda () env))
            (t3-shell-links-open "https://app.t3.codes/new?prompt=Review+this+repository&repo=example%2Ffixture"
                                 (lambda (b f) (setq result (or b f)))))
          (should (t3-shell-links-unit--spin (lambda () result))))
        ;; The question names the repository and the server.
        (should (string-search "example/fixture" offered))
        (should (string-search (t3-shell-env-display-label env t) offered))
        (should (bufferp result))
        (should (equal "Review this repository" (t3-shell-links-unit--input result)))
        (should-not (t3-shell-session-project-id (t3-shell-buffer-session result))))
      ;; Cancelling opens nothing.
      (let (result)
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) nil)))
          (with-temp-buffer
            (setq-local t3-shell-context-environment-function (lambda () env))
            (t3-shell-links-open "https://app.t3.codes/new?prompt=x&repo=example%2Ffixture" (lambda (b f) (setq result (or b f)))))
          (should (t3-shell-links-unit--spin (lambda () result))))
        (should (stringp result))
        (should (= 1 (length (t3-shell-buffers))))))))

(ert-deftest t3-shell-links-pull-request-link-asks-then-drafts-a-worktree-on-the-same-server ()
  (t3-shell-links-unit--with-envs
    (let* ((worktree '((type . "existing_worktree") (branch . "pr-7") (worktreePath . "/w")))
           (t3-shell-links-unit--answers
            `(("prepare-prompt-link" . ,(lambda (_e params)
                                          (if (alist-get 'projectId params)
                                              `(((prompt (text . "Reply with OK.")) (project (id . "p1"))
                                                 (options) (workspaceStrategy . ,worktree)))
                                            '(((confirmPullRequest . "https://github.com/o/r/pull/7") (project (id . "p1")))))))))
           (link "https://app.t3.codes/new?prompt=Reply+with+OK.&pr=o%2Fr%237"))
      ;; Declining checks nothing out.
      (let (result)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (with-current-buffer (t3-shell-links-unit--shell env2 "t2" (t3-shell-links-unit--projection))
            (t3-shell-links-open link (lambda (b f) (setq result (or b f)))))
          (should (t3-shell-links-unit--spin (lambda () result))))
        (should (string-match-p "cancelled" result))
        (should (= 1 (length (seq-filter (lambda (r) (equal "prepare-prompt-link" (cadr r))) requests)))))
      ;; Confirming asks again on the same server and drafts the worktree there.
      (setq requests nil)
      (let (result)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (with-current-buffer (car (t3-shell-buffers))
            (t3-shell-links-open link (lambda (b f) (setq result (or b f)))))
          (should (t3-shell-links-unit--spin (lambda () (bufferp result)))))
        (should (equal '(env2 env2) (mapcar (lambda (r) (if (eq (car r) env2) 'env2 'env))
                                            (seq-filter (lambda (r) (equal "prepare-prompt-link" (cadr r))) requests))))
        (let ((session (t3-shell-buffer-session result)))
          (should (eq env2 (t3-shell-session-env session)))
          (should (equal "p1" (t3-shell-session-project-id session)))
          (should (equal worktree (plist-get (t3-shell-session-draft session) :workspace-strategy))))
        (should (equal "Reply with OK." (t3-shell-links-unit--input result)))))))

;;;; Chips and cards in sent prompts

(defun t3-shell-links-unit--press (buffer key)
  "Run KEY's binding at point in BUFFER, as the keymap at point gives it."
  (with-current-buffer buffer
    (let ((map (get-text-property (point) 'keymap)))
      (should map)
      (call-interactively (lookup-key map (kbd key))))))

(ert-deftest t3-shell-links-thread-chip-opens-its-thread ()
  (t3-shell-links-unit--with-envs
    (let ((buffer (t3-shell-links-unit--shell
                   env "t1" (t3-shell-links-unit--projection
                             '("u1" "user_message" (text . "See [Source](t3-context://v1/thread/c1) now")
                               (context (records ((kind . "thread") (contextId . "c1") (label . "Source")
                                                  (title . "Source thread") (environmentId . "e2") (threadId . "t2")))))))))
      (should-not (t3-shell-test-text-in buffer "t3-context://"))
      (t3-shell-links-unit--goto buffer "@Source thread")
      (t3-shell-links-unit--press buffer "RET")
      ;; A quote before the reference in the same prompt leaves the chip intact.
      (let ((mixed (t3-shell-links-render-prompt
                    "[Assistant quote](t3-citation://v1/e2/t2/m1?text=a&start=0&end=1&prefix=&suffix=) then [Source](t3-context://v1/thread/c1)"
                    '(((kind . "thread") (contextId . "c1") (label . "Source") (environmentId . "e2") (threadId . "t2")))
                    (lambda (text _records) text))))
        (should (equal "❝ a\nthen @Source" (substring-no-properties mixed))))
      (let ((shown (t3-shell-find-session env2 "t2")))
        (should shown)))))

(ert-deftest t3-shell-links-reply-card-leads-the-prompt-and-goes-to-the-response ()
  (t3-shell-links-unit--with-envs
    (let ((buffer (t3-shell-links-unit--shell
                   env "t1" (t3-shell-links-unit--projection
                             '("a1" "assistant_message" (messageId . "m1") (text . "FIRST-ANSWER here"))
                             '("u1" "user_message" (text . "[FIRST-ANSWER here](t3-context://v1/response/r1) REPLY-BODY why?")
                               (context (records ((kind . "response") (contextId . "r1") (label . "FIRST-ANSWER here")
                                                  (citation (environmentId . "e1") (threadId . "t1") (messageId . "m1")
                                                            (text . "FIRST-ANSWER here\nand more")))))))))
          result)
      (should-not (t3-shell-test-text-in buffer "t3-context://"))
      (with-current-buffer buffer
        (goto-char (point-min))
        (should (re-search-forward "^T3> ↩ Replying to: FIRST-ANSWER here and more\nREPLY-BODY why\\?" nil t)))
      (t3-shell-links-unit--goto buffer "↩ Replying to")
      (with-current-buffer buffer (t3-shell-links-open-chip nil (lambda (pos f) (setq result (or pos f)))))
      (should (t3-shell-links-unit--spin (lambda () result)))
      (should (integerp result))
      (with-current-buffer buffer
        (should (equal "a1" (alist-get 'id (alist-get 'item (get-text-property (point) 't3-shell-row)))))))))

(ert-deftest t3-shell-links-quote-card-shows-the-passage-and-opens-it ()
  (t3-shell-links-unit--with-envs
    (let* ((href "t3-citation://v1/e2/t2/m1?text=amber-01&start=4&end=12&prefix=The+&suffix=+token&comment=Why+this%3F")
           (t3-shell-links-unit--answers
            `(("resolve-assistant-citation" . (((environmentId . "e2") (threadId . "t2") (messageId . "m1") (text . "amber-01"))))))
           (target (t3-shell-links-unit--shell env2 "t2" (t3-shell-links-unit--projection
                                                         '("a1" "assistant_message" (messageId . "m1") (text . "The amber-01 token")))))
           (buffer (t3-shell-links-unit--shell
                    env "t1" (t3-shell-links-unit--projection
                              `("u1" "user_message" (text . ,(format "Look: [Assistant quote](%s)" href))))))
           result)
      (should (equal '((environmentId . "e2") (threadId . "t2") (messageId . "m1") (text . "amber-01")
                       (prefix . "The ") (suffix . " token") (comment . "Why this?"))
                     (t3-shell-links-parse-citation href)))
      ;; Ids are percent-encoded path parts; decoding one must not lose the query.
      (should (equal "message:native%3A0"
                     (alist-get 'messageId (t3-shell-links-parse-citation
                                            "t3-citation://v1/e/t/message%3Anative%253A0?text=x&start=0&end=1&prefix=&suffix="))))
      (should-not (t3-shell-test-text-in buffer "t3-citation://"))
      (with-current-buffer buffer
        (goto-char (point-min))
        (should (search-forward "Look:\n❝ …The amber-01 token…\nWhy this?" nil t)))
      (t3-shell-links-unit--goto buffer "amber-01")
      (with-current-buffer buffer (t3-shell-links-open-at-point (lambda (pos f) (setq result (or pos f)))))
      (should (t3-shell-links-unit--spin (lambda () result)))
      (should (equal href (alist-get 'href (t3-shell-links-unit--request requests "resolve-assistant-citation"))))
      (with-current-buffer target (should (looking-at-p "amber-01 token"))))))

(ert-deftest t3-shell-links-prompt-markdown-links-are-live ()
  (t3-shell-links-unit--with-envs
    (let ((buffer (t3-shell-links-unit--shell
                   env "t1" (t3-shell-links-unit--projection
                             '("u1" "user_message"
                               (text . "Read [Open user file](notes%20x.md:2) and `https://example.org/lit` **as is**"))))))
      (t3-shell-links-unit--goto buffer "Open user file")
      (with-current-buffer buffer
        (should (equal "notes%20x.md:2" (get-text-property (point) 't3-shell-link)))
        (should-not (t3-shell-test-text-in buffer "](notes"))
        (should (t3-shell-test-text-in buffer "**as is**"))
        (goto-char (point-min))
        (search-forward "https://example.org/lit")
        (should-not (get-text-property (match-beginning 0) 't3-shell-link))))))

(defun t3-shell-test-text-in (buffer text)
  (with-current-buffer buffer (save-excursion (goto-char (point-min)) (search-forward text nil t))))

;;;; Org links and bookmarks

(ert-deftest t3-shell-links-org-link-stores-and-follows ()
  (require 'ol)
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers '(("history" . (((found . t))))))
           (buffer (t3-shell-links-unit--shell
                    env2 "t2" (t3-shell-links-unit--projection
                               '("a1" "assistant_message" (messageId . "m1") (text . "first reply"))
                               '("a2" "assistant_message" (messageId . "m2") (text . "second reply")))))
           (org-stored-links nil))
      (setf (alist-get 'title (alist-get 'thread (t3-shell-session-projection (t3-shell-buffer-session buffer)))) "Links")
      (should (assoc "t3-shell" org-link-parameters))
      (t3-shell-links-unit--goto buffer "second reply")
      (with-current-buffer buffer (call-interactively #'org-store-link))
      (should (equal '("t3-shell:t2?env=e2&message=m2" "Links") (car org-stored-links)))
      ;; Following it from elsewhere reuses the live shell and lands on the message.
      (with-current-buffer buffer (goto-char (point-min)))
      (with-temp-buffer
        (org-link-open-from-string "[[t3-shell:t2?env=e2&message=m2]]"))
      (should (t3-shell-links-unit--spin
               (lambda () (with-current-buffer buffer (looking-at-p "second reply")))))
      (should (= 1 (length (t3-shell-buffers))))
      ;; A link to a server that is not connected says so.
      (should (string-match-p "not connected"
                              (cadr (should-error (org-link-open-from-string "[[t3-shell:t9?env=e7]]")
                                                  :type 'user-error)))))))

(ert-deftest t3-shell-links-bookmark-reopens-the-thread ()
  (require 'bookmark)
  (t3-shell-links-unit--with-envs
    (let* ((buffer (t3-shell-links-unit--shell env2 "t2" (t3-shell-links-unit--projection
                                                         '("a1" "assistant_message" (messageId . "m1") (text . "first reply")))))
           (record (with-current-buffer buffer (funcall bookmark-make-record-function))))
      (should (eq 't3-shell-links-bookmark-jump (bookmark-prop-get record 'handler)))
      (should (equal "t2" (bookmark-prop-get record 'thread)))
      (should (equal "e2" (bookmark-prop-get record 'environment)))
      (should (equal "u2" (bookmark-prop-get record 'url)))
      (kill-buffer buffer)
      (let (shown)
        (cl-letf (((symbol-function 'pop-to-buffer-same-window) (lambda (b &rest _) (setq shown b))))
          (bookmark-jump (cons "T3" (cdr record))))
        (should (bufferp shown))
        (should (equal "t2" (t3-shell-session-thread-id (t3-shell-buffer-session shown))))
        (should (eq env2 (t3-shell-session-env (t3-shell-buffer-session shown)))))
      ;; A disconnected server is named rather than silently opened elsewhere.
      (setf (t3-shell-env-state env2) 'disconnected)
      (should (string-match-p "u2" (cadr (should-error (t3-shell-links-bookmark-jump record) :type 'user-error)))))))

(ert-deftest t3-shell-links-thread-links-show-the-thread-title ()
  ;; Stock shows a T3 thread link as the target thread's title, whatever its label.
  (t3-shell-links-unit--with-envs
    (puthash "t9" '((id . "t9") (title . "Titled link target")) (t3-shell-rows env2))
    (with-current-buffer (t3-shell-links-unit--shell env "t1")
      (let ((out (t3-shell-markdown-render
                  "[Open custom T3 thread](t3-thread://v2/e2/t9), <t3-thread://v2/e2/t9>, [hosted](https://app.t3.codes/threads/e2/t9) and [gone](t3-thread://v2/e2/nope).")))
        (should (equal "Titled link target, Titled link target, Titled link target and gone." (string-trim (substring-no-properties out))))
        (should (equal "t3-thread://v2/e2/t9" (get-text-property 0 't3-shell-link out)))))))

(ert-deftest t3-shell-links-input-recall-keeps-references ()
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers
           '(("paste-thread-context" . (((text . "[Src](t3-context://v1/thread/c1)")
                                         (records ((kind . "thread") (contextId . "c1") (threadId . "t2") (environmentId . "e1")))))))))
      (with-current-buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))
        (kill-new "https://app.t3.codes/threads/e1/t2")
        (goto-char (point-max)) (insert "See ")
        (t3-shell-links-yank)
        (t3-shell-send-input)
        (setq requests nil)
        (t3-shell-previous-input 1)
        (t3-shell-send-input)
        (should (equal "t2" (alist-get 'threadId (aref (alist-get 'threadReferences (t3-shell-links-unit--request requests "send")) 0))))))))

;; Stock's composer shows a pasted reference as a chip: its record's title, or a dashed
;; "Unavailable context" chip when the paste carried no record it imports (a file mention).
;; The text sent is the reference itself, unchanged.
(ert-deftest t3-shell-links-yank-shows-references-as-chips ()
  (t3-shell-links-unit--with-envs
    (let* ((record '((kind . "thread") (contextId . "c1") (environmentId . "e1") (threadId . "src") (title . "Source")))
           (pasted "Read [notes.txt](t3-context://v1/mention/m1) and [Src](t3-context://v1/thread/c1)")
           (t3-shell-links-unit--answers `(("paste-thread-context" . (((text . ,pasted) (records ,record))))))
           (buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))))
      (kill-new pasted)
      (with-current-buffer buffer
        (goto-char (point-max))
        (t3-shell-links-yank)
        (should (equal pasted (t3-shell-links-unit--input buffer)))
        (let ((mention (progn (goto-char t3-shell--input-start) (search-forward "[notes") (match-beginning 0)))
              (thread (progn (search-forward "[Src") (match-beginning 0))))
          (should (equal "◌ notes.txt" (substring-no-properties (get-text-property mention 'display))))
          (should (equal "Unavailable context, notes.txt" (get-text-property mention 'help-echo)))
          ;; The chip covers the whole reference and nothing after it.
          (should (equal (+ mention (length "[notes.txt](t3-context://v1/mention/m1)"))
                         (next-single-property-change mention 'display)))
          (should (equal "@Source" (substring-no-properties (get-text-property thread 'display))))
          ;; Typing right after a chip is plain text.
          (goto-char (point-max))
          (insert-and-inherit "!")
          (should-not (get-text-property (1- (point-max)) 'display))
          (delete-char -1))
        (t3-shell-send-input))
      (should (equal pasted (alist-get 'text (t3-shell-links-unit--request requests "send")))))))

(ert-deftest t3-shell-links-goto-message-tolerates-killed-buffer ()
  (t3-shell-links-unit--with-envs
    (let* ((buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection)))
           (session (t3-shell-buffer-session buffer))
           (result :unset))
      (setf (t3-shell-session-opened session) nil)
      (t3-shell-links-goto-message buffer "m1" (lambda (pos f) (setq result (list pos f))))
      (kill-buffer buffer)
      (should (t3-shell-links-unit--spin (lambda () (not (eq result :unset)))))
      (should (null (car result))))))

(ert-deftest t3-shell-viewport-follows-t3-links-and-stores-org-links ()
  (require 't3-shell-viewport)
  (require 'ol)
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers
            `(("resolve-thread-link" . ,(lambda (e _params)
                                          (if (eq e env) '(((environmentId . "e2")))
                                            '(((environmentId . "e2") (threadId . "t2"))))))))
           (buffer (t3-shell-links-unit--shell
                    env "t1" (t3-shell-links-unit--projection
                              '("a1" "assistant_message" (messageId . "m1")
                                (text . "See [other](t3code://threads/e2/t2)")))))
           (viewport (with-current-buffer buffer (t3-shell-viewport-view))))
      (unwind-protect
          (with-current-buffer viewport
            (goto-char (point-min))
            (search-forward "other")
            (goto-char (match-beginning 0))
            (t3-shell-markdown-follow-link)
            (should (t3-shell-links-unit--spin (lambda () (t3-shell-find-session env2 "t2"))))
            (cl-letf (((symbol-function 'org-link-store-props) (lambda (&rest plist) plist)))
              (let ((stored (t3-shell-links-org-store)))
                (should (equal "t3-shell:t1?env=e1&message=m1" (plist-get stored :link))))))
        (when (buffer-live-p viewport) (kill-buffer viewport))))))

(ert-deftest t3-shell-remote-file-links-require-an-explicit-mapping ()
  (t3-shell-links-unit--with-envs
    (let* ((projection '((thread . ((id . "t1") (title . "Remote") (projectId . "p1")
                                    (worktreePath . "/server/feature")))))
           (shell (t3-shell-links-unit--shell env "t1" projection))
           (t3-shell-remote-file-name-function nil)
           (local-file (locate-library "t3-shell"))
           opened browsed mapping)
      (with-current-buffer shell
        (cl-letf (((symbol-function 'find-file-other-window)
                   (lambda (file &rest _) (setq opened file)))
                  ((symbol-function 'browse-url)
                   (lambda (url &rest _) (setq browsed url))))
          (should (file-exists-p local-file))
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_prompt _options &rest args) (should (equal (nth 4 args) "Cancel")) "Cancel")))
            (t3-shell--follow-link "README.md"))
          (should-not kill-ring)
          (should-error (t3-shell--follow-link local-file) :type 'user-error)
          (should-not opened)
          (t3-shell--follow-link "https://example.org/doc")
          (should (equal browsed "https://example.org/doc"))
          ;; An explicit checkout mapping is allowed. Retain line/col handling.
          (let ((t3-shell-remote-file-name-function
                 (lambda (origin root path) (setq mapping (list origin root path)) local-file)))
            (t3-shell--follow-link "README.md:1"))
          (should (equal mapping (list env "/server/feature" "README.md")))
          (should (equal opened local-file)))))))

(ert-deftest t3-shell-remote-file-link-workspace-bounds ()
  ;; Pure lexical checks: the helper's size limit is in UTF-16 units.
  (dolist (path (list "README.md" "./docs/a file" "src\\main.el" "src/a..b"
                      (make-string 2048 ?a) (make-string 1024 ?🔧)))
    (should (t3-shell-markdown--workspace-file-link-p path path)))
  (dolist (path (list "" "   " (make-string 2049 ?a) (make-string 1025 ?🔧)))
    (should-not (t3-shell-markdown--workspace-file-link-p path path))))

(ert-deftest t3-shell-remote-file-links-validate-before-calling-mapper ()
  (t3-shell-links-unit--with-envs
    (let* ((shell (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection)))
           mapped opened browsed
           (t3-shell-remote-file-name-function
            (lambda (_env _workspace path) (push path mapped) "/mapped/document")))
      (with-current-buffer shell
        (cl-letf (((symbol-function 'file-exists-p) (lambda (file) (equal file "/mapped/document")))
                  ((symbol-function 'find-file-other-window) (lambda (file &rest _) (push file opened)))
                  ((symbol-function 'browse-url) (lambda (url &rest _) (push url browsed))))
          ;; Exercise the same link dispatch as a click, without touching a file.
          (dolist (dest '("/docs/note" "C:/docs/note" "C:12" "\\\\server\\docs"
                          "~/docs/note" "/ssh:build:/docs/note" "file://host/docs/note"
                          "vscode://file/docs/note" "file:note" "custom:note"
                          "../docs/note" "docs\\..\\note" "docs/%2e%2e/note" "%2Fdocs/note"))
            (should-error (funcall t3-shell-markdown-link-function dest) :type 'user-error))
          (should-not mapped)
          (should-not opened)
          (should-not browsed)
          (funcall t3-shell-markdown-link-function "docs/a%20note.md#L1")
          (should (equal mapped '("docs/a note.md")))
          (should (equal opened '("/mapped/document")))
          (funcall t3-shell-markdown-link-function "https://example.org/docs")
          (should (equal browsed '("https://example.org/docs")))
          (should (equal mapped '("docs/a note.md"))))))))

(ert-deftest t3-shell-unmapped-copy-location-from-shell-viewport-and-reader ()
  (require 't3-shell-viewport)
  (require 't3-shell-recall)
  (t3-shell-links-unit--with-envs
    (let* ((proj (t3-shell-links-unit--projection
                  '("m1" "assistant_message" (messageId . "first") (text . "See [Source](src/my%20file.el#L12C4-L15C6)."))))
           (row (car (alist-get 'visibleTurnItems proj)))
           (item (alist-get 'item row))
           (t3-shell-remote-file-name-function (lambda (&rest _) nil))
           (host "https://build.example.test:4422")
           (text (concat "Host: " host " [e1]\nWorkspace: /work/feature\nThread: t1\nFile: src/my file.el#L12C4-L15C6"))
           shell viewport reader)
      (setf (t3-shell-env-url env) host
            (t3-shell-env-name env) "worker"
            (t3-shell-env-name env2) "worker"
            (alist-get 'worktreePath (alist-get 'thread proj)) "/work/feature")
      (setq shell (t3-shell-links-unit--shell env "t1" proj)
            viewport (with-current-buffer shell (t3-shell-viewport-view)))
      (let ((t3-shell-links-unit--answers
             `(("thread-transcript" ,(concat "{\"title\":\"Reader\"}\n"
                                             (json-encode `((sourceThreadId . "t1") (item . ,item))))))))
        (setq reader (t3-shell-recall-read-thread env "t1")))
      (unwind-protect
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (prompt options &rest _)
                       (should (string-search host prompt))
                       (should-not (string-search "/work/feature" prompt))
                       (should (member "Cancel" options))
                       "Copy location"))
                    ((symbol-function 'find-file-other-window) (lambda (&rest _) (ert-fail "Opened a file")))
                    ((symbol-function 'browse-url) (lambda (&rest _) (ert-fail "Opened a browser"))))
            (dolist (buffer (list shell viewport reader))
              (setq kill-ring nil)
              (t3-shell-links-unit--goto buffer "Source")
              (with-current-buffer buffer
                (call-interactively (or (key-binding (kbd "RET")) (ert-fail "No link activation"))))
              (should (equal (current-kill 0 t) text))))
        (when (buffer-live-p viewport) (kill-buffer viewport))
        (when (buffer-live-p reader) (kill-buffer reader))))))

(ert-deftest t3-shell-inline-images-use-source-and-owning-directory ()
  (t3-shell-links-unit--with-envs
    (setf (t3-shell-env-url env) "http://127.0.0.1:3773")
    (let* ((shell (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection)))
           (dir (make-temp-file "t3-source-" t))
           (parent (expand-file-name "parent" dir))
           own inherited result)
      (unwind-protect
          (progn
            (puthash "parent" `((id . "parent") (worktreePath . ,parent)) (t3-shell-rows env))
            (with-current-buffer shell
              (setq default-directory (file-name-as-directory dir))
              (setq own (t3-shell--figure-image-source "shot.png"))
              (let ((t3-shell-figures--source-thread "parent"))
                (setq inherited (t3-shell--figure-image-source "shot.png"))))
            (should-not (equal (car own) (car inherited)))
            (with-temp-buffer
              (funcall (cdr own) (lambda (location) (setq result location)))
              (should (equal result (list :file (expand-file-name "shot.png" dir))))
              (funcall (cdr inherited) (lambda (location) (setq result location)))
              (should (equal result (list :file (expand-file-name "shot.png" parent))))))
        (delete-directory dir)))))

(ert-deftest t3-shell-inline-attachment-checks-owner-before-deferred-fetch ()
  (t3-shell-links-unit--with-envs
    (let* ((shell (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection)))
           (source (with-current-buffer shell (t3-shell--figure-attachment-source "private")))
           (result 'waiting))
      (setf (t3-shell-env-id env) "replacement")
      (funcall (cdr source) (lambda (location) (setq result location)))
      (should-not result)
      (should-not (t3-shell-links-unit--request requests "attachment-url")))))

(ert-deftest t3-shell-unmapped-inherited-row-never-uses-viewing-checkout ()
  (require 't3-shell-viewport)
  (t3-shell-links-unit--with-envs
    (let* ((proj (t3-shell-links-unit--projection
                  '("m" "assistant_message" (text . "[Source](lib/one.ts:3:8)"))))
           (parent (car (alist-get 'visibleTurnItems proj)))
           (t3-shell-remote-file-name-function (lambda (&rest _) (ert-fail "Guessed a checkout"))))
      (setf (alist-get 'sourceThreadId parent) "unloaded-source"
            (alist-get 'worktreePath (alist-get 'thread proj)) "/viewing/fork")
      (let* ((shell (t3-shell-links-unit--shell env "t1" proj))
             (viewport (with-current-buffer shell (t3-shell-viewport-view))))
        (unwind-protect
            (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Copy location"))
                      ((symbol-function 'find-file-other-window) (lambda (&rest _) (ert-fail "Opened a file"))))
              ;; The origin in the page is not necessarily the row under point in its shell.
              (with-current-buffer shell (goto-char (point-max)))
              (dolist (buffer (list viewport shell))
                (t3-shell-links-unit--goto buffer "Source")
                (with-current-buffer buffer (call-interactively (key-binding (kbd "RET"))))
                (should (equal "Host: e1\nThread: unloaded-source\nFile: lib/one.ts:3:8" (current-kill 0 t)))))
          (when (buffer-live-p viewport) (kill-buffer viewport)))))))

(ert-deftest t3-shell-unmapped-reader-keeps-origin-after-repairing-without-a-shell ()
  (require 't3-shell-recall)
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-remote-file-name-function (lambda (&rest _) (ert-fail "Used a replacement host")))
           (t3-shell-links-unit--answers
            '(("thread-transcript" "{\"title\":\"Copy\"}\n{\"item\":{\"type\":\"assistant_message\",\"text\":\"[Line](src/edit.el:2)\"}}")))
           (reader (t3-shell-recall-read-thread env "old-thread")))
      (unwind-protect
          (progn
            (setf (t3-shell-env-id env) "new-environment")
            (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Copy location"))
                      ((symbol-function 'find-file-other-window) (lambda (&rest _) (ert-fail "Opened a file"))))
              (t3-shell-links-unit--goto reader "Line")
              (with-current-buffer reader (call-interactively (key-binding (kbd "RET"))))
              (should (equal "Host: e1\nThread: old-thread\nFile: src/edit.el:2" (current-kill 0 t)))
              (should-not t3-shell--sessions)))
        (when (buffer-live-p reader) (kill-buffer reader))))))

(ert-deftest t3-shell-own-loopback-shell-preserves-local-links-without-a-cached-project ()
  (t3-shell-links-unit--with-envs
    (let* ((dir (make-temp-file "t3-local-link-" t))
           (file (expand-file-name "readme.txt" dir))
           (proj (t3-shell-links-unit--projection
                  `("m" "assistant_message" (text . ,(format "[Relative](readme.txt:2) [Absolute](%s:1)" file)))))
           local opened)
      (setf (t3-shell-env-url env) "http://127.0.0.1:3773")
      (unwind-protect
          (progn
            (with-temp-file file (insert "one\ntwo\n"))
            (setq local (t3-shell-links-unit--shell env "t1" proj))
            (with-current-buffer local
              (setq default-directory (file-name-as-directory dir))
              (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "Offered to copy a local file")))
                        ((symbol-function 'find-file-other-window) (lambda (name &rest _) (push name opened))))
                (dolist (label '("Relative" "Absolute"))
                  (t3-shell-links-unit--goto local label)
                  (call-interactively (key-binding (kbd "RET"))))
                (should (equal (list file file) opened)))))
        (delete-directory dir t)))))



;;;; From a viewport's view page

(ert-deftest t3-shell-links-quote-from-a-view-page-lands-in-the-compose-draft ()
  (require 't3-shell-viewport)
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers '(("build-assistant-citation" . ("[Assistant quote](t3-citation://v1/q)"))))
           (shell (t3-shell-links-unit--shell
                   env "t1" (t3-shell-links-unit--projection
                             '("u1" "user_message" (text . "ask"))
                             '("a1" "assistant_message" (messageId . "m1") (text . "plain amber-01 tail")))))
           (viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (unwind-protect
          (with-current-buffer viewport
            ;; A parked draft is kept, and the shell's prompt stays untouched.
            (t3-shell-viewport-reply)
            (insert "Earlier draft")
            (t3-shell-viewport-previous-page)
            (goto-char (point-min))
            (search-forward "amber-01")
            (set-mark (match-beginning 0))
            (goto-char (match-end 0))
            (activate-mark)
            (call-interactively #'t3-shell-links-quote)
            (should (derived-mode-p 't3-shell-viewport-compose-mode))
            (should (equal "Earlier draft\n[Assistant quote](t3-citation://v1/q)"
                           (buffer-substring-no-properties (point-min) (point-max))))
            (should (equal "m1" (alist-get 'messageId (t3-shell-links-unit--request requests "build-assistant-citation"))))
            (should (equal "" (t3-shell-links-unit--input shell))))
        (kill-buffer viewport)))))

(ert-deftest t3-shell-links-reply-and-yank-from-a-view-page-reach-the-compose-page ()
  (require 't3-shell-viewport)
  (t3-shell-links-unit--with-envs
    (let* ((record '((kind . "response") (contextId . "r1") (label . "ANSWER")
                     (citation (environmentId . "e1") (threadId . "t1") (messageId . "m1"))))
           (t3-shell-links-unit--answers
            `(("build-response-record" . (((record . ,record) (reference . "[ANSWER](t3-context://v1/response/r1)"))))
              ("paste-thread-context" . (((text . "pasted"))))))
           (shell (t3-shell-links-unit--shell
                   env "t1" (t3-shell-links-unit--projection
                             '("u1" "user_message" (text . "ask"))
                             '("a1" "assistant_message" (messageId . "m1") (text . "ANSWER body")))))
           (viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (unwind-protect
          (with-current-buffer viewport
            (goto-char (point-min))
            (search-forward "ANSWER body")
            (let ((view-point (point)))
              (kill-new "something")
              (t3-shell-links-yank)
              (should (derived-mode-p 't3-shell-viewport-compose-mode))
              (should (equal "pasted" (buffer-string)))
              (t3-shell-viewport-previous-page)
              (should (= view-point (point)))
              (t3-shell-links-reply)
              (should (derived-mode-p 't3-shell-viewport-compose-mode))
              (should (equal "[ANSWER](t3-context://v1/response/r1) pasted"
                             (buffer-substring-no-properties (point-min) (point-max))))
              (should (equal (list record) (t3-shell-links-records (buffer-string))))
              (should (equal "" (t3-shell-links-unit--input shell)))))
        (kill-buffer viewport)))))

;;;; Ergonomics

(ert-deftest t3-shell-links-prompt-link-asks-which-server-outside-a-shell ()
  "With several servers and no shell or other context, the prompt link's server is read, not guessed."
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers '(("prepare-prompt-link" . (nil . "stop here"))))
          asked result)
      (cl-letf (((symbol-function 't3-shell-read-environment)
                 (lambda (prompt &rest _) (setq asked prompt) env2)))
        (with-temp-buffer
          (t3-shell-links-open-prompt-link "https://app.t3.codes/new?prompt=x" (lambda (_ f) (setq result f))))
        (should (t3-shell-links-unit--spin (lambda () result))))
      (should asked)
      (should (eq env2 (car (seq-find (lambda (r) (equal "prepare-prompt-link" (cadr r))) requests)))))))

(ert-deftest t3-shell-links-open-commands-offer-the-link-at-point-or-copied ()
  (t3-shell-links-unit--with-envs
    (let (asked)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (prompt &optional _init _hist default &rest _) (push (cons prompt default) asked) default)))
        (with-temp-buffer
          (kill-new "https://app.t3.codes/new?prompt=x")
          ;; A copied prompt link is offered to the prompt-link and generic commands, not the thread one.
          (should (equal '("https://app.t3.codes/new?prompt=x")
                         (eval (cadr (interactive-form 't3-shell-links-open-prompt-link)) t)))
          (should (equal '("https://app.t3.codes/new?prompt=x")
                         (eval (cadr (interactive-form 't3-shell-links-open)) t)))
          (eval (cadr (interactive-form 't3-shell-links-open-thread-link)) t)
          (should (equal '("T3 thread link: ") (mapcar #'car (seq-take asked 1))))
          (should-not (cdar asked))
          ;; A link at point wins over the kill ring.
          (insert "see t3code://threads/e1/t9 here")
          (goto-char 8)
          (should (equal '("t3code://threads/e1/t9")
                         (eval (cadr (interactive-form 't3-shell-links-open-thread-link)) t)))
          (should (string-search "(default t3code://threads/e1/t9)" (caar asked))))))))

(ert-deftest t3-shell-links-menu-and-copy-messages-name-their-object ()
  (t3-shell-links-unit--with-envs
    (let ((buffer (t3-shell-links-unit--shell
                   env "t1" (t3-shell-links-unit--projection
                             '("a1" "assistant_message" (messageId . "m1") (text . "First line of the answer\nmore")))))
          shown prompt)
      (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (setq shown (apply #'format fmt args)))))
        (with-current-buffer buffer
          (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell-links-copy-thread-link))
          (should (string-search "t1" shown))
          (t3-shell-links-unit--goto buffer "First line")
          (t3-shell-links-copy-message)
          (should (string-search "First line of the answer" shown))
          (should-not (string-search "more" shown))
          (cl-letf (((symbol-function 'completing-read) (lambda (p &rest _) (setq prompt p) (throw 'done nil))))
            (catch 'done (t3-shell-links-menu)))
          (should (equal "Link action: " prompt)))))))

(ert-deftest t3-shell-links-commands-refuse-other-buffers-before-asking ()
  (with-temp-buffer
    (insert "some text")
    (transient-mark-mode 1)
    (set-mark (point-min)) (goto-char (point-max)) (activate-mark)
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Prompted")))
              ((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "Prompted"))))
      (dolist (command '(t3-shell-links-menu t3-shell-links-copy t3-shell-links-quote t3-shell-links-reply t3-shell-links-yank
                         t3-shell-links-copy-message t3-shell-links-copy-thread-link
                         t3-shell-links-copy-transcript t3-shell-links-copy-prompt-link))
        (should (command-modes command))
        (let ((current-prefix-arg '(4)))
          (should-error (call-interactively command) :type 'user-error))))))

(ert-deftest t3-shell-links-written-link-stops-before-the-prose ()
  (dolist (link '("https://app.t3.codes/threads/e1/t9" "t3-thread://v1/e1/t9" "t3-citation://v1/abc"
                  "t3code://new?prompt=hi"))
    (dolist (around '(("" . ".") ("" . ", and") ("" . "。然后") ("看" . "，好") ("`" . "`") ("**" . "**")
                      ("\"" . "\"") ("'" . "'") ("(" . ").") ("<" . ">") ("" . "") ("" . "?!")))
      (with-temp-buffer
        (insert (car around))
        (save-excursion (insert link (cdr around)))
        (should (equal (cons around link) (cons around (t3-shell-links--link-at-point))))))))

;; Output can arrive while the comment is typed and move the selected text.
(ert-deftest t3-shell-links-quote-takes-the-text-selected-before-the-comment ()
  (t3-shell-links-unit--with-envs
    (let* ((t3-shell-links-unit--answers '(("build-assistant-citation" . ("[Assistant quote](t3-citation://v1/q)"))))
           (buffer (t3-shell-links-unit--shell
                    env "t1" (t3-shell-links-unit--projection
                              '("a1" "assistant_message" (messageId . "m1") (text . "First amber-01 tail"))))))
      (with-current-buffer buffer
        (t3-shell-links-unit--goto buffer "amber-01")
        (set-mark (+ (point) 8))
        (let ((transient-mark-mode t) (mark-active t) (current-prefix-arg '(4)))
          (cl-letf (((symbol-function 'read-string)
                     (lambda (&rest _)
                       (save-excursion (goto-char (point-min))
                                       (let ((inhibit-read-only t)) (insert "a line more\n")))
                       "why?")))
            (call-interactively #'t3-shell-links-quote))))
      (let ((params (t3-shell-links-unit--request requests "build-assistant-citation")))
        (should (equal '(6 . 14) (cons (alist-get 'start params) (alist-get 'end params))))
        (should (equal "why?" (alist-get 'comment params)))))))

(ert-deftest t3-shell-links-choices-are-distinct-and-need-an-answer ()
  (t3-shell-links-unit--with-envs
    (let ((buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection)))
          (records '(((kind . "thread") (label . "Fix") (environmentId . "e1") (threadId . "t2"))
                     ((kind . "thread") (label . "Fix") (environmentId . "e2") (threadId . "t3"))))
          opened)
      (with-current-buffer buffer
        (cl-letf (((symbol-function 't3-shell-links--references-at-point) (lambda () records))
                  ((symbol-function 't3-shell-links-open-reference) (lambda (r &rest _) (push r opened))))
          (dolist (n '(0 1))
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_p choices &rest _) (car (nth n choices)))))
              (t3-shell-links-open-at-point)))
          (should (equal records (reverse opened)))
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "")))
            (should (equal "Nothing chosen" (cadr (should-error (t3-shell-links-menu) :type 'user-error))))
            (should (equal "Nothing chosen" (cadr (should-error (t3-shell-links-open-at-point) :type 'user-error))))))))))

(ert-deftest t3-shell-links-org-errors-use-the-server-remedy-even-for-unknown-ids ()
  (t3-shell-links-unit--with-envs
    (setf (t3-shell-env-state env2) 'disconnected)
    (with-temp-buffer
      (use-local-map (make-sparse-keymap))
      (local-set-key (kbd "C-c @") #'t3-shell-connections)
      (should (equal (cadr (should-error (t3-shell-not-connected env2) :type 'user-error))
                     (cadr (should-error (t3-shell-links-org-follow "t?env=e2") :type 'user-error))))
      (should (equal "e7 is not connected.  C-c @ shows why and reconnects"
                     (cadr (should-error (t3-shell-links-org-follow "t?env=e7") :type 'user-error)))))
    (should-not requests)))

(ert-deftest t3-shell-links-copy-uses-the-threads-checkout-in-either-editor ()
  (require 't3-shell-actions)
  (require 't3-shell-viewport)
  (t3-shell-links-unit--with-envs
    (let* ((projection (copy-tree (t3-shell-links-unit--projection)))
           (shell (t3-shell-links-unit--shell env "t1" projection))
           (thread (alist-get 'thread projection))
           (t3-shell-links-unit--answers '(("thread-link" . (((text . "link") (html . "reference"))))))
           (choice "Thread ID"))
      (setf (alist-get 'branch thread) "topic" (alist-get 'worktreePath thread) "/trees/topic"
            (alist-get 'thread projection) thread)
      (with-current-buffer shell (setq t3-shell--branch "main"))
      (save-window-excursion
        (switch-to-buffer shell)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt table &rest _)
                     (if (equal prompt "T3 Actions: ")
                         (progn (should (member "Copy…" (all-completions "" table))) "Copy…")
                       (should (equal "Copy: " prompt))
                       (should (member choice (all-completions "" table))) choice))))
          (dolist (page (list #'ignore #'t3-shell-viewport-view #'t3-shell-viewport-reply))
            (funcall page)
            (dolist (pair '(("Thread ID" . "t1") ("Branch" . "topic") ("Checkout path" . "/trees/topic")))
              (setq choice (car pair))
              (t3-shell-actions)
              (should (equal (cdr pair) (current-kill 0)))))
          (should-not (t3-shell-links-unit--request requests "thread-link"))
          (setf (alist-get 'worktreePath thread) nil)
          (setq choice "Branch")
          (t3-shell-links-copy)
          (should (equal "main" (current-kill 0)))
          (setq choice "Thread link")
          (t3-shell-links-copy)
          (should (equal "link" (current-kill 0)))
          (should (equal "reference" (get-text-property 0 't3-shell-links-html (current-kill 0)))))))))

(ert-deftest t3-shell-links-copy-omits-unknown-values-and-rejects-a-new-server ()
  (t3-shell-links-unit--with-envs
    (with-current-buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt table &rest _)
                   (should (equal '("Thread link" "Thread ID") (all-completions "" table)))
                   (setf (t3-shell-env-id env) "other") "Thread link")))
        (should-error (t3-shell-links-copy) :type 'user-error))
      (should-not requests)
      (should-not kill-ring))))

;; C-y pastes at once; T3's answer then turns the pasted text into the reference.
(ert-deftest t3-shell-links-plain-yank-takes-a-reference-with-its-context ()
  (require 't3-shell-viewport)
  (t3-shell-links-unit--with-envs
    (let* ((record '((kind . "thread") (contextId . "c1") (environmentId . "e1") (threadId . "src") (title . "Source")))
           (link "https://app.t3.codes/threads/e1/src") (ref "[Source](t3-context://v1/thread/c1)")
           later
           (shell (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection)))
           (compose (with-current-buffer shell (t3-shell-viewport-compose))))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env method params &optional callback _timeout)
                   (push (cons method params) requests)
                   (setq later callback))))
        (unwind-protect
            (dolist (buffer (list compose shell))
              (with-current-buffer buffer
                (goto-char (point-max))
                (insert "See ")
                (t3-shell-links--kill link "<fragment>")
                (call-interactively (key-binding (kbd "C-y")))
                (should (equal (concat "See " link) (t3-shell-links-unit--input buffer)))
                (should (equal `("paste-thread-context" (text . ,link) (html . "<fragment>")) (car requests)))
                (insert " now")
                (funcall later `((text . ,ref) (records ,record)) nil)
                (should (equal (concat "See " ref " now") (t3-shell-links-unit--input buffer)))
                (should (equal (list record) (t3-shell-links-records (buffer-string))))
                (should (= (point) (point-max)))
                ;; Pasted text that changed meanwhile, and a failure, stay as they are.
                (t3-shell--set-input "")
                (call-interactively (key-binding (kbd "C-y")))
                (goto-char (+ 5 t3-shell--input-start)) (insert "X")
                (funcall later `((text . ,ref) (records ,record)) nil)
                (should (equal "httpsX://app.t3.codes/threads/e1/src" (t3-shell-links-unit--input buffer)))
                (t3-shell--set-input "")
                (goto-char (point-max))
                (call-interactively (key-binding (kbd "C-y")))
                (funcall later nil "T3 said no")
                (should (equal link (t3-shell-links-unit--input buffer)))
                ;; Other text asks T3 nothing, and neither does a server that is away.
                (setq requests nil)
                (t3-shell--set-input "")
                (kill-new "https://example.com/threads/e1/src")
                (call-interactively (key-binding (kbd "C-y")))
                (setf (t3-shell-env-state env) 'disconnected)
                (t3-shell-links--kill link "<fragment>")
                (call-interactively (key-binding (kbd "C-y")))
                (setf (t3-shell-env-state env) 'connected)
                (should-not requests)
                (t3-shell--set-input "")))
          (kill-buffer compose))))))

;;; t3-shell-links-unit.el ends here
