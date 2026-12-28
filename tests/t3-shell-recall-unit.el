;;; t3-shell-recall-unit.el --- Unit tests for T3 Shell recall, queue picker and program status -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-recall-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell-recall)
(require 't3-shell-queue)
(require 't3-shell-program-status)

(defvar t3-shell-recall-unit--answers nil
  "Function of (ENV METHOD PARAMS) returning (RESULT . FAILURE) for the stubbed transport.")

(defmacro t3-shell-recall-unit--with-envs (urls &rest body)
  "Run BODY with connected servers named by URLS bound to `envs'.
Helper requests are recorded in `requests' as (URL METHOD PARAMS) and answered
synchronously by `t3-shell-recall-unit--answers'.  Shell buffers are killed afterwards."
  (declare (indent 1))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--projects (make-hash-table :test #'equal))
          (t3-shell--sessions nil)
          (t3-shell--subscriptions nil)
          (t3-shell-rows-changed-hook nil)
          (requests nil)
          (envs (mapcar (lambda (url)
                          (let ((env (t3-shell-env--make :url url :name url :state 'connected)))
                            (puthash url env t3-shell--environments)
                            (puthash url `(((id . ,(concat url "-p")) (title . ,(concat url "-project")))) t3-shell--projects)
                            env))
                        ,urls)))
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (env method params &optional callback _timeout)
                  (push (list (t3-shell-env-url env) method params) requests)
                  (let ((answer (and t3-shell-recall-unit--answers
                                     (funcall t3-shell-recall-unit--answers env method params))))
                    (when callback (funcall callback (car answer) (cdr answer)))))))
       (unwind-protect (progn ,@body)
         (mapc #'kill-buffer (t3-shell-buffers))))))

(defun t3-shell-recall-unit--projection (items &rest extra)
  "A projection whose visible items are ITEMS (alists), plus EXTRA fields."
  `((thread . ((id . "t1") (title . "Thread one") (projectId . "a-p")))
    (visibleTurnItems . ,(mapcar (lambda (item) `((item . ,item))) items))
    ,@extra))

(defun t3-shell-recall-unit--pick (prefix)
  "A `completing-read' stub choosing the candidate that starts with PREFIX; records what it saw."
  (lambda (_prompt table &rest _)
    (let ((candidates (all-completions "" table)))
      (setq t3-shell-recall-unit--offered
            (list candidates (cdr (funcall table "" nil 'metadata))))
      (or (seq-find (lambda (c) (string-prefix-p prefix c)) candidates)
          (error "No candidate %S in %S" prefix candidates)))))

(defvar t3-shell-recall-unit--offered nil)

;;;; Recall

(defun t3-shell-recall-unit--search-answers (env method _params)
  (pcase (cons (t3-shell-env-url env) method)
    (`("a" . "search")
     (cons `((titleIds . ["t2"])
             (threads . [((id . "t1") (title . "Thread one") (projectId . "a-p"))
                         ((id . "t2") (title . "Zebracorn title") (projectId . "a-p"))])
             (matches . [((threadId . "t1") (projectId . "a-p") (source . "assistant")
                          (snippet . "…the zebracorn ledger.") (messageCreatedAt . "2020-01-01T00:00:00Z")
                          (messageId . "m-agent"))
                         ((threadId . "t1") (projectId . "a-p") (source . "user")
                          (snippet . "where is the zebracorn") (messageId . "m-user"))]))
           nil))
    (`("b" . "search")
     (cons `((titleIds . []) (threads . [((id . "t9") (title . "Other server") (projectId . "b-p"))])
             (matches . [((threadId . "t9") (projectId . "b-p") (source . "assistant")
                          (snippet . "zebracorn on b") (messageId . "m-b"))]))
           nil))))

(ert-deftest t3-shell-recall-merges-servers-with-context ()
  (t3-shell-recall-unit--with-envs '("a" "b")
    (let ((t3-shell-recall-unit--answers #'t3-shell-recall-unit--search-answers))
      (cl-letf (((symbol-function 'completing-read) (t3-shell-recall-unit--pick "zebracorn on b")))
        (t3-shell-recall "zebracorn"))
      ;; One search per server, each unscoped.
      (should (equal '("a" "b") (sort (mapcar #'car (seq-filter (lambda (r) (equal (nth 1 r) "search")) requests)) #'string<)))
      (should-not (seq-some (lambda (r) (assq 'projectId (nth 2 r))) requests))
      (pcase-let ((`(,candidates ,metadata) t3-shell-recall-unit--offered))
        (should (eq 't3-shell-recall (alist-get 'category metadata)))
        ;; Server a: the title hit first, then message hits in T3's rank; then server b.
        (should (equal '("Zebracorn title" "…the zebracorn ledger." "where is the zebracorn" "zebracorn on b")
                       (mapcar (lambda (c) (substring-no-properties c 0 (1- (length c)))) candidates)))
        (let ((annotate (alist-get 'annotation-function metadata)))
          (should (string-match-p "agent · Thread one · a-project · a · " (funcall annotate (nth 1 candidates))))
          (should (string-match-p "\\`[^·]*you · Thread one" (substring-no-properties (funcall annotate (nth 2 candidates)))))
          (should (string-match-p "title · a-project" (funcall annotate (nth 0 candidates))))))
      ;; The hit opens its thread on its own server and pages toward its message.
      (should (member '("b" "open" ((threadId . "t9") (keep . t))) requests))
      (should (member '("b" "history" ((threadId . "t9") (throughEntryId . "m-b"))) requests))
      (should-not (seq-find (lambda (r) (and (equal (nth 1 r) "open") (equal (car r) "a"))) requests)))))

(ert-deftest t3-shell-recall-scopes-to-the-shell-project ()
  (t3-shell-recall-unit--with-envs '("a" "b")
    (let ((t3-shell-recall-unit--answers #'t3-shell-recall-unit--search-answers))
      (with-current-buffer (t3-shell--session-buffer (t3-shell-make-session (car envs) nil '(:project-id "a-p")))
        (cl-letf (((symbol-function 'completing-read) (t3-shell-recall-unit--pick "Zebracorn"))
                  ((symbol-function 'read-string) (lambda (&rest _) "zebracorn")))
          (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell-recall))))
      (let ((searches (seq-filter (lambda (r) (equal (nth 1 r) "search")) requests)))
        (should (equal '(("a" "search" ((query . "zebracorn") (projectId . "a-p")))) searches)))
      ;; A title hit opens the thread and pages nothing.
      (should (member '("a" "open" ((threadId . "t2") (keep . t))) requests))
      (should-not (assoc "history" (mapcar #'cdr requests))))))

(ert-deftest t3-shell-recall-opens-at-the-message-after-paging ()
  (t3-shell-recall-unit--with-envs '("a")
    (let* ((env (car envs))
           (old (t3-shell-recall-unit--projection
                 '(((id . "i-late") (type . "assistant_message") (messageId . "m-late") (text . "A later reply.")))))
           (paged (t3-shell-recall-unit--projection
                   '(((id . "i-user") (type . "user_message") (messageId . "m-user") (text . "Find it"))
                     ((id . "i-agent") (type . "assistant_message") (messageId . "m-agent")
                      (text . "Here is the zebracorn ledger you wanted."))
                     ((id . "i-late") (type . "assistant_message") (messageId . "m-late") (text . "A later reply.")))))
           (open-callback nil))
      ;; The open request answers later, like the helper; history pages in the older items.
      (setq t3-shell-recall-unit--answers
            (lambda (_env method _params)
              (pcase method
                ("history"
                 (let ((session (t3-shell-find-session env "t1")))
                   (setf (t3-shell-session-projection session) paged)
                   (cons '((found . t)) nil))))))
      (unwind-protect
          (cl-letf* ((stub (symbol-function 't3-shell-request))
                     ((symbol-function 't3-shell-request)
                      (lambda (env method params &optional callback timeout)
                        (if (equal method "open")
                            (progn (push (list (t3-shell-env-url env) method params) requests)
                                   (setq open-callback callback))
                          (funcall stub env method params callback timeout)))))
            (let* ((buffer (t3-shell-recall-open env "t1" "m-agent" "zebracorn"))
                   (session (t3-shell-buffer-session buffer)))
              (should-not (assoc "history" (mapcar #'cdr requests)))
              ;; The thread opens on its newest window, without the message.
              (setf (t3-shell-session-projection session) old)
              (funcall open-callback nil nil)
              (should-not (with-current-buffer buffer (t3-shell-recall-goto "m-agent")))
              (let ((deadline (+ (float-time) 2)))
                (while (and (not (assoc "history" (mapcar #'cdr requests))) (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (should (equal '((threadId . "t1") (throughEntryId . "m-agent"))
                             (nth 2 (seq-find (lambda (r) (equal (nth 1 r) "history")) requests))))
              (with-current-buffer buffer
                (should (equal "zebracorn" (buffer-substring-no-properties (point) (+ (point) 9))))
                (should (overlayp t3-shell-recall--overlay))
                (should (equal "zebracorn" (buffer-substring-no-properties (overlay-start t3-shell-recall--overlay)
                                                                           (overlay-end t3-shell-recall--overlay))))
                ;; The next command drops the highlight; the mark is where the jump started.
                (run-hooks 'pre-command-hook)
                (should-not t3-shell-recall--overlay)
                (should-not (overlays-in (point-min) (point-max)))
                (goto-char (point-max))
                (t3-shell-recall-goto "m-agent" "zebracorn")
                (should (= (mark t) (point-max)))
                ;; A phrase the block holds is highlighted whole; otherwise its first word.
                (t3-shell-recall-goto "m-agent" "zebracorn ledger")
                (should (equal "zebracorn ledger" (buffer-substring-no-properties (overlay-start t3-shell-recall--overlay)
                                                                                  (overlay-end t3-shell-recall--overlay))))
                (t3-shell-recall-goto "m-agent" "zebracorn missing")
                (should (equal "zebracorn" (buffer-substring-no-properties (overlay-start t3-shell-recall--overlay)
                                                                           (overlay-end t3-shell-recall--overlay)))))))
        (setq t3-shell-recall-unit--answers nil)))))

;;;; Reader

(defun t3-shell-recall-unit--transcript ()
  "A `thread-transcript' answer: a header line, then rows of a two-turn thread."
  (mapconcat
   #'json-encode
   (list '((title . "Reader thread") (threadId . "t1"))
         '((position . 0) (item . ((id . "i-u1") (type . "user_message") (messageId . "m-u1") (text . "First question"))))
         '((position . 1) (item . ((id . "i-c1") (type . "command_execution") (title . "Run tests") (input . "make test"))))
         '((position . 2) (item . ((id . "i-r1") (type . "reasoning") (text . "Thinking it over"))))
         '((position . 3) (item . ((id . "i-a1") (type . "assistant_message") (messageId . "m-a1")
                                   (text . "First **answer** with the zebracorn."))))
         '((position . 4) (item . ((id . "i-u2") (type . "user_message") (messageId . "m-u2") (text . "Second question"))))
         '((position . 5) (item . ((id . "i-a2") (type . "assistant_message") (messageId . "m-a2") (text . "Second answer.")))))
   "\n"))

(defmacro t3-shell-recall-unit--with-reader (&rest body)
  "BODY in a reader buffer for thread t1 of server a, its transcript answered at once."
  (declare (indent 0))
  `(t3-shell-recall-unit--with-envs '("a")
     (let ((t3-shell-recall-unit--answers
            (lambda (_env method _params)
              (pcase method ("thread-transcript" (cons (t3-shell-recall-unit--transcript) nil))))))
       (let ((reader (t3-shell-recall-read-thread (car envs) "t1")))
         (unwind-protect (with-current-buffer reader ,@body)
           (kill-buffer reader))))))

(defun t3-shell-recall-unit--visible-text ()
  "The reader's text without the parts its invisibility spec hides."
  (let ((pos (point-min)) (out ""))
    (while (< pos (point-max))
      (let ((next (next-single-char-property-change pos 'invisible)))
        (unless (invisible-p pos) (setq out (concat out (buffer-substring-no-properties pos next))))
        (setq pos next)))
    out))

(ert-deftest t3-shell-recall-reader-late-reply-cannot-replace-refreshed-transcript ()
  (t3-shell-recall-unit--with-envs '("a")
    (let (callbacks reader)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-thread-call)
                     (lambda (_env _thread _method _params callback) (push callback callbacks))))
            (setq reader (t3-shell-recall-read-thread (car envs) "t1"))
            (should (eq reader (t3-shell-recall-read-thread (car envs) "t1")))
            (funcall (car callbacks) "{\"title\":\"newer\"}" nil)
            (funcall (cadr callbacks) "{\"title\":\"stale\"}" nil)
            (with-current-buffer reader (should (equal "newer" (nth 2 t3-shell-recall-reader--source)))))
        (when (buffer-live-p reader) (kill-buffer reader))))))

(ert-deftest t3-shell-recall-reader-renders-the-server-transcript ()
  (t3-shell-recall-unit--with-reader
    (should (eq major-mode 't3-shell-recall-reader-mode))
    (should buffer-read-only)
    (should (string-match-p "Reader thread" (buffer-name)))
    ;; Fetched from T3 for this thread, not from a shell.
    (should (equal '("a" "thread-transcript" ((threadId . "t1"))) (car requests)))
    (should-not (t3-shell-find-session (car envs) "t1"))
    ;; Clean view: prompts and answers only; tools and thoughts are in the buffer but hidden.
    (let ((clean (t3-shell-recall-unit--visible-text)))
      (dolist (text '("First question" "First answer with the zebracorn." "Second question" "Second answer."))
        (should (string-search text clean)))
      (should-not (string-search "make test" clean))
      (should-not (string-search "Thinking it over" clean)))
    (should (string-search "make test" (buffer-string)))
    ;; c toggles the full view.
    (t3-shell-recall-reader-toggle-clean)
    (let ((full (t3-shell-recall-unit--visible-text)))
      (should (string-search "make test" full))
      (should (string-search "Thinking it over" full)))
    (t3-shell-recall-reader-toggle-clean)
    (should-not (string-search "make test" (t3-shell-recall-unit--visible-text)))
    (should (eq (key-binding "c") #'t3-shell-recall-reader-toggle-clean))))

(ert-deftest t3-shell-recall-reader-moves-between-messages ()
  (t3-shell-recall-unit--with-reader
    (cl-flet ((at () (plist-get (get-text-property (point) 't3-shell-recall-block) :id)))
      (goto-char (point-min))
      (should (eq (key-binding "n") #'t3-shell-recall-reader-next-user))
      (call-interactively (key-binding "n")) (should (equal "i-u1" (at)))
      (call-interactively (key-binding "n")) (should (equal "i-u2" (at)))
      (should-error (call-interactively (key-binding "n")) :type 'user-error)
      (call-interactively (key-binding "p")) (should (equal "i-u1" (at)))
      (call-interactively (key-binding "N")) (should (equal "i-a1" (at)))
      (call-interactively (key-binding "N")) (should (equal "i-a2" (at)))
      (call-interactively (key-binding "P")) (should (equal "i-a1" (at)))
      (call-interactively (key-binding "]")) (should (equal "i-u2" (at)))
      (call-interactively (key-binding "[")) (should (equal "i-a1" (at)))
      (call-interactively (key-binding "[")) (should (equal "i-u1" (at))))))

(ert-deftest t3-shell-recall-reader-exports-markdown-on-demand ()
  (t3-shell-recall-unit--with-reader
    (let ((clean (t3-shell-recall-reader-export)))
      (unwind-protect
          (with-current-buffer clean
            (should (equal (concat "# Reader thread\n\n## You\n\nFirst question\n\n"
                                   "## Agent\n\nFirst **answer** with the zebracorn.\n\n"
                                   "## You\n\nSecond question\n\n## Agent\n\nSecond answer.\n")
                           (buffer-string))))
        (kill-buffer clean)))
    ;; The full view's export keeps the tool and thought lines.
    (t3-shell-recall-reader-toggle-clean)
    (let ((full (t3-shell-recall-reader-export)))
      (unwind-protect
          (with-current-buffer full
            (should (string-search "> Run tests · make test" (buffer-string)))
            (should (string-search "> Thinking it over" (buffer-string))))
        (kill-buffer full)))))

(ert-deftest t3-shell-recall-read-opens-the-hit-in-the-reader ()
  (t3-shell-recall-unit--with-envs '("a")
    (let ((t3-shell-recall-unit--answers
           (lambda (_env method _params)
             (pcase method
               ("search" (cons '((titleIds . []) (threads . [((id . "t1") (title . "Reader thread") (projectId . "a-p"))])
                                 (matches . [((threadId . "t1") (projectId . "a-p") (source . "assistant")
                                              (snippet . "answer with the zebracorn") (messageId . "m-a1"))]))
                               nil))
               ("thread-transcript" (cons (t3-shell-recall-unit--transcript) nil))))))
      (cl-letf (((symbol-function 'completing-read) (t3-shell-recall-unit--pick "answer with")))
        (t3-shell-recall-read "zebracorn"))
      (let ((reader (window-buffer)))
        (unwind-protect
            (with-current-buffer reader
              (should (eq major-mode 't3-shell-recall-reader-mode))
              ;; No shell was opened for the hit.
              (should-not (assoc "open" (mapcar #'cdr requests)))
              (should (equal "zebracorn" (buffer-substring-no-properties (point) (+ (point) 9))))
              (should (equal "i-a1" (plist-get (get-text-property (point) 't3-shell-recall-block) :id)))
              (should (equal "zebracorn" (buffer-substring-no-properties (overlay-start t3-shell-recall--overlay)
                                                                         (overlay-end t3-shell-recall--overlay)))))
          (kill-buffer reader))))))

(ert-deftest t3-shell-recall-input-offers-this-shell-first ()
  (t3-shell-recall-unit--with-envs '("a")
    (let* ((env (car envs))
           (here (t3-shell--session-buffer (t3-shell-make-session env "t1")))
           (other (t3-shell--session-buffer (t3-shell-make-session env "t2"))))
      (setf (t3-shell-session-projection (t3-shell-buffer-session here))
            (t3-shell-recall-unit--projection '(((id . "u1") (type . "user_message") (text . "first prompt"))
                                                ((id . "u2") (type . "user_message") (text . "second prompt")))))
      (setf (t3-shell-session-projection (t3-shell-buffer-session other))
            (t3-shell-recall-unit--projection '(((id . "u3") (type . "user_message") (text . "other shell prompt"))
                                                ((id . "u4") (type . "user_message") (text . "second prompt")))))
      (with-current-buffer here
        (ring-insert t3-shell--input-ring "typed just now")
        (cl-letf (((symbol-function 'completing-read) (t3-shell-recall-unit--pick "other shell")))
          (t3-shell-recall-input))
        (should (equal "other shell prompt" (t3-shell--input)))
        (pcase-let ((`(,candidates ,metadata) t3-shell-recall-unit--offered))
          (should (equal '("typed just now" "second prompt" "first prompt" "other shell prompt")
                         (mapcar (lambda (c) (substring-no-properties c 0 (1- (length c)))) candidates)))
          (should (string-match-p "Thread one" (funcall (alist-get 'annotation-function metadata) (nth 3 candidates))))
          (should-not (funcall (alist-get 'annotation-function metadata) (nth 1 candidates))))
        ;; A draft is added to at point, never replaced.
        (t3-shell--set-input "before  after")
        (goto-char (+ t3-shell--input-start 7))
        (cl-letf (((symbol-function 'completing-read) (t3-shell-recall-unit--pick "second")))
          (t3-shell-recall-input))
        (should (equal "before second prompt after" (t3-shell--input)))
        (goto-char (point-min))
        (cl-letf (((symbol-function 'completing-read) (t3-shell-recall-unit--pick "first")))
          (t3-shell-recall-input))
        (should (equal "before second prompt afterfirst prompt" (t3-shell--input)))))))

;;;; Queue picker

(defun t3-shell-recall-unit--queue-shell (env)
  "A shell with three queued runs (out of order) and one running."
  (let ((buffer (t3-shell--session-buffer (t3-shell-make-session env "t1"))))
    (setf (t3-shell-session-projection (t3-shell-buffer-session buffer))
          `((thread . ((id . "t1") (projectId . "a-p")))
            (visibleTurnItems)
            (runs . [((id . "r0") (status . "running") (userMessageId . "m0") (ordinal . 1))
                     ((id . "r3") (status . "queued") (userMessageId . "m3") (ordinal . 4) (queuePosition . 3))
                     ((id . "r1") (status . "queued") (userMessageId . "m1") (ordinal . 2) (queuePosition . 1)
                      (queueHeld . t) (freshContext . t))
                     ((id . "r2") (status . "queued") (userMessageId . "m2") (ordinal . 3) (queuePosition . 2))])
            (messages . [((id . "m1") (text . "first queued\nsecond line") (attachments . [((id . "f1"))]))
                         ((id . "m2") (text . "second queued"))
                         ((id . "m3") (text . "third queued"))])))
    buffer))

(ert-deftest t3-shell-queue-lists-in-queue-order-with-marks ()
  (t3-shell-recall-unit--with-envs '("a")
    (let ((buffer (t3-shell-recall-unit--queue-shell (car envs))))
      (with-current-buffer buffer
        (let ((candidates (t3-shell-queue--candidates (t3-shell-buffer-session buffer))))
          ;; A held flag does not make a queue resumable during a run.
          (should (equal '("1. first queued" "2. second queued" "3. third queued" "[Remove all]")
                         (mapcar #'substring-no-properties candidates)))
          (setq t3-shell-queue--buffer buffer)
          (should (equal "held · fresh session · 1 file"
                         (substring-no-properties (string-trim (t3-shell-queue--annotate (car candidates))))))
          (should-not (t3-shell-queue--annotate (nth 1 candidates)))
          ;; A candidate stripped of its properties still resolves by position.
          (should (equal "r2" (t3-shell-queue--run-id "2. second queued"))))))))

(ert-deftest t3-shell-queue-acts-through-the-shell ()
  (t3-shell-recall-unit--with-envs '("a")
    (let ((buffer (t3-shell-recall-unit--queue-shell (car envs))))
      (with-current-buffer buffer
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (question) (should (equal "Remove “second queued”? " question))))
                  ((symbol-function 'completing-read)
                   (lambda (prompt table &rest _)
                     (if (string-prefix-p "Action" prompt) "remove"
                       (seq-find (lambda (c) (string-prefix-p "2." c)) (all-completions "" table))))))
          (t3-shell-queue))
        (should (equal '("a" "cancel-queued-prompt" ((threadId . "t1") (runId . "r2"))) (car requests)))
        (setq requests nil)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt table &rest _)
                     (seq-find (lambda (c) (equal c "[Remove all]")) (all-completions "" table))))
                  ((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
          (t3-shell-queue))
        (should (equal '("r1" "r2" "r3") (reverse (mapcar (lambda (r) (alist-get 'runId (nth 2 r))) requests))))
        (setq requests nil)
        (t3-shell-queue-act buffer 'resume nil)
        (should (equal "resume-queue" (nth 1 (car requests))))
        (setq requests nil)
        (t3-shell-queue-act buffer "r3" 'edit)
        (should (equal '("a" "queued-prompt-edit" ((threadId . "t1") (runId . "r3"))) (car requests)))
        ;; A run that already left the queue is refused before any request.
        (setq requests nil)
        (should-error (t3-shell-queue-act buffer "r0" 'start) :type 'user-error)
        (should-not requests)))))

(ert-deftest t3-shell-queue-offers-only-the-current-delivery-action ()
  (t3-shell-recall-unit--with-envs '("a")
    (let* ((buffer (t3-shell-recall-unit--queue-shell (car envs)))
           (session (t3-shell-buffer-session buffer))
           (projection (t3-shell-session-projection session))
           (runs (append (alist-get 'runs projection) nil))
           prompts actions)
      (with-current-buffer buffer
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt table &rest _)
                     (if (string-prefix-p "Action" prompt)
                         (progn (setq actions (all-completions "" table)) (or (car (member "start" actions)) (signal 'quit nil)))
                       (setq prompts (all-completions "" table)) (cadr prompts)))))
          ;; The projection, not the thread list, identifies the active turn.
          (setf (alist-get 'runs projection) (cdr runs) (t3-shell-session-status session) 'working)
          (t3-shell-queue)
          (should (member "[Resume queue]" prompts))
          (should (equal '("edit" "start" "move up" "move down" "view" "remove") actions))
          (should (eq #'t3-shell-queue-embark-start (lookup-key t3-shell-queue-embark-map "s")))
          (should (equal '(("a" "start-queued-prompt" ((threadId . "t1") (runId . "r2")))) requests))
          (setq requests nil)
          (setf (alist-get 'runs projection) runs (t3-shell-session-status session) 'done)
          (should (eq 'quit (condition-case nil (t3-shell-queue) (quit 'quit))))
          (should-not (member "[Resume queue]" prompts))
          (should (equal '("edit" "steer" "move up" "move down" "view" "remove") actions))
          (should (eq #'t3-shell-queue-embark-steer (lookup-key t3-shell-queue-embark-map "s")))
          (should-error (t3-shell-queue-act buffer "r2" 'start) :type 'user-error)
          (setf (alist-get 'runs projection) (cdr runs)
                (alist-get 'thread projection) '((id . "t1") (archivedAt . "2026-01-02")))
          (should (eq 'quit (condition-case nil (t3-shell-queue) (quit 'quit))))
          (should (equal '("edit" "move up" "move down" "view" "remove") actions))
          (should-not (lookup-key t3-shell-queue-embark-map "s"))
          (should-not (member "[Resume queue]" prompts))
          (should-not requests))))))

(ert-deftest t3-shell-queue-removal-confirms-the-selected-prompt-and-rechecks-it ()
  (t3-shell-recall-unit--with-envs '("a")
    (let* ((buffer (t3-shell-recall-unit--queue-shell (car envs)))
           (session (t3-shell-buffer-session buffer))
           (candidates (t3-shell-queue--candidates session))
           (t3-shell-queue--buffer buffer) asked change)
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (prompt)
                   (push prompt asked)
                   (when change
                     (setf (alist-get 'messages (t3-shell-session-projection session))
                           [((id . "m1") (text . "a replacement"))])
                     t))))
        (t3-shell-queue-act buffer "r1" 'remove)
        (t3-shell-queue-embark-remove (car candidates))
        (should (equal '("Remove “first queued …”? " "Remove “first queued …”? ") asked))
        (should-not requests)
        (setq change t)
        (should-error (t3-shell-queue-act buffer "r1" 'remove) :type 'user-error)
        (should-not requests)))))

;;;; Program status

(defmacro t3-shell-recall-unit--with-status (&rest body)
  "Run BODY with program status on; reports land in `sent'."
  (declare (indent 0))
  `(let ((sent nil)
         (t3-shell-program-status--records (make-hash-table :test #'eq))
         (t3-shell-program-status--subscription nil))
     (cl-letf (((symbol-function 't3-shell-program-status--send)
                (lambda (report &optional _terminals) (push report sent))))
       (unwind-protect (progn (t3-shell-program-status-mode 1) ,@body)
         (t3-shell-program-status-mode -1)))))

(defun t3-shell-recall-unit--decode (report)
  "REPORT's fields as an alist, title and msg decoded."
  (when (string-match "\\`\e\\]7501;\\(.*\\)\e\\\\\\'" report)
    (mapcar (lambda (pair)
              (let* ((cut (string-search "=" pair))
                     (key (intern (substring pair 0 cut)))
                     (value (substring pair (1+ cut))))
                (cons key (if (memq key '(title msg))
                              (decode-coding-string (base64-decode-string value) 'utf-8)
                            value))))
            (split-string (match-string 1 report) ":"))))

(ert-deftest t3-shell-program-status-formats-reports ()
  (should (equal "\e]7501;state=working:id=abc:app=emacs:title=VA==:msg=bQ==\e\\"
                 (t3-shell-program-status-format "working" :id "abc" :app "emacs" :title "T" :msg "m")))
  (should (equal "\e]7501;state=clear:id=a/b\e\\" (t3-shell-program-status-format "clear" :id "a/b")))
  (should-error (t3-shell-program-status-format "busy"))
  (should-error (t3-shell-program-status-format "done" :kind "permission"))
  (should-error (t3-shell-program-status-format "idle" :id "bad id"))
  (should (equal "a-b" (t3-shell-program-status--segment "a  b")))
  (should (equal "ab" (t3-shell-program-status--text "a\nb" 10)))
  (should (equal "é" (t3-shell-program-status--text "éé" 3))))

(ert-deftest t3-shell-program-status-maps-session-states ()
  (should (equal "working" (t3-shell-program-status-state 'working nil)))
  (should (equal "working" (t3-shell-program-status-state 'background "done")))
  (should (equal "blocked" (t3-shell-program-status-state 'blocked "working")))
  (should (equal "done" (t3-shell-program-status-state 'done "working")))
  (should (equal "idle" (t3-shell-program-status-state 'done nil)))
  (should (equal "idle" (t3-shell-program-status-state 'done "idle")))
  (should (equal "error" (t3-shell-program-status-state 'limited "working")))
  (should (equal "idle" (t3-shell-program-status-state 'stopped "working")))
  (should-not (t3-shell-program-status-state 'new nil)))

(ert-deftest t3-shell-program-status-follows-a-turn ()
  (t3-shell-recall-unit--with-envs '("a")
    (t3-shell-recall-unit--with-status
      (let* ((env (car envs))
             (session (t3-shell-make-session env "thread-1"))
             (buffer (t3-shell--session-buffer session))
             (other (get-buffer-create "*not a shell*"))
             (reports (lambda () (mapcar #'t3-shell-recall-unit--decode (reverse sent)))))
        (t3-shell--apply-rows env `(((id . "thread-1") (title . "My thread") (latestRunId . "r1") (status . "completed")
                                     (latestVisibleMessage . ((text . "All\ndone."))))))
        (setq sent nil)
        ;; A launch sets `working' without a state-changed event; the next event reports it.
        (setf (t3-shell-session-status session) 'working)
        (t3-shell--emit "session-restored" session)
        (t3-shell--emit "tool-call-update" session
                        (list :item '((type . "command_execution") (status . "running") (title . "Run the slow step"))))
        (let ((deadline (+ (float-time) 2)))
          (while (and (< (length sent) 2) (< (float-time) deadline)) (accept-process-output nil 0.05)))
        (t3-shell--set-status session 'blocked 'question)
        (t3-shell--set-status session 'done nil)
        (should (equal '(((state . "working") (id . "thread-1") (app . "emacs") (title . "My thread") (msg . "Working"))
                         ((state . "working") (id . "thread-1") (app . "emacs") (title . "My thread") (msg . "Run the slow step"))
                         ((state . "blocked") (id . "thread-1") (kind . "question") (app . "emacs") (title . "My thread"))
                         ((state . "done") (id . "thread-1") (app . "emacs") (title . "My thread") (msg . "All done.")))
                       (funcall reports)))
        ;; Showing another buffer does nothing; showing the shell acknowledges `done'.
        (setq sent nil)
        (switch-to-buffer other)
        (t3-shell-program-status--seen)
        (should-not sent)
        (switch-to-buffer buffer)
        (run-hook-with-args 'window-buffer-change-functions (selected-window))
        (should (equal '(((state . "idle") (id . "thread-1") (app . "emacs") (title . "My thread"))) (funcall reports)))
        ;; Killing the shell clears its record.
        (setq sent nil)
        (kill-buffer other)
        (kill-buffer buffer)
        (should (equal '(((state . "clear") (id . "thread-1"))) (funcall reports)))
        (should (zerop (hash-table-count t3-shell-program-status--records)))))))

(ert-deftest t3-shell-program-status-new-work-acknowledges-other-errors ()
  (t3-shell-recall-unit--with-envs '("a")
    (t3-shell-recall-unit--with-status
      (let* ((env (car envs))
             (failed (t3-shell-make-session env "t-failed"))
             (busy (t3-shell-make-session env "t-busy")))
        (t3-shell--session-buffer failed)
        (t3-shell--session-buffer busy)
        (t3-shell--set-status failed 'working nil)
        (t3-shell--set-status failed 'failed nil)
        (setq sent nil)
        (t3-shell--set-status busy 'working nil)
        (should (equal '(("t-failed" . "idle") ("t-busy" . "working"))
                       (mapcar (lambda (r) (let ((d (t3-shell-recall-unit--decode r)))
                                             (cons (alist-get 'id d) (alist-get 'state d))))
                               (reverse sent))))))))

;; Seen in a stock run: T3 moved the failed row after the user had looked at it, and the error came back.
(ert-deftest t3-shell-program-status-a-seen-error-stays-seen ()
  (t3-shell-recall-unit--with-envs '("a")
    (t3-shell-recall-unit--with-status
      (let* ((session (t3-shell-make-session (car envs) "t-failed"))
             (buffer (t3-shell--session-buffer session))
             (states (lambda () (mapcar (lambda (r) (alist-get 'state (t3-shell-recall-unit--decode r))) (reverse sent)))))
        (t3-shell--set-status session 'working nil)
        (t3-shell--set-status session 'failed nil)
        (switch-to-buffer buffer)
        (setq sent nil)
        (t3-shell-program-status--seen)
        (t3-shell--emit "projection" session)
        (t3-shell--emit "title-changed" session '(:title "Later"))
        (should (equal '("idle") (funcall states)))
        ;; The next failure is news, even when no working state was seen before it.
        (setq sent nil)
        (t3-shell--set-status session 'done nil)
        (t3-shell--set-status session 'failed nil)
        (should (equal "error" (car (last (funcall states)))))))))

(ert-deftest t3-shell-program-status-slugs-stay-unique ()
  (t3-shell-recall-unit--with-envs '("a")
    (t3-shell-recall-unit--with-status
      (let* ((env (car envs))
             (long (make-string 40 ?x))
             (one (t3-shell-make-session env long))
             (two (t3-shell-make-session env long)))
        (should (equal (make-string 32 ?x) (t3-shell-program-status--record-slug (t3-shell-program-status--record one))))
        (should (equal (concat (make-string 30 ?x) "-2")
                       (t3-shell-program-status--record-slug (t3-shell-program-status--record two))))))))

;; A projection event right after a tool update must not skip the 0.5 s merge.
(ert-deftest t3-shell-program-status-merges-detail-across-projection-events ()
  (t3-shell-recall-unit--with-envs '("a")
    (t3-shell-recall-unit--with-status
      (let* ((env (car envs))
             (session (t3-shell-make-session env "t-merge")))
        (t3-shell--session-buffer session)
        (t3-shell--set-status session 'working nil)
        (setq sent nil)
        (dolist (title '("Step A" "Step B"))
          (t3-shell--emit "tool-call-update" session (list :item `((status . "running") (title . ,title))))
          (t3-shell--emit "projection" session))
        (should-not sent)
        (let ((deadline (+ (float-time) 2)))
          (while (and (not sent) (< (float-time) deadline)) (accept-process-output nil 0.05)))
        (should (equal '("Step B") (mapcar (lambda (r) (alist-get 'msg (t3-shell-recall-unit--decode r))) sent)))))))

(ert-deftest t3-shell-program-status-resends-a-changed-done-message ()
  (t3-shell-recall-unit--with-envs '("a")
    (t3-shell-recall-unit--with-status
      (let* ((env (car envs))
             (session (t3-shell-make-session env "t-late"))
             (buffer (t3-shell--session-buffer session))
             (msgs (lambda () (mapcar (lambda (r) (let ((d (t3-shell-recall-unit--decode r)))
                                                    (cons (alist-get 'state d) (alist-get 'msg d))))
                                      (reverse sent)))))
        (t3-shell--set-status session 'working nil)
        (t3-shell--set-status session 'done nil)
        (setq sent nil)
        ;; The last agent message arrives after the row turned done.
        (setf (t3-shell-session-projection session)
              (t3-shell-recall-unit--projection '(((id . "x") (type . "assistant_message") (text . "Late answer")))))
        (t3-shell--emit "projection" session)
        (t3-shell--emit "projection" session)
        (should (equal '(("done" . "Late answer")) (funcall msgs)))
        ;; Once acknowledged it stays idle, even as more events arrive.
        (setq sent nil)
        (switch-to-buffer buffer)
        (t3-shell-program-status--seen)
        (t3-shell--emit "projection" session)
        (should (equal '(("idle")) (funcall msgs)))))))

(ert-deftest t3-shell-queue-embark-refuses-shifted-run ()
  (t3-shell-recall-unit--with-envs '("a")
    (let* ((buffer (t3-shell-recall-unit--queue-shell (car envs)))
           (session (t3-shell-buffer-session buffer)))
      (with-current-buffer buffer
        (let* ((candidates (t3-shell-queue--candidates session))
               ;; Strip properties as Embark does before acting.
               (plain-first (substring-no-properties (car candidates)))
               (proj (copy-tree (t3-shell-session-projection session)))
               (kept-runs (cl-remove "r1" (alist-get 'runs proj)
                                     :key (lambda (r) (alist-get 'id r)) :test #'equal)))
          (setq t3-shell-queue--buffer buffer)
          ;; Simulate r1 starting so r2 moves into position 1.
          (setf (t3-shell-session-projection session)
                (cons (cons 'runs kept-runs) (cl-remove 'runs proj :key #'car)))
          (should-error (t3-shell-queue-embark-remove plain-first) :type 'user-error)
          (should-not requests))))))

(ert-deftest t3-shell-recall-open-cleans-subscription-and-keeps-reader-separate ()
  (t3-shell-recall-unit--with-envs '("a" "b")
    (let ((before (length t3-shell--subscriptions))
          (t3-shell-recall-unit--answers
           (lambda (_e method _p)
             (when (equal method "thread-transcript")
               (cons (json-encode '((title . "Same") (threadId . "t1"))) nil)))))
      (cl-letf (((symbol-function 't3-shell-open-session) #'ignore))
        (let* ((buf (t3-shell-recall-open (car envs) "t-fail" "m1" "q"))
               (session (t3-shell-buffer-session buf))
               (after-open (length t3-shell--subscriptions)))
          (t3-shell--emit "error" session '(:message "boom"))
          (should (= (1- after-open) (length t3-shell--subscriptions)))
          (kill-buffer buf)
          (should (= before (length t3-shell--subscriptions)))))
      (let ((r1 (t3-shell-recall-read-thread (car envs) "t1"))
            (r2 (t3-shell-recall-read-thread (nth 1 envs) "t2")))
        (unwind-protect
            (should-not (eq r1 r2))
          (when (buffer-live-p r1) (kill-buffer r1))
          (when (buffer-live-p r2) (kill-buffer r2)))))))

(ert-deftest t3-shell-output-keys-by-environment ()
  (require 't3-shell-output)
  (t3-shell-recall-unit--with-envs '("a" "b")
    (let* ((s1 (t3-shell-make-session (car envs) "t1"))
           (s2 (t3-shell-make-session (nth 1 envs) "t1"))
           (b1 (t3-shell--session-buffer s1))
           (b2 (t3-shell--session-buffer s2))
           (proj '((visibleTurnItems . (((sourceItemId . "x") (item . ((id . "c1") (type . "command_execution") (input . "ls")))))))))
      (setf (t3-shell-session-projection s1) proj
            (t3-shell-session-projection s2) proj)
      (with-current-buffer b1 (t3-shell-rerender))
      (with-current-buffer b2 (t3-shell-rerender))
      (let ((out1 (with-current-buffer b1 (goto-char (point-min)) (search-forward "Command") (t3-shell-command-output)))
            (out2 (with-current-buffer b2 (goto-char (point-min)) (search-forward "Command") (t3-shell-command-output))))
        (unwind-protect
            (should-not (eq out1 out2))
          (when (buffer-live-p out1) (kill-buffer out1))
          (when (buffer-live-p out2) (kill-buffer out2)))))))

;; Each frame carries the whole output.  A window scrolled back to read stays where it is;
;; a window at the end follows the new output.
(ert-deftest t3-shell-output-refresh-keeps-each-window-position ()
  (require 't3-shell-output)
  (let ((buffer (generate-new-buffer "*T3 Output test*"))
        (lines (lambda (n) (mapconcat (lambda (i) (format "line %d" i)) (number-sequence 1 n) "\n"))))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (puthash "output-test" buffer t3-shell-output--views)
          (t3-shell-output--on-event nil `((event . "command-output") (subscriptionId . "output-test")
                                           (running . t) (text . ,(funcall lines 50))))
          (let* ((reading (selected-window))
                 (following (split-window reading)))
            (set-window-buffer reading buffer)
            (set-window-buffer following buffer)
            (let ((middle (with-current-buffer buffer
                            (goto-char (point-min)) (forward-line 20) (point))))
              (set-window-point reading middle)
              (set-window-point following (with-current-buffer buffer (point-max)))
              ;; The reader is not the selected window.
              (select-window (split-window following))
              (switch-to-buffer (get-buffer-create "*scratch*"))
              (t3-shell-output--on-event nil `((event . "command-output") (subscriptionId . "output-test")
                                               (running . t) (text . ,(funcall lines 60))))
              (should (= middle (window-point reading)))
              (should (= (with-current-buffer buffer (point-max)) (window-point following))))))
      (remhash "output-test" t3-shell-output--views)
      (kill-buffer buffer))))

;;; t3-shell-recall-unit.el ends here

(ert-deftest t3-shell-recall-reader-toggle-leaves-the-title-alone ()
  "A title that says \"full view\" is not the status line."
  (with-temp-buffer
    (insert "Add a full view toggle\nbox · full view · 3 items\n\nbody\n")
    (setq buffer-invisibility-spec nil)
    (t3-shell-recall-reader-toggle-clean)
    (should (equal (buffer-string) "Add a full view toggle\nbox · clean view · 3 items\n\nbody\n"))))

(ert-deftest t3-shell-find-steps-through-matches-and-wraps ()
  (with-temp-buffer
    (let ((total 3) calls pages)
      (cl-letf (((symbol-function 't3-shell-buffer-session) (lambda (_) 'session))
                ((symbol-function 'message) #'ignore)
                ((symbol-function 't3-shell-recall--page-to) (lambda (_shell target query &rest _) (push (cons target query) pages)))
                ((symbol-function 't3-shell-session-call)
                 (lambda (_session method params callback)
                   (should (equal "find" method))
                   (push params calls)
                   (let ((index (or (alist-get 'index params) 0)))
                     (funcall callback (and (> total 0)
                                            `((total . ,total) (index . ,index)
                                              (match (messageId . ,(format "m%d" index)))))
                              nil)))))
        (should-error (t3-shell-find-next) :type 'user-error)
        (should-error (t3-shell-find "  ") :type 'user-error)
        (should-not calls)
        (t3-shell-find "needle")
        (should (equal '(("m0" . "needle")) pages))
        (t3-shell-find-previous)
        (should (equal 2 (alist-get 'index (car calls))))
        (should (equal '("m2" . "needle") (car pages)))
        (t3-shell-find-next)
        (should (equal 0 (alist-get 'index (car calls))))
        (t3-shell-find-next)
        (should (equal 1 (alist-get 'index (car calls))))
        (should (equal "needle" (alist-get 'query (car calls))))
        ;; No match leaves the last position and point alone.
        (setq total 0)
        (t3-shell-find "absent")
        (should (= 4 (length pages)))
        (should (equal 1 (plist-get t3-shell--find-state :index)))))))

;;;; Ergonomics

(ert-deftest t3-shell-recall-reader-keys-context-and-revert ()
  "TAB and S-TAB move by message, g reads the transcript again, and the reader's server is the context."
  (t3-shell-recall-unit--with-reader
    (cl-flet ((at () (plist-get (get-text-property (point) 't3-shell-recall-block) :id)))
      (should (eq (car envs) (t3-shell-context-environment)))
      (goto-char (point-min))
      (should (eq (key-binding (kbd "TAB")) #'t3-shell-recall-reader-next-message))
      (call-interactively (key-binding (kbd "TAB"))) (should (equal "i-u1" (at)))
      (call-interactively (key-binding (kbd "TAB"))) (should (equal "i-a1" (at)))
      (call-interactively (key-binding (kbd "<backtab>"))) (should (equal "i-u1" (at)))
      (should (eq (key-binding "g") #'revert-buffer))
      (setq requests nil)
      (revert-buffer)
      (should (equal '("a" "thread-transcript" ((threadId . "t1"))) (car requests))))))

(ert-deftest t3-shell-recall-reader-commands-refuse-other-buffers ()
  (with-temp-buffer
    (insert "A title\nbox · clean view · 3 items\n")
    (dolist (command '(t3-shell-recall-reader-toggle-clean t3-shell-recall-reader-next-message
                       t3-shell-recall-reader-previous-message t3-shell-recall-reader-next-user
                       t3-shell-recall-reader-export t3-shell-recall-reader-open-shell
                       t3-shell-recall-reader-refresh))
      (should (command-modes command))
      (should-error (call-interactively command) :type 'user-error))
    (should (equal "A title\nbox · clean view · 3 items\n" (buffer-string)))))

(ert-deftest t3-shell-find-offers-the-last-query-and-refuses-other-buffers-first ()
  (with-temp-buffer
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Prompted outside a shell"))))
      (dolist (command '(t3-shell-find t3-shell-find-next t3-shell-find-previous t3-shell-recall-input
                                       t3-shell-recall-reader))
        (should (command-modes command))
        (should-error (call-interactively command) :type 'user-error))))
  (with-temp-buffer
    (t3-shell-mode)
    (setq t3-shell--session (t3-shell-session--make :thread-id "t1" :env (t3-shell-env--make :url "unit"))
          t3-shell--find-state '(:query "needle" :index 0 :total 2))
    (let (asked)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (prompt _init hist default &rest _) (setq asked (list prompt hist default)) default)))
        ;; The interactive spec alone: the arguments `t3-shell-find' would get.
        (should (equal '("needle") (eval (cadr (interactive-form 't3-shell-find)) t))))
      (should (equal '("Search (default needle): " t3-shell-find-history "needle") asked)))))

(ert-deftest t3-shell-recall-query-has-a-history ()
  (let (asked)
    (cl-letf (((symbol-function 'read-string) (lambda (prompt _init history &rest _) (setq asked (list prompt history)) "q")))
      (should (equal '("q" nil) (t3-shell-recall--read-query))))
    (should (equal '("Search all threads: " t3-shell-recall-history) asked))))

(ert-deftest t3-shell-recall-reader-refresh-keeps-the-place ()
  (t3-shell-recall-unit--with-reader
    (t3-shell-recall-reader-next-agent)
    (forward-line 1)
    (forward-char 3)
    (let ((line (line-number-at-pos)) (column (current-column)))
      (should (> line 3))
      (revert-buffer)
      (should (equal (list line column) (list (line-number-at-pos) (current-column)))))))
