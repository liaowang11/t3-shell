;;; t3-shell-approval-text-unit.el --- What an approval card tells -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)

(defun t3-shell-approval-test--item (&rest fields)
  `((id . "a") (requestId . "r") (type . "approval_request") (requestKind . "command") (status . "pending") ,@fields))

(defun t3-shell-approval-test--card (item)
  (substring-no-properties (t3-shell-ui-approval-block item '((id . "r")))))

(defun t3-shell-approval-test--row (item)
  (string-trim (substring-no-properties (t3-shell-ui-approval-block item nil))))

(defun t3-shell-approval-test--has (text &rest parts)
  "Check that TEXT has PARTS, in that order."
  (let ((start 0))
    (dolist (part parts)
      (let ((at (string-search part text start)))
        (should (equal (list part (and at t)) (list part t)))
        (setq start (+ at (length part)))))))

;; Pi sends a tool's arguments as JSON.
(ert-deftest t3-shell-approval-shows-json-arguments-as-text ()
  (let ((card (t3-shell-approval-test--card
               (t3-shell-approval-test--item
                '(title . "Allow bash?")
                '(prompt . "{\n  \"command\": \"printf 'a\\\\n' \\\"x\\\"\\nls\",\n  \"timeout\": 10\n}")))))
    (t3-shell-approval-test--has card "Run command:" "printf 'a\\n' \"x\"" "ls" "timeout: 10")
    (should-not (string-search "{" card))
    (should-not (string-search "command\"" card)))
  (let ((card (t3-shell-approval-test--card
               `((requestKind . "file-change")
                 ,@(t3-shell-approval-test--item
                    '(title . "Allow edit?")
                    '(prompt . "{\"path\":\"notes.txt\",\"edits\":[{\"oldText\":\"alpha\\nbeta\",\"newText\":\"\"}],\"force\":false,\"note\":null,\"tags\":[]}"))))))
    (t3-shell-approval-test--has card "Change files:" "notes.txt" "edits:" "- oldText:" "alpha" "beta" "newText: \"\"" "force: false" "tags: []")
    ;; Nothing the agent sent is left out without a word.
    (t3-shell-approval-test--has card "note: null")))

(ert-deftest t3-shell-approval-shows-other-text-as-it-is ()
  (dolist (text '("ls {a,b}" "{ echo hi; }" "{\"command\": \"cut\n... 90 more characters not shown (sha256 ab)" "[1, 2]" "{}"))
    (t3-shell-approval-test--has (t3-shell-approval-test--card (t3-shell-approval-test--item `(prompt . ,text)))
                                 (car (split-string text "\n")))))

;; A tool that is no shell does not run a command, and its name matters.
(ert-deftest t3-shell-approval-names-the-tool ()
  (pcase-dolist (`(,title ,prompt ,heading)
                 '(("Allow mcp__linear__delete_issue?" "{\"id\":\"L-1\"}" "Use mcp__linear__delete_issue:")
                   ("webfetch" "https://example.com" "Use webfetch:")
                   ("Clear the cache?" "This removes 3 files." "Clear the cache?")
                   ("bash" "ls" "Run command:") (nil "ls" "Run command:") ("ls" "ls" "Run command:")))
    (let ((card (t3-shell-approval-test--card (t3-shell-approval-test--item `(title . ,title) `(prompt . ,prompt)))))
      (t3-shell-approval-test--has card heading))))

;; Pi, OpenCode and Muse finish the request in the same way for a yes and a no.
(ert-deftest t3-shell-approval-row-claims-no-unknown-decision ()
  (let ((item (lambda (status driver) `((status . ,status) (nativeItemRef . ((driver . ,driver)))
                                        ,@(t3-shell-approval-test--item '(title . "Allow bash?") '(prompt . "{\"command\":\"make\",\"timeout\":1}"))))))
    (should (equal "✓ Allowed · Run command: make" (t3-shell-approval-test--row (funcall item "completed" "claudeAgent"))))
    (should (equal "✗ Not allowed · Run command: make" (t3-shell-approval-test--row (funcall item "cancelled" "pi"))))
    (dolist (driver '("pi" "opencode" "muse"))
      (should (equal "• Answered · Run command: make" (t3-shell-approval-test--row (funcall item "completed" driver)))))
    ;; OpenCode 2 lists its choices and closes a refused request as cancelled; Muse only lists them.
    (pcase-dolist (`(,driver ,shown) '(("opencode" "✓ Allowed · Run command: make") ("muse" "• Answered · Run command: make")))
      (should (equal shown (t3-shell-approval-test--row (append '((options ((decision . "accept") (label . "Approve"))))
                                                                (funcall item "completed" driver))))))))

;; OpenCode asks for the parts of `a; b' on separate lines; a script has many.
(ert-deftest t3-shell-one-line-row-marks-the-lines-it-leaves-out ()
  (should (equal "✓ Allowed · Run command: sleep 12 …"
                 (t3-shell-approval-test--row `((status . "completed") (nativeItemRef . ((driver . "claudeAgent")))
                                                ,@(t3-shell-approval-test--item '(title . "shell") '(prompt . "sleep 12\necho woke"))))))
  (pcase-dolist (`(,text ,limit ,shown) '(("ls\n" nil "ls") ("ls" nil "ls") ("a\n\nb" nil "a …") ("" nil "") (nil nil "")
                                          ("abcdefgh\nb" 5 "abcd…") ("abcde\nb" 5 "abcde …")))
    (should (equal shown (t3-shell-ui--first-line text limit)))))

;; Codex runs everything as /path/to/zsh -lc '...'.
(ert-deftest t3-shell-command-shows-without-its-shell ()
  (pcase-dolist (`(,sent ,shown)
                 '(("/etc/profiles/bin/zsh -lc 'mkfifo a'" "mkfifo a")
                   ("bash -c \"echo \\\"hi\\\" \\$HOME\"" "echo \"hi\" $HOME")
                   ("/bin/zsh -lc 'git status\nsed -n '\"'1,20p' a.el\"" "git status\nsed -n '1,20p' a.el")
                   ("sh -e -c ls\\ -l" "ls -l")
                   ;; What the script is cannot be told, or there is more than the script.
                   ("zsh -lc 'echo it's'" nil) ("zsh -lc \"echo" nil) ("bash -c 'ls' extra" nil) ("bash -c 'ls'; rm -r x" nil)
                   ("bash -o pipefail -c 'ls'" nil) ("bash -c ''" nil) ("bash run.sh" nil) ("mybash -c 'ls'" nil) ("ls -c 'a'" nil) ("bash -c $x" nil)))
    (should (equal (or shown sent) (t3-shell-ui-command-text sent))))
  ;; A long script does not exhaust the regexp matcher.
  (let ((script (apply #'concat (make-list 40000 "a\\\"b "))))
    (should (equal (string-replace "\\" "" (string-trim script)) (t3-shell-ui-command-text (format "bash -c \"%s\"" script)))))
  (let ((text (make-string 400000 ?x))) (should (equal text (t3-shell-ui-command-text text))))
  (let* ((sent "/etc/profiles/bin/zsh -lc 'mkfifo a'")
         (item (lambda (status prompt) `((status . ,status) (nativeItemRef . ((driver . "codex")))
                                         ,@(t3-shell-approval-test--item '(title . nil) `(prompt . ,prompt)))))
         (label (t3-shell-ui-tool-label `((type . "command_execution") (input . ,sent)))))
    (should (equal "mkfifo a" (nth 1 label)))
    (should (string-prefix-p "$ mkfifo a\n" (nth 3 label)))
    (should (equal "✓ Allowed · Run command: mkfifo a"
                   (t3-shell-approval-test--row (funcall item "completed" (concat sent "\ncwd /p")))))
    (should (equal "✗ Not allowed · Run command: mkfifo a …"
                   (t3-shell-approval-test--row (funcall item "cancelled" (concat sent "\ncwd /p\nnetwork https example.com")))))
    ;; Before the answer everything shows as it was sent: /tmp/evil/bash is no bash.
    (t3-shell-approval-test--has (t3-shell-approval-test--card (funcall item "pending" (concat sent "\ncwd /p"))) sent "cwd /p")))

(ert-deftest t3-shell-approval-explains-itself-as-t3-does ()
  (let ((card (t3-shell-approval-test--card
               (t3-shell-approval-test--item '(prompt . "rm -rf $X") '(appName . "Linear") '(fullAccessOverride . "provider_check")
                                             '(options . (((decision . "accept") (label . "Approve"))
                                                          ((decision . "acceptForSession") (label . "This session") (warning . "It can delete files."))))))))
    (t3-shell-approval-test--has card "rm -rf $X" "Linear" "safety checks of its own" "This session: It can delete files."))
  (t3-shell-approval-test--has
   (t3-shell-approval-test--card (t3-shell-approval-test--item '(prompt . "ls") '(fullAccessOverride . "ask_rule"))) "ask rule")
  (let ((card (t3-shell-approval-test--card
               (t3-shell-approval-test--item '(prompt . "Run the hooks of this repository?")
                                             '(pushHooks . ((branch . "main") (files . (".husky/pre-push"))
                                                            (commands . (((name . "lint") (command . "npm run lint"))))))))))
    (t3-shell-approval-test--has card "Run this repository's push hooks?" "Branch: main" "Hook file: .husky/pre-push"
                                 "Configured hook: lint  npm run lint"))
  (t3-shell-approval-test--has
   (t3-shell-approval-test--card `((requestKind . "permission") ,@(t3-shell-approval-test--item '(prompt . "Use the camera"))))
   "Allow an app permission:" "Use the camera"))

;; "!" may not give a lasting permission when a button beside it says this session.
(ert-deftest t3-shell-approval-keys-are-each-one-answer ()
  (let* ((options (lambda (&rest decisions)
                    `(options . ,(mapcar (lambda (d) `((decision . ,d) (label . ,d))) decisions))))
         (card (lambda (options)
                 (t3-shell-ui-approval-block (t3-shell-approval-test--item '(prompt . "ls") options) '((id . "r")))))
         (press (lambda (card key)
                  (let (answer)
                    (cl-letf (((symbol-function 't3-shell-respond) (lambda (_ decision) (setq answer decision))))
                      (call-interactively (lookup-key (get-text-property 0 'keymap card) key)))
                    answer))))
    (let ((both (funcall card (funcall options "acceptForSession" "acceptAlways" "accept"))))
      (t3-shell-approval-test--has both "acceptForSession (!)" "acceptAlways (+)")
      (should (equal "acceptForSession" (funcall press both "!")))
      (should (equal "acceptAlways" (funcall press both "+"))))
    (let ((one (funcall card (funcall options "acceptAlways" "accept"))))
      (t3-shell-approval-test--has one "acceptAlways (!)")
      (should (equal "acceptAlways" (funcall press one "!"))))))

;; A character that draws as nothing, or turns text around, can hide what runs.
(ert-deftest t3-shell-approval-names-characters-a-screen-hides ()
  (let ((card (t3-shell-approval-test--card
               (t3-shell-approval-test--item `(prompt . ,(concat "echo \u202Egnp.exe\u200B \e[2J a\rb\tc 👩\u200D💻 ❤\uFE0F 1\uFE0F\u20E3"))))))
    (t3-shell-approval-test--has card "echo <U+202E>gnp.exe<U+200B> <\\e>[2J a<\\r>b" "c 👩\u200D💻 ❤\uFE0F 1\uFE0F\u20E3")))

;; The view has the arguments as sent too, and each answer the card has.
(ert-deftest t3-shell-approval-view-has-everything ()
  (let* ((sent "{\n  \"command\": \"ls\\npwd\",\n  \"timeout\": 10\n}")
         (item (t3-shell-approval-test--item
                `(prompt . ,sent)
                '(options . (((decision . "acceptForSession") (label . "Session")) ((decision . "acceptAlways") (label . "For good"))))))
         (env (t3-shell-env--make :url "https://one" :id "e"))
         (session (t3-shell-make-session env "th"))
         answered view)
    (setf (t3-shell-session-projection session)
          `((thread . ((id . "th") (title . "T"))) (runtimeRequests . (((id . "r") (status . "pending"))))
            (visibleTurnItems . (((sourceItemId . "a") (item . ,item))))))
    (let ((shell (t3-shell--session-buffer session)))
      (save-window-excursion
        (unwind-protect
            (cl-letf (((symbol-function 't3-shell-session-call)
                       (lambda (_session _method params &rest _) (setq answered (alist-get 'decision params)))))
              (switch-to-buffer shell)
              (setq view (window-buffer (t3-shell-view-request "r")))
              (set-buffer view)
              (should (looking-at-p "ls\npwd\ntimeout: 10\n"))
              (t3-shell-approval-test--has (buffer-string) "Run command:\nls\npwd" "As the agent sent it:" sent)
              (should (equal " ! Session   + For good   q Close" (substring-no-properties (t3-shell-requests--view-header))))
              (call-interactively (key-binding "+"))
              (should (equal "acceptAlways" answered)))
          (when (buffer-live-p view) (kill-buffer view))
          (kill-buffer shell))))))

;; Nothing can take an answer once the agent's process is gone.
(ert-deftest t3-shell-approval-without-its-process-offers-no-answer ()
  (let* ((item (t3-shell-approval-test--item '(prompt . "ls")))
         (card (t3-shell-ui-approval-block item '((id . "r") (responseCapability . ((type . "not_resumable"))))))
         (text (substring-no-properties card)))
    (t3-shell-approval-test--has text "ls" "View (v)" "Provider process is gone. Interrupt or restart the run to respond.")
    (should-not (string-search "Allow" text))
    (should-not (string-search "Reject" text))
    (should-not (string-search "at the prompt" text))
    (should-not (lookup-key (get-text-property 0 'keymap card) "y"))
    (should (equal '(view) (mapcar #'car (get-text-property 0 't3-shell-request-actions card))))
    ;; A live request still takes one.
    (t3-shell-approval-test--has
     (t3-shell-ui-approval-block item '((id . "r") (responseCapability . ((type . "live"))))) "Allow" "Reject")))

(provide 't3-shell-approval-text-unit)
;;; t3-shell-approval-text-unit.el ends here
