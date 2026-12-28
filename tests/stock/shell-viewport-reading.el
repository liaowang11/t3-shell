;;; shell-viewport-reading.el --- Reading and replying in the T3 Shell viewport -*- lexical-binding: t; -*-
;; Drives the viewport as a reader does, by key, on a real thread: the reading
;; column, the header's key hints, item motion across pages, a Mermaid diagram,
;; an image label, a minibuffer follow-up, compose history and the action list.
;; Only `completing-read' is stubbed.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-viewport)
(require 't3-shell-figures)

(defun t3-reading-test-turn (shell text done)
  "Send TEXT from SHELL and wait for the reply text DONE."
  (t3-shell-test-type shell text)
  (t3-shell-test-wait (format "the reply to %S" text)
                      (lambda () (and (eq 'done (t3-shell-test-status shell)) (t3-shell-test-text shell done)))
                      90))

(defun t3-reading-test-key (key)
  "Run KEY in the selected window's buffer as typed there."
  (with-current-buffer (window-buffer)
    (let ((command (key-binding (kbd key) t)))
      (unless (commandp command) (error "%s is not bound in %s" key (buffer-name)))
      (call-interactively command))))

(defun t3-reading-test-at (buffer text)
  "Position of TEXT in BUFFER, or an error."
  (with-current-buffer buffer
    (save-excursion
      (goto-char (point-min))
      (or (and (search-forward text nil t) (match-beginning 0))
          (error "%s lacks %S" (buffer-name buffer) text)))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_READING")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t)))
     (t3-reading-test-turn shell "READ the rich reply" "READ-RICH-DONE")
     (t3-reading-test-turn shell "READ a short one" "READ-SHORT-DONE")
     (switch-to-buffer shell)
     (goto-char (point-min))
     (search-forward "READ-RICH-DONE")
     (t3-reading-test-key "C-c C-o")
     (let ((viewport (window-buffer)))
       (unless (with-current-buffer viewport (derived-mode-p 't3-shell-viewport-view-mode))
         (error "C-c C-o showed %s" (buffer-name viewport)))

       ;; Reading column: the prompt and the reply sit two columns in, wrapped
       ;; lines stay there, and the buffer text itself has no added spaces.
       (with-current-buffer viewport
         (let ((prompt (t3-reading-test-at viewport "READ the rich reply"))
               (para (t3-reading-test-at viewport "The viewport keeps"))
               (item (t3-reading-test-at viewport "First numbered point")))
           (unless (equal "  " (get-text-property prompt 'line-prefix)) (error "Prompt inset %S" (get-text-property prompt 'line-prefix)))
           (unless (memq 't3-shell-viewport-prompt (ensure-list (get-text-property prompt 'face)))
             (error "Prompt face %S" (get-text-property prompt 'face)))
           (unless (equal "  " (get-text-property para 'wrap-prefix)) (error "Paragraph wrap %S" (get-text-property para 'wrap-prefix)))
           (unless (> (length (get-text-property item 'wrap-prefix)) 2) (error "List item wrap %S" (get-text-property item 'wrap-prefix)))
           (unless (= para (save-excursion (goto-char para) (line-beginning-position))) (error "The paragraph has literal indentation"))))
       ;; Key hints are off by default; this checks them switched on.
       (let ((header (with-current-buffer viewport
                       (let ((t3-shell-viewport-key-hints t))
                         (substring-no-properties (t3-shell-viewport--header-line))))))
         (unless (string-match-p "1/2" header) (error "Header lacks the position: %S" header))
         (unless (string-match-p "\\bf\\b" header) (error "Header lacks the next-page key: %S" header))
         (princ (format "Header: %S\n" header)))
       (princ "The page showed the prompt and reply in one inset column; the header named the position and keys.\n")
       (t3-stock-snap "01-reading-column")

       ;; The Mermaid block becomes an image in a graphic frame (pele-native), text art in a
       ;; terminal (omp), else stays source.
       (let ((mermaid (t3-reading-test-at viewport "graph TD"))
             (drawing (lambda () (with-current-buffer viewport
                                   (get-char-property (t3-reading-test-at viewport "graph TD") 'display)))))
         (when (display-images-p)
           (t3-shell-test-wait "the Mermaid drawing" drawing 40))
         (cond
          ((eq 'image (car-safe (funcall drawing)))
           (princ "Mermaid drew as an image; the source stays underneath.\n"))
          ((not (executable-find "omp"))
             (princ "omp is not installed: the Mermaid block stayed source.\n"))
          (t
           (t3-shell-test-wait "the Mermaid text art"
                               (lambda () (with-current-buffer viewport
                                            (stringp (get-char-property (t3-reading-test-at viewport "graph TD") 'display))))
                               40)
           (let ((art (with-current-buffer viewport (get-char-property (t3-reading-test-at viewport "graph TD") 'display))))
             (unless (and (string-match-p "Ask" art) (string-match-p "Answer" art)) (error "Text art %S" art))
             (princ (format "Mermaid drew as %d lines of text art; the source stays underneath.\n" (length (split-string art "\n")))))))
         (ignore mermaid))
       ;; The image cannot be drawn in a terminal: its label is a link to the file.
       (let ((label (t3-reading-test-at viewport "🖼 shot")))
         (unless (equal "docs/shot.png" (with-current-buffer viewport (get-text-property label 't3-shell-link)))
           (error "Image label link %S" (with-current-buffer viewport (get-text-property label 't3-shell-link)))))
       (t3-stock-snap "02-figures")

       ;; n walks the page's items in order and then crosses to the next page.
       (with-current-buffer viewport (goto-char (point-min)))
       (let (stops)
         (dotimes (_ 40)
           (when (equal '(1 . 2) (with-current-buffer viewport (t3-shell-viewport-position)))
             (t3-reading-test-key "n")
             (with-current-buffer viewport
               (push (string-trim (buffer-substring-no-properties (point) (min (point-max) (+ (point) 24)))) stops))))
         (setq stops (nreverse stops))
         (princ (format "n stopped at: %S\n" stops))
         (dolist (want '("project page" "export const" "🖼 shot"))
           (unless (seq-find (lambda (stop) (string-prefix-p want stop)) stops) (error "n never stopped at %S: %S" want stops)))
         (unless (equal '(2 . 2) (with-current-buffer viewport (t3-shell-viewport-position)))
           (error "n did not cross to page 2: %S" (with-current-buffer viewport (t3-shell-viewport-position)))))
       (t3-shell-test-wait "page 2" (lambda () (t3-shell-test-text viewport "READ-SHORT-DONE")) 10)
       ;; p goes back across the page boundary.
       (dotimes (_ 3) (t3-reading-test-key "p"))
       (unless (equal '(1 . 2) (with-current-buffer viewport (t3-shell-viewport-position))) (error "p did not return to page 1"))
       (princ "n visited the link, the code block and the image, crossed to page 2, and p came back.\n")

       ;; F asks for a short follow-up in the minibuffer; the page stays put while typing.
       ;; Batch Emacs has no minibuffer to type in: there the command gets its text directly.
       (if noninteractive
           (with-current-buffer viewport (t3-shell-viewport-follow-up "READ follow up"))
         (setq unread-command-events (listify-key-sequence (kbd "READ SPC follow SPC up RET")))
         (t3-reading-test-key "F"))
       (t3-shell-test-wait "the follow-up reply" (lambda () (and (eq 'done (t3-shell-test-status shell))
                                                                 (t3-shell-test-text shell "READ-FOLLOW-DONE")))
                           90)
       ;; The page being read stays; its header counts the new page, and > turns to it.
       (t3-shell-test-wait "the page count" (lambda () (equal '(1 . 3) (with-current-buffer viewport (t3-shell-viewport-position)))) 20)
       (when (t3-shell-test-text viewport "READ-FOLLOW-DONE") (error "The follow-up replaced the page being read"))
       (t3-reading-test-key ">")
       (t3-shell-test-wait "the follow-up page" (lambda () (t3-shell-test-text viewport "READ-FOLLOW-DONE")) 20)
       (princ "F sent a follow-up from the minibuffer; the page stayed, and > turned to the reply.\n")
       (t3-stock-snap "03-follow-up")

       ;; r composes; M-p walks back through this thread's prompts, M-n forward, keeping the draft.
       (t3-reading-test-key "r")
       (unless (with-current-buffer viewport (derived-mode-p 't3-shell-viewport-compose-mode)) (error "r did not compose"))
       (with-current-buffer viewport (insert "draft in progress"))
       (t3-reading-test-key "M-p")
       (unless (equal "READ follow up" (with-current-buffer viewport (string-trim (buffer-string))))
         (error "M-p gave %S" (with-current-buffer viewport (buffer-string))))
       (t3-reading-test-key "M-p")
       (unless (equal "READ a short one" (with-current-buffer viewport (string-trim (buffer-string))))
         (error "Second M-p gave %S" (with-current-buffer viewport (buffer-string))))
       (t3-stock-snap "04-compose-history")
       (t3-reading-test-key "M-n")
       (t3-reading-test-key "M-n")
       (unless (equal "draft in progress" (with-current-buffer viewport (string-trim (buffer-string))))
         (error "M-n did not restore the draft: %S" (with-current-buffer viewport (buffer-string))))
       (with-current-buffer viewport
         (erase-buffer)
         (insert "READ composed again"))
       (t3-reading-test-key "C-c C-c")
       (t3-shell-test-wait "the composed reply" (lambda () (and (eq 'done (t3-shell-test-status shell))
                                                               (t3-shell-test-text viewport "READ-AGAIN-DONE")))
                           90)
       (princ "The compose page recalled earlier prompts with M-p, restored the draft with M-n, and sent with C-c C-c.\n")

       ;; C-c . offers the thread's actions from the page.
       (let (offered)
         (cl-letf (((symbol-function 'completing-read)
                    (lambda (_prompt collection &rest _)
                      (setq offered (all-completions "" collection))
                      (signal 'quit nil))))
           (condition-case nil (t3-reading-test-key "C-c .") (quit nil)))
         (dolist (want '("Search this thread" "Review" "Follow up"))
           (unless (seq-find (lambda (label) (string-match-p want label)) offered) (error "C-c . lacks %s: %S" want offered)))
         (princ (format "C-c . offered %d actions, including find, review work and follow up.\n" (length offered))))

       ;; ? lists the keys that work here.
       (t3-reading-test-key "<")
       (save-window-excursion
         (t3-reading-test-key "?")
         (let ((help (seq-find (lambda (b) (with-current-buffer b (save-excursion (goto-char (point-min)) (search-forward "Switch to the shell" nil t))))
                               (buffer-list))))
           (unless help (error "? showed no key list"))
           (t3-stock-snap "05-help")))
       (princ "PASS shell-viewport-reading\n")))))
