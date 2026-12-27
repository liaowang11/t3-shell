;;; shell-queue-held.el --- T3 Shell queue picker: a held queue, [Resume queue], [Remove all] -*- lexical-binding: t; -*-
;; Drives `t3-shell-queue' against stock T3; only the picker's answers are stubbed (in a terminal
;; Emacs the first read shows in a real minibuffer for the shot).
(eval-and-compile (load (expand-file-name "shell-recall-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-queue)

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_QUEUE")))
          (t3-shell-confirm-interrupt nil)
          (shell (t3-recall-test-launch env project "Run the slow step")))
     (t3-shell-test-wait "the slow step" (lambda () (t3-shell-test-text shell "sleep 20")) 60)
     (dolist (text '("QUEUE one" "QUEUE two" "QUEUE three"))
       (let ((before (length (t3-recall-test-runs shell "queued"))))
         (t3-shell-test-type shell text #'t3-shell-queue-input)
         (t3-shell-test-wait text (lambda () (> (length (t3-recall-test-runs shell "queued")) before)) 30)))
     ;; Stop the turn: T3 interrupts it and holds the queue.
     (with-current-buffer shell (t3-shell-interrupt))
     (t3-shell-test-wait "the held queue"
                         (lambda () (let ((queued (t3-recall-test-runs shell "queued")))
                                      (and (= 3 (length queued))
                                           (seq-every-p (lambda (e) (t3-shell-truthy (alist-get 'queueHeld (car e)))) queued)
                                           (t3-recall-test-runs shell "interrupted"))))
                         60)
     (when (file-exists-p (expand-file-name "slow-finished" (getenv "T3_TEST_QUEUE"))) (error "The stopped command finished"))
     (unless (and (t3-shell-test-text shell "Start (s)") (not (t3-shell-test-text shell "Steer (s)")))
       (error "The held queue must offer Start instead of Steer"))
     ;; The picker offers the held queue in order, marked held, with [Resume queue] and [Remove all].
     (with-current-buffer shell
       (t3-recall-test-show-picker "01-held-queue" (list :path (t3-shell-test-web-path shell) :waitText "QUEUE three")
                                   #'t3-shell-queue (t3-recall-test-answer "[Resume queue]")))
     (let ((offered t3-recall-test-offered))
       (unless (equal '("1. QUEUE one" "2. QUEUE two" "3. QUEUE three" "[Resume queue]" "[Remove all]") (mapcar #'car offered))
         (error "Held queue candidates: %S" offered))
       (unless (string-match-p "\\`held\\b" (cadr (assoc "1. QUEUE one" offered)))
         (error "The held prompt is not marked held: %S" offered))
       (princ (format "Held queue offered %S; 1. annotated %S.\n" (mapcar #'car offered) (cadr (car offered)))))
     ;; [Resume queue]: T3 starts the head of the queue.
     (t3-shell-test-wait "QUEUE one running"
                         (lambda () (and (t3-shell-test-text shell "sleep 10")
                                         (= 2 (length (t3-recall-test-runs shell "queued")))))
                         60)
     (when (seq-some (lambda (e) (t3-shell-truthy (alist-get 'queueHeld (car e)))) (t3-recall-test-runs shell "queued"))
       (error "The queue is still held after [Resume queue]"))
     (princ "[Resume queue] started QUEUE one; the two behind it are no longer held.\n")
     ;; [Remove all] while QUEUE one runs: the rest never start.
     (let (asked)
       (with-current-buffer shell
         (cl-letf (((symbol-function 'completing-read) (t3-recall-test-answer "[Remove all]"))
                   ((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) t)))
           (t3-shell-queue)))
       (unless (and asked (string-match-p "Remove all 2 queued prompts" asked))
         (error "Remove all confirmation: %S" asked)))
     (unless (equal '("1. QUEUE two" "2. QUEUE three" "[Remove all]") (mapcar #'car t3-recall-test-offered))
       (error "Running queue candidates: %S" t3-recall-test-offered))
     (t3-shell-test-wait "an empty queue" (lambda () (null (t3-recall-test-runs shell "queued"))) 30)
     (t3-shell-test-wait "QUEUE one done" (lambda () (and (t3-shell-test-text shell "ONE-DONE") (eq 'done (t3-shell-test-status shell)))) 90)
     (let ((cancelled (mapcar #'cdr (t3-recall-test-runs shell "cancelled"))))
       (unless (equal '("QUEUE three" "QUEUE two") (sort cancelled #'string<))
         (error "Cancelled prompts: %S" cancelled))
       (when (seq-some (lambda (e) (alist-get 'startedAt (car e))) (t3-recall-test-runs shell "cancelled"))
         (error "A removed prompt started")))
     (t3-shell-test-wait "the composer settles" (lambda () (not (t3-shell-test-text shell "Queued"))) 10)
     (t3-stock-snap "02-queue-removed" :path (t3-shell-test-web-path shell) :waitText "ONE-DONE")
     (princ "[Remove all] offered (\"1. QUEUE two\" \"2. QUEUE three\" \"[Remove all]\") and cancelled both before they started; QUEUE one finished.\n")
     (princ "PASS shell-queue-held\n"))))
