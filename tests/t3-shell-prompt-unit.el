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
    (call-interactively command)))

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
                             (lambda () (t3-shell-show-archived env))
                             (lambda ()
                               (cl-letf (((symbol-function 'run-at-time) (lambda (_time _repeat function &rest args)
                                                                           (apply function args)))
                                         ((symbol-function 't3-shell-session-call)
                                          (lambda (_session _method _params callback)
                                            (funcall callback '(((threadId . "s1") (title . "Side"))) nil))))
                                 (t3-shell-side-chats)))))
        (t3-shell-prompt-test--choosing (list "")
          (should-error (funcall command) :type 'user-error))))
    (should (= 2 (length t3-shell-compose--files)))
    (should-not calls)
    (should (equal (list shell) (t3-shell-buffers)))))

(provide 't3-shell-prompt-unit)
;;; t3-shell-prompt-unit.el ends here
