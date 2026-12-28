;;; t3-shell-prompt-unit.el --- The shell's prompt, its keys and its drafts -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)

(defmacro t3-shell-prompt-test--with-shell (&rest body)
  "Run BODY in a shell of thread t1; CALLS collects (METHOD . PARAMS), newest first."
  (declare (indent 0) (debug t))
  `(let* ((t3-shell--sessions nil)
          (env (t3-shell-env--make :url "unit" :state 'connected :id "env"))
          (session (t3-shell-make-session env "t1"))
          (shell (progn (setf (t3-shell-session-projection session)
                              '((thread . ((id . "t1") (title . "Unit"))) (visibleTurnItems)))
                        (t3-shell--session-buffer session)))
          calls)
     (ignore env)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params &optional _callback _timeout)
                  (push (cons method params) calls))))
       (unwind-protect
           (save-window-excursion
             (switch-to-buffer shell)
             (goto-char (point-max))
             ,@body)
         (when (buffer-live-p shell) (kill-buffer shell))))))

(defun t3-shell-prompt-test--items (session &rest items)
  "Show ITEMS as SESSION's transcript, with approval items pending."
  (setf (alist-get 'visibleTurnItems (t3-shell-session-projection session))
        (mapcar (lambda (item) `((sourceItemId . ,(alist-get 'id item)) (sourceThreadId . "t1") (item . ,item))) items)
        (alist-get 'runtimeRequests (t3-shell-session-projection session))
        (cl-loop for item in items when (equal (alist-get 'type item) "approval_request")
                 collect `((id . ,(alist-get 'requestId item)) (status . "pending") (kind . "command")
                           (responseCapability . ((type . "live"))))))
  (with-current-buffer (t3-shell-session-buffer session) (t3-shell-rerender)))

(defun t3-shell-prompt-test--approval (id &optional prompt)
  "An approval item with request ID and PROMPT."
  `((id . ,id) (requestId . ,id) (type . "approval_request") (requestKind . "command")
    (status . "waiting") (prompt . ,(or prompt "rm -rf build"))))

(defun t3-shell-prompt-test--key (key)
  "Run the command KEY is bound to at point."
  (let ((command (key-binding (kbd key) t)))
    (setq last-command-event (aref (kbd key) (1- (length (kbd key)))))
    (cl-letf (((symbol-function 'this-command-keys) (lambda () (kbd key))))
      (call-interactively command))))

;;;; Point and display

;; A letter typed for the prompt must not reach a card that arrived between two keystrokes.
(ert-deftest t3-shell-prompt-request-moves-point-only-when-idle ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--items session (t3-shell-prompt-test--approval "r1"))
    (let (idle messages)
      (cl-letf (((symbol-function 'current-idle-time) (lambda () idle))
                ((symbol-function 'message)
                 (lambda (format &rest args) (when format (push (apply #'format format args) messages)))))
        (dolist (busy (list nil '(0 1 0 0)))
          (setq idle busy messages nil)
          (goto-char (point-max))
          (t3-shell--emit "permission-request" session)
          (should (= (point) (point-max)))
          (should (string-search "C-c C-a" (car messages))))
        ;; The hint names the key in force.
        (let ((t3-shell-mode-map (copy-keymap t3-shell-mode-map)))
          (use-local-map t3-shell-mode-map)
          (keymap-set t3-shell-mode-map "C-c C-a" nil)
          (keymap-set t3-shell-mode-map "<f9>" #'t3-shell-jump-to-request)
          (t3-shell--emit "permission-request" session)
          (should (string-search "<f9>" (car messages))))
        (setq idle '(0 3 0 0) messages nil)
        (t3-shell--emit "permission-request" session)
        (should (equal "r1" (get-text-property (point) 't3-shell-request)))
        (should-not messages)))))

;; Redisplay draws the cursor after an after-string unless a character in it says where.
(ert-deftest t3-shell-prompt-busy-hint-keeps-the-cursor-at-the-input ()
  (t3-shell-prompt-test--with-shell
    (setf (t3-shell-session-status session) 'working)
    (t3-shell-rerender)
    (let ((hint (overlay-get t3-shell--busy-hint 'after-string)))
      (should (get-text-property 0 'cursor hint))
      ;; `cursor' on a newline has no effect.
      (should (eq ?\s (aref hint 0))))))

(ert-deftest t3-shell-prompt-line-start-is-the-input-start ()
  (t3-shell-prompt-test--with-shell
    ;; As typing does: text takes the sticky properties of what precedes it.
    (insert-and-inherit "hello")
    (t3-shell-prompt-test--key "C-a")
    (should (= (point) t3-shell--input-start))
    (kill-line)
    (insert-and-inherit "bye")
    (should (equal "bye" (t3-shell--input)))
    (should-not (text-properties-at t3-shell--input-start))))

(ert-deftest t3-shell-prompt-output-scrolls-without-recentering ()
  (t3-shell-prompt-test--with-shell
    (should (> scroll-conservatively 100))))

;; The thread you are in is in the header; only a child's card must say who asked.
(ert-deftest t3-shell-prompt-own-request-card-names-no-owner ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--items session (t3-shell-prompt-test--approval "r1"))
    (should (string-search "rm -rf build" (buffer-string)))
    (should-not (string-search "Responds in" (buffer-string)))
    (setf (alist-get 'lineage (alist-get 'thread (t3-shell-session-projection session)))
          '((relationshipToParent . "subagent") (parentThreadId . "t0")))
    (t3-shell-rerender)
    (should (string-search "Responds in: Unit @ " (buffer-string)))))

(ert-deftest t3-shell-prompt-deleted-thread-asks-and-waits-for-nothing ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--items session '((id . "c1") (type . "command_execution") (status . "running") (input . "make"))
                                 (t3-shell-prompt-test--approval "r1"))
    (setf (alist-get 'runs (t3-shell-session-projection session))
          '(((id . "run1") (status . "running") (startedAt . "2026-12-23T00:00:00Z"))
            ((id . "run2") (status . "queued") (userMessageId . "m2")))
          (alist-get 'messages (t3-shell-session-projection session)) '(((id . "m2") (text . "later"))))
    (t3-shell--set-status session 'blocked 'permission)
    (t3-shell-rerender)
    (should (string-match-p "Allow (y)\\(.\\|\n\\)*later\\(.\\|\n\\)*Working for" (buffer-string)))
    (t3-shell--on-event env '((event . "thread-deleted") (threadId . "t1")))
    (t3-shell-rerender)
    (should (string-search "rm -rf build" (buffer-string)))
    (should (string-search "This T3 thread was deleted." (buffer-string)))
    (should-not (string-match-p "Allow (y)\\|later\\|Working\\|◔" (buffer-string)))
    (should (string-search "⏹ Command" (buffer-string)))
    (should-not (string-search "needs you" (t3-shell--header-line)))))

(ert-deftest t3-shell-prompt-settled-approval-stands-clear-of-the-next-prompt ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--items session (t3-shell-prompt-test--approval "r1")
                                 '((id . "u1") (type . "user_message") (text . "next")))
    (setf (alist-get 'runtimeRequests (t3-shell-session-projection session)) nil)
    (t3-shell-rerender)
    (should (string-match-p "Run command: rm -rf build\n\n.*next\n" (buffer-substring-no-properties (point-min) (point-max))))))

;;;; Prompt history

(ert-deftest t3-shell-prompt-history-keeps-the-draft-and-stops-at-both-ends ()
  (t3-shell-prompt-test--with-shell
    ;; A reopened thread: its prompts come from the server, those sent here from the ring.
    (t3-shell-prompt-test--items session '((id . "u1") (type . "user_message") (text . "first"))
                                 '((id . "u2") (type . "user_message") (text . "second")))
    (ring-insert t3-shell--input-ring "sent here")
    (let ((draft (concat "my " (propertize "@a.el" 't3-shell-mention "a.el"))))
      (t3-shell--set-input draft)
      (should-error (t3-shell-prompt-test--key "M-n") :type 'user-error)
      (should (equal "my @a.el" (t3-shell--input)))
      (dolist (prompt '("sent here" "second" "first"))
        (t3-shell-prompt-test--key "M-p")
        (should (equal prompt (t3-shell--input))))
      (should-error (t3-shell-prompt-test--key "M-p") :type 'user-error)
      (should (equal "first" (t3-shell--input)))
      (t3-shell-next-input 2)
      (should (equal "sent here" (t3-shell--input)))
      (t3-shell-prompt-test--key "M-n")
      (should (equal-including-properties draft (buffer-substring t3-shell--input-start (point-max)))))))

(ert-deftest t3-shell-prompt-history-draft-outlives-a-send-of-an-older-prompt ()
  (t3-shell-prompt-test--with-shell
    (ring-insert t3-shell--input-ring "again")
    (let ((kill-ring nil) (interprogram-cut-function nil))
      (t3-shell--set-input "half a thought")
      (t3-shell-prompt-test--key "M-p")
      (t3-shell-send-input)
      (should (equal "again" (alist-get 'text (cdar calls))))
      (should (equal '("half a thought") kill-ring)))))

;;;; Pickers

(defmacro t3-shell-prompt-test--choosing (answers &rest body)
  "Run BODY with each completion read answered from ANSWERS, in turn.
An answer is the text to return, or `default' for what RET would take."
  (declare (indent 1) (debug t))
  `(let ((answers ,answers))
     (cl-letf (((symbol-function 'completing-read)
                (lambda (_prompt _table &optional _pred _match _initial _history default &rest _)
                  (let ((answer (if answers (pop answers) (ert-fail "One question too many"))))
                    (if (eq answer 'default) (or default "") answer)))))
       ,@body)))

(defconst t3-shell-prompt-test--models
  '((models . (((label . "Opus") (instanceId . "claude") (model . "opus"))
               ((label . "Haiku") (instanceId . "claude") (model . "haiku"))))))

(ert-deftest t3-shell-prompt-answer-keeps-labels-whole-and-refuses-nothing ()
  (t3-shell-prompt-test--with-shell
    (let ((ask (lambda (multi)
                 (t3-shell-prompt-test--items
                  session `((id . "i1") (requestId . "q1") (type . "user_input_request")
                            (questions . (((id . "what") (question . "Add what?") (multiSelect . ,multi)
                                           (options . (((label . "Tests, docs") (value . "both"))
                                                       ((label . "Lint")) ((label . "Types"))))))))))))
      (funcall ask t)
      ;; RET at the second question takes its default: no more.
      (t3-shell-prompt-test--choosing (list "Tests, docs" "Types" 'default)
        (t3-shell-answer "q1"))
      (should (equal '((what . ["both" "Types"])) (alist-get 'answers (cdar calls))))
      ;; Nothing replies here; the first answer would be on its way for good.
      (setf (t3-shell-session-answering session) nil)
      (setq calls nil)
      (t3-shell-prompt-test--choosing (list 'default)
        (should-error (t3-shell-answer "q1") :type 'user-error))
      (funcall ask :false)
      (t3-shell-prompt-test--choosing (list 'default)
        (should-error (t3-shell-answer "q1") :type 'user-error))
      (should-not calls)
      ;; Your own answer is allowed, as in stock.
      (t3-shell-prompt-test--choosing (list "Something else")
        (t3-shell-answer "q1"))
      (should (equal '((what . "Something else")) (alist-get 'answers (cdar calls)))))))

;; A card with several questions is filled in on the card, in any order.
(defconst t3-shell-prompt-test--two-questions
  '((id . "i1") (requestId . "q1") (type . "user_input_request")
    (questions . (((id . "parts") (header . "Parts") (question . "Which parts?") (multiSelect . t)
                   (options . (((label . "Tests")) ((label . "Docs") (value . "docs")) ((label . "Lint")))))
                  ((id . "speed") (header . "Speed") (question . "How fast?")
                   (options . (((label . "Slow")) ((label . "Fast")))))))))

(defun t3-shell-prompt-test--pending-questions (session)
  "Show `t3-shell-prompt-test--two-questions' in SESSION, waiting."
  (setf (alist-get 'runtimeRequests (t3-shell-session-projection session))
        '(((id . "q1") (status . "pending") (kind . "user_input") (responseCapability . ((type . "live"))))))
  (setf (alist-get 'visibleTurnItems (t3-shell-session-projection session))
        `(((sourceItemId . "i1") (sourceThreadId . "t1") (item . ,t3-shell-prompt-test--two-questions))))
  (with-current-buffer (t3-shell-session-buffer session) (t3-shell-rerender)))

(ert-deftest t3-shell-prompt-numbers-fill-in-a-card-of-several-questions ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--pending-questions session)
    (t3-shell-jump-to-request)
    (should (looking-at-p "Tests"))
    (dolist (key '("1" "2" "3" "1")) (t3-shell-prompt-test--key key))
    (should-not calls)
    (let ((text (buffer-string)))
      (dolist (line '("1. ☐ Tests" "2. ☑ Docs" "3. ☑ Lint" "1. ○ Slow" "2. ○ Fast"))
        (should (string-search line text))))
    ;; On to the other question; its one answer leads to the button.
    (search-forward "Fast")
    (backward-char)
    (t3-shell-prompt-test--key "1")
    (should (string-search "1. ● Slow" (buffer-string)))
    (should (looking-at-p (regexp-quote "[ Answer (y) ]")))
    ;; An answer can still change, by its label too.
    (search-backward "Fast")
    (t3-shell-ui-press)
    (should (string-search "1. ○ Slow" (buffer-string)))
    (should (string-search "2. ● Fast" (buffer-string)))
    (t3-shell-prompt-test--choosing nil (t3-shell-prompt-test--key "y"))
    (should (equal '((parts . ["docs" "Lint"]) (speed . "Fast")) (alist-get 'answers (cdar calls))))))

(ert-deftest t3-shell-prompt-answer-asks-only-what-the-card-leaves-open ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--pending-questions session)
    (t3-shell-jump-to-request)
    ;; Away from the questions, a number answers the first one still open.
    (search-forward "[ Answer")
    (t3-shell-prompt-test--key "2")
    (t3-shell-prompt-test--key "1")
    (should (string-search "2. ☑ Docs" (buffer-string)))
    (should (string-search "1. ● Slow" (buffer-string)))
    (setf (t3-shell-session-picks session) '(("q1" ("speed" "Slow"))))
    (t3-shell-prompt-test--choosing (list "Tests" 'default) (t3-shell-answer "q1"))
    (should (equal '((parts . ["Tests"]) (speed . "Slow")) (alist-get 'answers (cdar calls))))))

(ert-deftest t3-shell-prompt-choosing-the-current-model-keeps-its-options ()
  (t3-shell-prompt-test--with-shell
    (setq t3-shell--launch-options t3-shell-prompt-test--models)
    (setf (alist-get 'modelSelection (alist-get 'thread (t3-shell-session-projection session)))
          '((instanceId . "claude") (model . "opus") (options . (((id . "effort") (value . "high"))))))
    (t3-shell-prompt-test--choosing (list 'default)
      (t3-shell-set-model))
    (should (equal [((id . "effort") (value . "high"))]
                   (alist-get 'options (alist-get 'modelSelection (cdar calls)))))
    (t3-shell-prompt-test--choosing (list "Haiku")
      (t3-shell-set-model))
    (should (equal '((instanceId . "claude") (model . "haiku")) (alist-get 'modelSelection (cdar calls))))))

;; Default completion returns "" for a bare RET even when it requires a match.
(ert-deftest t3-shell-prompt-pickers-refuse-an-empty-choice ()
  (t3-shell-prompt-test--with-shell
    (setq t3-shell--launch-options t3-shell-prompt-test--models
          t3-shell-compose--files (list (list :path "/tmp/a") (list :path "/tmp/b")))
    (setf (alist-get 'modelSelection (alist-get 'thread (t3-shell-session-projection session)))
          '((instanceId . "claude") (model . "gone")))
    (cl-letf (((symbol-function 't3-shell-env-peer-address) #'ignore)
              ((symbol-function 't3-shell-lifecycle-archived-rows) (lambda (&rest _) '(((id . "x") (title . "Old"))))))
      (dolist (command (list #'t3-shell-detach #'t3-shell-set-model
                             (lambda () (t3-shell-show-archived env))))
        (t3-shell-prompt-test--choosing (list "")
          (should-error (funcall command) :type 'user-error)))
      ;; This one asks once the list has arrived, so its refusal is a message.
      (let (messages)
        (cl-letf (((symbol-function 'run-at-time) (lambda (_time _repeat function &rest args) (apply function args)))
                  ((symbol-function 'message)
                   (lambda (format &rest args) (when format (push (apply #'format-message format args) messages))))
                  ((symbol-function 't3-shell-session-call)
                   (lambda (_session _method _params callback)
                     (funcall callback '(((threadId . "s1") (title . "Side"))) nil))))
          (t3-shell-prompt-test--choosing (list "")
            (t3-shell-side-chats)))
        (should (equal '("Nothing chosen") messages))))
    (should (= 2 (length t3-shell-compose--files)))
    (should-not calls)
    (should (equal (list shell) (t3-shell-buffers)))))

;; A picker opens when its list arrives, by when the user may be elsewhere.
(ert-deftest t3-shell-prompt-late-picker-reports-and-does-not-interrupt ()
  (t3-shell-prompt-test--with-shell
    (let (reply messages)
      (cl-letf (((symbol-function 't3-shell-request) (lambda (_env _method _params callback) (setq reply callback)))
                ((symbol-function 'run-at-time) (lambda (_time _repeat function &rest args) (apply function args)))
                ((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "A picker opened")))
                ((symbol-function 'message)
                 (lambda (format &rest args) (when format (push (apply #'format-message format args) messages)))))
        (t3-shell-set-effort)
        (funcall reply t3-shell-prompt-test--models nil)
        (should (equal '("This model has no reasoning setting") messages))
        ;; From another buffer it only says that the list is there.
        (setq t3-shell--launch-options nil messages nil)
        (let ((this-command 't3-shell-set-model)) (t3-shell-set-model))
        (with-temp-buffer
          (switch-to-buffer (current-buffer))
          (funcall reply t3-shell-prompt-test--models nil)
          (switch-to-buffer shell))
        (should t3-shell--launch-options)
        (should (string-search "C-c C-v" (car messages)))))))

;; What the side chat's header shows is what it runs with.
(ert-deftest t3-shell-prompt-side-chat-runs-with-the-settings-it-shows ()
  (t3-shell-prompt-test--with-shell
    (setf (alist-get 'thread (t3-shell-session-projection session))
          '((id . "t1") (runtimeMode . "full-access") (interactionMode . "default")
            (modelSelection . ((instanceId . "claude") (model . "opus") (options . (((id . "effort") (value . "high"))))))))
    (cl-letf (((symbol-function 't3-shell--display-buffer) #'switch-to-buffer))
      (t3-shell-side-chat))
    (let ((draft (t3-shell-buffer-session (current-buffer))) (first t))
      (unwind-protect
          (progn
            (should (equal '("claude" "opus") (mapcar #'cdr (seq-take (car (t3-shell--settings draft)) 2))))
            (dolist (expected '((nil nil nil) ("haiku" "approval-required" "plan")))
              (unless first
                (setf (t3-shell-session-draft draft)
                      (thread-first (t3-shell-session-draft draft)
                                    (plist-put :model-selection '((instanceId . "claude") (model . "haiku")))
                                    (plist-put :runtime-mode "approval-required")
                                    (plist-put :interaction-mode "plan"))))
              (setq first nil)
              (t3-shell-lifecycle-launch-side-chat draft '(:text "why?") #'ignore)
              (let ((params (cdar calls)))
                (should (equal "side-chat-create" (caar calls)))
                (should (equal "t1" (alist-get 'threadId params)))
                (should (equal expected (list (alist-get 'model (alist-get 'modelSelection params))
                                              (alist-get 'runtimeMode params) (alist-get 'interactionMode params)))))))
        (kill-buffer (t3-shell-session-buffer draft))))))

;;;; Keys

(ert-deftest t3-shell-prompt-transcript-keys-move-and-quote ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--items session '((id . "a") (type . "assistant_message") (text . "First answer"))
                                 '((id . "b") (type . "assistant_message") (text . "Second answer")))
    (goto-char (point-min))
    (dolist (step '(("n" . "Second") ("p" . "First") ("TAB" . "Second") ("S-TAB" . "First")))
      (t3-shell-prompt-test--key (car step))
      (should (looking-at-p (concat ".*" (cdr step)))))
    (should (eq 't3-shell-ui-previous-item (key-binding (kbd "<backtab>"))))
    (let (did)
      (cl-letf (((symbol-function 't3-shell-links-quote) (lambda (&rest _) (interactive "r") (setq did 'quote)))
                ((symbol-function 't3-shell-links-reply) (lambda (&rest _) (interactive) (setq did 'reply))))
        (t3-shell-prompt-test--key "r")
        (should (eq did 'reply))
        (let ((transient-mark-mode t) (mark-even-if-inactive nil))
          (push-mark (+ (point) 3) t t)
          (t3-shell-prompt-test--key "r"))
        (should (eq did 'quote))))
    ;; In the prompt they are letters, and TAB completes only where a completion starts.
    (goto-char (point-max))
    (deactivate-mark)
    (dolist (key '("n" "p" "r")) (t3-shell-prompt-test--key key))
    (should (equal "npr" (t3-shell--input)))
    (should-not (memq (key-binding (kbd "TAB")) '(t3-shell-ui-next-item completion-at-point)))
    (insert " @src")
    (should (eq 'completion-at-point (key-binding (kbd "TAB"))))))

;; Moving on with n must not reject the request that n has just reached.
(ert-deftest t3-shell-prompt-n-n-does-not-reject-a-request ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--items session (t3-shell-prompt-test--approval "r1"))
    (goto-char (point-min))
    (setq calls nil)
    (let ((last-command 't3-shell-ui-next-item))
      (while (not (get-text-property (point) 't3-shell-request)) (t3-shell-ui-next-item))
      (should-error (t3-shell-prompt-test--key "n") :type 'user-error)
      (should-not calls))
    (let ((last-command 't3-shell-ui-next-item))
      (cl-letf (((symbol-function 'this-command-keys) (lambda () "n")))
        (should-error (t3-shell-ui-child-respond env "child" "r2" "decline") :type 'user-error)))
    (let ((last-command 'ignore)) (t3-shell-prompt-test--key "n"))
    (should (equal "decline" (alist-get 'decision (cdar calls))))))

(ert-deftest t3-shell-prompt-secret-and-link-cards-take-y-and-n ()
  (t3-shell-prompt-test--with-shell
    (let ((last-command 'ignore) did)
      (cl-letf (((symbol-function 't3-shell-answer-secret-request) (lambda (id) (push (list 'save id) did)))
                ((symbol-function 't3-shell-decline-secret-request) (lambda (id) (push (list 'no id) did)))
                ((symbol-function 't3-shell-answer-link-request) (lambda (id) (push (list 'link id) did)))
                ((symbol-function 't3-shell-decline-link-request) (lambda (id) (push (list 'no id) did))))
        (dolist (case '((((id . "s") (type . "secret_request") (label . "Tok") (secretStatus . "pending"))
                         "Save securely (y)" save)
                        (((id . "l") (type . "link_request") (linkStatus . "pending")) "Choose machine… (y)" link)))
          (setq did nil)
          (t3-shell-prompt-test--items session (car case))
          (goto-char (point-min))
          (search-forward (nth 1 case))
          (dolist (key '("y" "n")) (t3-shell-prompt-test--key key))
          (should (equal `((no ,(alist-get 'id (car case))) (,(nth 2 case) ,(alist-get 'id (car case)))) did)))))))

(ert-deftest t3-shell-prompt-yank-takes-an-image-only-without-text ()
  (t3-shell-prompt-test--with-shell
    (let (text (image t) pasted)
      (cl-letf (((symbol-function 'display-graphic-p) #'always)
                ((symbol-function 'gui-get-selection) (lambda (_type data-type) (and (eq data-type 'STRING) text)))
                ((symbol-function 't3-shell-paste-image)
                 (lambda () (if image (setq pasted (1+ (or pasted 0))) (user-error "No image on the clipboard")))))
        (kill-new "words")
        (t3-shell-prompt-test--key "C-y")
        (should (equal 1 pasted))
        (should (equal "" (t3-shell--input)))
        ;; A spreadsheet puts both on the clipboard; its text is meant.
        (setq text "words")
        (t3-shell-prompt-test--key "C-y")
        (should (equal "words" (t3-shell--input)))
        (setq text nil image nil)
        (t3-shell-prompt-test--key "C-y")
        (should (equal "wordswords" (t3-shell--input)))
        (should (equal 1 pasted))))))

;;;; Visiting

(ert-deftest t3-shell-prompt-visits-only-in-a-focused-frame ()
  (t3-shell-prompt-test--with-shell
    (let ((focus nil))
      (puthash "t1" (list (cons 'id "t1") (cons 'unread t)) (t3-shell-rows env))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&optional _frame) focus)))
        (t3-shell--maybe-visit)
        (should-not calls)
        (should (eq t (alist-get 'unread (t3-shell-session-row session))))
        ;; Coming back to Emacs is the visit.  A terminal that cannot tell counts as focused.
        (setq focus 'unknown)
        (funcall after-focus-change-function)
        (should (equal "visit" (alist-get 'action (cdar calls))))))))

;;;; Mentions

(ert-deftest t3-shell-prompt-mention-survives-text-typed-after-it ()
  (t3-shell-prompt-test--with-shell
    (cl-letf (((symbol-function 't3-shell-request-sync)
               (lambda (&rest _) '((cwd . "/w") (paths . ("src/a.el"))))))
      (insert "@src/a.el")
      (t3-shell-compose--search-files session "src/a.el")
      (t3-shell-compose--mark-mention session t3-shell--input-start "src/a.el")
      (delete-char -1)
      (insert-and-inherit ", please")
      (should (equal '("/w" "src/a.el") (t3-shell-compose-mentions)))
      (should-not (get-text-property (1- (point)) 'face)))))

(ert-deftest t3-shell-prompt-file-search-forgets-old-answers ()
  (t3-shell-prompt-test--with-shell
    (let ((files nil) (asked 0) (now 1000.0))
      (cl-letf (((symbol-function 't3-shell-request-sync)
                 (lambda (&rest _) (cl-incf asked) `((cwd . "/w") (paths . ,files))))
                ((symbol-function 'float-time) (lambda (&rest _) now)))
        (should-not (nth 1 (t3-shell-compose--search-files session "new")))
        (t3-shell-compose--search-files session "new")
        (should (= 1 asked))
        ;; Meanwhile the agent creates the file.
        (setq files '("new.ts") now 1016.0)
        (should (equal '("new.ts") (nth 1 (t3-shell-compose--search-files session "new"))))))))

(ert-deftest t3-shell-prompt-names-the-key-of-the-next-request ()
  (t3-shell-prompt-test--with-shell
    (t3-shell-prompt-test--items session (t3-shell-prompt-test--approval "r1") (t3-shell-prompt-test--approval "r2"))
    (let (messages)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env _method _params callback &rest _) (funcall callback nil nil)))
                ((symbol-function 'message)
                 (lambda (format &rest args) (when format (push (apply #'format-message format args) messages)))))
        (t3-shell-respond "r2" "accept")
        (should (= (point) (point-max)))
        (should (string-search "C-c C-a" (car messages)))
        (t3-shell-prompt-test--items session (t3-shell-prompt-test--approval "r1"))
        (setq messages nil)
        (t3-shell-respond "r1" "accept")
        (should-not messages)))))

;;;; Header, hints and help

(ert-deftest t3-shell-prompt-context-near-its-limit-stays-in-a-narrow-header ()
  (t3-shell-prompt-test--with-shell
    (pcase-dolist (`(,percent ,face) '((41 nil) (80 nil) (86 warning) (97 error)))
      (setf (alist-get 'contextWindow (t3-shell-session-projection session))
            `((usedTokens . 1) (maxTokens . 2) (usedPercentage . ,percent)))
      (let* ((label (format "Context %d%%" percent)) (wide (t3-shell--header-line 300)) (narrow (t3-shell--header-line 40))
             (at (string-search label wide)))
        (should at)
        (should-not (string-search label wide (1+ at)))
        (should (eq face (get-text-property at 'face wide)))
        (should (eq (and face t) (and (string-search label narrow) t)))))
    (let ((t3-shell-header-segments '(model)))
      (should-not (string-search "Context" (t3-shell--header-line 300))))))

(ert-deftest t3-shell-prompt-new-shell-names-the-actions-key ()
  (t3-shell-prompt-test--with-shell
    (let ((draft (t3-shell-new env "p1")))
      (unwind-protect
          (with-current-buffer draft
            (should (string-search "C-c . lists what you can do" (buffer-string)))
            ;; The key in force, not a fixed one.
            (let ((map (make-sparse-keymap)))
              (set-keymap-parent map t3-shell-mode-map)
              (keymap-set map "C-c ." #'ignore)
              (keymap-set map "<f8>" #'t3-shell-actions)
              (use-local-map map)
              (t3-shell-rerender)
              (should (string-search "<f8> lists what you can do" (buffer-string)))))
        (kill-buffer draft)))))

;;;; Toggle

(ert-deftest t3-shell-prompt-toggle-shows-and-buries-the-project-shell ()
  (t3-shell-prompt-test--with-shell
    (let* ((root (file-name-as-directory (make-temp-file "t3-toggle-" t)))
           (t3-shell--projects (make-hash-table :test #'equal))
           (t3-shell--environments (make-hash-table :test #'equal))
           (other (progn (puthash "unit" `(((id . "p1") (title . "one") (workspaceRoot . ,root))
                                           ((id . "p2") (title . "two") (workspaceRoot . "/nowhere")))
                                  t3-shell--projects)
                         (puthash "unit" env t3-shell--environments)
                         (t3-shell-new env "p2")))
           started)
      (setf (alist-get 'projectId (alist-get 'thread (t3-shell-session-projection session))) "p1")
      (unwind-protect
          (with-temp-buffer
            (setq default-directory root)
            (switch-to-buffer (current-buffer))
            (delete-other-windows)
            (let ((work (current-buffer)))
              (cl-letf (((symbol-function 't3-shell) (lambda (&rest _) (interactive) (setq started t))))
                ;; OTHER was used last, but belongs to another project.
                (switch-to-buffer other)
                (switch-to-buffer work)
                (t3-shell-toggle)
                (should (eq shell (window-buffer (selected-window))))
                (t3-shell-toggle)
                (should (eq work (window-buffer (selected-window))))
                ;; It hides a shell shown in another window too, and leaves this one selected.
                (display-buffer shell '(display-buffer-pop-up-window))
                (t3-shell-toggle)
                (should-not (get-buffer-window shell))
                (should (eq work (window-buffer (selected-window))))
                (should-not started)
                (kill-buffer shell)
                (t3-shell-toggle)
                (should started))))
        (kill-buffer other)
        (delete-directory root t)))))

(provide 't3-shell-prompt-unit)
;;; t3-shell-prompt-unit.el ends here
