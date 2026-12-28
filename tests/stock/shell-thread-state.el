;;; shell-thread-state.el --- T3 Shell: slow prompts, favorites, queue order, resume, restart -*- lexical-binding: t; -*-
;; Stock T3 answers everything; only the pickers' answers are stubbed.
(eval-and-compile (load (expand-file-name "shell-recall-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-queue)

(defvar t3-state-test-sent nil "The prompt to look for in every redraw.")
(defvar t3-state-test-seen nil "What the redraws showed: `sending', `arrived' or `twice'.")

(defun t3-state-test-look (&rest _)
  "Note how the transcript shows `t3-state-test-sent'."
  (when (and t3-state-test-sent t3-shell--input-start)
    (let* ((text (buffer-substring-no-properties (point-min) t3-shell--input-start))
           (count (1- (length (split-string text (regexp-quote t3-state-test-sent))))))
      (cl-pushnew (cond ((> count 1) 'twice) ((= count 0) 'absent)
                        ((string-search "Sending…" text) 'sending) (t 'arrived))
                  t3-state-test-seen))))

(defun t3-state-test-check-sent (what)
  (advice-remove 't3-shell-rerender #'t3-state-test-look)
  (unless (and (memq 'sending t3-state-test-seen) (memq 'arrived t3-state-test-seen) (not (memq 'twice t3-state-test-seen)))
    (error "%s: the redraws showed %S" what t3-state-test-seen))
  (princ (format "%s: \"Sending…\" gave way to T3's row, never both.\n" what)))

(defun t3-state-test-agents ()
  "The status of each agent session in this fixture, from T3's own database."
  (let ((db (sqlite-open (car (directory-files-recursively (expand-file-name "t3-home" (getenv "FIXTURE")) "\\`statev2\\.sqlite\\'")))))
    (unwind-protect
        (mapcar #'car (sqlite-select db "SELECT status FROM orchestration_v2_projection_provider_sessions"))
      (sqlite-close db))))

(defun t3-state-test-watch (text)
  (setq t3-state-test-sent text t3-state-test-seen nil)
  (advice-add 't3-shell-rerender :after #'t3-state-test-look))

(defun t3-state-test-queued (shell)
  (mapcar (lambda (entry) (alist-get 'text (cdr entry))) (t3-shell-queue--runs (t3-shell-test-session shell))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_STATE")))
          (t3-shell-confirm-interrupt nil) shell)
     ;; Every prompt counts as slow here.
     (setq t3-shell-sending--delay 0)
     (t3-state-test-watch "Run the slow step")
     (setq shell (t3-recall-test-launch env project "Run the slow step"))
     (t3-shell-test-wait "the slow step" (lambda () (t3-shell-test-text shell "sleep 20")) 60)
     (t3-state-test-check-sent "Launch")
     ;; A favorite is T3's, and leads the picker.
     (let* (name first
            (read (lambda (choose)
                    (setq first nil)
                    (with-current-buffer shell
                      (t3-shell--options
                       (lambda (options)
                         (cl-letf (((symbol-function 'completing-read)
                                    (lambda (_prompt table &rest _) (funcall choose (all-completions "" table)))))
                           (t3-shell-read-model "Model" (alist-get 'models options) nil))))))))
       (funcall read (lambda (all) (setq first (car all)) (setq name (car (last all 2)))))
       (t3-shell-test-wait "the models" (lambda () name) 30)
       (when (equal first name) (error "The scenario needs two models"))
       (with-current-buffer shell
         (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) name))) (t3-shell-toggle-favorite-model)))
       (t3-shell-test-wait "the picker with the favorite"
                           (lambda ()
                             (funcall read (lambda (all) (setq first (car all))))
                             (and first (equal (t3-recall-test-strip first) (t3-recall-test-strip name))))
                           30)
       (princ (format "Favorite %S now leads the model picker.\n" (t3-recall-test-strip name))))
     ;; Queue two prompts and swap them.
     (dolist (text '("STATE one" "STATE two"))
       (t3-state-test-watch text)
       (t3-shell-test-type shell text #'t3-shell-queue-input)
       (t3-shell-test-wait text (lambda () (member text (t3-state-test-queued shell))) 30)
       (with-current-buffer shell (t3-shell-rerender))
       (t3-state-test-check-sent text))
     (t3-shell-queue-act shell (alist-get 'id (car (cadr (t3-shell-queue--runs (t3-shell-test-session shell))))) 'up)
     (t3-shell-test-wait "the new order" (lambda () (equal '("STATE two" "STATE one") (t3-state-test-queued shell))) 30)
     (princ "STATE two moved before STATE one.\n")
     ;; Stop, then RET at the empty prompt.
     (with-current-buffer shell (t3-shell-interrupt))
     (t3-shell-test-wait "the notice of the stopped turn" (lambda () (t3-shell-test-text shell "Resume turn")) 60)
     (when (file-exists-p (expand-file-name "slow-finished" (getenv "T3_TEST_STATE"))) (error "The stopped command finished"))
     (t3-stock-snap "01-stopped-turn" :path (t3-shell-test-web-path shell) :waitText "STATE one")
     (t3-shell-test-type shell "")
     (t3-shell-test-wait "both queued prompts"
                         (lambda () (and (t3-shell-test-text shell "ONE-DONE") (t3-shell-test-text shell "TWO-DONE")
                                         (eq 'done (t3-shell-test-status shell))))
                         90)
     (with-current-buffer shell
       (let ((text (buffer-string)))
         (unless (and (string-search "SLOW-DONE" text)
                      (< (string-search "SLOW-DONE" text) (string-search "TWO-DONE" text) (string-search "ONE-DONE" text)))
           (error "Not the turn, STATE two and STATE one in this order: %s" text))
         (when (string-search "Resume turn" text) (error "The notice of the stopped turn is still there"))))
     (princ "RET at the empty prompt resumed the turn; STATE two and STATE one followed.\n")
     ;; Restart the agent: its session ends, and the thread goes on.
     (let (said)
       (unless (equal '("ready") (t3-state-test-agents)) (error "Before the restart: %S" (t3-state-test-agents)))
       (cl-letf* ((real (symbol-function 'message))
                  ((symbol-function 'message)
                   (lambda (format &rest args)
                     (let ((text (apply real format args)))
                       (when (and text (string-match-p "restarts with your next prompt\\|^T3:" text)) (setq said text))
                       text))))
         (with-current-buffer shell (t3-shell-restart-agent))
         (t3-shell-test-wait "the restart" (lambda () said) 60))
       (unless (equal said "The agent restarts with your next prompt; this conversation stays") (error "Restart: %s" said))
       (unless (equal '("stopped") (t3-state-test-agents)) (error "The old agent is still there: %S" (t3-state-test-agents))))
     (t3-shell-test-type shell "After the restart")
     (t3-shell-test-wait "an answer after the restart"
                         (lambda () (and (t3-shell-test-text shell "RESTART-DONE") (eq 'done (t3-shell-test-status shell)))) 90)
     (unless (equal '("ready") (t3-state-test-agents)) (error "No new agent: %S" (t3-state-test-agents)))
     (princ "The old agent stopped; a new one answered in the same thread.\n")
     (princ "PASS shell-thread-state\n"))))
