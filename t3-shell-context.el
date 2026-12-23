;;; t3-shell-context.el --- T3 Shell: what the editor shows, for a prompt -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `t3-shell-insert-context' puts what you are looking at in a thread's draft.
;; `t3-shell-context-sources' says what that is: the first source with something
;; to say gives the text.  A file is named by its path in the thread's checkout,
;; so the agent can open it; a buffer without a file is quoted.

;;; Code:

(require 'seq)
(require 'subr-x)

(declare-function dired-get-marked-files "dired" (&optional localp arg filter distinguish-one-marked error))
(declare-function flymake-diagnostics "flymake" (&optional beg end))
(declare-function flymake-diagnostic-beg "flymake" (diag))
(declare-function flymake-diagnostic-text "flymake" (diag &optional parts))
(declare-function flymake-diagnostic-type "flymake" (diag))
(declare-function flycheck-overlay-errors-at "ext:flycheck" (pos))
(declare-function flycheck-error-column "ext:flycheck" (err))
(declare-function flycheck-error-level "ext:flycheck" (err))
(declare-function flycheck-error-line "ext:flycheck" (err))
(declare-function flycheck-error-message "ext:flycheck" (err))

(defcustom t3-shell-context-sources '(files region error line)
  "What `t3-shell-insert-context' looks at, in order.
The first source that has something to say gives the text:
  `files'   the marked files in Dired, or the one at point; the file of a
            buffer that shows no text, such as an image or a PDF
  `region'  the active region, with its place
  `error'   the Flymake or Flycheck errors at point
  `line'    the place of the current line
A source may also be a function.  It is called in the editor buffer with the
directory of the thread's checkout, or nil when that is unknown, and returns
the text or nil."
  :type '(repeat (choice (const :tag "Files in Dired, images and PDFs" files)
                         (const :tag "Active region" region)
                         (const :tag "Error at point" error)
                         (const :tag "Current line" line)
                         function))
  :group 't3-shell)

(defvar t3-shell-context-mapped-root nil
  "Where the target thread's checkout is on this machine, if that differs.")

(defun t3-shell-context-path (file root)
  "FILE as the agent of a thread in checkout ROOT names it."
  ;; Purely lexical: do not open a server path or consult TRAMP.
  (let* ((file (expand-file-name file))
         (inside (lambda (dir file)
                   (and dir (string-prefix-p (file-name-as-directory dir) file)
                        (substring file (length (file-name-as-directory dir)))))))
    (or (funcall inside t3-shell-context-mapped-root file)
        (funcall inside root (file-local-name file))
        (file-local-name file))))

(defun t3-shell-context--language ()
  "Best-effort Markdown fence language name from the current `major-mode'."
  (if (derived-mode-p 'comint-mode 'compilation-mode 'special-mode 'fundamental-mode) ""
    (let ((name (string-remove-suffix "-mode" (symbol-name major-mode))))
      (setq name (string-remove-suffix "-ts" name))
      (if (equal name "emacs-lisp") "elisp" name))))

(defun t3-shell-context--fence (text)
  "TEXT in a code fence longer than any inside it."
  (let ((fence "```"))
    (while (string-search fence text) (setq fence (concat fence "`")))
    (format "%s%s\n%s\n%s" fence (t3-shell-context--language) (string-trim-right text) fence)))

(defun t3-shell-context-region (beg end root)
  "The text BEG..END and its place, for a thread in checkout ROOT."
  (let* ((l1 (line-number-at-pos beg t))
         ;; A region up to the start of a line does not include that line.
         (l2 (line-number-at-pos (if (and (> end beg) (save-excursion (goto-char end) (bolp))) (1- end) end) t))
         (several (/= l1 l2)))
    (concat (if buffer-file-name
                (format (if several "@%s:L%d-L%d\n" "@%s:L%d\n") (t3-shell-context-path buffer-file-name root) l1 l2)
              (format "From the Emacs buffer %s:\n" (buffer-name)))
            (t3-shell-context--fence (buffer-substring-no-properties beg end)))))

(defun t3-shell-context--files (root)
  (let ((files (cond ((derived-mode-p 'dired-mode) (dired-get-marked-files nil nil nil nil nil))
                     ((and buffer-file-name (derived-mode-p 'image-mode 'doc-view-mode 'pdf-view-mode))
                      (list buffer-file-name)))))
    (and files (mapconcat (lambda (file) (concat "@" (t3-shell-context-path file root))) files " "))))

(defun t3-shell-context--severity (type)
  "The plain name of diagnostic TYPE, such as `:error' or `eglot-warning'."
  (let ((name (format "%s" type)))
    (cond ((string-search "warn" name) "warning")
          ((string-match-p "note\\|info" name) "note")
          (t "error"))))

(defun t3-shell-context--error (root)
  (when-let* ((errors
               (or (and (bound-and-true-p flymake-mode)
                        (mapcar (lambda (diag)
                                  (save-excursion
                                    (goto-char (flymake-diagnostic-beg diag))
                                    (list (line-number-at-pos nil t) (1+ (current-column))
                                          (flymake-diagnostic-type diag) (flymake-diagnostic-text diag))))
                                (flymake-diagnostics (point))))
                   (and (bound-and-true-p flycheck-mode)
                        (mapcar (lambda (err)
                                  (list (flycheck-error-line err) (or (flycheck-error-column err) 1)
                                        (flycheck-error-level err) (flycheck-error-message err)))
                                (flycheck-overlay-errors-at (point)))))))
    (let ((path (if buffer-file-name (t3-shell-context-path buffer-file-name root) (buffer-name))))
      (mapconcat (pcase-lambda (`(,line ,column ,type ,text))
                   (format "@%s:L%d:%d %s: %s" path line column (t3-shell-context--severity type)
                           (string-trim (or text ""))))
                 errors "\n"))))

(defun t3-shell-context--line (root)
  (if buffer-file-name
      (format "@%s:L%d" (t3-shell-context-path buffer-file-name root) (line-number-at-pos nil t))
    ;; The agent cannot open this buffer, so a place in it says nothing.
    (let ((beg (line-beginning-position)) (end (line-end-position)))
      (unless (string-blank-p (buffer-substring-no-properties beg end))
        (t3-shell-context-region beg end root)))))

(defun t3-shell-context (root)
  "What this buffer shows at point, for a thread in checkout ROOT, or nil."
  (seq-some (lambda (source)
              (pcase source
                ('files (t3-shell-context--files root))
                ('region (and (use-region-p) (t3-shell-context-region (region-beginning) (region-end) root)))
                ('error (t3-shell-context--error root))
                ('line (t3-shell-context--line root))
                (_ (funcall source root))))
            t3-shell-context-sources))

(provide 't3-shell-context)
;;; t3-shell-context.el ends here
