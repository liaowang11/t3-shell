;;; t3-shell-consult-unit.el --- Unit tests for T3 Shell's Consult features -*- lexical-binding: t; -*-
;; With Consult (the straight build of this host's Doom Emacs, if present):
;;   emacs -Q --batch -L . -l tests/t3-shell-consult-unit.el -f ert-run-tests-batch-and-exit
;; Without Consult (the `completing-read' fallback only):
;;   T3_TEST_NO_CONSULT=1 emacs -Q --batch -L . -l tests/t3-shell-consult-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(unless (getenv "T3_TEST_NO_CONSULT")
  (dolist (package '("compat" "consult"))
    (when-let* ((dir (car (last (file-expand-wildcards
                                 (expand-file-name (concat "~/.config/emacs/.local/straight/build-*/" package)))))))
      (add-to-list 'load-path dir)))
  (require 'consult nil t))
(require 't3-shell-consult)
(load (expand-file-name "t3-shell-viewport-unit" (file-name-directory (macroexp-file-name))) nil t)

(defconst t3-consult-unit--items
  (append (t3-viewport-unit--items
           `(1 "first prompt" "first reply"
               (((id . "c1") (type . "command_execution") (input . "ls") (output . "alpha-out") (status . "completed"))
                ((id . "c2") (type . "command_execution") (input . "make") (output . "beta-hidden-line\nsecond") (status . "completed"))))
           '(2 "second prompt" "second reply mentions alpha-out too"))))

(defun t3-consult-unit--record (buffer text &optional all-pages)
  (seq-find (lambda (r) (string-match-p (regexp-quote text) (plist-get r :line)))
            (t3-shell-consult--records buffer all-pages)))

(defun t3-consult-unit--line-at-point ()
  (buffer-substring-no-properties (line-beginning-position) (line-end-position)))

(ert-deftest t3-shell-consult-finds-and-opens-folded-text-in-a-shell ()
  (t3-viewport-unit--with-shell (session shell t3-consult-unit--items)
    (with-current-buffer shell
      ;; The group and its fragments are closed: the body is not in the buffer.
      (should-not (t3-viewport-unit--shows shell "beta-hidden-line"))
      (let ((record (t3-consult-unit--record shell "beta-hidden-line")))
        (should record)
        ;; The group and the fragment around the hit both open.
        (should (equal '("i:c2" "g:c1") (plist-get record :open)))
        (t3-shell-consult--show record)
        (should (string-match-p "beta-hidden-line" (t3-consult-unit--line-at-point)))
        ;; The other fragment stays closed.
        (should-not (t3-viewport-unit--shows shell "alpha-out\n"))))))

(ert-deftest t3-shell-consult-line-fallback-jumps ()
  (t3-viewport-unit--with-shell (session shell t3-consult-unit--items)
    (with-current-buffer shell
      (cl-letf (((symbol-function 't3-shell-consult--available-p) #'ignore)
                ((symbol-function 'completing-read)
                 (lambda (_prompt candidates &rest _)
                   (or (seq-find (lambda (c) (string-match-p "beta-hidden-line" c)) candidates)
                       (error "No candidate")))))
        (goto-char (point-min))
        (search-forward "second reply")
        (call-interactively #'t3-shell-consult-line))
      (should (string-match-p "beta-hidden-line" (t3-consult-unit--line-at-point)))
      ;; The mark is where the search started.
      (goto-char (mark t))
      (should (string-match-p "second reply" (t3-consult-unit--line-at-point))))))

(ert-deftest t3-shell-consult-imenu-lists-prompts-responses-and-fragments ()
  (t3-viewport-unit--with-shell (session shell t3-consult-unit--items)
    (with-current-buffer shell
      (let (offered)
        (cl-letf (((symbol-function 't3-shell-consult--available-p) #'ignore)
                  ((symbol-function 'completing-read)
                   (lambda (_prompt candidates &rest _)
                     (setq offered (mapcar #'substring-no-properties candidates))
                     (seq-find (lambda (c) (string-match-p "Command  make" c)) candidates))))
          (call-interactively #'t3-shell-consult-imenu))
        (should (seq-find (lambda (c) (string-match-p "\\`Prompt +T3> first prompt" c)) offered))
        (should (seq-find (lambda (c) (string-match-p "\\`Response +second reply" c)) offered))
        (should (seq-find (lambda (c) (string-match-p "\\`Activity +✓ Ran 2 commands" c)) offered))
        ;; Choosing a fragment opens it as well as its group.
        (should (string-match-p "Command  make" (t3-consult-unit--line-at-point)))
        (should (t3-viewport-unit--shows shell "beta-hidden-line"))))))

(ert-deftest t3-shell-consult-viewport-wide-turns-the-page ()
  (t3-viewport-unit--with-shell (session shell t3-consult-unit--items)
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (should (equal '(2 . 2) (t3-shell-viewport-position)))
        ;; The page shown has no such line; every loaded page does.
        (should-not (t3-consult-unit--record viewport "beta-hidden-line"))
        (let ((record (t3-consult-unit--record viewport "beta-hidden-line" t)))
          (t3-shell-consult--show record)
          (should (equal '(1 . 2) (t3-shell-viewport-position)))
          (should (string-match-p "beta-hidden-line" (t3-consult-unit--line-at-point))))
        ;; The viewport opened its own folds, not the shell's.
        (should-not (t3-viewport-unit--shows shell "beta-hidden-line"))))))

(ert-deftest t3-shell-consult-preview-restores-folds-and-page ()
  (t3-viewport-unit--with-shell (session shell t3-consult-unit--items)
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (with-current-buffer viewport
        (let* ((records (t3-shell-consult--records viewport t))
               (pair (t3-shell-consult--candidates records (lambda (r n) (format "%d %s" n (plist-get r :line)))))
               (hit (seq-find (lambda (c) (string-match-p "beta-hidden-line" c)) (car pair)))
               (state (t3-shell-consult--state viewport (cdr pair) nil)))
          (funcall state 'preview hit)
          (should (equal '(1 . 2) (t3-shell-viewport-position)))
          (should (t3-viewport-unit--shows viewport "beta-hidden-line"))
          ;; Quitting puts the page and the folds back.
          (funcall state 'preview nil)
          (funcall state 'exit nil)
          (should (equal '(2 . 2) (t3-shell-viewport-position)))
          (should-not (gethash "i:c2" t3-shell-ui--folds))
          (should-not (gethash "g:c1" t3-shell-ui--folds)))))))

(ert-deftest t3-shell-consult-buffer-previews-never-create-viewports ()
  (skip-unless (featurep 'consult))
  (t3-viewport-unit--with-shell (session shell t3-consult-unit--items)
    (let* ((other-session (t3-shell-make-session (t3-shell-session-env session) "t2"))
           (other (t3-shell--session-buffer other-session))
           (viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (unwind-protect
          (progn
            (switch-to-buffer other)
            (let ((buffers (buffer-list))
                  (state (t3-shell-consult--buffer-state)))
              (dolist (name (t3-shell-consult--buffer-names))
                (funcall state 'preview name)
                ;; A shell with a viewport previews the viewport; one without previews itself.
                (should (eq (window-buffer) (if (equal name (buffer-name shell)) viewport (get-buffer name)))))
              (funcall state 'preview nil)
              (funcall state 'exit nil)
              (should-not (t3-shell-viewport-buffer other t))
              (should (seq-set-equal-p buffers (buffer-list)))))
        (kill-buffer other)))))

(ert-deftest t3-shell-consult-buffer-prefix-uses-other-window ()
  (t3-viewport-unit--with-shell (session shell t3-consult-unit--items)
    (let (shown)
      (cl-letf (((symbol-function 't3-shell-consult--available-p) #'ignore)
                ((symbol-function 'completing-read) (lambda (&rest _) (buffer-name shell)))
                ((symbol-function 'switch-to-buffer) (lambda (b &rest _) (push (cons 'same b) shown)))
                ((symbol-function 'switch-to-buffer-other-window) (lambda (b &rest _) (push (cons 'other b) shown))))
        (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell-consult-buffer))
        (call-interactively #'t3-shell-consult-buffer))
      (should (equal (list (cons 'same shell) (cons 'other shell)) shown))
      (ignore session))))

(ert-deftest t3-shell-consult-tells-lines-apart-by-case ()
  (t3-viewport-unit--with-shell
      (session shell (t3-viewport-unit--items '(1 "prompt" "ERROR\n\nerror\n\nError")))
    (with-current-buffer shell
      (let ((case-fold-search t))
        (dolist (line '("ERROR" "error" "Error"))
          (let ((record (seq-find (lambda (r) (equal line (string-trim (plist-get r :line))))
                                  (t3-shell-consult--records shell))))
            (should record)
            (t3-shell-consult--show record)
            (should (equal line (string-trim (t3-consult-unit--line-at-point))))))))))

(ert-deftest t3-shell-consult-jump-leaves-the-other-windows ()
  (t3-viewport-unit--with-shell (session shell t3-consult-unit--items)
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer shell)
      (let* ((other (split-window)) (place (with-current-buffer shell (goto-char (point-min)) (search-forward "second prompt") (point))))
        (set-window-point other place)
        (t3-shell-consult--show (t3-consult-unit--record shell "first reply"))
        (should (string-search "first reply" (t3-consult-unit--line-at-point)))
        (with-current-buffer shell
          (goto-char (window-point other))
          (should (string-search "second prompt" (t3-consult-unit--line-at-point))))))))

(provide 't3-shell-consult-unit)
;;; t3-shell-consult-unit.el ends here
