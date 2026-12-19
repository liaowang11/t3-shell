;;; shell-viewport.el --- T3 Shell viewport and Consult search against stock T3 -*- lexical-binding: t; -*-
;; Drives `t3-shell-viewport' (view pages, the compose page, C-c C-o, paged history) and
;; `t3-shell-consult-line' on a real thread.  Only `completing-read' is stubbed (Consult is
;; not loaded here; tests/t3-shell-consult-unit.el covers the Consult path).
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-viewport)
(require 't3-shell-consult)


(defvar t3-viewport-test-requests nil "Helper methods requested since the last reset, newest first.")
(advice-add 't3-shell-request :before
            (lambda (_env method &rest _) (push method t3-viewport-test-requests)))

(defun t3-viewport-test-turn (shell text done &optional count)
  "Send TEXT from SHELL and wait until the reply text DONE shows COUNT times (default 1)."
  (t3-shell-test-type shell text)
  (t3-shell-test-wait (format "the reply to %S" text)
                      (lambda () (and (eq 'done (t3-shell-test-status shell))
                                      (= (or count 1) (t3-shell-test-count shell done))))
                      90))

(defun t3-viewport-test-key (key)
  "Run KEY in the selected window's buffer as typed there (text keymaps and remaps included)."
  (with-current-buffer (window-buffer)
    (let ((command (key-binding (kbd key) t)))
      (unless (commandp command) (error "%s is not bound in %s" key (buffer-name)))
      (call-interactively command))))

(defun t3-viewport-test-expect (buffer &rest pairs)
  "Signal unless BUFFER shows each text of PAIRS marked t and none marked nil."
  (cl-loop for (text shown) on pairs by #'cddr
           do (unless (eq (and (t3-shell-test-text buffer text) t) shown)
                (error "%s %s %S" (buffer-name buffer) (if shown "lacks" "shows") text))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_VIEWPORT")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t)))
     (t3-viewport-test-turn shell "VIEWPORT run the listing" "VIEWPORT-ONE-DONE")
     (t3-viewport-test-turn shell "VIEWPORT explain pages" "VIEWPORT-TWO-DONE")
     ;; The finished turn folds its work; opened, the command's own fragment is
     ;; still folded: its second line is not in the buffer.
     (t3-viewport-test-expect shell "echo viewport-tool-out" nil)
     (t3-shell-test-open-folds shell "t:")
     (t3-viewport-test-expect shell "echo viewport-tool-out" t "folded-second-line" nil)
     (setq t3-viewport-test-requests nil)

     ;; C-c C-o from the first reply opens that interaction's page at the same place.
     (switch-to-buffer shell)
     (goto-char (point-min))
     (search-forward "VIEWPORT-ONE-DONE")
     (t3-viewport-test-key "C-c C-o")
     (let ((viewport (window-buffer)))
       (unless (with-current-buffer viewport (derived-mode-p 't3-shell-viewport-view-mode))
         (error "C-c C-o showed %s" (buffer-name viewport)))
       (unless (equal (concat (buffer-name shell) " [viewport]") (buffer-name viewport))
         (error "Viewport name %S" (buffer-name viewport)))
       (with-current-buffer viewport
         (unless (equal '(1 . 2) (t3-shell-viewport-position)) (error "Page %S" (t3-shell-viewport-position)))
         (unless (looking-back "VIEWPORT-ONE-DONE" (line-beginning-position)) (error "Point did not follow: %S" (point))))
       ;; The page folds the turn's work like the shell, with its own fold state.
       (t3-viewport-test-expect viewport "echo viewport-tool-out" nil)
       (t3-shell-test-open-folds viewport "t:")
       (with-current-buffer viewport (goto-char (point-min)) (search-forward "VIEWPORT-ONE-DONE"))
       (t3-viewport-test-expect viewport "VIEWPORT run the listing" t "echo viewport-tool-out" t
                                "VIEWPORT-ONE-DONE" t "VIEWPORT explain pages" nil "folded-second-line" nil)
       (princ (format "View page 1/2: %S\n" (with-current-buffer viewport (string-trim (buffer-substring-no-properties (point-min) (point-max))))))
       (t3-stock-snap "01-view-page" :path (t3-shell-test-web-path shell) :waitText "VIEWPORT-TWO-DONE")

       ;; RET on the fragment header opens it on this page only.
       (with-current-buffer viewport
         (goto-char (point-min))
         (search-forward "echo viewport-tool-out")
         (t3-viewport-test-key "RET"))
       (t3-viewport-test-expect viewport "folded-second-line" t)
       (t3-viewport-test-expect shell "folded-second-line" nil)

       ;; f turns to the Markdown reply; reading sent no history request.
       (t3-viewport-test-key "f")
       (t3-viewport-test-expect viewport "VIEWPORT explain pages" t "one page per interaction" t "VIEWPORT run the listing" nil)
       (when (member "history" t3-viewport-test-requests) (error "Reading loaded pages requested history"))

       ;; r writes on the compose page; C-c C-c sends through the shell.
       (t3-viewport-test-key "r")
       (unless (with-current-buffer viewport (derived-mode-p 't3-shell-viewport-compose-mode)) (error "r did not compose"))
       (with-current-buffer viewport (insert "VIEWPORT composed from the page"))
       (t3-stock-snap "02-compose")
       (t3-viewport-test-key "C-c C-c")
       (t3-shell-test-wait "the composed reply"
                           (lambda () (and (eq 'done (t3-shell-test-status shell))
                                           (t3-shell-test-text viewport "VIEWPORT-COMPOSED-DONE")))
                           90)
       (with-current-buffer viewport
         (unless (equal '(3 . 3) (t3-shell-viewport-position)) (error "After the send: page %S" (t3-shell-viewport-position))))
       (t3-viewport-test-expect viewport "VIEWPORT composed from the page" t "VIEWPORT explain pages" nil)
       (unless (string-empty-p (with-current-buffer shell (t3-shell--input))) (error "The send left the shell's prompt dirty"))
       (let ((sent (seq-find (lambda (request) (string-match-p "VIEWPORT composed from the page" (json-encode request)))
                             (t3-shell-test-fake-requests))))
         (unless sent (error "The provider never saw the composed prompt")))
       (t3-stock-snap "03-composed-page" :path (t3-shell-test-web-path shell) :waitText "VIEWPORT-COMPOSED-DONE")

       ;; C-c C-o from the page returns to the shell at the same prompt.
       (with-current-buffer viewport (goto-char (point-min)) (search-forward "VIEWPORT composed"))
       (t3-viewport-test-key "C-c C-o")
       (unless (eq (window-buffer) shell) (error "C-c C-o from the viewport showed %s" (buffer-name (window-buffer))))
       (with-current-buffer shell
         (unless (looking-back "VIEWPORT composed" (line-beginning-position)) (error "Shell point %S" (point)))))

     ;; Nine fillers: twelve user turns, so stock's first window (ten turns) starts at the composed one.
     (dotimes (i 9)
       (t3-viewport-test-turn shell (format "VIEWPORT filler %02d" (1+ i)) "VIEWPORT-FILLER-DONE" (1+ i)))
     (let ((id (t3-shell-session-thread-id (t3-shell-test-session shell))))
       (kill-buffer shell)
       (setq t3-viewport-test-requests nil)
       (let ((shell (t3-shell-open-thread env id t)))
         (t3-shell-test-wait "the reopened thread" (lambda () (t3-shell-test-text shell "VIEWPORT filler 09")) 30)
         (when (t3-shell-test-text shell "VIEWPORT explain pages") (error "The first window already holds turn 2"))
         (with-current-buffer shell (goto-char (point-max)))
         (switch-to-buffer shell)
         (let ((viewport (t3-shell-viewport-view)))
           (with-current-buffer viewport
             (unless (equal '(10 . 10) (t3-shell-viewport-position)) (error "Reopened: page %S" (t3-shell-viewport-position)))
             (unless (string-match-p "10/10\\+" (t3-shell-viewport--header-line)) (error "Header %S" (t3-shell-viewport--header-line))))
           (t3-viewport-test-key "<")
           (t3-viewport-test-expect viewport "VIEWPORT composed from the page" t)
           (when (member "history" t3-viewport-test-requests) (error "Opening and paging the window requested history"))
           ;; b past the first loaded page asks for exactly one earlier page and lands on turn 2.
           (t3-viewport-test-key "b")
           (t3-shell-test-wait "the earlier page"
                               (lambda () (t3-shell-test-text viewport "VIEWPORT explain pages")) 60)
           (t3-viewport-test-expect viewport "VIEWPORT composed from the page" nil "one page per interaction" t)
           (let ((pages (with-current-buffer viewport (t3-shell-viewport-position))))
             (unless (equal 1 (cl-count "history" t3-viewport-test-requests :test #'equal))
               (error "History requests: %S" (cl-count "history" t3-viewport-test-requests :test #'equal)))
             (princ (format "Reopened at 10/10+, < went to the first loaded page without a request, b loaded one history page and showed %d/%d (turn 2).\n"
                            (car pages) (cdr pages))))
           ;; Emacs only: the web client opens a thread at its newest turn, so it cannot show turn 2 alone.
           (t3-stock-snap "04-earlier-page")

           ;; Viewport-wide line search reaches the folded output on another page and turns to it.
           (with-current-buffer viewport
             (cl-letf (((symbol-function 'completing-read)
                        (lambda (_prompt candidates &rest _)
                          (or (seq-find (lambda (c) (string-match-p "folded-second-line" c)) candidates)
                              (error "No folded line among %d candidates" (length candidates))))))
               (t3-shell-consult-line t))
             (unless (string-match-p "folded-second-line" (buffer-substring (line-beginning-position) (line-end-position)))
               (error "Viewport search landed on %S" (buffer-substring (line-beginning-position) (line-end-position))))
             (unless (equal 1 (car (t3-shell-viewport-position))) (error "Search showed page %S" (t3-shell-viewport-position))))
           ;; A live Consult session, when the tty run can load Consult (T3_TEST_CONSULT_PATH, colon-separated
           ;; directories of consult and compat): typed input narrows, the selection previews, RET lands.
           (when-let* ((path (and (not noninteractive) (getenv "T3_TEST_CONSULT_PATH"))))
             (dolist (dir (split-string path ":" t)) (add-to-list 'load-path dir))
             (require 'consult)
             (let ((previews 0) (completion-styles '(substring)))
               (advice-add 't3-shell-consult--state :filter-return
                           (lambda (state) (lambda (action cand) (when (and (eq action 'preview) cand) (cl-incf previews))
                                             (funcall state action cand)))
                           '((name . t3-viewport-test-count)))
               (unwind-protect
                   (with-current-buffer viewport
                     (goto-char (point-min))
                     (setq unread-command-events (listify-key-sequence (kbd "folded-second RET")))
                     (t3-shell-consult-line t))
                 (advice-remove 't3-shell-consult--state 't3-viewport-test-count))
               (with-current-buffer viewport
                 (unless (string-match-p "folded-second-line" (buffer-substring (line-beginning-position) (line-end-position)))
                   (error "Live Consult landed on %S" (buffer-substring (line-beginning-position) (line-end-position)))))
               (unless (> previews 0) (error "Live Consult never previewed a candidate"))
               (princ (format "A live Consult session narrowed by typed input, previewed %d time(s) and landed on the folded line.\n" previews))))
           (t3-stock-snap "05-viewport-search")))))
   (princ "PASS shell-viewport\n")))
