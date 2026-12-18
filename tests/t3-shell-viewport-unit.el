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
          (should (get-text-property (point) 't3-shell-fold)))))))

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
