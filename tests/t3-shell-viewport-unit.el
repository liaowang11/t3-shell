;;; t3-shell-viewport-unit.el --- Unit tests for the T3 Shell viewport -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-viewport-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)

(defvar t3-viewport-unit--requests nil "Helper requests made during a test: (METHOD . PARAMS), oldest first.")

(defun t3-viewport-unit--items (&rest turns)
  "Items for TURNS: each (N PROMPT REPLY &optional TOOLS) gives a prompt, tool items and a reply."
  (cl-loop for (n prompt reply tools) in turns
           append (append (list `((id . ,(format "u%d" n)) (type . "user_message") (text . ,prompt) (status . "completed")))
                          tools
                          (list `((id . ,(format "a%d" n)) (type . "assistant_message") (text . ,reply) (status . "completed"))))))

(defun t3-viewport-unit--project (session items &optional history)
  "Give SESSION a projection of ITEMS and HISTORY, and announce it as the session layer does."
  (setf (t3-shell-session-projection session)
        `((thread . ((id . "t1") (title . "Viewport unit")))
          (visibleTurnItems . ,(cl-loop for item in items for n from 0
                                        collect `((sourceItemId . ,(format "s%d" n)) (item . ,item)))))
        (t3-shell-session-history session) history)
  (t3-shell--emit "projection" session))

