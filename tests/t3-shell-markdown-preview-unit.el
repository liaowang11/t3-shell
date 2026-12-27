;;; t3-shell-markdown-preview-unit.el --- Unit tests for the Markdown preview -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-markdown-preview-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell-markdown-preview)

(defmacro t3-preview-unit--with (text &rest body)
  "Run BODY in a buffer that previews TEXT, with point on a plain first line."
  (declare (indent 1))
  `(with-temp-buffer
     (text-mode)
     (insert "top\n\n" ,text)
     (goto-char (point-min))
     (t3-shell-markdown-preview-mode 1)
     (t3-preview-unit--command)
     ,@body))

(defun t3-preview-unit--command (&optional function)
  "Run FUNCTION as a command does."
  (run-hooks 'pre-command-hook)
  (when function (funcall function))
  (run-hooks 'post-command-hook))

(defun t3-preview-unit--shown (&optional all)
  "The text as drawn, without the first two lines unless ALL."
  (let ((pos (point-min)) (out ""))
    (while (< pos (point-max))
      (let ((next (next-char-property-change pos (point-max))) (display (get-char-property pos 'display)))
        (setq out (concat out (cond ((invisible-p pos) "")
                                    ((stringp display) display)
                                    (t (buffer-substring-no-properties pos next)))))
        (setq pos next)))
    (setq out (substring-no-properties out))
    (if all out (string-remove-prefix "top\n\n" out))))

(defun t3-preview-unit--face-p (face text)
  "Whether all of TEXT is drawn with FACE."
  (save-excursion
    (goto-char (point-min))
    (search-forward text)
    (seq-every-p (lambda (pos) (let ((at (get-char-property pos 'face)))
                                 (if (listp at) (member face at) (eq face at))))
                 (number-sequence (match-beginning 0) (1- (match-end 0))))))

(ert-deftest t3-shell-markdown-preview-hides-inline-markup ()
  (pcase-dolist (`(,text ,shown . ,faces)
                 '(("a **bold** b" "a bold b" (bold "bold"))
                   ("a __bold__ b" "a bold b" (bold "bold"))
                   ("an *old* _one_" "an old one" (italic "old") (italic "one"))
                   ("**a *b* c**" "a b c" (bold "a ") (italic "b") (bold "b") (bold " c"))
                   ("***both***" "both" (bold "both") (italic "both"))
                   ("**two\nlines** x" "two\nlines x" (bold "two") (bold "lines"))
                   ("~~gone~~" "gone" ((:strike-through t) "gone"))
                   ("run `make **x**` now" "run make **x** now" (t3-shell-markdown-code "make **x**"))
                   ("see [the *docs*](https://example.com/a_b_c)" "see the docs"
                    (t3-shell-markdown-link "the ") (t3-shell-markdown-link "docs"))
                   ("<https://example.com>" "https://example.com" (t3-shell-markdown-link "https://example.com"))
                   ("https://example.com/a_b_" "https://example.com/a_b_" (t3-shell-markdown-link "https://example.com/a_b_"))
                   ("not \\*this\\*" "not *this*")
                   ;; What the transcript replaces stays as typed here.
                   ("`src/deep/file.el` and /Users/me/x.el" "src/deep/file.el and /Users/me/x.el")
                   ("**![alt](a.png) &amp; x**" "![alt](a.png) &amp; x" (bold "alt"))
                   ("[](https://example.com)" "[](https://example.com)")
                   ("snake_case_name and 2 * 3 * 4" "snake_case_name and 2 * 3 * 4")
                   ("**open and `half" "**open and `half")))
    (ert-info ((format "%S" text))
      (t3-preview-unit--with text
        (should (equal shown (t3-preview-unit--shown)))
        (pcase-dolist (`(,face ,part) faces)
          (ert-info ((format "%S on %S" face part))
            (should (t3-preview-unit--face-p face part))))
        ;; Only overlays: what is sent is what was typed.
        (should (equal-including-properties (concat "top\n\n" text) (buffer-string)))))))

(ert-deftest t3-shell-markdown-preview-draws-blocks ()
  (pcase-dolist (`(,text ,shown . ,faces)
                 '(("# One\n### Two ##\ntext" "One\nTwo\ntext" (t3-shell-markdown-h1 "One") (t3-shell-markdown-h3 "Two"))
                   ("- a\n  - *b*\n- [ ] c\n- [x] d\n1. e" "• a\n  ◦ b\n☐ c\n☑ d\n1. e"
                    (italic "b") (t3-shell-markdown-bullet "1."))
                   ("---" "---" (t3-shell-markdown-rule "---"))
                   ("```sh\necho **x**\n```\n**y**" "```sh\necho **x**\n```\ny"
                    (t3-shell-markdown-code-block "echo **x**") (bold "y"))
                   ;; An unclosed fence takes in the rest, as it will once sent.
                   ("```\n**x**" "```\n**x**")
                   ("| **a** | b |\n|---|---|\n| *c* | d |" "| **a** | b |\n|---|---|\n| *c* | d |")
                   ("[a b][r] c\n\n[r]: https://example.com" "a b c\n\n[r]: https://example.com" (t3-shell-markdown-link "a b"))))
    (ert-info ((format "%S" text))
      (t3-preview-unit--with text
        (should (equal shown (t3-preview-unit--shown)))
        (pcase-dolist (`(,face ,part) faces)
          (ert-info ((format "%S on %S" face part))
            (should (t3-preview-unit--face-p face part))))))))

;; The quote a reply starts with.
(ert-deftest t3-shell-markdown-preview-styles-quotes ()
  (t3-preview-unit--with "> ## Plan\n>\n> Use **this** `code`:\n> - one\n> > deeper\n\nMy *answer*"
    (should (equal "▎ Plan\n▎\n▎ Use this code:\n▎ • one\n▎ ▎ deeper\n\nMy answer" (t3-preview-unit--shown)))
    (dolist (part '("Plan" "Use " "this" "code" "one" "deeper"))
      (should (t3-preview-unit--face-p 't3-shell-markdown-quote part)))
    (should (t3-preview-unit--face-p 't3-shell-markdown-h2 "Plan"))
    (should (t3-preview-unit--face-p 'bold "this"))
    (should-not (t3-preview-unit--face-p 't3-shell-markdown-quote "My "))))

(ert-deftest t3-shell-markdown-preview-reveals-markup-at-point ()
  (t3-preview-unit--with "a **b *c* d** e\n- item"
    (let ((go (lambda (text) (t3-preview-unit--command (lambda () (goto-char (point-min)) (search-forward text)))))
          (transient-mark-mode t))
      (funcall go "a ")
      (should (equal "a **b c d** e\n• item" (t3-preview-unit--shown)))
      (funcall go "*c")
      (should (equal "a **b *c* d** e\n• item" (t3-preview-unit--shown)))
      (funcall go "- it")
      (should (equal "a b c d e\n- item" (t3-preview-unit--shown)))
      ;; A selection copies the markup, so it shows it.
      (t3-preview-unit--command (lambda () (goto-char (point-min)) (push-mark (point-max) t t)))
      (should (equal "a **b *c* d** e\n- item" (t3-preview-unit--shown)))
      (t3-preview-unit--command #'deactivate-mark)
      (should (equal "a b c d e\n• item" (t3-preview-unit--shown))))))

;; In Evil's normal state nothing moves under point, and point never rests on hidden text.
(ert-deftest t3-shell-markdown-preview-keeps-point-off-hidden-markup ()
  (t3-preview-unit--with "a **b** c\n# Head\n**end**"
    (let ((t3-shell-markdown-preview-reveal-function #'ignore)
          (go (lambda (text) (goto-char (point-min)) (search-forward text) (goto-char (match-beginning 0)))))
      (t3-preview-unit--command (lambda () (funcall go " **b")))
      (t3-preview-unit--command #'forward-char)
      (should (looking-at-p "b\\*\\* c"))
      (t3-preview-unit--command #'forward-char)
      (should (looking-at-p " c"))
      (t3-preview-unit--command #'backward-char)
      (should (looking-at-p "b\\*\\* c"))
      (t3-preview-unit--command (lambda () (funcall go "# Head")))
      (should (looking-at-p "Head"))
      (t3-preview-unit--command (lambda () (goto-char (1- (point-max)))))
      (should (looking-at-p "d\\*\\*"))
      (should (equal "a b c\nHead\nend" (t3-preview-unit--shown))))))

(ert-deftest t3-shell-markdown-preview-follows-edits ()
  (t3-preview-unit--with "x"
    (t3-preview-unit--command (lambda () (goto-char (point-max)) (insert " **new**\n")))
    (should (equal "x new\n" (t3-preview-unit--shown)))
    (t3-preview-unit--command (lambda () (search-backward "**") (delete-char 2) (goto-char (point-min))))
    (should (equal "x **new\n" (t3-preview-unit--shown)))
    ;; Text that arrives between commands is drawn too, by a timer.
    (goto-char (point-max))
    (insert "*later*\n")
    (should (timerp t3-shell-markdown-preview--timer))
    (goto-char (point-min))
    (timer-event-handler t3-shell-markdown-preview--timer)
    (should (equal "x **new\nlater\n" (t3-preview-unit--shown)))
    (should-not t3-shell-markdown-preview--timer)
    (t3-shell-markdown-preview-mode -1)
    (should (equal "x **new\n*later*\n" (t3-preview-unit--shown)))
    (should-not (overlays-in (point-min) (point-max)))))

(ert-deftest t3-shell-markdown-preview-leaves-with-its-mode ()
  (t3-preview-unit--with "**x**"
    (insert "y")
    (fundamental-mode)
    (should-not (overlays-in (point-min) (point-max)))
    (should-not t3-shell-markdown-preview--timer)))

;; Chips and mentions have a look of their own, and `__' in a file name is no markup.
(ert-deftest t3-shell-markdown-preview-leaves-mentions-alone ()
  (t3-preview-unit--with ""
    (goto-char (point-max))
    (insert "**see** " (propertize "@src/__init__.py" 't3-shell-mention "src/__init__.py" 'face 't3-shell-mention) " and "
            (propertize "[Other](t3-context://v1/thread/1)" 'display "@Other"))
    (goto-char (point-min))
    (t3-preview-unit--command)
    (should (equal "see @src/__init__.py and @Other" (t3-preview-unit--shown)))
    (should (t3-preview-unit--face-p 't3-shell-mention "@src/__init__.py"))))

(provide 't3-shell-markdown-preview-unit)
