;;; shell-file-approval.el --- Reviewing a change before and after it is made -*- lexical-binding: t; -*-
;; Two agents ask to change a file.  An ACP agent sends the diff with its request, so the full
;; request view shows it.  Codex's comes with the request since T3 0.1.18; before, it reached
;; clients only after the answer, and the view says so.
;; Then the turn's recorded diff: RET to the file, on this host, on a host whose checkout is
;; mapped and on one that is not, and a comment for the agent.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-diff)

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (root (file-truename (getenv "T3_TEST_EDIT")))
          (file (expand-file-name "src/a.el" root))
          (project (t3-shell-test-project env root))
          (draft (lambda (instance model)
                   (t3-shell-new env project `(:runtime-mode "approval-required"
                                               :model-selection ((instanceId . ,instance) (model . ,model)))
                                 t)))
          (codex (funcall draft "codex" "fake-codex-main"))
          (shell (funcall draft "acpStub" "stub-model"))
          (codex-diff (with-current-buffer (url-retrieve-synchronously
                                            (concat (getenv "T3_TEST_URL") "/.well-known/t3/environment") t)
                        (goto-char (point-min))
                        (re-search-forward "\r?\n\r?\n")
                        (version<= "0.1.18" (replace-regexp-in-string
                                             "-.*" "" (alist-get 'serverVersion (json-parse-buffer :object-type 'alist))))))
          (contents (lambda () (with-temp-buffer (insert-file-contents file) (buffer-string))))
          (ask (lambda (shell expected)
                 (t3-shell-test-type shell "Change the file")
                 (t3-shell-test-wait "the request" (lambda () (eq 'blocked (t3-shell-test-status shell))) 90)
                 ;; T3 lists the thread as waiting a moment before the request arrives.
                 (t3-shell-test-wait "its card" (lambda () (t3-shell-test-text shell "View (v)")) 20)
                 (switch-to-buffer shell)
                 (delete-other-windows)
                 (t3-shell-jump-to-request)
                 (t3-shell-test-key shell "v")
                 (let ((view (window-buffer (selected-window))))
                   (t3-shell-test-wait "the change" (lambda () (not (t3-shell-test-text view "Loading the change"))) 20)
                   (with-current-buffer view
                     (unless (derived-mode-p 't3-shell-request-view-mode) (error "v showed %S" view))
                     (goto-char (point-min))
                     (dolist (text expected)
                       (unless (search-forward text nil t) (error "The request view lacks %S: %s" text (buffer-string)))
                       (unless (or (get-text-property (match-beginning 0) 'face) (string-suffix-p "better." text))
                         (error "%S is not coloured" text))))
                   view)))
          (answer (lambda (shell key said)
                    (t3-shell-test-key (window-buffer (selected-window)) key)
                    (t3-shell-test-wait said (lambda () (t3-shell-test-text shell said)) 60)
                    (t3-shell-test-wait "the end of the turn" (lambda () (eq 'done (t3-shell-test-status shell))) 30))))
     ;; Codex, declined.
     (funcall ask codex (cons "The word reads better."
                              (if codex-diff '("-  1)" "+  \"One, as a word.\")")
                                '("The agent sent no diff with this request."))))
     (funcall answer codex "n" "CODEX-LEFT")
     (unless (string-search "  1)" (funcall contents)) (error "The declined change was made"))
     (princ (format "Codex: the request view showed its reason and %s; n left the file alone.\n"
                    (if codex-diff "the coloured diff" "said that no diff came")))
     ;; The ACP agent, declined, then allowed.
     (funcall ask shell '("-  1)" "+  \"One, as a word.\")"))
     (t3-stock-snap "01-request-diff")
     (funcall answer shell "n" "AGENT-LEFT")
     (unless (string-search "  1)" (funcall contents)) (error "The declined change was made"))
     (funcall ask shell '("-  1)" "+  \"One, as a word.\")"))
     (funcall answer shell "y" "AGENT-CHANGED")
     (unless (string-search "One, as a word" (funcall contents)) (error "The allowed change was not made"))
     (t3-shell-test-wait "the turn's diff card" (lambda () (t3-shell-test-text shell "changed file")) 60)
     (princ "The ACP agent: the request view showed the coloured diff; n left the file alone and y changed it.\n")
     ;; The edit in the transcript, whose diff T3 sends only once it is opened.
     (with-current-buffer shell
       (goto-char (point-max))
       (dolist (row '("Worked for" "Edit  "))
         (search-backward row)
         (goto-char (line-beginning-position))
         (call-interactively (key-binding (kbd "RET")))
         (goto-char (point-max)))
       (unless (t3-shell-test-text shell "Edit  src/a.el") (error "The edit does not name src/a.el"))
       (t3-shell-test-wait "the diff in the transcript" (lambda () (t3-shell-test-text shell "+  \"One, as a word.\")")) 20)
       (t3-stock-snap "02-edit-opened"))
     (princ "Opening the edit in the transcript loaded its diff.\n")
     ;; The recorded diff.
     (with-current-buffer shell (t3-shell-checkpoint-patch))
     (let (diff)
       (t3-shell-test-wait "the recorded diff"
                           (lambda () (setq diff (seq-find (lambda (b) (with-current-buffer b
                                                                         (and (derived-mode-p 't3-shell-diff-mode)
                                                                              (t3-shell-test-text b "One, as a word"))))
                                                           (buffer-list))))
                           30)
       (with-current-buffer diff
         (goto-char (point-min))
         (search-forward "One, as a word")
         (let* ((place (point))
               (local (symbol-function 't3-shell-env-local-p))
               (visit (lambda (want)
                        (t3-shell-test-wait want
                                            (lambda () (with-current-buffer (window-buffer (selected-window))
                                                         (and (not (derived-mode-p 't3-shell-diff-mode))
                                                              (string-search "One, as a word" (buffer-string))
                                                              (= 2 (line-number-at-pos)))))
                                            30)
                        (prog1 (window-buffer (selected-window)) (switch-to-buffer diff) (goto-char place)))))
           (switch-to-buffer diff)
           (delete-other-windows)
           (goto-char place)
           (call-interactively (key-binding (kbd "RET")))
           (let ((there (funcall visit "the local file")))
             (unless (equal file (file-truename (buffer-file-name there))) (error "RET opened %S" there))
             (kill-buffer there))
           (princ "RET on the changed line opened the local file at line 2.\n")
           (unwind-protect
               (progn
                 ;; The same server, treated as another host.
                 (fset 't3-shell-env-local-p #'ignore)
                 (call-interactively (key-binding (kbd "RET")))
                 (let ((there (funcall visit "the file read through T3")))
                   (when (buffer-file-name there) (error "An unmapped file was opened from disk: %S" there))
                   (unless (buffer-local-value 'buffer-read-only there) (error "The server's file is writable here"))
                   (kill-buffer there))
                 (princ "With the server on another host, RET read the file through T3, at line 2 and read-only.\n")
                 (let ((t3-shell-remote-file-name-function (lambda (_env workspace path) (expand-file-name path workspace))))
                   (call-interactively (key-binding (kbd "RET")))
                   (let ((there (funcall visit "the mapped file")))
                     (unless (equal file (file-truename (or (buffer-file-name there) ""))) (error "The mapping opened %S" there))
                     (kill-buffer there)))
                 (princ "With a mapping for that host, RET opened the mapped file.\n"))
             (fset 't3-shell-env-local-p local)))
         ;; A comment goes to the draft and is not sent.
         (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Say it in French")))
           (call-interactively (key-binding (kbd "c")))))
       (t3-shell-test-wait "the comment in the draft"
                           (lambda () (with-current-buffer shell
                                        (let ((draft (t3-shell--input)))
                                          (and (string-search "src/a.el" draft) (string-search "Say it in French" draft)
                                               (string-search "+  \"One, as a word.\")" draft)))))
                           10)
       (unless (eq 'done (t3-shell-test-status shell)) (error "The comment was sent"))
       (switch-to-buffer shell)
       (delete-other-windows)
       (t3-stock-snap "03-diff-comment")
       (princ "c put the path, the line, the diff and the comment in the draft; nothing was sent.\n"))
     (princ "PASS shell-file-approval\n"))))
