;;; shell-visibility.el --- T3 Shell: stock's tool-call visibility modes across history pages -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-recall)

(defun t3-shell-test-turn (shell text done &optional count)
  "Send TEXT and wait until DONE shows COUNT times (default 1) and SHELL is idle.
Fillers share one reply, so each waits for its own copy; otherwise the next filler can be
sent while the previous run is still active and the turns merge."
  (t3-shell-test-type shell text)
  (t3-shell-test-wait done (lambda () (= (or count 1) (t3-shell-test-count shell done))) 90)
  (t3-shell-test-wait "idle" (lambda () (eq (t3-shell-test-status shell) 'done)) 30))

(defun t3-shell-test-visibility (shell mode)
  (with-current-buffer shell
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) mode)))
      (call-interactively (key-binding (kbd "C-c M-v"))))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_HISTORY_ROOT")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t)))
     (t3-shell-test-turn shell "visibility: older ok" "OLDER-OK-DONE")
     (t3-shell-test-turn shell "visibility: older failed" "OLDER-FAILED-DONE")
     (dotimes (i 8) (t3-shell-test-turn shell (format "visibility filler %d" i) "Filler reply." (1+ i)))
     (t3-shell-test-turn shell "visibility: recent ok" "RECENT-OK-DONE")
     (t3-shell-test-turn shell "visibility: recent failed" "RECENT-FAILED-DONE")
     (let* ((thread (t3-shell-session-thread-id (t3-shell-test-session shell)))
            (shell (progn (kill-buffer shell) (t3-shell-open-thread env thread t)))
            (shown (lambda (text) (t3-shell-test-text shell text))))
       (t3-shell-test-wait "the reopened thread" (lambda () (funcall shown "RECENT-FAILED-DONE")) 60)
       (when (funcall shown "echo older-failed") (error "The older page rendered before paging"))
       ;; Hide successful: the failed recent command shows on its own; the successful one is gone.
       (t3-shell-test-visibility shell "Hide successful")
       (unless (funcall shown "echo recent-failed") (error "Hide successful hid a failed command"))
       (when (funcall shown "printf recent-ok") (error "Hide successful showed a successful command"))
       (t3-stock-snap "01-hide-successful")
       ;; An older page loaded now follows the chosen mode.
       (with-current-buffer shell (goto-char (point-min)) (search-forward "Earlier messages") (t3-shell-return))
       (t3-shell-test-wait "the older page" (lambda () (funcall shown "OLDER-FAILED-DONE")) 60)
       (unless (funcall shown "echo older-failed") (error "The older page hid its failed command"))
       (when (funcall shown "printf older-ok") (error "The older page showed a successful command"))
       ;; Hide all: no command at all; commentary and replies stay.
       (t3-shell-test-visibility shell "Hide all")
       (when (or (funcall shown "echo older-failed") (funcall shown "echo recent-failed")) (error "Hide all showed a command"))
       (unless (funcall shown "COMMENTARY:") (error "Hide all hid the commentary"))
       ;; Zen: prompts and final answers only.
       (t3-shell-test-visibility shell "Zen")
       (when (funcall shown "COMMENTARY:") (error "Zen showed commentary"))
       (unless (and (funcall shown "RECENT-OK-DONE") (funcall shown "T3> visibility: recent ok"))
         (error "Zen lost a prompt or its final answer"))
       (t3-stock-snap "02-zen")
       ;; A recall jump to the hidden commentary reveals it, and only it (stock's revealedMessageId).
       (let ((message (seq-some (lambda (row) (let ((item (alist-get 'item row)))
                                                (and (string-prefix-p "COMMENTARY:" (or (alist-get 'text item) ""))
                                                     (alist-get 'messageId item))))
                                (alist-get 'visibleTurnItems (t3-shell-session-projection (t3-shell-test-session shell))))))
         (unless message (error "No commentary message in the projection"))
         (unless (with-current-buffer shell (t3-shell-recall-goto message "recent command"))
           (error "The recall jump did not land on the hidden commentary"))
         (unless (funcall shown "COMMENTARY:") (error "The jump did not reveal its target"))
         (when (funcall shown "printf recent-ok") (error "The jump revealed more than its target"))
         (unless (with-current-buffer shell (looking-at-p "recent command")) (error "Point is not on the match")))
       (t3-stock-snap "02-zen-revealed")
       ;; Show all restores what is already loaded, without another request.
       (t3-shell-test-visibility shell "Show all")
       (with-current-buffer shell
         (goto-char (point-min))
         (while (text-property-search-forward 't3-shell-fold nil (lambda (_ v) (and v (string-prefix-p "g:" v))))
           (save-excursion (backward-char) (t3-shell-ui-toggle))))
       (unless (and (funcall shown "COMMENTARY:") (funcall shown "printf older-ok") (funcall shown "echo older-failed"))
         (error "Show all did not restore the loaded history"))
       (t3-stock-snap "03-show-all" :path (t3-shell-test-web-path shell) :waitText "RECENT-FAILED-DONE"))
     (princ "Hide successful, Hide all, Zen and Show all filtered both history pages as stock describes.\n")
     (princ "PASS shell-visibility\n"))))
