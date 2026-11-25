;;; shell-lifecycle-lib.el --- Helpers for the shell-lifecycle-* scenarios -*- lexical-binding: t; -*-
;; Not a scenario: run-all.sh skips files ending in -lib.el.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-links)

(defun t3-shell-test-thread (shell) (t3-shell-session-thread (t3-shell-test-session shell)))

(defun t3-shell-test-new-buffer (before)
  "The one T3 Shell buffer not in BEFORE, once it exists."
  (t3-shell-test-wait "a new shell" (lambda () (seq-remove (lambda (b) (memq b before)) (t3-shell-buffers))) 60)
  (car (seq-remove (lambda (b) (memq b before)) (t3-shell-buffers))))

(defun t3-shell-test-in (shell keys)
  "Run the command KEYS is bound to in SHELL."
  (with-current-buffer shell (call-interactively (key-binding (kbd keys)))))

(defun t3-lc-call (function &rest args)
  "Call FUNCTION with ARGS and a callback; wait and return its value, or signal its failure."
  (let (done value failure)
    (apply function (append args (list (lambda (v f) (setq done t value v failure f)))))
    (t3-shell-test-wait (format "%s" function) (lambda () done) 60)
    (when failure (error "%s: %s" function failure))
    value))

(defun t3-lc-failure (function &rest args)
  "Call FUNCTION with ARGS and a callback that must report a failure; return it."
  (let (done failure)
    (apply function (append args (list (lambda (_v f) (setq done t failure f)))))
    (t3-shell-test-wait (format "%s to fail" function) (lambda () done) 60)
    (or failure (error "%s did not fail" function))))

(defun t3-lc-items (buffer)
  (mapcar (lambda (row) (alist-get 'item row))
          (alist-get 'visibleTurnItems (t3-shell-session-projection (t3-shell-test-session buffer)))))

(defun t3-lc-item (buffer type needle)
  "The first projected TYPE item in BUFFER whose text contains NEEDLE."
  (seq-find (lambda (item) (and (equal type (alist-get 'type item)) (string-search needle (or (alist-get 'text item) ""))))
            (t3-lc-items buffer)))

(defun t3-lc-turn (buffer text &optional reply)
  "Send TEXT from BUFFER; wait until the shell is done and has one more REPLY (a string) than before."
  (let ((before (t3-shell-test-count buffer reply)))
    (t3-shell-test-type buffer text)
    (t3-shell-test-wait (format "the turn %S" text) (lambda () (> (t3-shell-test-count buffer reply) before)) 120)
    (t3-shell-test-wait "idle" (lambda () (eq (t3-shell-test-status buffer) 'done)) 60)
    (t3-lc-wait-settled buffer)))

(defun t3-lc-wait-settled (buffer)
  "Wait until every run of BUFFER's thread finished and has a ready or missing checkpoint."
  (t3-shell-test-wait
   "settled runs and checkpoints"
   (lambda ()
     (let* ((projection (t3-shell-session-projection (t3-shell-test-session buffer)))
            (runs (alist-get 'runs projection))
            (checkpoints (alist-get 'checkpoints projection)))
       (and runs
            (seq-every-p (lambda (run) (member (alist-get 'status run) '("completed" "rolled_back" "failed" "interrupted" "cancelled"))) runs)
            (seq-every-p (lambda (run)
                           (or (equal "rolled_back" (alist-get 'status run))
                               (seq-find (lambda (c) (and (equal (alist-get 'appRunOrdinal c) (alist-get 'ordinal run))
                                                          (member (alist-get 'status c) '("ready" "missing"))))
                                         checkpoints)))
                         runs))))
   60))

(defun t3-lc-goto (buffer text &optional type)
  "Move point in BUFFER to the first visible row showing TEXT (of row TYPE when given)."
  (with-current-buffer buffer
    (goto-char (point-min))
    (while (progn (unless (search-forward text nil t) (error "%s does not show %S" (buffer-name buffer) text))
                  (and type (not (equal type (alist-get 'type (alist-get 'item (t3-shell-row-at-point))))))))
    (goto-char (match-beginning 0))))

(defun t3-lc-input (buffer) (with-current-buffer buffer (t3-shell--input)))

(defun t3-lc-git (dir &rest args)
  (with-temp-buffer
    (let ((default-directory (file-name-as-directory dir)))
      (unless (zerop (apply #'call-process "git" nil t nil args)) (error "git %S failed in %s: %s" args dir (buffer-string)))
      (string-trim (buffer-string)))))

(defun t3-lc-read-file (file) (with-temp-buffer (insert-file-contents-literally file) (buffer-string)))

(defun t3-lc-user-error (buffer keys-or-function)
  "Run KEYS-OR-FUNCTION in BUFFER; return the `user-error' message it must signal."
  (with-current-buffer buffer
    (condition-case err
        (progn (if (stringp keys-or-function) (call-interactively (key-binding (kbd keys-or-function)))
                 (funcall keys-or-function))
               (error "%S did not refuse" keys-or-function))
      (user-error (message "%s" (error-message-string err)) (error-message-string err)))))

(defun t3-lc-snap (name &rest web)
  "`t3-stock-snap' NAME (with WEB) of the selected window alone, so its header line fits."
  (delete-other-windows)
  (apply #'t3-stock-snap name web))

(provide 'shell-lifecycle-lib)
