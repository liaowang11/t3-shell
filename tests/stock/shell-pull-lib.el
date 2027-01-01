;;; shell-pull-lib.el --- Helpers of the pull request scenarios -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-pull-request)

(defun t3-pull-stock--key (buffer key &optional text)
  "Press KEY in BUFFER's window, on the line of TEXT; return the buffer shown then."
  (switch-to-buffer buffer)
  (when text
    (goto-char (point-min))
    (search-forward text)
    (beginning-of-line))
  (execute-kbd-macro (kbd key))
  (window-buffer))

(defun t3-pull-stock--config (change)
  "Read the fake GitHub's state and call CHANGE with it; write the state only if it changed."
  (let* ((file (getenv "T3_TEST_GITHUB_CONFIG"))
         (config (with-temp-buffer (insert-file-contents file) (json-parse-buffer :object-type 'hash-table)))
         (pull (aref (gethash "example/fixture" (gethash "pulls" config)) 0))
         (old (json-serialize config)))
    (prog1 (funcall change pull)
      ;; The fake GitHub reads and writes it too: replace it at once, and not when only reading.
      (unless (equal old (json-serialize config))
        (with-temp-file (concat file ".new") (insert (json-serialize config)))
        (rename-file (concat file ".new") file t)))))

(defun t3-pull-stock--sent (test)
  "The last request the fake GitHub received for which TEST is non-nil."
  (with-temp-buffer
    (insert-file-contents (getenv "T3_TEST_GITHUB_LOG"))
    (car (last (seq-filter test (mapcar (lambda (line) (json-parse-string line :object-type 'alist :array-type 'list :false-object nil))
                                        (split-string (buffer-string) "\n" t)))))))

(defun t3-pull-stock--sees (buffer text)
  "Wait until BUFFER shows TEXT."
  (t3-shell-test-wait text (lambda () (t3-shell-test-text buffer text)) 40))

(defun t3-pull-stock--act (buffer label &rest answers)
  "Choose LABEL in Actions in BUFFER and give ANSWERS to the questions that follow.
Return what each question offered."
  (let ((answers (cons label answers)) offered)
    ;; GitHub has a change before the page knows, and the page takes one at a time.
    (t3-shell-test-wait "the last change" (lambda () (not (buffer-local-value 't3-shell-forge--writing buffer))) 40)
    (switch-to-buffer buffer)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (prompt table &rest _)
                 (push (all-completions "" table) offered)
                 (let ((answer (or (pop answers) (error "Unexpected question: %s" prompt))))
                   ;; An answer may be the start of a long candidate.
                   (or (car (all-completions answer table))
                       (error "%s does not offer %S but %S" prompt answer (car offered))))))
              ((symbol-function 'yes-or-no-p) (lambda (_) t)))
      (execute-kbd-macro (kbd "C-c .")))
    (when answers (error "Not asked for: %S" answers))
    (cdr (nreverse offered))))
