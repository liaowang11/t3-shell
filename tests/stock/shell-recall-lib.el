;;; shell-recall-lib.el --- Helpers for the shell-recall-*, shell-queue-* and shell-switch-* scenarios -*- lexical-binding: t; -*-
;; Not a scenario: run-all.sh skips files ending in -lib.el.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(defvar t3-recall-test-tty-output "" "Everything Emacs wrote to the pty terminal.")
(defvar t3-recall-test-offered nil "Candidates of the last stubbed read, without keys, with annotations.")
(defvar t3-recall-test-reads nil "`t3-recall-test-offered' of every stubbed read, newest first.")

(defun t3-recall-test-strip (candidate)
  "CANDIDATE without its invisible trailing key characters."
  (substring-no-properties (concat (seq-take-while (lambda (ch) (< ch #x100000)) candidate))))

(defun t3-recall-test-answer (&rest answers)
  "A `completing-read' stub: each call takes the next of ANSWERS, text the candidate to pick starts with
(or, failing that, holds).
Records ((CANDIDATE ANNOTATION) ...) in `t3-recall-test-offered'."
  (lambda (_prompt table &rest _)
    (let* ((candidates (all-completions "" table))
           (metadata (and (functionp table) (cdr (funcall table "" nil 'metadata))))
           (annotate (alist-get 'annotation-function metadata))
           (prefix (pop answers)))
      (setq t3-recall-test-offered
            (mapcar (lambda (c) (list (t3-recall-test-strip c)
                                      (string-trim (substring-no-properties (or (and annotate (funcall annotate c)) "")))))
                    candidates))
      (push t3-recall-test-offered t3-recall-test-reads)
      (or (seq-find (lambda (c) (string-prefix-p prefix c)) candidates)
          (seq-find (lambda (c) (string-search prefix c)) candidates)
          (error "No candidate %S among %S" prefix t3-recall-test-offered)))))

(defun t3-recall-test-launch (env project text &optional draft)
  "A new shell (DRAFT settings, default full access) that sent TEXT; returns it once the thread exists."
  (let ((shell (t3-shell-new env project (or draft '(:runtime-mode "full-access")) t)))
    (t3-shell-test-type shell text)
    (t3-shell-test-wait "the launch" (lambda () (t3-shell-session-thread-id (t3-shell-test-session shell))) 60)
    shell))

(defun t3-recall-test-runs (shell status)
  "SHELL's runs with STATUS, each as (RUN . PROMPT-TEXT)."
  (let ((projection (t3-shell-session-projection (t3-shell-test-session shell))))
    (delq nil (mapcar (lambda (run)
                        (when (equal (alist-get 'status run) status)
                          (cons run (alist-get 'text (seq-find (lambda (m) (equal (alist-get 'id m) (alist-get 'userMessageId run)))
                                                               (alist-get 'messages projection))))))
                      (alist-get 'runs projection)))))

;;;; Program status on a pty terminal

(defun t3-recall-test-open-pty ()
  "A terminal frame on a pty this scenario holds, as Rex would; returns (FRAME . PROCESS).
Everything Emacs writes to that terminal collects in `t3-recall-test-tty-output'."
  (let* ((main (selected-frame))
         (sink (make-process :name "rex-pty" :command '("sh" "-c" "stty raw -echo; exec sleep 600")
                             :connection-type 'pty :noquery t
                             :filter (lambda (_p s) (setq t3-recall-test-tty-output (concat t3-recall-test-tty-output s)))))
         (frame (progn (accept-process-output sink 0.3)
                       (make-terminal-frame `((tty . ,(process-tty-name sink)) (tty-type . "xterm-256color")
                                              (environment . ("REX_BLOCK=1" "TERM=xterm-256color")))))))
    (select-frame main)
    (cons frame sink)))

(defun t3-recall-test-close-pty (pty)
  (when (frame-live-p (car pty)) (delete-frame (car pty) t))
  (delete-process (cdr pty)))

(defun t3-recall-test-reports ()
  "The OSC 7501 reports written to the pty so far, decoded: ((state . S) (id . I) (msg . M) ...)."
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

(defun t3-recall-test-reports-of (id)
  (mapcar (lambda (r) (delq nil (list (alist-get 'state r) (alist-get 'kind r) (alist-get 'msg r))))
          (seq-filter (lambda (r) (equal (alist-get 'id r) id)) (t3-recall-test-reports))))

;;;; Showing a picker in a terminal Emacs

(defun t3-recall-test-show-picker (name web table-fn chooser)
  "Shoot NAME (WEB as for `t3-stock-snap') with a real minibuffer over TABLE-FN's read, then answer.
In batch Emacs (no screen) CHOOSER, a `completing-read' stub, answers instead and nothing is shot.
TABLE-FN is a function that runs the command reading the picker."
  (if noninteractive
      (cl-letf (((symbol-function 'completing-read) chooser)) (funcall table-fn))
    (let ((answer nil) (shot nil))
      (fido-vertical-mode 1)
      (unwind-protect
          (cl-letf* ((real (symbol-function 'completing-read))
                     ((symbol-function 'completing-read)
                      (lambda (prompt table &rest args)
                        ;; Work out the answer with the stub, then let the real minibuffer show the list
                        ;; (the first read only; later reads, such as an action, are answered directly).
                        (setq answer (funcall chooser prompt table))
                        (if shot answer
                        (setq shot t)
                        (run-at-time 0.8 nil (lambda ()
                                               (apply #'t3-stock-snap name web)
                                               ;; A click on the test's window selects another one, where
                                               ;; the answer would go into a read-only transcript.
                                               (select-window (active-minibuffer-window))
                                               (delete-minibuffer-contents)
                                               (insert answer)
                                               (exit-minibuffer)))
                        (let ((result (apply real prompt table args)))
                          ;; fido completes to the first candidate; the stub's choice is the answer.
                          (ignore result)
                          answer)))))
            (funcall table-fn))
        (fido-vertical-mode -1)))))

(provide 'shell-recall-lib)
