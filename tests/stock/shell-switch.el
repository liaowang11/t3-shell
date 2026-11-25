;;; shell-switch.el --- T3 Shell switcher and jump history against stock T3 -*- lexical-binding: t; -*-
;; Drives `t3-shell-switch' and `t3-shell-jump-back'/`-forward' for real; only the
;; `completing-read' choice is stubbed.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-switch)

(defvar t3-switch-test-offered nil
  "What the last stubbed read was offered: a list of (TITLE ANNOTATION), and the metadata.")

(defun t3-switch-test-choose (title)
  "Run `t3-shell-switch' with the read answering the candidate titled TITLE."
  (cl-letf (((symbol-function 'completing-read)
             (lambda (_prompt table &rest _)
               (let* ((metadata (cdr (funcall table "" nil 'metadata)))
                      (annotate (alist-get 'annotation-function metadata))
                      (candidates (all-completions "" table)))
                 (setq t3-switch-test-offered
                       (list (mapcar (lambda (c)
                                       (list (concat (seq-take-while (lambda (ch) (< ch t3-shell-switch--key-char)) c))
                                             (substring-no-properties (or (funcall annotate c) ""))))
                                     candidates)
                             metadata))
                 (or (seq-find (lambda (c) (string-prefix-p title c)) candidates)
                     (error "No candidate %S among %S" title (car t3-switch-test-offered)))))))
    (call-interactively #'t3-shell-switch)))

(defun t3-switch-test-thread (buffer)
  (t3-shell-session-thread-id (t3-shell-test-session buffer)))

(defun t3-switch-test-step (command expected label)
  "Run jump COMMAND and check the selected window shows EXPECTED."
  (funcall command)
  ;; Batch Emacs never redisplays, so run the window hook the jump would trigger.
  (run-hook-with-args 'window-buffer-change-functions (selected-window))
  (unless (eq (window-buffer) expected)
    (error "%s showed %S, expected %S" label (buffer-name (window-buffer)) (buffer-name expected))))

;; A live completion session, as `shell-viewport' drives Consult: only in a terminal run
;; (T3_SCREENS_DIR) with T3_TEST_EMBARK_PATH naming the directories of compat, consult, vertico,
;; marginalia and embark (embark-consult optional).  Keys reach the minibuffer through `unread-command-events'.
(defvar t3-switch-test-shown nil "The candidate lines Vertico drew when <f9> was pressed.")

(defun t3-switch-test-capture ()
  "Record what Vertico draws, take the screenshot, then act with Embark on the selection."
  (interactive)
  (setq t3-switch-test-shown (substring-no-properties (or (overlay-get vertico--candidates-ov 'before-string) "")))
  (t3-stock-snap "01-live-narrow-marginalia")
  (setq unread-command-events (listify-key-sequence (kbd "<f10> e"))))

(defun t3-switch-test-live (env path project-name alpha beta gamma-id)
  "Narrow, read the annotations and settle Alpha through Embark in a live minibuffer.
PATH is T3_TEST_EMBARK_PATH.  ALPHA and BETA are open shells; Gamma (GAMMA-ID) has none."
  (dolist (dir (split-string path ":" t)) (add-to-list 'load-path dir))
  (dolist (feature '(compat consult vertico marginalia embark)) (require feature))
  ;; Optional: Embark warns when Consult is loaded without it.
  (require 'embark-consult nil t)
  (vertico-mode 1)
  (marginalia-mode 1)
  (define-key vertico-map [f9] #'t3-switch-test-capture)
  (define-key vertico-map [f10] #'embark-act)
  (let ((alpha-id (t3-switch-test-thread alpha)) (beta-id (t3-switch-test-thread beta)))
    ;; From Alpha: Beta comes first, Alpha (the origin) last, so the action is on a
    ;; candidate that is not the default.  `o SPC' narrows to open shells.
    (switch-to-buffer alpha)
    (setq unread-command-events (listify-key-sequence (kbd "o SPC <down> <f9>")))
    ;; Embark quits the switcher's minibuffer and runs the action after it.
    (condition-case nil (call-interactively #'t3-shell-switch) (quit nil))
    (let ((lines (seq-remove #'string-blank-p (split-string t3-switch-test-shown "\n" t))))
      (unless (and (= 2 (length lines)) (string-search "Beta" (nth 0 lines)) (string-search "Alpha" (nth 1 lines)))
        (error "Narrowed to open shells, Vertico drew %S" lines))
      (dolist (line lines)
        (unless (and (string-search "ready" line) (string-search project-name line))
          (error "No annotation under Marginalia: %S" line)))
      (princ (format "Live: `o SPC' narrowed to %d open shells; Marginalia showed %S\n" (length lines) lines)))
    (t3-shell-test-wait "Embark's settle of Alpha"
                        (lambda () (equal "settled" (alist-get 'shelf (t3-shell-row env alpha-id)))) 30)
    (dolist (id (list beta-id gamma-id))
      (when (equal "settled" (alist-get 'shelf (t3-shell-row env id)))
        (error "Embark settled %s too" id)))
    (princ "Embark `e' on the second candidate settled Alpha only.\n")))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_SWITCH")))
          (project-name (t3-shell-project-name env project))
          (launch (lambda (text name)
                    (let ((shell (t3-shell-new env project '(:runtime-mode "full-access") t)))
                      (t3-shell-test-type shell text)
                      (t3-shell-test-wait "the launch" (lambda () (t3-switch-test-thread shell)) 60)
                      (t3-shell-test-wait "the reply" (lambda () (t3-shell-test-text shell "SWITCH-DONE")) 90)
                      (t3-shell-test-wait "the finished turn" (lambda () (eq 'done (t3-shell-test-status shell))) 60)
                      ;; Stable titles to find candidates by (T3 retitles new threads in the background).
                      (with-current-buffer shell (t3-shell-rename name))
                      (t3-shell-test-wait (format "title %s" name)
                                          (lambda () (equal name (t3-shell-session-title (t3-shell-test-session shell)))) 30)
                      shell)))
          (alpha (funcall launch "SWITCH alpha" "Alpha"))
          (beta (funcall launch "SWITCH beta" "Beta"))
          (gamma (funcall launch "SWITCH gamma" "Gamma"))
          (gamma-id (t3-switch-test-thread gamma)))
     ;; Close Gamma's shell: T3 still lists the thread, now without a buffer.
     (kill-buffer gamma)
     (when (t3-shell-find-session env gamma-id) (error "Gamma's session outlived its buffer"))
     (t3-shell-refresh-rows env)
     (t3-shell-test-wait "Gamma's row" (lambda () (equal "Gamma" (alist-get 'title (t3-shell-row env gamma-id)))) 30)
     (dolist (id (list (t3-switch-test-thread alpha) (t3-switch-test-thread beta) gamma-id))
       (t3-shell-test-wait "rows at rest" (lambda () (eq 'done (car (t3-shell-row-status (t3-shell-row env id))))) 60))
     ;; Start in Alpha.
     (switch-to-buffer alpha)
     (run-hook-with-args 'window-buffer-change-functions (selected-window))
     ;; The switcher offers the open shells and the bufferless thread, and opens it.
     (t3-switch-test-choose "Gamma")
     (pcase-let ((`(,offered ,metadata) t3-switch-test-offered))
       (unless (eq 't3-shell-thread (alist-get 'category metadata)) (error "Metadata: %S" metadata))
       (dolist (title '("Alpha" "Beta" "Gamma"))
         (unless (assoc title offered) (error "%s not offered: %S" title offered)))
       (let ((alpha-note (cadr (assoc "Alpha" offered)))
             (gamma-note (cadr (assoc "Gamma" offered))))
         (dolist (note (list alpha-note gamma-note))
           (unless (and (string-search "ready" note) (string-search project-name note))
             (error "Annotation lacks status or project: %S" note)))
         ;; Open shells come first, the bufferless thread after them.
         (unless (< (seq-position (mapcar #'car offered) "Alpha") (seq-position (mapcar #'car offered) "Gamma"))
           (error "Order: %S" (mapcar #'car offered)))
         (princ (format "Offered %S; Alpha: %s; Gamma: %s\n" (mapcar #'car offered) alpha-note gamma-note))))
     (let ((gamma2 (window-buffer)))
       (unless (equal gamma-id (and (buffer-local-value 't3-shell--session gamma2) (t3-switch-test-thread gamma2)))
         (error "Choosing Gamma showed %S" (buffer-name gamma2)))
       (t3-shell-test-wait "Gamma's transcript" (lambda () (t3-shell-test-text gamma2 "SWITCH-DONE")) 30)
       (princ "Choosing the bufferless Gamma opened it in a shell with its transcript.\n")
       ;; Then Beta: the trail is Alpha -> Gamma -> Beta.
       (t3-switch-test-choose "Beta")
       (unless (eq (window-buffer) beta) (error "Choosing Beta showed %S" (buffer-name (window-buffer))))
       (t3-switch-test-step #'t3-shell-jump-back gamma2 "back 1")
       (t3-switch-test-step #'t3-shell-jump-back alpha "back 2")
       (condition-case nil (progn (t3-shell-jump-back) (error "Back past Alpha did not stop"))
         (user-error nil))
       (t3-switch-test-step #'t3-shell-jump-forward gamma2 "forward 1")
       (t3-switch-test-step #'t3-shell-jump-forward beta "forward 2")
       (condition-case nil (progn (t3-shell-jump-forward) (error "Forward past Beta did not stop"))
         (user-error nil))
       (princ "Jump back went Beta -> Gamma -> Alpha, forward returned Gamma -> Beta; both stop at the ends.\n")
       ;; Gamma without a buffer again, so narrowing to open shells leaves it out.
       (kill-buffer gamma2)
       (if-let* ((path (and (not noninteractive) (getenv "T3_TEST_EMBARK_PATH"))))
           (t3-switch-test-live env path project-name alpha beta gamma-id)
         (princ "Skipped the live Vertico/Marginalia/Embark step (needs T3_SCREENS_DIR and T3_TEST_EMBARK_PATH).\n")))
     (princ "PASS shell-switch\n"))))
