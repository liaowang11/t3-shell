;;; t3-shell-markdown-unit.el --- Link forms in T3 Shell Markdown -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-markdown-unit.el -f ert-run-tests-batch-and-exit
;; The link forms stock T3 makes actionable (and those it leaves plain), from the old UI's
;; verified scenarios markdown-link-forms, file-links and paged-titled-links.
(require 'ert)
(require 't3-shell-markdown)

(defun t3-shell-markdown-unit--link (out text &optional nth)
  "The link destination on the NTH (default first) occurrence of TEXT in OUT, or `missing'."
  (let ((at (string-search text out)))
    (dotimes (_ (or nth 0)) (setq at (and at (string-search text out (1+ at)))))
    (if at (get-text-property at 't3-shell-link out) 'missing)))

(defun t3-shell-markdown-unit--plain (out text)
  "Non-nil when OUT shows TEXT with no link on any of its characters."
  (let ((at (string-search text out)))
    (and at (not (text-property-not-all at (+ at (length text)) 't3-shell-link nil out)))))

;; Definitions are document-wide (CommonMark, stock): a quote or <details> body uses them too.
(ert-deftest t3-shell-markdown-reference-links-resolve-in-nested-blocks ()
  (let ((out (t3-shell-markdown-render
              (concat "See [top][d].\n\n> Quoted [inner][d] and note[^n].\n\n"
                      "<details>\n<summary>More</summary>\n\nHidden [deep][d].\n\n</details>\n\n"
                      "[d]: https://example.com/docs\n\n[^n]: The note.\n"))))
    (should (equal "https://example.com/docs" (t3-shell-markdown-unit--link out "top")))
    (should (equal "https://example.com/docs" (t3-shell-markdown-unit--link out "inner")))
    (should (equal "#fn-n" (t3-shell-markdown-unit--link out "[n]")))
    (should (equal "https://example.com/docs" (t3-shell-markdown-unit--link out "deep")))))

(ert-deftest t3-shell-markdown-link-forms ()
  (let ((out (t3-shell-markdown-render
              (concat "## Setup\n\nLINK-FORMS see [the docs][ref], www.example.com/start, mail me@example.com,"
                      " a note[^1], [jump](#setup), :codex-file-citation[x]{path=\"src/x.txt\" line_range_start=\"2\"},"
                      " [vs](vscode://file/w/project/notes.md:3), <a href=\"https://example.org/raw\">raw anchor</a>,"
                      " 打开 http://localhost:18780，然后刷新, [zed](zed://file/w/project/notes.md).\n\n"
                      "[ref]: https://example.com/docs\n\n[^1]: The note.\n\nEND-LINKS"))))
    (should (equal "https://example.com/docs" (t3-shell-markdown-unit--link out "the docs")))
    (should (equal "http://www.example.com/start" (t3-shell-markdown-unit--link out "www.example.com/start")))
    (should (equal "mailto:me@example.com" (t3-shell-markdown-unit--link out "me@example.com")))
    (should (equal "#fn-1" (t3-shell-markdown-unit--link out "[1]")))
    (should (equal "#setup" (t3-shell-markdown-unit--link out "jump")))
    ;; Stock labels a Codex citation with the file's name and line.
    (should (equal "src/x.txt#L2" (t3-shell-markdown-unit--link out "x.txt · L2")))
    (should-not (string-search "codex-file-citation" out))
    (should (equal "vscode://file/w/project/notes.md:3" (t3-shell-markdown-unit--link out "vs")))
    (should (equal "https://example.org/raw" (t3-shell-markdown-unit--link out "raw anchor")))
    (should-not (string-search "<a href" out))
    (should (equal "http://localhost:18780" (t3-shell-markdown-unit--link out "http://localhost:18780")))
    (should (t3-shell-markdown-unit--plain out "，然后刷新"))
    (should (t3-shell-markdown-unit--plain out "zed"))
    ;; The definition renders as nothing; the footnote as its note, linking back.
    (should-not (string-search "[ref]:" out))
    (should (equal "#fnref-1" (t3-shell-markdown-unit--link out "[1]" 1)))
    (should (string-search "The note." out))))

(ert-deftest t3-shell-markdown-anchors-for-headings-and-footnotes ()
  (let* ((out (t3-shell-markdown-render "## Setup\n\nText[^n].\n\n## Setup\n\n[^n]: Note."))
         (anchors nil))
    (dotimes (i (length out))
      (when-let* ((a (get-text-property i 't3-shell-markdown-anchor out)))
        (unless (equal a (car anchors)) (push a anchors))))
    (should (equal '("setup" "fnref-n" "setup-1" "fn-n") (nreverse anchors)))
    (should (get-text-property 0 't3-shell-markdown-doc out))))

(ert-deftest t3-shell-markdown-fragment-jumps-within-its-message ()
  (with-temp-buffer
    (insert (t3-shell-markdown-render "## Setup\n\nfirst message"))
    (let ((second (point)))
      (insert (t3-shell-markdown-render "Intro [jump](#setup) and[^1].\n\n## Setup\n\nbody\n\n[^1]: The note."))
      (goto-char (point-min))
      (search-forward "jump")
      (goto-char (match-beginning 0))
      (t3-shell-markdown-follow-link)
      (should (> (point) second))
      (should (looking-at-p "Setup"))
      (goto-char (point-min))
      (search-forward "[1]")
      (goto-char (match-beginning 0))
      (t3-shell-markdown-follow-link)
      (should (looking-at-p "\\[1\\]: The note")))))

;; Stock's fragment click: GitHub's `user-content-' prefix is dropped, the id is
;; percent-decoded, and a heading only another message has is still found.
(ert-deftest t3-shell-markdown-fragment-decodes-and-falls-back-to-other-messages ()
  (with-temp-buffer
    (insert (t3-shell-markdown-render "## Café Setup\n\nolder message"))
    (insert (t3-shell-markdown-render "See [here](#user-content-caf%C3%A9-setup)."))
    (goto-char (point-max))
    (search-backward "here")
    (t3-shell-markdown-follow-link)
    (should (= (point) (point-min)))
    (should (looking-at-p "Café Setup"))))

(ert-deftest t3-shell-markdown-file-links-follow-stock-rules ()
  (let ((out (t3-shell-markdown-render
              (concat "FILE-LINKS edit `src/x.txt:2` and read /w/project/notes.md:3. Not `origin/main`,"
                      " GET /api/users.json, `os.path`, or\n\n```\n/w/project/notes.md\n```\nEND-LINKS"))))
    ;; Found paths read as stock labels them: the file's name and line.
    (should (equal "src/x.txt:2" (t3-shell-markdown-unit--link out "x.txt · L2")))
    (should (equal "/w/project/notes.md:3" (t3-shell-markdown-unit--link out "notes.md · L3")))
    (should-not (string-search "/w/project/notes.md:3" out))
    (should (t3-shell-markdown-unit--plain out "origin/main"))
    (should (t3-shell-markdown-unit--plain out "/api/users.json"))
    (should (t3-shell-markdown-unit--plain out "os.path"))
    (should (t3-shell-markdown-unit--plain out "/w/project/notes.md\n"))))

(ert-deftest t3-shell-markdown-titled-and-escaped-links ()
  (let* ((file "titled%20link%20fixture.txt")
         (out (t3-shell-markdown-render
               (mapconcat
                #'identity
                (list (format "- [Open quoted fixture](%s:2:4 \"Quoted title\")" file)
                      (format "- [Open apostrophe fixture](%s:2:4 'Apostrophe title')" file)
                      (format "- [Open parentheses fixture](%s:2:4 (Paren title))" file)
                      (format "- [escaped \\[id\\] filename](%s:2:4)" file)
                      "- [Unbalanced destination](file(test.txt:2:4"
                      "- [Open escaped path](file\\(test\\).txt:2:4)"
                      "- [Open nested path](file(foo(bar)).txt:2:4)"
                      (format "- [Open suffix range](%s:2-3)" file)
                      (format "- [Open fragment range](%s#L2-L3)" file)
                      "- [Blocked browser scheme](javascript:alert(1))"
                      (format "- `[Not a link here](%s:2:4)` stays code." file)
                      (format "- ![File image](%s)" file)
                      "- ![Blocked image](javascript:alert(1))"
                      "Web: [Open HTTP fixture](http://example.org/a(b)c)."
                      "Autolinks: <https://example.org/angle?q=one%20two#section>, \\<https://example.org/angle-escaped>,"
                      "and `<https://example.org/angle-code>`."
                      "Bare: visit https://example.org/bare/path?q=one%20two#part. Also (see http://example.org/bare/a(b)c(d))."
                      "Code `https://example.org/bare-code` and xhttps://example.org/not-a-token stay plain."
                      "Thread: [Open custom T3 thread](t3-thread://v1/T9) and <t3-thread://v2/E1/T9>."
                      "Literal: \\<t3-thread://v1/literal-example> and `<t3-thread://v2/literal/example>`."
                      ""
                      "````text"
                      (format "[Literal in long fence](%s:2:4)" file)
                      "```"
                      (format "[Literal after short fence](%s:2:4)" file)
                      "````"
                      ""
                      "~~~"
                      (format "[Literal in tilde fence](%s:2:4)" file)
                      "~~~ not a close"
                      (format "[Literal after false close](%s:2:4)" file)
                      "~~~"
                      ""
                      (format "Inline ``[Literal in double ticks](%s:2:4) ` inside`` then [Open after inline](%s:2:4)." file file)
                      (format "Unmatched ` backtick, then [Open with unmatched backticks](%s:2:4)." file))
                "\n"))))
    (dolist (label '("Open quoted fixture" "Open apostrophe fixture" "Open parentheses fixture"))
      (should (equal (concat file ":2:4") (t3-shell-markdown-unit--link out label))))
    (should (equal (concat file ":2:4") (t3-shell-markdown-unit--link out "escaped [id] filename")))
    (should (equal "file(test).txt:2:4" (t3-shell-markdown-unit--link out "Open escaped path")))
    (should (equal "file(foo(bar)).txt:2:4" (t3-shell-markdown-unit--link out "Open nested path")))
    (should (equal (concat file ":2-3") (t3-shell-markdown-unit--link out "Open suffix range")))
    (should (equal (concat file "#L2-L3") (t3-shell-markdown-unit--link out "Open fragment range")))
    ;; An image's label opens the image, like other file links; `t3-shell-figures' may draw it.
    (should (equal file (t3-shell-markdown-unit--link out "🖼 File image")))
    (should (equal "http://example.org/a(b)c" (t3-shell-markdown-unit--link out "Open HTTP fixture")))
    (should (equal "https://example.org/angle?q=one%20two#section"
                   (t3-shell-markdown-unit--link out "https://example.org/angle?q=one%20two#section")))
    (should (equal "https://example.org/bare/path?q=one%20two#part"
                   (t3-shell-markdown-unit--link out "https://example.org/bare/path")))
    (should (t3-shell-markdown-unit--plain out ". Also (see"))
    (should (equal "http://example.org/bare/a(b)c(d)" (t3-shell-markdown-unit--link out "http://example.org/bare/a(b)c(d)")))
    (should (t3-shell-markdown-unit--plain out ").\nCode"))
    (should (equal "t3-thread://v1/T9" (t3-shell-markdown-unit--link out "Open custom T3 thread")))
    (should (equal "t3-thread://v2/E1/T9" (t3-shell-markdown-unit--link out "t3-thread://v2/E1/T9")))
    ;; An escaped `<' is a plain `<'; stock still finds the web URL after it, not a T3 link.
    (should (equal "https://example.org/angle-escaped" (t3-shell-markdown-unit--link out "https://example.org/angle-escaped")))
    (should (string-search "Literal: <t3-thread://v1/literal-example>" out))
    (should (equal (concat file ":2:4") (t3-shell-markdown-unit--link out "Open after inline")))
    (should (equal (concat file ":2:4") (t3-shell-markdown-unit--link out "Open with unmatched backticks")))
    (dolist (plain '("Blocked browser scheme" "Unbalanced destination" "Not a link here" "Blocked image"
                     "Literal in long fence" "Literal after short fence" "Literal in tilde fence"
                     "Literal after false close" "Literal in double ticks"
                     "https://example.org/angle-code"
                     "https://example.org/bare-code" "https://example.org/not-a-token"
                     "t3-thread://v1/literal-example" "t3-thread://v2/literal/example"))
      (should (t3-shell-markdown-unit--plain out plain)))))

(ert-deftest t3-shell-markdown-opens-files-at-their-position ()
  (let* ((dir (make-temp-file "t3-md" t))
         (file (expand-file-name "titled link fixture.txt" dir))
         (paren (expand-file-name "file(test).txt" dir)))
    (unwind-protect
        (progn
          (with-temp-file file (insert "first line\nTitled link fixture bytes\nthird\n"))
          (with-temp-file paren (insert "a\nbcdef\n"))
          (dolist (case `(("titled%20link%20fixture.txt:2:4" ,file 2 3)
                          ("titled%20link%20fixture.txt:2-3" ,file 2 0)
                          ("titled%20link%20fixture.txt#L2-L3" ,file 2 0)
                          ("./titled%20link%20fixture.txt#L2" ,file 2 0)
                          ("file(test).txt:2:4" ,paren 2 3)
                          (,(concat "vscode://file" paren ":2") ,paren 2 0)))
            (pcase-let ((`(,dest ,want ,line ,column) case))
              (save-window-excursion
                (t3-shell-markdown-open-destination dest dir)
                (should (equal want (buffer-file-name)))
                (should (= line (line-number-at-pos)))
                (should (= column (current-column)))
                (kill-buffer)))))
      (delete-directory dir t))))

;; CommonMark character references in a destination: hex and decimal decode, an invalid
;; code point becomes U+FFFD, an unknown name stays literal.
(ert-deftest t3-shell-markdown-destination-decodes-character-references ()
  (let ((out (t3-shell-markdown-render "[go](https://e.org/?q=&#x41;&#66;&lt;&#xD800;&#0;&bogus;)")))
    (should (equal "https://e.org/?q=AB<\uFFFD\uFFFD&bogus;" (t3-shell-markdown-unit--link out "go")))))

(ert-deftest t3-shell-markdown-links-only-keeps-other-markup ()
  (let ((out (t3-shell-markdown-inline "Read [Open](notes.md:2), **bold** and `https://x.y/z`" nil 'links-only)))
    (should (equal "Read Open, **bold** and `https://x.y/z`" (substring-no-properties out)))
    (should (equal "notes.md:2" (t3-shell-markdown-unit--link out "Open")))
    (should (t3-shell-markdown-unit--plain out "https://x.y/z"))))

(ert-deftest t3-shell-markdown-blocks-after-formatted-paragraph ()
  (pcase-dolist (`(,source ,expected)
                 ;; A list is framed by a blank line; prose-like blocks are not.
                 '(("1. **First**" "\n1. First") ("- [x] Done" "\n☑ Done")
                   ("> Quote" "▎ Quote") ("## Heading" "Heading")
                   ("[^a]: Note" "[a]: Note")))
    (should (equal (concat "Intro\n" expected "\n")
                   (t3-shell-markdown-render (concat "**Intro**\n" source))))))

(ert-deftest t3-shell-markdown-heading-hashes ()
  (let ((out (t3-shell-markdown-render "  ## C# ##\n# F#")))
    (should (equal out "C#\nF#\n"))
    (should (equal "c" (get-text-property 0 't3-shell-markdown-anchor out)))))

(ert-deftest t3-shell-markdown-fence-indent-and-line-endings ()
  (let ((out (t3-shell-markdown-render "  ~~~\r\n a\r\n   b\r\n  ~~~\r\nEnd")))
    (should (equal "a\n b\n\nEnd\n" out))
    (should (equal "a\n b" (get-text-property 0 't3-shell-code out)))))

(ert-deftest t3-shell-markdown-fence-only-selects-configured-modes ()
  (let (called)
    (cl-letf (((symbol-function 't3-test-global-mode) (lambda () (setq called t))))
      (should (equal "t3-test-global\nx\n"
                     (t3-shell-markdown-render "```t3-test-global\nx\n```")))
      (should-not called)
      (should (eq 'emacs-lisp-mode (t3-shell-markdown--mode "elisp"))))))

;; Code and tables belong to the list item their indentation names.  They show
;; under its text through `line-prefix', so copied code has no indentation.
(ert-deftest t3-shell-markdown-code-and-tables-inside-list-items ()
  (dolist (case '(("1. Edit:\n\n    ```ini\n    [Service]\n      a = *b*\n    ```\n\n2. Reload" 3)
                  ("- a\n  1. b\n     ```ini\n     [Service]\n       a = *b*\n     ```\n- c" 5)
                  ("- a\n\n\t```ini\n\t[Service]\n\t  a = *b*\n\t```\n- c" 2)))
    (let* ((out (t3-shell-markdown-render (car case)))
           (at (string-search "[Service]" out))
           (prefix (make-string (cadr case) ?\s)))
      (should (string-search "\n\nini\n[Service]\n  a = *b*\n\n" out))
      (should (equal "[Service]\n  a = *b*" (get-text-property at 't3-shell-code out)))
      (should (equal prefix (get-text-property at 'line-prefix out)))
      (should (equal prefix (get-text-property at 'wrap-prefix out)))))
  (let* ((t3-shell-markdown-table-width 20)
         (out (t3-shell-markdown-render "- a\n\n  | one | two |\n  |---|---|\n  | word word word | x |\n"))
         (at (string-search "┌" out)))
    (should (equal "  " (get-text-property at 'line-prefix out)))
    (should (= 18 (string-width (substring out at (string-search "\n" out at))))))
  ;; Text left of the item ends it, so this is no fence.
  (should-not (text-property-any 0 5 't3-shell-code-block t
                                 (t3-shell-markdown-render "- a\n\ntext\n\n    ```\n    x\n    ```"))))

(ert-deftest t3-shell-markdown-fence-on-the-item-line ()
  (let ((out (t3-shell-markdown-render "- ```bash\n  npm ci\n    x\n  ```\n- **next**\n\n1. ```\n   y\n   ```\n\n## End")))
    (should (equal "• bash\nnpm ci\n  x\n\n• next\n\n1.\ny\n\nEnd\n" (replace-regexp-in-string " +$" "" out)))
    (should (equal "npm ci\n  x" (get-text-property (string-search "npm" out) 't3-shell-code out)))
    (should (equal "  " (get-text-property (string-search "npm" out) 'line-prefix out)))
    (should-not (get-text-property 0 'line-prefix out))
    (should (memq 'bold (ensure-list (get-text-property (string-search "next" out) 'face out))))))

;; What a nested block hides from the definition and details scans.
(ert-deftest t3-shell-markdown-nested-fences-hide-definitions-and-details ()
  (let ((out (t3-shell-markdown-render "1. a\n\n    ```\n    [d]: x.md\n    ```\n\n[d]")))
    (should (string-suffix-p "\n[d]\n" out)))
  (should (equal "Details\n• a\n\n</details>\n\nb\n"
                 (t3-shell-markdown-render "<details>\n- a\n\n    ```\n    </details>\n    ```\n\nb\n</details>"))))

;; A closing marker takes the nearest opener, so an earlier stray star stays.
(ert-deftest t3-shell-markdown-emphasis-closes-the-nearest-opener ()
  (let ((out (t3-shell-markdown-inline "Run on *.ts files; this is *important* and **bold**.")))
    (should (equal "Run on *.ts files; this is important and bold." (substring-no-properties out)))
    (should-not (get-text-property (string-search ".ts" out) 'face out))
    (should (memq 'italic (ensure-list (get-text-property (string-search "important" out) 'face out))))
    (should (memq 'bold (ensure-list (get-text-property (string-search "bold" out) 'face out)))))
  (should (equal "x int *p; then *q" (t3-shell-markdown-inline "x int *p; then *q")))
  (let ((out (t3-shell-markdown-inline "***both*** and *a **b** c*")))
    (should (equal "both and a b c" (substring-no-properties out)))
    (dolist (face '(bold italic)) (should (memq face (get-text-property 0 'face out))))))

;; Pasted terminal logs are full of `[' and stray backticks that nothing closes.
(ert-deftest t3-shell-markdown-unclosed-markup-scans-once ()
  (let* ((scans 0) (searches 0) (text (apply #'concat (make-list 300 "\e[32m1\e[39m ok ` ``x\n")))
         (brackets (symbol-function 't3-shell-markdown--brackets))
         (unclosed (concat (apply #'concat (make-list 300 "[a ")) "```")))
    (cl-letf (((symbol-function 't3-shell-markdown--brackets)
               (lambda (&rest args) (cl-incf scans) (apply brackets args))))
      (should (equal unclosed (t3-shell-markdown-inline unclosed)))
      (should (= 1 scans))
      (should (string-prefix-p "\e[32m1\e[39m ok " (t3-shell-markdown-inline text)))
      (should (= 2 scans)))
    (let ((misses (list 'unclosed)) (match (symbol-function 'string-match)))
      (cl-letf (((symbol-function 'string-match)
                 (lambda (&rest args) (cl-incf searches) (apply match args))))
        (dotimes (_ 5) (should-not (t3-shell-markdown--code-end "` a `` b `` c" 0 misses))))
      ;; Four searches the first time, then only the one that measures the run.
      (should (equal '(unclosed 1) misses))
      (should (= 8 searches)))))

;; Common HTML and CommonMark leftovers read as stock shows them, not as markup.
(ert-deftest t3-shell-markdown-inline-html-entities-and-hard-breaks ()
  (let ((out (t3-shell-markdown-render
              "Press <kbd>Ctrl</kbd> &lt;div&gt; &amp; <b>go *on*</b> a&mdash;b &bogus;\\\nnext<br/>line <b>open <i")))
    (should (equal "Press Ctrl <div> & go on a—b &bogus;\nnext\nline <b>open <i\n" (substring-no-properties out)))
    (should (memq 't3-shell-markdown-code (ensure-list (get-text-property (string-search "Ctrl" out) 'face out))))
    (should (seq-set-equal-p '(italic bold) (get-text-property (string-search "on a" out) 'face out))))
  (should (equal "`&lt;` <b>x</b>" (t3-shell-markdown-inline "`&lt;` <b>x</b>" nil t)))
  (should (equal "&lt;\n" (t3-shell-markdown-render "`&lt;`")))
  (should (equal (concat "┌─────┬───┐\n│ a   │ b │\n├─────┼───┤\n│ one │ x │\n│ two │   │\n└─────┴───┘\n")
                 (t3-shell-markdown-render "| a | b |\n|---|---|\n| one<br>two | x |"))))

(ert-deftest t3-shell-markdown-underlined-heading ()
  (let ((out (t3-shell-markdown-render "Intro\n\nBig *title*\n===\ntext\n\n===\n")))
    (should (equal "Intro\n\nBig title\ntext\n\n===\n" (substring-no-properties out)))
    (should (equal "big-title" (get-text-property (string-search "Big" out) 't3-shell-markdown-anchor out)))))

(ert-deftest t3-shell-markdown-wrapped-item-is-one-text ()
  (let ((out (t3-shell-markdown-render "- **long bold\n  phrase** and [a\n  link](b.md)\n- next")))
    (should (equal "• long bold\n  phrase and a\n  link\n• next\n" (substring-no-properties out)))
    (should (memq 'bold (ensure-list (get-text-property (string-search "phrase" out) 'face out))))
    (should (equal "  " (get-text-property (string-search "phrase" out) 'wrap-prefix out)))))

(ert-deftest t3-shell-markdown-bullets-follow-nesting-not-spaces ()
  (should (equal "• a\n    ◦ b\n        ▪ c\n• d\n\n1. e\n   ◦ f\n"
                 (substring-no-properties
                  (t3-shell-markdown-render "- a\n    - b\n        - c\n- d\n\n1. e\n   - f")))))

;; Fonts draw some characters wider than their columns, so a graphic display
;; places each border at its column; the characters stay plain spaces.
(ert-deftest t3-shell-markdown-table-borders-keep-their-columns ()
  (pcase-dolist (`(,source ,left) '(("| 名称 | b |\n|---|--:|\n| x | 🎉 |" 0)
                                    ("- a\n\n  | 名称 | b |\n  |---|--:|\n  | x | 🎉 |" 2)
                                    ("> | 名称 | b |\n> |---|--:|\n> | x | 🎉 |" 2)))
    (let* ((plain (t3-shell-markdown-render source))
           (out (t3-shell-markdown-align-tables (copy-sequence plain)))
           (ends '()))
      (should (equal (substring-no-properties plain) (substring-no-properties out)))
      (let ((pos (string-search "│" out)))
        (while (setq pos (next-single-property-change pos 'display out))
          (pcase (get-text-property pos 'display out)
            (`(when (display-graphic-p) . (space :align-to (,column . width)))
             (should (eq ?\s (aref out pos)))
             (let ((end (next-single-property-change pos 'display out)))
               (should (eq ?│ (aref out end)))
               (push column ends)
               (setq pos (1- end)))))))
      (should (equal (list (+ left 7) (+ left 12) (+ left 7) (+ left 12)) (nreverse ends))))))

;; `font-lock-face' wins over `face' where Font Lock is on, so a leftover one
;; would hide the block's background.
(ert-deftest t3-shell-markdown-code-has-one-look ()
  (let* ((out (t3-shell-markdown-render "```elisp\n(setq a \"text\")\n```"))
         (at (string-search "\"text" out)))
    (should (equal '(font-lock-string-face t3-shell-markdown-code-block) (get-text-property at 'face out)))
    (should-not (text-property-not-all 0 (length out) 'font-lock-face nil out))))

(ert-deftest t3-shell-markdown-diff-colours-its-last-line ()
  (let ((out (t3-shell-markdown-render "```diff\n-old\n+new\n```\n")))
    (should (memq 'diff-added (ensure-list (get-text-property (string-search "\n" out (string-search "new" out)) 'face out)))))
  (let ((out (t3-shell-markdown-fontify "@@ -1 +1 @@\n-old\n+new" "diff")))
    (should (equal "@@ -1 +1 @@\n-old\n+new" (substring-no-properties out)))
    (dolist (case '(("old" . diff-removed) ("new" . diff-added)))
      (should (memq (cdr case) (ensure-list (get-text-property (string-search (car case) out) 'face out)))))))

(ert-deftest t3-shell-markdown-diff-starts-no-process ()
  "`diff-refine' runs `diff' for every hunk, for overlays that nobody would see."
  (let ((started 0))
    (cl-letf* ((real (symbol-function 'call-process))
               ((symbol-function 'call-process) (lambda (&rest args) (cl-incf started) (apply real args))))
      (let ((out (t3-shell-markdown-fontify "@@ -7 +7 @@\n-old word\n+new word" "diff")))
        (should (memq 'diff-added (ensure-list (get-text-property (string-search "new" out) 'face out)))))
      (should (= 0 started)))))

(ert-deftest t3-shell-markdown-table-copy-keeps-markup ()
  (with-temp-buffer
    (setq major-mode 't3-shell-mode)
    (insert (t3-shell-markdown-render
             "| File | Doc |\n|---|---|\n| `src/app/main.ts:12` | [guide](https://ex.org/g) **x** `a\\|b` |"))
    (goto-char (point-min))
    (let (kill-ring)
      (t3-shell-copy-block)
      (should (equal (concat "| File | Doc |\n| --- | --- |\n"
                             "| `src/app/main.ts:12` | [guide](https://ex.org/g) **x** `a\\|b` |")
                     (car kill-ring)))
      (t3-shell-copy-block t)
      (should (equal "File,Doc\nmain.ts · L12,guide x a|b" (car kill-ring))))))

(ert-deftest t3-shell-markdown-fontify-says-nothing ()
  (let ((t3-shell-markdown--fontify-cache (make-hash-table :test #'equal))
        (t3-shell-markdown-languages '(("noisy" . t3-test-noisy-mode)))
        (messages (lambda () (with-current-buffer (messages-buffer) (buffer-string)))) quiet)
    (cl-letf (((symbol-function 't3-test-noisy-mode)
               (lambda () (setq quiet inhibit-message) (message "T3 noisy indentation setup"))))
      (t3-shell-markdown-fontify "x" "noisy"))
    (should quiet)
    (should-not (string-search "T3 noisy" (funcall messages)))))

;; Agent text must not choose a host for TRAMP to connect to.
(ert-deftest t3-shell-markdown-file-links-stay-on-this-host ()
  (cl-letf* ((exists (symbol-function 'file-exists-p))
             ((symbol-function 'file-exists-p)
              (lambda (file) (if (string-search "evil" file) (ert-fail "Looked at another host") (funcall exists file)))))
    (dolist (dest '("/ssh:evil.example:/etc/hosts" "file:///ssh:evil.example:/etc/hosts"
                    "%2Fssh:evil.example:~/x" "../../ssh:evil.example:/x"))
      (should (string-match-p "another host"
                              (cadr (should-error (t3-shell-markdown-open-destination dest "/tmp/w/")
                                                  :type 'user-error)))))))

(ert-deftest t3-shell-markdown-definition-after-code ()
  (let ((out (t3-shell-markdown-render "[doc]\n```\nx\n```\n[doc]: notes.md")))
    (should (equal "doc\n\nx\n" out))
    (should (equal "notes.md" (t3-shell-markdown-unit--link out "doc")))))

(ert-deftest t3-shell-markdown-table-code-and-column-count ()
  (let ((out (t3-shell-markdown-render "a | b\n--|--\n``x|y`` | z")))
    (should (equal '(("a" "b") ("x|y" "z")) (get-text-property 0 't3-shell-table out))))
  (should (equal "a | b\n-|-|-\n" (t3-shell-markdown-render "a | b\n-|-|-"))))

(ert-deftest t3-shell-markdown-literal-delimiters ()
  (dolist (text '("foo__bar__baz" "a **partial" "a ~~partial" "*unfinished" "a * b * c" "*one_" "x ** y"))
    (should (equal text (t3-shell-markdown-inline text))))
  (let ((out (t3-shell-markdown-inline "**a *b* c** ~~d~~")))
    (should (equal "a b c d" out))
    (should (memq 'bold (get-text-property 2 'face out)))
    (should (memq 'italic (get-text-property 2 'face out)))
    (should (member '(:strike-through t) (get-text-property 6 'face out)))))

(ert-deftest t3-shell-markdown-prompt-code-spacing ()
  (should (equal "`` a ``" (t3-shell-markdown-inline "`` a ``" nil t)))
  (should (equal "a b" (t3-shell-markdown-inline "`a\nb`"))))

(ert-deftest t3-shell-markdown-consecutive-prose-paths ()
  (let ((out (t3-shell-markdown-render "/tmp/a_b.txt /tmp/c_d.txt")))
    (should (equal "a_b.txt c_d.txt\n" out))
    (should (equal "/tmp/c_d.txt" (t3-shell-markdown-unit--link out "c_d.txt")))))

(ert-deftest t3-shell-markdown-underscore-email ()
  (let ((out (t3-shell-markdown-render "To first_last@example.org.")))
    (should (equal "To first_last@example.org.\n" out))
    (should (equal "mailto:first_last@example.org" (t3-shell-markdown-unit--link out "first_last")))))

(ert-deftest t3-shell-markdown-escaped-destination-and-code-label ()
  (let ((out (t3-shell-markdown-render "[use `]`](https://example.org/?a=1&amp;b=2)")))
    (should (equal "use ]\n" out))
    (should (equal "https://example.org/?a=1&b=2" (t3-shell-markdown-unit--link out "use")))))

(ert-deftest t3-shell-markdown-table-too-narrow-for-grid ()
  (let* ((t3-shell-markdown-table-width 16)
         (out (t3-shell-markdown-render "a|b|c|d|e\n-|-|-|-|-\n1|2|3|4|five")))
    (should (string-search "five" out))
    (should (equal '(("a" "b" "c" "d" "e") ("1" "2" "3" "4" "five"))
                   (get-text-property 0 't3-shell-table out)))
    (dolist (line (split-string out "\n"))
      (should (<= (string-width line) 16)))))

(ert-deftest t3-shell-markdown-table-shares-uneven-budget ()
  (let* ((t3-shell-markdown-table-width 24)
         (out (t3-shell-markdown-render "first column|second column\n--|--\n1|2")))
    (should (string-prefix-p "┌" out))
    (dolist (line (split-string out "\n" t))
      (should (<= (string-width line) 24)))))

(ert-deftest t3-shell-markdown-wrap-exact-word-before-wide-glyph ()
  (should (equal '("12345" "abcd" "宽")
                 (t3-shell-markdown--wrap-cell "12345 abcd宽" 5))))

;; Emacs reports the composition before a position as the one at it when the
;; current buffer is on display and shorter than the string, so a loop over
;; compositions never ends.  An opening shell and a viewport page are that short.
(ert-deftest t3-shell-markdown-wraps-composed-glyphs-in-a-short-displayed-buffer ()
  (let ((find (symbol-function 'find-composition-internal)) (calls 0))
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (cl-letf (((symbol-function 'find-composition-internal)
                 (lambda (&rest args)
                   (when (> (cl-incf calls) 200) (error "Endless composition search"))
                   (apply find args))))
        (should (equal '("types ⚠️" "warn ok") (t3-shell-markdown--wrap-cell "types ⚠️ warn ok" 8)))
        (should (equal '("x" "👍🏽" "y") (t3-shell-markdown--glyphs "x👍🏽y")))))))

(ert-deftest t3-shell-markdown-file-labels-distinguish-parents ()
  (let ((out (t3-shell-markdown-render
              "`modules/home/gui/darwin/aerospace.nix:3:2`\n\n`tests/aerospace.nix:4-7`")))
    (should (equal "modules/home/gui/darwin/aerospace.nix:3:2"
                   (t3-shell-markdown-unit--link out "aerospace.nix · gui/darwin · L3:C2")))
    (should (equal "tests/aerospace.nix:4-7"
                   (t3-shell-markdown-unit--link out "aerospace.nix · tests · L4–7"))))
  (should (equal "x.txt · L2 x.txt · L3\n"
                 (t3-shell-markdown-render "`src/x.txt:2` `src/x.txt:3`"))))

(ert-deftest t3-shell-markdown-nested-lists-and-quoted-blocks ()
  (let ((out (t3-shell-markdown-render
              "1. First\n   - **Indented**\n\n> - [x] Done\n> > [Read](notes.md)\n> ```\n> *literal*\n> ```")))
    (should (equal "1. First\n   ◦ Indented\n\n▎ ☑ Done\n▎ \n▎ ▎ Read\n▎ \n▎ *literal*\n" out))
    (should (equal "notes.md" (t3-shell-markdown-unit--link out "Read")))))

;; Wrapped list items hang under their text, not under the bullet.  The
;; hanging indent is display-only: the text keeps just its source indentation.
(ert-deftest t3-shell-markdown-list-items-hang-when-wrapped ()
  (let ((out (t3-shell-markdown-render "- first item\n  - nested item\n10. tenth item")))
    (should (equal "  " (get-text-property (string-search "first" out) 'wrap-prefix out)))
    (should (equal "    " (get-text-property (string-search "nested" out) 'wrap-prefix out)))
    (should (equal "    " (get-text-property (string-search "tenth" out) 'wrap-prefix out)))
    (should-not (get-text-property (string-search "first" out) 'line-prefix out))
    (should (equal "• first item\n  ◦ nested item\n10. tenth item\n" (substring-no-properties out)))))

;; Lists, tables and code blocks get exactly one blank line where they meet
;; other blocks, however the source spaced them; prose next to headings stays.
(ert-deftest t3-shell-markdown-one-blank-line-between-block-types ()
  (should (equal (concat "Intro\n\n• a\n• b\n\nAfter list\n\ncode\n\nmore\n\n"
                         "┌───┬───┐\n│ h │ i │\n├───┼───┤\n│ 1 │ 2 │\n└───┴───┘\n\n"
                         "Tail\n\nSteps\n\n• one\n\nNotes\nplain\n\nEnd\n")
                 (substring-no-properties
                  (t3-shell-markdown-render
                   (concat "Intro\n- a\n- b\nAfter list\n```\ncode\n```\n```\nmore\n```\n"
                           "| h | i |\n|---|---|\n| 1 | 2 |\nTail\n\n\n\n## Steps\n- one\n\n\n"
                           "## Notes\nplain\n \n\t\nEnd")))))
  ;; A list item's continuation lines stay in the list.
  (let ((out (t3-shell-markdown-render "1. Do X.\n   Because Y.\n2. Do Z.\nAfter")))
    (should (equal "1. Do X.\n   Because Y.\n2. Do Z.\n\nAfter\n" (substring-no-properties out)))
    (should (equal "   " (get-text-property (string-search "Because" out) 'wrap-prefix out))))
  ;; A quote holding a code block is prose outside, like any other quote.
  (should (equal "Intro\n▎ x\nOutro\n"
                 (substring-no-properties (t3-shell-markdown-render "Intro\n> ```\n> x\n> ```\nOutro")))))

;;;; Growing text

(defconst t3-shell-markdown-unit--corpus
  (list
   "# Title\n\nIntro with **bold**, `src/a.ts:3` and [a link](https://ex.org/x_(y)).\nSecond line\n\n## Title\n\n- one\n- two\n  wrapped *and\n  emphasised*\n    - deep\n\n      para in deep\n- three\nlazy\n\n1. First\n\n   ```sh\n   npm ci\n   ```\n\n2. Second\n   | a | b |\n   |---|---|\n   | 1 | 2 |\n\n## Title\nEnd.\n"
   "Text\n\n> quote\n> - item\n>\n> ```js\n> let x\n> ```\n\n> again\nplain\n\n<details><summary>More **x**</summary>\n\n- in\n\n```\n</details>\n```\n\n</details>\n\nafter\n\n<details>\nnever closed\n\n# Heading inside\n\n- x\n"
   "See `lib/a.ts` first.\n\nPara one.\n\nThen `other/x.ts` and more.\n\nNow `src/a.ts:9` clashes.\n\n| File | N |\n|:--|--:|\n| `src/deep/a.ts` | 1 |\n| [t](b.md) | 宽 🌿 |\n\nDone `lib/a.ts:4`.\n"
   "Uses [ref] and [other][o] and a note[^1].\n\nBody.\n\n[ref]: https://ex.org/ref\n\nMore [ref].\n\n[^1]: The note.\n\n[o]: notes.md\n\nLast [^1].\n"
   "- ```bash\n  one\n  ```\n- next\n\n~~~\nunclosed\n\n# not a heading\n\n- not a list\n"
   "Big title\n===\n\ntext\n\n---\n\n* * *\n\n&lt;b&gt; <kbd>K</kbd><br>x \\\ny\n\nhttps://ex.org/a_b. www.x.org/y and me@ex.org\n\n***both*** *.ts and *it*\n\n    ```\n    x\n    ```\n"
   "a\r\n\r\n- b\r\n\r\nc **d**\r\n"
   "/Users/me/w/file.el:12 and more\n\n/Users/me/z/file.el:1\n\n\n\n[x] `` a ` b `` [y\n\nz]\n")
  "Documents covering each construct and each way later text changes earlier text.")

(defun t3-shell-markdown-unit--grow (document width chunk)
  "Render DOCUMENT as it grows by CHUNK characters or fewer, for WIDTH columns.
Check each step against a render from nothing.  Return the number of
characters of inline text rendered by the growing and by the fresh renders."
  (let ((state nil) (notes nil) (end 0) (grown 0) (fresh 0) (rest (concat document "\n\n" document))
        (inline (symbol-function 't3-shell-markdown-inline))
        (t3-shell-markdown-table-width width)
        (t3-shell-markdown-link-label-function
         (lambda (dest label) (t3-shell-markdown-note (list 'label dest label nil)) nil)))
    (while (< end (length rest))
      (setq end (min (length rest) (+ end 1 (random chunk))))
      (let* ((text (substring rest 0 end)) count
             (render (lambda (from)
                       (setq count 0)
                       (let ((t3-shell-markdown-state from) (t3-shell-markdown-notes nil))
                         (cl-letf (((symbol-function 't3-shell-markdown-inline)
                                    (lambda (text &rest args) (cl-incf count (length text)) (apply inline text args))))
                           (list (t3-shell-markdown-render text) t3-shell-markdown-state t3-shell-markdown-notes)))))
             (more (prog1 (funcall render state) (cl-incf grown count)))
             (whole (prog1 (funcall render nil) (cl-incf fresh count))))
        (setq state (nth 1 more) notes (nth 2 more))
        (unless (and (equal-including-properties (car whole) (car more)) (equal (nth 2 whole) notes))
          (ert-fail (list 'after text 'fresh (car whole) 'grown (car more) (nth 2 whole) notes)))))
    (cons grown fresh)))

(ert-deftest t3-shell-markdown-growing-text-renders-as-from-nothing ()
  (random "grow")
  (dolist (document t3-shell-markdown-unit--corpus)
    (dolist (width '(nil 24))
      (t3-shell-markdown-unit--grow document width (if width 15 40))))
  ;; And mixed: any order of any blocks.
  (dotimes (_ 6)
    (let ((blocks (apply #'append (mapcar (lambda (document) (split-string document "\n\n")) t3-shell-markdown-unit--corpus))))
      (t3-shell-markdown-unit--grow
       (string-join (cl-loop repeat 8 collect (seq-random-elt blocks)) (seq-random-elt '("\n\n" "\n"))) 30 40))))

(ert-deftest t3-shell-markdown-growing-text-renders-only-its-tail ()
  (random "tail")
  (let ((counts (t3-shell-markdown-unit--grow
                 (string-join (cl-loop for n below 40 collect (format "Paragraph %d of `file-%d.el`.\n\n- item\n- item" n n)) "\n\n")
                 80 20)))
    (should (< (* 10 (car counts)) (cdr counts)))))

;; CommonMark's indented code, as stock's renderer shows it.
(ert-deftest t3-shell-markdown-indented-code-stays-as-written ()
  (let ((code (lambda (text)
                (let ((shown (t3-shell-markdown-render text)))
                  (when-let* ((pos (text-property-not-all 0 (length shown) 't3-shell-code-block nil shown)))
                    (get-text-property pos 't3-shell-code shown))))))
    (should (equal "x = __init__ + a[1](2)\n- not a list\n\n  <b>&amp;</b>"
                   (funcall code "Run this:\n\n    x = __init__ + a[1](2)\n    - not a list\n\n      <b>&amp;</b>\n\nThen.\n")))
    (should (equal "rm *.o *.a" (funcall code "1. step\n\n       rm *.o *.a\n")))
    (should (equal "tabbed" (funcall code "\ttabbed\n")))
    ;; A paragraph goes on, and so does a list, however deep it is indented.
    (dolist (text '("Some prose\n    goes on.\n" "- item\n\n    second paragraph\n" "- a\n\n        - deep\n" "- a\n    - b\n        - c\n"))
      (should-not (funcall code text)))
    ;; As it grows, too.
    (random "indented")
    (dotimes (_ 60)
      (t3-shell-markdown-unit--grow
       (string-join (cl-loop repeat 12 collect (seq-random-elt '("" "" "text" "    code *a*" "      more" "- item" "  under" "       in item" "# Head" "```" "\tx")))
                    "\n")
       nil 5))))

(ert-deftest t3-shell-markdown-any-lines-grow-as-from-nothing ()
  (random "lines")
  (dotimes (_ 400)
    (t3-shell-markdown-unit--grow
     (string-join (cl-loop repeat (+ 2 (random 7))
                           collect (seq-random-elt '("" "" "text" "    - item" "- item" "  - sub" "    code" "        deep" "\tcode" "# H"
                                                     "    more" "```" "> q" "[^1]: note" "x[^1]" "| a | b |" "|---|---|" "1. one"
                                                     "   cont" "---" "      six")))
                  "\n")
     nil 6)))

(ert-deftest t3-shell-markdown-indented-lines-of-a-footnote-are-its-text ()
  (let* ((shown (t3-shell-markdown-render
                 "Claim[^1].\n\n[^1]: See the note, which\n    explains **why** in [detail](a.md).\n\n    And a second paragraph.\n\nDone.\n\n    code\n"))
         (at (string-search "explains why in detail" shown)))
    (should at)
    (should-not (text-property-not-all at (string-search "Done." shown) 't3-shell-code-block nil shown))
    (should (get-text-property (string-search "detail" shown at) 't3-shell-link shown))
    ;; After the note, indented code is code again.
    (should (get-text-property (string-search "code" shown) 't3-shell-code-block shown))))

(provide 't3-shell-markdown-unit)
;;; t3-shell-markdown-unit.el ends here