(defmacro t3-viewport-unit--with-shell (spec &rest body)
  "Run BODY with (SESSION SHELL) bound to a connected session of ITEMS (SPEC = (SESSION SHELL ITEMS HISTORY))."
  (declare (indent 1))
  (pcase-let ((`(,session ,shell ,items ,history) spec))
    `(let* ((env (t3-shell-env--make :url "viewport-unit" :state 'connected))
            (,session (t3-shell-make-session env "t1"))
            (t3-viewport-unit--requests nil)
            (,shell nil))
       (cl-letf (((symbol-function 't3-shell-request)
                  (lambda (_env method params &optional callback _timeout)
                    (setq t3-viewport-unit--requests (append t3-viewport-unit--requests (list (cons method params))))
                    (when callback (funcall callback nil nil)))))
         (t3-viewport-unit--project ,session ,items ,history)
         (setq ,shell (t3-shell--session-buffer ,session))
         (unwind-protect (progn ,@body)
           (when-let* ((viewport (t3-shell-viewport-buffer ,shell t))) (kill-buffer viewport))
           (kill-buffer ,shell))))))

(defun t3-viewport-unit--shows (buffer text)
  (with-current-buffer buffer (save-excursion (goto-char (point-min)) (search-forward text nil t))))

(ert-deftest t3-shell-viewport-completed-work-fold ()
  (require 't3-shell-consult)
  (t3-viewport-unit--with-shell
      (session shell '(((id . "u") (type . "user_message") (text . "push"))
                       ((id . "c") (type . "command_execution") (input . "git push") (output . "pushed") (status . "completed") (runId . "r"))
                       ((id . "m") (type . "assistant_message") (text . "progress") (runId . "r"))
                       ((id . "l") (type . "todo_list") (steps . [((text . "task") (status . "completed"))]) (runId . "r"))
                       ((id . "q") (type . "approval_request") (requestId . "q") (runId . "r"))
                       ((id . "a") (type . "assistant_message") (text . "finished") (runId . "r"))))
    (setf (alist-get 'runs (t3-shell-session-projection session))
          (list (list '(id . "r") (cons 'status "completed")
                      '(startedAt . "2026-12-01T00:00:00Z") '(completedAt . "2026-12-01T00:00:09Z"))))
    (with-current-buffer shell
      (t3-shell-rerender)
      (should-not (t3-viewport-unit--shows shell "progress"))
      (t3-shell-reveal-message shell "m")
      (should (t3-viewport-unit--shows shell "progress")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (should (t3-viewport-unit--shows viewport "Worked for 9s"))
        (should (t3-viewport-unit--shows viewport "finished"))
        (should (t3-shell-viewport--block-start "q"))
        (should-not (t3-viewport-unit--shows viewport "progress"))
        (should-not (t3-viewport-unit--shows viewport "Plan"))
        (should-not (t3-viewport-unit--shows viewport "Command"))
        (let* ((hit (seq-find (lambda (r) (string-search "pushed" (plist-get r :line)))
                              (t3-shell-consult--records viewport)))
               (undo (t3-shell-consult--show hit)))
          (should (looking-at-p "pushed"))
          (funcall undo)
          (should-not (t3-viewport-unit--shows viewport "Command")))
        (goto-char (point-min))
        (search-forward "Worked")
        (t3-shell-viewport-toggle-fold)
        (search-forward "Command")
        (t3-shell-viewport-toggle-fold)
        (t3-shell-viewport-refresh)
        (should (t3-viewport-unit--shows viewport "pushed"))
        (should (t3-viewport-unit--shows viewport "progress"))
        (should (t3-viewport-unit--shows viewport "Plan"))
        (goto-char (point-min))
        (search-forward "Worked")
        (t3-shell-viewport-toggle-fold)
        (should-not (t3-viewport-unit--shows viewport "pushed"))
        (setf (alist-get 'status (car (alist-get 'runs (t3-shell-session-projection session)))) "running")
        (t3-shell-viewport-refresh)
        (should (t3-viewport-unit--shows viewport "pushed"))
        (should-not (t3-viewport-unit--shows viewport "Worked for"))))))

(ert-deftest t3-shell-viewport-table-reflows-with-window ()
  (save-window-excursion
    (delete-other-windows)
    (t3-viewport-unit--with-shell
        (session shell (t3-viewport-unit--items
                        '(1 "show" "| Name | Info |\n|--|--|\n| **宽** | [abcdefghijklmnopqrstuvwxyz0123456789](a.md) and text |")))
      (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
        (dolist (buffer (list shell viewport))
          (switch-to-buffer buffer)
          (let* ((win (selected-window))
                 (other (split-window win 32 t))
                 (kill-ring nil))
            (run-hook-with-args 'window-size-change-functions win)
            (goto-char (point-min))
            (search-forward "┌")
            (let ((width (1+ (- (line-end-position) (point))))
                  (inset (string-width (or (get-text-property (line-beginning-position) 'line-prefix) ""))))
              (should (<= (+ width inset) (window-body-width win)))
              (while (looking-at-p ".*[┬┼│┴]")
                (should (= width (string-width (buffer-substring (line-beginning-position) (line-end-position)))))
                (forward-line)))
            (goto-char (point-min))
            (search-forward "宽")
            (should (memq 'bold (ensure-list (get-text-property (1- (point)) 'face))))
            (search-forward "89")
            (should (equal "a.md" (get-text-property (1- (point)) 't3-shell-link)))
            (t3-shell-copy-block t)
            (should (equal "Name,Info\n宽,abcdefghijklmnopqrstuvwxyz0123456789 and text" (car kill-ring)))
            (delete-window other)
            (run-hook-with-args 'window-size-change-functions win)
            (should (t3-viewport-unit--shows buffer "abcdefghijklmnopqrstuvwxyz0123456789"))))))))

(ert-deftest t3-shell-viewport-markdown-details ()
  (t3-viewport-unit--with-shell
      (session shell (t3-viewport-unit--items
                      '(1 "show" "<details>\n<summary>Summary</summary>\n\n- **Body**\n</details>\n<details open><summary>Extra</summary>Visible</details>")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (should (t3-viewport-unit--shows viewport "Summary"))
        (should-not (t3-viewport-unit--shows viewport "<details"))
        (should-not (t3-viewport-unit--shows viewport "Body"))
        (should (t3-viewport-unit--shows viewport "Visible"))
        (goto-char (point-min))
        (search-forward "Summary")
        (t3-shell-viewport-toggle-fold)
        (should (t3-viewport-unit--shows viewport "• Body"))
        (search-forward "Extra")
        (t3-shell-viewport-toggle-fold)
        (t3-shell-viewport-refresh)
        (should (t3-viewport-unit--shows viewport "• Body"))
        (should-not (t3-viewport-unit--shows viewport "Visible"))))))

(ert-deftest t3-shell-viewport-streaming-details ()
  (let ((start "<details\topen><summary>Output</summary>\n```\n</details>\n```\nWorking"))
    (t3-viewport-unit--with-shell
        (session shell (t3-viewport-unit--items (list 1 "show" start)))
      (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
        (with-current-buffer viewport
          (should (t3-viewport-unit--shows viewport "Working"))
          (t3-viewport-unit--project session (t3-viewport-unit--items (list 1 "show" (concat start "\n</details>"))))
          (goto-char (point-min))
          (search-forward "Output")
          (should (t3-viewport-unit--shows viewport "Working"))
          (should (t3-viewport-unit--shows viewport "</details>"))
          (t3-shell-viewport-toggle-fold)
          (should-not (t3-viewport-unit--shows viewport "Working"))
          (should (t3-viewport-unit--shows viewport "Output")))))))

(ert-deftest t3-shell-viewport-confirms-file-only-draft-discard ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "Hi" "Hello")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (t3-shell-viewport-reply)
        (t3-shell-compose--yank-image 'image/png "pixels")
        (let ((path (plist-get (car t3-shell-compose--files) :path)) (prompts 0))
          (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (cl-incf prompts) nil)))
            (should-error (t3-shell-viewport-compose-cancel) :type 'user-error)
            (should (= 1 prompts))
            (should (file-exists-p path))
            (should t3-shell-compose--files))
          (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
            (t3-shell-viewport-compose-cancel))
          (should-not (file-exists-p path)))))))

(ert-deftest t3-shell-viewport-one-page-per-interaction ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "first reply") '(2 "second prompt" "second reply")))
    (let ((viewport (with-current-buffer shell (goto-char (point-max)) (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (should (derived-mode-p 't3-shell-viewport-view-mode))
        ;; The newest interaction first, alone.
        (should (t3-viewport-unit--shows viewport "second prompt"))
        (should (t3-viewport-unit--shows viewport "second reply"))
        (should-not (t3-viewport-unit--shows viewport "first"))
        (should (equal '(2 . 2) (t3-shell-viewport-position)))
        (should (string-match-p "2/2" (t3-shell-viewport--header-line)))
        (t3-shell-viewport-previous-page)
        (should (t3-viewport-unit--shows viewport "first prompt"))
        (should (t3-viewport-unit--shows viewport "first reply"))
        (should-not (t3-viewport-unit--shows viewport "second"))
        (should (equal '(1 . 2) (t3-shell-viewport-position)))
        (should-error (t3-shell-viewport-previous-page) :type 'user-error)
        (t3-shell-viewport-next-page)
        (should (equal '(2 . 2) (t3-shell-viewport-position)))
        (should-error (t3-shell-viewport-next-page) :type 'user-error)
        ;; Reading never touched the shell's own transcript.
        (should (t3-viewport-unit--shows shell "first prompt"))
        (should-not t3-viewport-unit--requests)))))

(ert-deftest t3-shell-viewport-follows-the-session ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "streaming")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (t3-viewport-unit--project session (t3-viewport-unit--items '(1 "first prompt" "streaming done")))
      (should (t3-viewport-unit--shows viewport "streaming done"))
      ;; A new interaction while reading the last page: the viewport moves on to it.
      (t3-viewport-unit--project session (t3-viewport-unit--items '(1 "first prompt" "streaming done") '(2 "next prompt" "next reply")))
      (should (t3-viewport-unit--shows viewport "next reply"))
      ;; Reading an older page stays there while the session changes.
      (with-current-buffer viewport (t3-shell-viewport-previous-page))
      (t3-viewport-unit--project session (t3-viewport-unit--items '(1 "first prompt" "streaming done") '(2 "next prompt" "next reply, longer")))
      (should (t3-viewport-unit--shows viewport "streaming done"))
      (should-not (t3-viewport-unit--shows viewport "next reply")))))

(ert-deftest t3-shell-viewport-pages-earlier-history-only-past-the-first-page ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(5 "loaded five" "r5") '(6 "loaded six" "r6"))
                                         '((hasMoreHistory . t) (historyCursor . "c1")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (should (string-match-p "2/2\\+" (t3-shell-viewport--header-line)))
        (t3-shell-viewport-previous-page)
        (should (equal '(1 . 2) (t3-shell-viewport-position)))
        ;; No history request while moving within the loaded pages.
        (should-not (assoc "history" t3-viewport-unit--requests))
        (t3-shell-viewport-previous-page)
        (should (equal 1 (length (seq-filter (lambda (r) (equal (car r) "history")) t3-viewport-unit--requests)))))
      ;; The page arrives: the viewport lands on the interaction just before the one it showed.
      (t3-viewport-unit--project session (t3-viewport-unit--items '(4 "paged four" "r4") '(5 "loaded five" "r5") '(6 "loaded six" "r6"))
                                 '((hasMoreHistory . :false) (historyCursor . nil)))
      (t3-shell--emit "history-paged" session)
      (should (t3-viewport-unit--shows viewport "paged four"))
      (should-not (t3-viewport-unit--shows viewport "loaded five"))
      (with-current-buffer viewport
        (should (equal '(1 . 3) (t3-shell-viewport-position)))
        (should (string-match-p "1/3\\'" (string-trim-right (t3-shell-viewport--header-line))))
        (should-error (t3-shell-viewport-previous-page) :type 'user-error))
      (should (equal 1 (length (seq-filter (lambda (r) (equal (car r) "history")) t3-viewport-unit--requests)))))))

(ert-deftest t3-shell-viewport-folds-buttons-and-requests-act-on-the-session ()
  (let ((items (append (t3-viewport-unit--items
                        `(1 "run it" "ran" (((id . "c1") (type . "command_execution") (input . "ls") (output . "fold-body-xyz") (status . "completed")))))
                       (list '((id . "ap") (type . "approval_request") (requestId . "req1") (requestKind . "command")
                               (prompt . "rm -rf build") (status . "pending"))))))
    (t3-viewport-unit--with-shell (session shell items)
      (setf (alist-get 'runtimeRequests (t3-shell-session-projection session))
            '(((id . "req1") (status . "pending"))))
      (with-current-buffer shell (t3-shell-rerender))
      (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
        (with-current-buffer viewport
          (should-not (t3-viewport-unit--shows viewport "fold-body-xyz"))
          (goto-char (point-min))
          (search-forward "Command")
          ;; RET on a fragment header, as the keymap at point resolves it (remaps included).
          (call-interactively (key-binding (kbd "RET") t))
          (should (t3-viewport-unit--shows viewport "fold-body-xyz"))
          ;; The shell's own fold stays closed.
          (should-not (t3-viewport-unit--shows shell "fold-body-xyz"))
          ;; A permission key in the page answers through the shell's session.
          (goto-char (point-min))
          (search-forward "rm -rf build")
          (call-interactively (key-binding (kbd "y") t))
          (should (equal '((threadId . "t1") (requestId . "req1") (decision . "accept"))
                         (cdr (assoc "respond" t3-viewport-unit--requests)))))))))

(ert-deftest t3-shell-viewport-compose-sends-through-the-shell ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "first reply")))
    (let ((t3-shell-compose-params-functions
           (list (lambda (composition) (and (string-match-p "marker" (plist-get composition :text)) '((viewportMarker . t)))))))
      ;; From the shell's prompt, C-c C-o carries the unsent draft into the compose page.
      (with-current-buffer shell
        (goto-char (point-max))
        (insert "draft with marker")
        (t3-shell-viewport-toggle))
      (let ((viewport (t3-shell-viewport-buffer shell t)))
        (should (eq (window-buffer) viewport))
        (with-current-buffer viewport
          (should (derived-mode-p 't3-shell-viewport-compose-mode))
          (should (equal "draft with marker" (buffer-string)))
          (should (string-empty-p (with-current-buffer shell (t3-shell--input))))
          (goto-char (point-max))
          (insert " please")
          (t3-shell-viewport-compose-send)
          (let ((send (cdr (assoc "send" t3-viewport-unit--requests))))
            (should (equal "draft with marker please" (alist-get 'text send)))
            (should (eq t (alist-get 'viewportMarker send)))
            (should (equal "t1" (alist-get 'threadId send))))
          ;; Back to reading; the shell's prompt is empty again.
          (should (derived-mode-p 't3-shell-viewport-view-mode))
          (should (string-empty-p (with-current-buffer shell (t3-shell--input)))))))))

(ert-deftest t3-shell-viewport-compose-refuses-over-a-shell-draft ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "first reply")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-compose))))
      (with-current-buffer shell (goto-char (point-max)) (insert "shell draft"))
      (with-current-buffer viewport
        (insert "compose text")
        (should-error (t3-shell-viewport-compose-send) :type 'user-error)
        (should (equal "compose text" (buffer-string))))
      (should (equal "shell draft" (with-current-buffer shell (t3-shell--input))))
      (should-not (assoc "send" t3-viewport-unit--requests)))))

(ert-deftest t3-shell-viewport-toggle-keeps-the-place ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "first reply") '(2 "second prompt" "second reply")))
    (with-current-buffer shell
      (goto-char (point-min))
      (search-forward "first reply")
      (t3-shell-viewport-toggle))
    (let ((viewport (t3-shell-viewport-buffer shell t)))
      (should (eq (window-buffer) viewport))
      (with-current-buffer viewport
        (should (equal '(1 . 2) (t3-shell-viewport-position)))
        (should (looking-back "first reply" (line-beginning-position))))
      ;; Back to the shell at the same place.
      (with-current-buffer viewport
        (goto-char (point-min))
        (search-forward "first prompt")
        (t3-shell-viewport-toggle))
      (should (eq (window-buffer) shell))
      (with-current-buffer shell
        (should (looking-back "first prompt" (line-beginning-position)))
        ;; And from a shell prompt back to the viewport at the same place.
        (goto-char (point-min))
        (search-forward "first prompt")
        (t3-shell-viewport-toggle))
      (should (eq (window-buffer) viewport))
      (with-current-buffer viewport
        (should (equal '(1 . 2) (t3-shell-viewport-position)))
        (should (looking-back "first prompt" (line-beginning-position)))))))

(ert-deftest t3-shell-viewport-dies-with-its-shell ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "p" "r")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (should (equal (concat (buffer-name shell) " [viewport]") (buffer-name viewport)))
      (kill-buffer shell)
      (should-not (buffer-live-p viewport))
      (setq shell (get-buffer-create " t3-viewport-unit-dummy")))))

(ert-deftest t3-shell-viewport-tab-navigates-past-fragment-header ()
  (t3-viewport-unit--with-shell
      (session shell (t3-viewport-unit--items
                      '(1 "ask" "reply"
                          (((id . "c1") (type . "command_execution") (input . "echo 1") (output . "1") (status . "completed"))
                           ((id . "a0") (type . "assistant_message") (text . "mid") (status . "completed"))
                           ((id . "c2") (type . "command_execution") (input . "echo 2") (output . "2") (status . "completed"))))))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (goto-char (point-min))
        (search-forward "Command")
        (goto-char (match-beginning 0))
        (should (get-text-property (point) 't3-shell-fold))
        (should (eq #'t3-shell-ui-next-item (key-binding (kbd "TAB"))))
        (should (eq #'t3-shell-ui-next-item (key-binding (kbd "<tab>"))))
        (let ((start (point)))
          (call-interactively (key-binding (kbd "TAB")))
          (should (> (point) start))
          ;; The response between the two commands is an item of its own.
          (should (looking-at-p "mid"))
          (call-interactively (key-binding (kbd "TAB")))
          (should (get-text-property (point) 't3-shell-fold))
          (should (string-search "echo 2" (buffer-substring (point) (line-end-position)))))))))

(ert-deftest t3-shell-viewport-memoizes-pages-and-remembers-scroll ()
  (t3-viewport-unit--with-shell
      (session shell (t3-viewport-unit--items
                      '(1 "first ask" "first reply"
                          (((id . "c1") (type . "command_execution") (input . "echo 1") (output . "out1") (status . "completed"))))
                      '(2 "second ask" "second reply")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
          (block-calls 0)
          (orig-blocks (symbol-function 't3-shell-ui-blocks)))
      (with-current-buffer viewport
        (cl-letf (((symbol-function 't3-shell-ui-blocks)
                   (lambda (&rest args)
                     (cl-incf block-calls)
                     (apply orig-blocks args))))
          (setq t3-shell-viewport--pages-cache nil)
          (t3-shell-viewport-pages session)
          (t3-shell-viewport-pages session)
          (should (= 1 block-calls))
          ;; Page back to page 1 (which has a command fold), toggle fold, verify cache invalidates.
          (t3-shell-viewport-previous-page)
          (should (= 1 block-calls))
          (goto-char (point-min))
          (search-forward "Command")
          (goto-char (match-beginning 0))
          (t3-shell-viewport-toggle-fold)
          (t3-shell-viewport-pages session)
          (should (= 2 block-calls)))
        ;; Remember point and window-start on page 1 when moving to page 2 and back.
        (let* ((saved-point (progn (goto-char (point-min)) (search-forward "first reply") (point)))
               (win (selected-window))
               (saved-start (progn (set-window-buffer win viewport) (set-window-start win saved-point) (window-start win))))
          (t3-shell-viewport-next-page)
          (should (equal '(2 . 2) (t3-shell-viewport-position)))
          (t3-shell-viewport-previous-page)
          (should (equal '(1 . 2) (t3-shell-viewport-position)))
          (should (= saved-point (point)))
          (should (= saved-start (alist-get "u1" t3-shell-viewport--page-starts nil nil #'equal))))))))

(ert-deftest t3-shell-viewport-can-request-another-chunk-without-a-new-prompt ()
  (let ((items (t3-viewport-unit--items '(5 "loaded five" "r5"))))
    (t3-viewport-unit--with-shell (session shell items '((hasMoreHistory . t) (historyCursor . "c1")))
      (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
        (with-current-buffer viewport
          (t3-shell-viewport-previous-page)
          (t3-shell-viewport-previous-page)
          (should (= 1 (length t3-viewport-unit--requests)))
          ;; An unrelated rerender before the first response must not clear the wait.
          (t3-shell-viewport-refresh)
          (should t3-shell-viewport--pending-earlier)
          (t3-viewport-unit--project
           session (cons '((id . "old-a") (type . "assistant_message")
                           (text . "End of the older turn") (status . "completed")) items)
           '((hasMoreHistory . t) (historyCursor . "c2")))
          (should-not t3-shell-viewport--pending-earlier)
          (t3-shell-viewport-previous-page)
          (should (= 2 (length t3-viewport-unit--requests)))
          (t3-viewport-unit--project session (t3-viewport-unit--items '(4 "older prompt" "r4")
                                                                      '(5 "loaded five" "r5"))
                                     '((hasMoreHistory . :false)))
          (should (t3-viewport-unit--shows viewport "older prompt"))
          (should-not t3-shell-viewport--pending-earlier))))))

(ert-deftest t3-shell-viewport-toggle-preserves-active-draft-and-attachments ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "p" "r")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-compose)))
          (file (make-temp-file "t3-viewport-file-" nil ".txt")))
      (unwind-protect
          (progn
            (with-current-buffer viewport
              (insert "look at this")
              (t3-shell-attach-file file)
              (t3-shell-viewport-toggle))
            (with-current-buffer shell (t3-shell-viewport-toggle))
            (with-current-buffer viewport
              (should (equal "look at this" (buffer-string)))
              (should (equal (list file) (mapcar (lambda (f) (plist-get f :path)) t3-shell-compose--files)))
              (t3-shell-viewport-compose-send)
              (let ((params (cdr (assoc "send" t3-viewport-unit--requests))))
                (should (equal "look at this" (alist-get 'text params)))
                (should (equal file (alist-get 'path (aref (alist-get 'files params) 0)))))))
        (delete-file file)))))
(ert-deftest t3-shell-viewport-omits-shell-prompt-prefix ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "hello viewport" "hi back")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (should (t3-viewport-unit--shows shell "T3> hello viewport"))
      (should (t3-viewport-unit--shows viewport "hello viewport"))
      (should-not (t3-viewport-unit--shows viewport "T3> ")))))

(defun t3-viewport-unit--streamed (n text)
  "Items of three turns whose newest answer reads TEXT; turn N's answer says so."
  (t3-viewport-unit--items (list 1 "first prompt" (if (= n 1) "first reply, edited" "first reply"))
                           '(2 "second prompt" "second reply")
                           (list 3 "third prompt" text)))

(ert-deftest t3-shell-viewport-earlier-page-skips-unchanged-body ()
  "Streaming into the newest page does no block work for an earlier page."
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--streamed 0 "streaming"))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
          (builds 0))
      (with-current-buffer viewport
        (t3-shell-viewport-previous-page)
        (t3-shell-viewport-previous-page)
        (should (equal '(1 . 3) (t3-shell-viewport-position))))
      (let ((blocks (symbol-function 't3-shell-ui-blocks)))
        (cl-letf (((symbol-function 't3-shell-ui-blocks)
                   (lambda (&rest args)
                     (when (eq (current-buffer) viewport) (cl-incf builds))
                     (apply blocks args))))
          (dotimes (i 5)
            (t3-viewport-unit--project session (t3-viewport-unit--streamed 0 (format "streaming %d" i))))
          (should (= 0 builds))
          (should (t3-viewport-unit--shows shell "streaming 4"))
          (should (t3-viewport-unit--shows viewport "first reply"))
          (with-current-buffer viewport
            (should (equal '(1 . 3) (t3-shell-viewport-position)))
            (should (string-match-p "1/3" (t3-shell-viewport--header-line))))
          ;; A change to the shown page itself is drawn.
          (t3-viewport-unit--project session (t3-viewport-unit--streamed 1 "streaming 4"))
          (should (t3-viewport-unit--shows viewport "first reply, edited"))
          ;; A new interaction updates the page count while the page stays.
          (t3-viewport-unit--project session (append (t3-viewport-unit--streamed 1 "done")
                                                     (t3-viewport-unit--items '(4 "fourth prompt" "fourth reply"))))
          (with-current-buffer viewport
            (should (equal '(1 . 4) (t3-shell-viewport-position)))
            (should (t3-viewport-unit--shows viewport "first reply, edited"))
            ;; The pages after it are current, though their bodies were skipped.
            (t3-shell-viewport-last-page)
            (should (t3-viewport-unit--shows viewport "fourth reply"))
            (t3-shell-viewport-previous-page)
            (should (t3-viewport-unit--shows viewport "done"))))))))

(ert-deftest t3-shell-viewport-first-page-follows-rows-before-the-first-prompt ()
  "Rows before the first loaded prompt belong to the first page and redraw it."
  (cl-flet ((items (lead) (cons `((id . "lead") (type . "assistant_message") (text . ,lead) (status . "completed"))
                                (t3-viewport-unit--streamed 0 "streaming"))))
    (t3-viewport-unit--with-shell (session shell (items "older answer"))
      (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
        (with-current-buffer viewport (t3-shell-viewport-first-page))
        (should (t3-viewport-unit--shows viewport "older answer"))
        (t3-viewport-unit--project session (items "older answer, revised"))
        (should (t3-viewport-unit--shows viewport "older answer, revised"))))))

(ert-deftest t3-shell-viewport-earlier-page-matches-a-fresh-render ()
  "Whatever an earlier page skips, it reads the same as a page drawn from scratch."
  (let* ((time (lambda (s) (format-time-string "%Y-%m-%dT%H:%M:%SZ" (+ 1797000000 s) t)))
         (row (lambda (id type &rest props) `((id . ,id) (type . ,type) ,@props)))
         ;; Edit in place: the item is shared with the projection's rows.
         (set-field (lambda (alist key value)
                      (if-let* ((cell (assq key alist))) (setcdr cell value)
                        (nconc alist (list (cons key value))))))
         (c3 (funcall row "c3" "command_execution" '(input . "make") '(status . "running") '(runId . "r2")))
         (items (list (funcall row "u1" "user_message" '(text . "one") '(runId . "r1"))
                      (funcall row "a1" "assistant_message" '(text . "reply one") '(runId . "r1"))
                      (funcall row "u2" "user_message" '(text . "two") '(runId . "r2"))
                      (funcall row "c2" "command_execution" '(input . "ls") '(status . "completed") '(runId . "r2")
                               `(startedAt . ,(funcall time 200)) `(completedAt . ,(funcall time 202)))
                      (funcall row "a2" "assistant_message" '(text . "reply two") '(runId . "r2")
                               `(updatedAt . ,(funcall time 205)))
                      (funcall row "u3" "user_message" '(text . "steer") '(runId . "r2") '(inputIntent . "steer"))
                      c3))
         (runs (list `((id . "r1") (status . "completed") (startedAt . ,(funcall time 100))
                       (completedAt . ,(funcall time 110)))
                     `((id . "r2") (status . "running") (startedAt . ,(funcall time 200))))))
    (t3-viewport-unit--with-shell (session shell items)
      (let ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
            (steps 0))
        (cl-flet ((announce ()
                    (let ((proj (copy-tree `((thread . ((id . "t1") (title . "Viewport unit")))
                                             (runs . ,runs)
                                             (visibleTurnItems . ,(cl-loop for item in items for n from 0
                                                                           collect `((sourceItemId . ,(format "s%d" n))
                                                                                     (item . ,item)))))
                                           t)))
                      (setf (t3-shell-session-projection session) proj)
                      (t3-shell--emit "projection" session))
                    (cl-incf steps)
                    (with-current-buffer viewport
                      (let ((shown (buffer-string)))
                        (t3-shell-ui-invalidate-cache)
                        (t3-shell-viewport-refresh)
                        (should (equal (list steps (buffer-string)) (list steps shown)))))))
          (announce)
          (with-current-buffer viewport (t3-shell-viewport-previous-page))
          (should (equal '(2 . 3) (with-current-buffer viewport (t3-shell-viewport-position))))
          ;; The steer's page streams.
          (funcall set-field c3 'output "building")
          (announce)
          (funcall set-field c3 'status "completed")
          (funcall set-field c3 'startedAt (funcall time 210))
          (funcall set-field c3 'completedAt (funcall time 240))
          (announce)
          ;; The run completes: page 2 gains its time from the run record alone.
          (funcall set-field (cadr runs) 'status "completed")
          (funcall set-field (cadr runs) 'completedAt (funcall time 250))
          (announce)
          (should (t3-viewport-unit--shows viewport "Worked for 50s"))
          (funcall set-field (cadr runs) 'completedAt (funcall time 255))
          (announce)
          (should (t3-viewport-unit--shows viewport "Worked for 55s"))
          ;; A new run starts before its prompt shows: r2 is no longer the latest,
          ;; so its time comes from its items.
          (setq runs (append runs (list `((id . "r3") (status . "queued") (startedAt . ,(funcall time 300))))))
          (announce)
          (should (t3-viewport-unit--shows viewport "Worked for 40s"))
          (setq items (append items (list (funcall row "u4" "user_message" '(text . "four") '(runId . "r3")))))
          (announce)
          ;; Later work of r2 on the steer's page lengthens page 2's time.
          (funcall set-field c3 'completedAt (funcall time 260))
          (announce)
          (should (t3-viewport-unit--shows viewport "Worked for 1m 0s"))
          ;; Zen: a later answer of r2 replaces page 2's as the run's final answer.
          (with-current-buffer shell (t3-shell-set-tool-visibility 'zen))
          (announce)
          (should-not (t3-viewport-unit--shows viewport "Worked for"))
          (should (t3-viewport-unit--shows viewport "reply two"))
          (setq items (append (butlast items)
                              (list (funcall row "a3" "assistant_message" '(text . "reply three") '(runId . "r2")))
                              (last items)))
          (announce)
          (should-not (t3-viewport-unit--shows viewport "reply two")))))))

(ert-deftest t3-shell-viewport-coalesces-streamed-pages ()
  "The newest page gathers streamed updates into one redraw and ends on the last."
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--streamed 0 "streaming"))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
          (t3-shell-render-synchronously nil)
          (t3-shell-render-delay 30))
      (with-current-buffer viewport (t3-shell-viewport--render))
      (dotimes (i 4)
        (t3-viewport-unit--project session (t3-viewport-unit--streamed 0 (format "streaming %d" i))))
      (should-not (t3-viewport-unit--shows viewport "streaming 3"))
      (with-current-buffer viewport
        (let ((timer t3-shell--render-timer))
          (should (timerp timer))
          (cancel-timer timer)
          (apply (timer--function timer) (timer--args timer))))
      (should (t3-viewport-unit--shows viewport "streaming 3"))
      ;; A state change draws the pending update at once.
      (t3-viewport-unit--project session (t3-viewport-unit--streamed 0 "streaming 4"))
      (should (timerp (buffer-local-value 't3-shell--render-timer viewport)))
      (t3-shell--set-status session 'done nil)
      (should-not (buffer-local-value 't3-shell--render-timer viewport))
      (should (t3-viewport-unit--shows viewport "streaming 4")))))

(ert-deftest t3-shell-viewport-refresh-redraws-what-the-caches-hold ()
  "`g' renders Markdown again, as after a figure finishes loading."
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "show" "a figure")))
    (let* ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
           (state "loading")
           (renderer (symbol-function 't3-shell-markdown-render)))
      (cl-letf (((symbol-function 't3-shell-markdown-render)
                 (lambda (text) (concat (funcall renderer text) "[" state "]\n"))))
        (with-current-buffer viewport (t3-shell-viewport-refresh))
        (should (t3-viewport-unit--shows viewport "[loading]"))
        (setq state "loaded")
        (t3-viewport-unit--project session (t3-viewport-unit--items '(1 "show" "a figure")))
        (should (t3-viewport-unit--shows viewport "[loading]"))
        (with-current-buffer viewport (t3-shell-viewport-refresh))
        (should (t3-viewport-unit--shows viewport "[loaded]"))))))

(ert-deftest t3-shell-viewport-earlier-page-shows-requests-at-once ()
  "A request on the newest page reaches the header and shell while reading an earlier one."
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--streamed 0 "streaming"))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport (t3-shell-viewport-first-page))
      (t3-viewport-unit--project
       session (append (t3-viewport-unit--streamed 0 "streaming")
                       (list '((id . "ap") (type . "approval_request") (requestId . "req1")
                               (requestKind . "command") (prompt . "rm -rf build") (status . "pending")))))
      (setf (alist-get 'runtimeRequests (t3-shell-session-projection session)) '(((id . "req1") (status . "pending"))))
      (t3-shell--emit "projection" session)
      (t3-shell--set-status session 'blocked 'permission)
      (should (t3-viewport-unit--shows shell "rm -rf build"))
      (with-current-buffer viewport
        (should (string-match-p "needs you" (t3-shell-viewport--header-line)))
        (should (equal '(1 . 3) (t3-shell-viewport-position)))
        (t3-shell-viewport-last-page)
        (should (t3-viewport-unit--shows viewport "rm -rf build"))))))

(provide 't3-shell-viewport-unit)
;;; t3-shell-viewport-unit.el ends here

(ert-deftest t3-shell-viewport-button-acts-on-the-row-it-is-on ()
  "A page's button uses the row under the viewport's point, not the shell's point."
  (require 't3-shell-lifecycle)
  (t3-viewport-unit--with-shell
      (session shell (list '((id . "u1") (type . "user_message") (text . "one") (status . "completed"))
                           '((id . "a1") (type . "assistant_message") (text . "r1") (status . "completed") (runId . "r1"))
                           '((id . "k1") (type . "checkpoint") (runId . "r1") (files . [((path . "a.el") (additions . 1) (deletions . 0))]))
                           '((id . "u2") (type . "user_message") (text . "two") (status . "completed"))
                           '((id . "a2") (type . "assistant_message") (text . "r2") (status . "completed") (runId . "r2"))
                           '((id . "k2") (type . "checkpoint") (runId . "r2") (files . [((path . "b.el") (additions . 1) (deletions . 0))]))))
    (with-current-buffer shell (t3-shell-rerender) (goto-char (point-max)))
    (with-current-buffer (with-current-buffer shell (t3-shell-viewport-view))
      (t3-shell-viewport-first-page)
      (goto-char (point-min))
      (search-forward "View diff")
      (backward-char 3)
      (setq t3-viewport-unit--requests nil)
      (t3-shell-viewport-press)
      (should (equal "r1" (alist-get 'runId (cdr (assoc "checkpoint-diff" t3-viewport-unit--requests))))))))

(ert-deftest t3-shell-viewport-follows-the-shell-tool-visibility ()
  "Tool visibility chosen in the shell applies to its viewport pages."
  (t3-viewport-unit--with-shell
      (session shell (list '((id . "u1") (type . "user_message") (text . "one") (status . "completed"))
                           '((id . "c1") (type . "command_execution") (input . "ls") (output . "x") (status . "completed") (runId . "r1"))
                           '((id . "a1") (type . "assistant_message") (text . "r1") (status . "running") (runId . "r1"))))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (should (t3-viewport-unit--shows viewport "Command"))
      (with-current-buffer shell (t3-shell-set-tool-visibility 'hide-all))
      (with-current-buffer viewport (t3-shell-viewport--render))
      (should-not (t3-viewport-unit--shows shell "Command"))
      (should-not (t3-viewport-unit--shows viewport "Command")))))

;; View pages set the prompt and its answer in a two-column reading column
;; drawn by display prefixes, so the buffer text, and any copy of it, holds
;; no presentational whitespace.  The prompt has its own face.
(ert-deftest t3-shell-viewport-reading-column ()
  (save-window-excursion
    (delete-other-windows)
    (t3-viewport-unit--with-shell
        (session shell (t3-viewport-unit--items
                        `(1 "please explain" "Answer **text**\n\n- item"
                            (((id . "c1") (type . "command_execution") (input . "ls")
                              (output . "out") (status . "completed"))))))
      (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
        (with-current-buffer viewport
          (goto-char (point-min))
          (search-forward "please")
          (let ((pos (match-beginning 0)))
            (should (equal "  " (get-text-property pos 'line-prefix)))
            (should (equal "  " (get-text-property pos 'wrap-prefix)))
            (should (eq 't3-shell-viewport-prompt (get-text-property pos 'face)))
            (should (eq 't3-shell-viewport-prompt (get-text-property pos 'font-lock-face))))
          (should (eq 'font-lock-doc-face (face-attribute 't3-shell-viewport-prompt :inherit)))
          (search-forward "Answer")
          (should (equal "  " (get-text-property (match-beginning 0) 'line-prefix)))
          (search-forward "item")
          (should (equal "  " (get-text-property (match-beginning 0) 'line-prefix)))
          (should (equal "    " (get-text-property (match-beginning 0) 'wrap-prefix)))
          ;; Fold arrows stay in the gutter; expanded output nests deeper.
          (goto-char (point-min))
          (search-forward "▶")
          (should-not (get-text-property (match-beginning 0) 'line-prefix))
          (t3-shell-viewport-toggle-fold)
          (goto-char (point-min))
          (search-forward "$ ls")
          (should (equal "    " (get-text-property (match-beginning 0) 'line-prefix)))
          (let ((text (buffer-substring-no-properties (point-min) (point-max))))
            (should (string-prefix-p "please explain\n" text))
            (should-not (string-match-p "^[ \t]+[^ \t\n]" text))
            (kill-ring-save (point-min) (point-max))
            (should (equal text (current-kill 0)))))
        ;; The shell keeps its own column.
        (with-current-buffer shell
          (goto-char (point-min))
          (search-forward "Answer")
          (should-not (get-text-property (match-beginning 0) 'line-prefix)))))))

;;;; Content-aware item navigation

(defun t3-viewport-unit--nav-items ()
  "Two turns; the first answer has a link and a code block, then a button."
  (append (t3-viewport-unit--items
           '(1 "ask" "See [docs](https://example.invalid/docs) here.\n\n```sh\necho hi\n```\n"))
          (list '((id . "k1") (type . "checkpoint")
                  (files . [((path . "a.el") (additions . 1) (deletions . 0))])))
          (t3-viewport-unit--items '(2 "next" "done"))))

(ert-deftest t3-shell-viewport-next-item-visits-content-and-crosses-pages ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--nav-items))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (t3-shell-viewport-first-page)
        (goto-char (point-min))
        (should (get-text-property (point) 't3-shell-turn))
        (t3-shell-ui-next-item)
        (should (equal "assistant_message"
                       (alist-get 'type (alist-get 'item (get-text-property (point) 't3-shell-row)))))
        (should (looking-at-p "See"))
        (t3-shell-ui-next-item)
        (should (equal "https://example.invalid/docs" (get-text-property (point) 't3-shell-link)))
        (t3-shell-ui-next-item)
        (should (looking-at-p "echo hi"))
        (should (get-text-property (point) 't3-shell-code-block))
        (t3-shell-ui-next-item)
        (should (get-text-property (point) 't3-shell-action))
        (should (looking-at-p (regexp-quote "[ View diff ]")))
        ;; No more items here: the next page's first item, its prompt.
        (t3-shell-ui-next-item)
        (should (equal '(2 . 2) (t3-shell-viewport-position)))
        (should (= (point) (point-min)))
        (should (looking-at-p "next"))
        ;; And back: the previous page's last item.
        (t3-shell-ui-previous-item)
        (should (equal '(1 . 2) (t3-shell-viewport-position)))
        (should (looking-at-p (regexp-quote "[ View diff ]")))
        ;; The last page's end and the first page's start stay put.
        (t3-shell-viewport-last-page)
        (goto-char (point-max))
        (should-error (t3-shell-ui-next-item) :type 'user-error)
        (should (derived-mode-p 't3-shell-viewport-view-mode))
        (t3-shell-viewport-first-page)
        (goto-char (point-min))
        (should-error (t3-shell-ui-previous-item) :type 'user-error)
        (should-not t3-viewport-unit--requests)))))

(ert-deftest t3-shell-viewport-previous-item-on-first-page-loads-history-once ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(5 "five" "r5"))
                                         '((hasMoreHistory . t) (historyCursor . "c1")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (goto-char (point-min))
        (t3-shell-ui-previous-item)
        (t3-shell-ui-previous-item)
        (should (equal 1 (length (seq-filter (lambda (r) (equal (car r) "history"))
                                             t3-viewport-unit--requests))))))))

(ert-deftest t3-shell-ui-item-stops-once-per-figure-and-code-block ()
  (t3-viewport-unit--with-shell
      (session shell (t3-viewport-unit--items '(1 "ask" "```mermaid\ngraph TD\nA-->B\n```\n\nafter")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (goto-char (point-min))
        (t3-shell-ui-next-item)
        (should (looking-at-p "mermaid"))   ; the answer starts with the fence label
        (t3-shell-ui-next-item)
        (should (looking-at-p "graph TD"))
        (should (get-text-property (point) 't3-shell-figure))
        (should (get-text-property (point) 't3-shell-code-block))
        (let ((at (point)))
          (should-error (t3-shell-ui-next-item) :type 'user-error)
          (should (= at (point))))))))

;;;; Composing and following up from the viewport

(ert-deftest t3-shell-viewport-compose-history-cycles-and-restores-the-draft ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1") '(2 "second prompt" "r2")))
    (with-current-buffer shell
      (ring-insert t3-shell--input-ring "sent from the shell"))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-compose))))
      (with-current-buffer viewport
        (insert "my ")
        (insert (propertize "draft" 'face 'bold))
        (should (eq #'t3-shell-viewport-compose-previous-input (key-binding (kbd "M-p"))))
        (should (eq #'t3-shell-viewport-compose-next-input (key-binding (kbd "M-n"))))
        (t3-shell-viewport-compose-previous-input 1)
        (should (equal "sent from the shell" (buffer-string)))
        (t3-shell-viewport-compose-previous-input 1)
        (should (equal "second prompt" (buffer-string)))
        (t3-shell-viewport-compose-previous-input 1)
        (should (equal "first prompt" (buffer-string)))
        (should-error (t3-shell-viewport-compose-previous-input 1) :type 'user-error)
        (should (equal "first prompt" (buffer-string)))
        ;; Leaving and coming back keeps the place in history and the draft.
        (t3-shell-viewport-previous-page)
        (t3-shell-viewport-reply)
        (should (equal "first prompt" (buffer-string)))
        (t3-shell-viewport-compose-next-input 2)
        (should (equal "sent from the shell" (buffer-string)))
        (t3-shell-viewport-compose-next-input 1)
        (should (equal-including-properties (concat "my " (propertize "draft" 'face 'bold)) (buffer-string)))
        (should-error (t3-shell-viewport-compose-next-input 1) :type 'user-error)
        (should (equal "my draft" (buffer-string)))
        ;; The shell's prompt is never touched.
        (should (equal "" (with-current-buffer shell (t3-shell--input))))))))

(ert-deftest t3-shell-viewport-compose-recall-searches-and-keeps-the-draft ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1") '(2 "second prompt" "r2")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-compose))))
      (with-current-buffer viewport
        (insert "unsent")
        (should (eq #'t3-shell-viewport-compose-recall (key-binding (kbd "M-r"))))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt table &rest _)
                     (seq-find (lambda (c) (string-prefix-p "first" c)) (all-completions "" table)))))
          (t3-shell-viewport-compose-recall))
        (should (derived-mode-p 't3-shell-viewport-compose-mode))
        (should (equal "first prompt" (buffer-string)))
        (t3-shell-viewport-compose-next-input 1)
        (should (equal "second prompt" (buffer-string)))
        (t3-shell-viewport-compose-next-input 1)
        (should (equal "unsent" (buffer-string)))))))

(ert-deftest t3-shell-viewport-reply-quotes-the-active-region ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "the first reply")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (goto-char (point-min))
        (search-forward "first reply")
        (set-mark (match-beginning 0))
        (goto-char (match-end 0))
        (activate-mark)
        (call-interactively (key-binding (kbd "r")))
        (should (derived-mode-p 't3-shell-viewport-compose-mode))
        (should (equal "> first reply\n\n" (buffer-string)))))))

(defmacro t3-viewport-unit--reading (input &rest body)
  "Run BODY with minibuffer reads answering INPUT; record prompts in PROMPTS."
  (declare (indent 1))
  `(let ((prompts nil))
     (cl-letf (((symbol-function 'read-string)
                (lambda (prompt &rest _) (push prompt prompts) ,input)))
       ,@body)))

(ert-deftest t3-shell-viewport-follow-up-sends-through-the-shell ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1") '(2 "second prompt" "r2")))
    (setf (t3-shell-session-status session) 'done)
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (t3-shell-viewport-previous-page)
        (t3-viewport-unit--reading "more please"
          (call-interactively #'t3-shell-viewport-follow-up))
        (let ((send (cdr (assoc "send" t3-viewport-unit--requests))))
          (should (equal "more please" (alist-get 'text send)))
          (should-not (alist-get 'mode send)))
        ;; The response stays on screen.
        (should (derived-mode-p 't3-shell-viewport-view-mode))
        (should (equal '(1 . 2) (t3-shell-viewport-position)))
        (should (equal "" (with-current-buffer shell (t3-shell--input))))))))

(ert-deftest t3-shell-viewport-follow-up-follows-the-busy-key-profile ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1")))
    (setf (t3-shell-session-status session) 'working)
    (dolist (profile '(t3-shell agent-shell))
      (with-current-buffer shell (setq-local t3-shell-busy-key-profile profile))
      (setq t3-viewport-unit--requests nil)
      (with-current-buffer (with-current-buffer shell (t3-shell-viewport-view))
        (t3-viewport-unit--reading "busy follow-up"
          (call-interactively #'t3-shell-viewport-follow-up)
          (should (string-match-p (if (eq profile 'agent-shell) "[Qq]ueue" "[Ss]teer") (car prompts)))))
      (should (equal (if (eq profile 'agent-shell) "queue" "steer")
                     (alist-get 'mode (cdr (assoc "send" t3-viewport-unit--requests))))))))

(ert-deftest t3-shell-viewport-follow-up-never-discards-a-draft ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1")))
    (setf (t3-shell-session-status session) 'done)
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-compose))))
      (with-current-buffer viewport
        (insert "parked draft")
        (t3-shell-viewport-previous-page)
        ;; A parked compose draft: refuse before reading anything.
        (t3-viewport-unit--reading "lost?"
          (should-error (call-interactively #'t3-shell-viewport-follow-up) :type 'user-error)
          (should-not prompts))
        (should (equal "parked draft" (plist-get t3-shell-viewport--compose-snapshot :string)))
        (t3-shell-viewport-reply)
        (erase-buffer)
        (t3-shell-viewport-compose-cancel)
        ;; A send the shell refuses keeps the follow-up as the compose draft.
        (cl-letf (((symbol-function 't3-shell-send-input) (lambda (&rest _) (user-error "Refused"))))
          (t3-viewport-unit--reading "keep me"
            (should-error (call-interactively #'t3-shell-viewport-follow-up) :type 'user-error)))
        (should (equal "keep me" (plist-get t3-shell-viewport--compose-snapshot :string)))
        (should (equal "" (with-current-buffer shell (t3-shell--input))))
        (t3-shell-viewport-reply)
        (should (equal "keep me" (buffer-string)))
        (erase-buffer)
        (t3-shell-viewport-compose-cancel)
        ;; A shell draft: refuse before reading, leave it alone.
        (with-current-buffer shell (goto-char (point-max)) (insert "shell draft"))
        (t3-viewport-unit--reading "unused"
          (should-error (call-interactively #'t3-shell-viewport-follow-up) :type 'user-error)
          (should-not prompts))
        (should (equal "shell draft" (with-current-buffer shell (t3-shell--input))))
        (should-not t3-shell-viewport--compose-snapshot)
        (should-not (assoc "send" t3-viewport-unit--requests))))))

;;;; Header

(defvar t3-viewport-unit--emulating nil)

(defun t3-viewport-unit--header (&optional width)
  (substring-no-properties (t3-shell-viewport--header-line width)))

(ert-deftest t3-shell-viewport-header-hints-follow-the-active-bindings ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1") '(2 "second prompt" "r2")))
    (setf (t3-shell-session-status session) 'done)
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
          (t3-shell-viewport-key-hints t))
      (with-current-buffer viewport
        (t3-shell-viewport-previous-page)
        (let ((header (t3-viewport-unit--header)))
          (should (string-search "f: next page" header))
          (should (string-search "r: reply" header))
          (should (string-search "?: help" header)))
        ;; Rebinding in place, after the header was drawn, shows the new key.
        (let ((map (make-sparse-keymap)))
          (set-keymap-parent map t3-shell-viewport-view-mode-map)
          (use-local-map map)
          (t3-viewport-unit--header)
          (define-key map "f" #'ignore)
          (define-key map (kbd "C-j") #'t3-shell-viewport-next-page)
          (let ((header (t3-viewport-unit--header)))
            (should (string-search "C-j: next page" header))
            (should-not (string-search "f: next page" header))))
        ;; A higher-priority map, as Evil's state maps are, shadows the mode map.
        (let* ((emulation (make-sparse-keymap))
               (t3-viewport-unit--emulating t)
               (emulation-mode-map-alists (list (list (cons 't3-viewport-unit--emulating emulation)))))
          (define-key emulation "?" #'ignore)
          (define-key emulation (kbd "g ?") #'t3-shell-viewport-help)
          (define-key emulation (kbd "g l") #'t3-shell-viewport-last-page)
          (let ((header (t3-viewport-unit--header)))
            (should (string-search "g ?: help" header))
            (should-not (string-search "· ?: help" header))
            (should (string-search "g l: latest" header))))
        ;; Point on a card or link does not change them.
        (let ((at-min (progn (goto-char (point-min)) (t3-viewport-unit--header))))
          (goto-char (point-max))
          (should (equal at-min (t3-viewport-unit--header))))))))


(ert-deftest t3-shell-viewport-header-hints-follow-the-context ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1")))
    (setf (t3-shell-session-status session) 'done)
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
          (t3-shell-viewport-key-hints t))
      (with-current-buffer viewport
        (should-not (string-search "interrupt" (t3-viewport-unit--header)))
        (setf (t3-shell-session-status session) 'working)
        (should (string-search "C-c C-c: interrupt" (t3-viewport-unit--header)))
        (setf (t3-shell-session-status session) 'blocked
              (alist-get 'runtimeRequests (t3-shell-session-projection session))
              '(((id . "q") (status . "pending") (kind . "command")
                 (responseCapability . ((type . "live"))))))
        (let ((header (t3-viewport-unit--header)))
          (should (string-search "C-c C-a: request" header))
          (should-not (string-search "interrupt" header)))
        (setf (alist-get 'runtimeRequests (t3-shell-session-projection session)) nil
              (t3-shell-session-status session) 'done)
        (t3-shell-viewport-reply)
        (let ((header (t3-viewport-unit--header)))
          (should (string-search "C-c C-c: submit" header))
          (should (string-search "M-p: history" header))
          (should (string-search "C-c ?: help" header))
          (should-not (string-search "next page" header)))
        ;; The option turns the extra hints off.
        (let ((t3-shell-viewport-key-hints nil))
          (should-not (string-search "M-p: history" (t3-viewport-unit--header)))
          (t3-shell-viewport-previous-page)
          (should-not (string-search "next page" (t3-viewport-unit--header))))))))

(ert-deftest t3-shell-viewport-header-keeps-the-position-in-a-narrow-window ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1") '(2 "second prompt" "r2")))
    (setf (t3-shell-session-status session) 'done
          (alist-get 'title (alist-get 'thread (t3-shell-session-projection session)))
          (concat "A very long thread title " (make-string 200 ?x)))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
          (t3-shell-viewport-key-hints t))
      (with-current-buffer viewport
        (should (string-search (make-string 200 ?x) (t3-viewport-unit--header)))
        (dolist (width '(100 60 30 12))
          (let ((header (t3-viewport-unit--header width)))
            (should (string-suffix-p "2/2" header))
            (when (>= width 30) (should (<= (string-width header) width)))
            (should-not (string-search (make-string 200 ?x) header))))
        ;; The title gives way before the hints do.
        (let ((header (t3-viewport-unit--header 100)))
          (should (string-search "A very long" header))
          (should (string-search "…" header))
          (should (string-search "next page" header)))
        ;; Displayed, the window's width applies.
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer viewport)
          (split-window-right 40)
          (let ((header (substring-no-properties
                         (eval (cadr (car header-line-format)) t))))
            (should (string-suffix-p "2/2" (string-trim-right header)))
            (should (<= (string-width header) (window-width)))))))))

(ert-deftest t3-shell-viewport-evil-keys-add-navigation-without-collisions ()
  (require 't3-shell-sidebar)
  (let ((bound '()) (hooks '(evil-normal-state-entry-hook evil-visual-state-entry-hook
                              evil-motion-state-entry-hook evil-operator-state-entry-hook
                              evil-insert-state-entry-hook evil-emacs-state-entry-hook
                              t3-shell-mode-hook t3-shell-viewport-view-mode-hook)))
    (cl-progv hooks (mapcar (lambda (h) (and (boundp h) (copy-sequence (symbol-value h)))) hooks)
      (cl-letf (((symbol-function 'evil-define-key*)
                 (lambda (state map &rest bindings)
                   (while bindings
                     (push (list state map (key-description (pop bindings)) (pop bindings)) bound)))))
        (t3-shell-evil-setup)))
    (let ((view (seq-filter (lambda (b) (eq (nth 1 b) t3-shell-viewport-view-mode-map)) bound)))
      (dolist (expected '(("] ]" t3-shell-ui-next-item) ("[ [" t3-shell-ui-previous-item)
                          ("g m" t3-shell-viewport-follow-up) ("g a" t3-shell-jump-to-request)))
        (should (equal (cadr expected) (nth 3 (seq-find (lambda (b) (equal (nth 2 b) (car expected))) view)))))
      ;; No key is bound twice for one map and state, and TAB stays unbound.
      (dolist (map (delete-dups (mapcar #'cadr bound)))
        (let ((keys (mapcar (lambda (b) (format "%S %s" (car b) (nth 2 b)))
                            (seq-filter (lambda (b) (eq (nth 1 b) map)) bound))))
          (should (equal (length keys) (length (delete-dups (copy-sequence keys)))))
          (should-not (seq-find (lambda (k) (string-match-p " \\(?:TAB\\|<tab>\\|RET\\)\\'" k)) keys)))))))

(ert-deftest t3-shell-viewport-help-lists-the-keys-bound-here ()
  (t3-viewport-unit--with-shell (session shell (t3-viewport-unit--items '(1 "first prompt" "r1")))
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (save-window-excursion
        (with-current-buffer viewport
          (let ((map (make-sparse-keymap)))
            (set-keymap-parent map t3-shell-viewport-view-mode-map)
            (use-local-map map)
            (define-key map "f" #'ignore)
            (define-key map (kbd "C-j") #'t3-shell-viewport-next-page)
            (t3-shell-viewport-help)))
        (with-current-buffer (help-buffer)
          (setq-local case-fold-search nil)
          (goto-char (point-min))
          (should (re-search-forward "^C-j +Next page$" nil t))
          (goto-char (point-min))
          (should-not (re-search-forward "^f[ ,]" nil t))
          (goto-char (point-min))
          (should (re-search-forward "^n, .*TAB +Next item" nil t)))))))
