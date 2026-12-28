;;; shell-recall.el --- T3 Shell recall, queue picker and program status against stock T3 -*- lexical-binding: t; -*-
;; Drives `t3-shell-recall', `t3-shell-recall-input', `t3-shell-queue' and
;; `t3-shell-program-status-mode' for real; only picker answers and removal confirmation are stubbed.
;; Program status goes to a terminal frame opened on a pty this scenario holds, so the OSC
;; 7501 reports are the bytes Emacs wrote to that terminal.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-recall)
(require 't3-shell-queue)
(require 't3-shell-program-status)

(defvar t3-recall-test-tty-output "" "Everything Emacs wrote to the pty terminal.")
(defvar t3-recall-test-offered nil "Candidates the last stubbed read was offered, without keys.")
(defvar t3-recall-test-reads nil "Candidates of every stubbed read, newest first.")
(defvar t3-recall-test-requests nil "Helper requests logged while recall runs: (METHOD . PARAMS).")

(defun t3-recall-test-reports ()
  "The OSC 7501 reports written to the pty so far, decoded: ((state . S) (id . I) (title . T) ...)."
  (let ((pos 0) reports)
    (while (string-match "\e]7501;\\([^\e]*\\)\e\\\\" t3-recall-test-tty-output pos)
      (setq pos (match-end 0))
      (push (mapcar (lambda (pair)
                      (let* ((cut (string-search "=" pair)) (key (intern (substring pair 0 cut))) (value (substring pair (1+ cut))))
                        (cons key (if (memq key '(title msg)) (decode-coding-string (base64-decode-string value) 'utf-8) value))))
                    (split-string (match-string 1 t3-recall-test-tty-output) ":"))
            reports))
    (nreverse reports)))

(defun t3-recall-test-report-p (&rest fields)
  "Non-nil when some report has every (KEY . VALUE) of FIELDS; a VALUE regexp matches msg."
  (seq-find (lambda (report)
              (seq-every-p (lambda (field)
                             (let ((value (alist-get (car field) report)))
                               (if (eq (car field) 'msg) (and value (string-match-p (cdr field) value))
                                 (equal value (cdr field)))))
                           fields))
            (t3-recall-test-reports)))

(defun t3-recall-test-strip (candidate)
  "CANDIDATE without its invisible trailing key."
  (substring-no-properties candidate 0 (if (>= (aref candidate (1- (length candidate))) #x100000) -1 nil)))

(defun t3-recall-test-answer (&rest answers)
  "A `completing-read' stub: each call takes the next of ANSWERS, a prefix of the candidate to pick."
  (lambda (_prompt table &rest _)
    (let* ((candidates (all-completions "" table))
           (prefix (pop answers)))
      (setq t3-recall-test-offered (mapcar #'t3-recall-test-strip candidates))
      (push t3-recall-test-offered t3-recall-test-reads)
      (or (seq-find (lambda (c) (string-prefix-p prefix c)) candidates)
          (error "No candidate %S among %S" prefix t3-recall-test-offered)))))

(defun t3-shell-find-session-buffer-for-test (env id)
  (let ((session (t3-shell-find-session env id))) (and session (t3-shell-session-buffer session))))

(defun t3-recall-test-launch (env project text)
  "A new shell that sent TEXT; returns it once the thread exists."
  (let ((shell (t3-shell-new env project '(:runtime-mode "full-access") t)))
    (t3-shell-test-type shell text)
    (t3-shell-test-wait "the launch" (lambda () (t3-shell-session-thread-id (t3-shell-test-session shell))) 60)
    shell))

(defun t3-recall-test-queued (shell)
  (seq-filter (lambda (r) (equal (alist-get 'status r) "queued"))
              (alist-get 'runs (t3-shell-session-projection (t3-shell-test-session shell)))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_RECALL")))
          (main-frame (selected-frame))
          (sink (make-process :name "rex-pty" :command '("sh" "-c" "stty raw -echo; exec sleep 600")
                              :connection-type 'pty :noquery t
                              :filter (lambda (_p s) (setq t3-recall-test-tty-output (concat t3-recall-test-tty-output s)))))
          (frame (progn (accept-process-output sink 0.3)
                        (make-terminal-frame `((tty . ,(process-tty-name sink)) (tty-type . "xterm-256color")
                                               (environment . ("REX_BLOCK=1" "TERM=xterm-256color")))))))
     (select-frame main-frame)
     (unwind-protect
         (progn
           (unless (t3-shell-program-status--rex-terminal-p (frame-terminal frame)) (error "The pty is not a Rex terminal"))
           (t3-shell-program-status-mode 1)
           ;; Program status: a fresh launch reports working, then done with the last message.
           (let* ((alpha (t3-recall-test-launch env project "RECALL alpha please"))
                  (alpha-id (t3-shell-session-thread-id (t3-shell-test-session alpha)))
                  (slug (t3-shell-program-status--segment alpha-id)))
             (t3-shell-test-wait "alpha done" (lambda () (eq 'done (t3-shell-test-status alpha))) 90)
             (t3-shell-test-wait "alpha's done report" (lambda () (t3-recall-test-report-p '(state . "done") `(id . ,slug))) 30)
             (unless (t3-recall-test-report-p '(state . "working") `(id . ,slug) '(app . "emacs"))
               (error "No working report for a fresh launch: %S" (t3-recall-test-reports)))
             (unless (t3-recall-test-report-p '(state . "done") `(id . ,slug) '(msg . "zebracorn ledger"))
               (error "The done report lacks the last message: %S" (t3-recall-test-reports)))
             (princ (format "Program status in the pty: %S\n"
                            (mapcar (lambda (r) (list (alist-get 'state r) (alist-get 'msg r)))
                                    (seq-filter (lambda (r) (equal (alist-get 'id r) slug)) (t3-recall-test-reports)))))
             (with-current-buffer alpha (t3-shell-rename "Alpha recall"))
             (t3-shell-test-wait "alpha's title" (lambda () (equal "Alpha recall" (alist-get 'title (t3-shell-row env alpha-id)))) 30)
             ;; Push the hit out of the first history window, so recall has to page it in.
             (dotimes (i 11)
               (t3-shell-test-type alpha (format "recall filler turn %02d" (1+ i)))
               (t3-shell-test-wait "a filler turn" (lambda () (and (eq 'done (t3-shell-test-status alpha))
                                                                   (= (+ 2 i) (t3-shell-test-count alpha "RECALL-DONE"))))
                                   90))
             ;; Queue picker: two prompts behind a slow turn, in order; remove the second one.
             (let* ((beta (t3-recall-test-launch env project "Run the slow step"))
                    (beta-slug (t3-shell-program-status--segment (t3-shell-session-thread-id (t3-shell-test-session beta)))))
               (t3-shell-test-wait "the slow step" (lambda () (t3-shell-test-text beta "sleep 12")) 60)
               (condition-case nil
                   (t3-shell-test-wait "beta's tool detail"
                                       (lambda () (t3-recall-test-report-p '(state . "working") `(id . ,beta-slug) '(msg . "sleep 12")))
                                       10)
                 (error (error "No tool detail for beta: %S"
                               (seq-filter (lambda (r) (equal (alist-get 'id r) beta-slug)) (t3-recall-test-reports)))))
               (t3-shell-test-type beta "QUEUE one" #'t3-shell-queue-input)
               (t3-shell-test-wait "the first queued prompt" (lambda () (= 1 (length (t3-recall-test-queued beta)))) 30)
               (t3-shell-test-type beta "QUEUE two" #'t3-shell-queue-input)
               (t3-shell-test-wait "the second queued prompt" (lambda () (= 2 (length (t3-recall-test-queued beta)))) 30)
               (unless (eq 'working (t3-shell-test-status beta)) (error "The slow turn ended before the queue test"))
               (setq t3-recall-test-reads nil)
               (with-current-buffer beta
                 (let (asked)
                   (cl-letf (((symbol-function 'completing-read) (t3-recall-test-answer "2." "remove"))
                             ((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) t)))
                     (t3-shell-queue))
                   (unless (and asked (string-search "QUEUE two" asked)) (error "Remove confirmation: %S" asked))))
               (t3-shell-test-wait "the removal" (lambda () (= 1 (length (t3-recall-test-queued beta)))) 30)
               (let* ((left (car (t3-recall-test-queued beta)))
                      (message (seq-find (lambda (m) (equal (alist-get 'id m) (alist-get 'userMessageId left)))
                                         (alist-get 'messages (t3-shell-session-projection (t3-shell-test-session beta))))))
                 (unless (equal "QUEUE one" (alist-get 'text message)) (error "The wrong prompt was removed: %S" message)))
               (let ((offered (car (last t3-recall-test-reads))))
                 (unless (equal '("1. QUEUE one" "2. QUEUE two" "[Remove all]") offered)
                   (error "Queue candidates: %S" offered))
                 (princ (format "Queue picker offered %S while working, then %S; removing 2. left QUEUE one queued.\n"
                                offered t3-recall-test-offered)))
               (t3-shell-test-wait "beta idle after its queue" (lambda () (and (eq 'done (t3-shell-test-status beta))
                                                                               (null (t3-recall-test-queued beta))))
                                   120)
               (t3-shell-test-wait "beta's done report" (lambda () (t3-recall-test-report-p '(state . "done") `(id . ,beta-slug))) 30)
               ;; Showing beta acknowledges its done; killing alpha clears its record.
               (switch-to-buffer beta)
               (run-hook-with-args 'window-buffer-change-functions (selected-window))
               (t3-shell-test-wait "beta's idle report"
                                   (lambda () (let ((own (seq-filter (lambda (r) (equal (alist-get 'id r) beta-slug)) (t3-recall-test-reports))))
                                                (equal "idle" (alist-get 'state (car (last own))))))
                                   10)
               (kill-buffer alpha)
               (t3-shell-test-wait "alpha's clear report" (lambda () (t3-recall-test-report-p '(state . "clear") `(id . ,slug))) 10)
               (princ "Showing beta reported idle; killing alpha's shell reported clear.\n")
               ;; Reopen alpha in the background: its first window must not hold the hit.
               (let ((reopened (t3-shell-open-thread env alpha-id)))
                 (t3-shell-test-wait "alpha's bounded window" (lambda () (t3-shell-test-text reopened "recall filler turn 11")) 30)
                 (when (t3-shell-test-text reopened "zebracorn") (error "The hit is inside alpha's first history window"))
                 (princ "Reopened alpha shows its newest window without the hit.\n"))
               ;; Recall: search every server, choose the message hit, open alpha at it.
               (let (answer)
                 (t3-shell-test-wait "the search index"
                                     (lambda () (setq answer (t3-shell-request-sync env "search" '((query . "zebracorn")) 10))
                                       (seq-find (lambda (m) (equal (alist-get 'threadId m) alpha-id)) (alist-get 'matches answer)))
                                     30))
               (let ((log (lambda (_env method params &rest _) (push (cons method params) t3-recall-test-requests))))
                 (advice-add 't3-shell-request :before log)
                 (unwind-protect
                     (cl-letf (((symbol-function 'completing-read) (t3-recall-test-answer "…alpha answer names the zebracorn")))
                       (t3-shell-recall "zebracorn"))
                   ;; Keep logging until the page-in is sent; it follows the open asynchronously.
                   (t3-shell-test-wait "the page-in request" (lambda () (assoc "history" t3-recall-test-requests)) 30)
                   (advice-remove 't3-shell-request log)))
               (unless (alist-get 'throughEntryId (cdr (assoc "history" t3-recall-test-requests)))
                 (error "Recall paged without a target: %S" (assoc "history" t3-recall-test-requests)))
               (let ((alpha2 (window-buffer)))
                 (unless (equal alpha-id (t3-shell-session-thread-id (t3-shell-buffer-session alpha2)))
                   (error "Recall showed %S" (buffer-name alpha2)))
                 (unless (eq alpha2 (t3-shell-find-session-buffer-for-test env alpha-id))
                   (error "Recall did not reuse the live shell"))
                 (t3-shell-test-wait "point at the hit"
                                     (lambda () (with-current-buffer alpha2
                                                  (and t3-shell-recall--overlay
                                                       (equal "zebracorn" (buffer-substring-no-properties
                                                                           (point) (min (point-max) (+ (point) 9))))
                                                       (= (point) (overlay-start t3-shell-recall--overlay)))))
                                     30)
                 (princ (format "Recall offered %S, paged history through the hit outside the first window, and opened Alpha recall at the highlighted hit.\n" t3-recall-test-offered))
                 ;; Prompt recall in the reopened shell (empty input ring): its own prompt first, then beta's.
                 (with-current-buffer alpha2
                   (cl-letf (((symbol-function 'completing-read) (t3-recall-test-answer "RECALL alpha")))
                     (t3-shell-recall-input))
                   (unless (equal "RECALL alpha please" (t3-shell--input)) (error "Recalled input: %S" (t3-shell--input))))
                 ;; Alpha's own prompts first, newest first (paging loaded the oldest), then beta's.
                 (let ((offered t3-recall-test-offered))
                   (unless (and (equal "recall filler turn 11" (car offered))
                                (equal '("RECALL alpha please" "QUEUE one" "Run the slow step")
                                       (seq-drop offered 11)))
                     (error "Prompt candidates: %S" offered))
                   (princ (format "Prompt recall offered %d prompts, alpha's newest first and beta's last %S, and put the choice in the prompt.\n"
                                  (length offered) (seq-drop offered 11)))))))
           (princ "PASS shell-recall\n"))
       (t3-shell-program-status-mode -1)
       (when (frame-live-p frame) (delete-frame frame t))
       (delete-process sink)))))
