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
                      (format "- ![Not a file image](%s)" file)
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
    (dolist (plain '("Blocked browser scheme" "Unbalanced destination" "Not a link here" "Not a file image"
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

(ert-deftest t3-shell-markdown-links-only-keeps-other-markup ()
  (let ((out (t3-shell-markdown-inline "Read [Open](notes.md:2), **bold** and `https://x.y/z`" nil 'links-only)))
    (should (equal "Read Open, **bold** and `https://x.y/z`" (substring-no-properties out)))
    (should (equal "notes.md:2" (t3-shell-markdown-unit--link out "Open")))
    (should (t3-shell-markdown-unit--plain out "https://x.y/z"))))

(provide 't3-shell-markdown-unit)
;;; t3-shell-markdown-unit.el ends here
