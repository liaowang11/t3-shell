;;; t3-shell-redraw-unit.el --- What a transcript redraw keeps -*- lexical-binding: t; -*-

;;; Commentary:

;; A redraw rewrites only the text that differs, so everything that points at
;; other text (point, the region, windows, undo) stays where it is.

;;; Code:

(require 'ert)
(require 't3-shell)
(require 't3-shell-viewport)

(defmacro t3-redraw-unit--with (blocks &rest body)
  "Evaluate BODY in a displayed transcript buffer showing BLOCKS."
  (declare (indent 1))
  `(save-window-excursion
     (with-temp-buffer
       (switch-to-buffer (current-buffer))
       (delete-other-windows)
       (setq t3-shell-ui--end (point-min-marker))
       (t3-shell-ui-update ,blocks)
       ,@body)))

(defun t3-redraw-unit--contents (blocks)
  "The transcript text BLOCKS give in a new buffer, with its properties."
  (with-temp-buffer
    (setq t3-shell-ui--end (point-min-marker))
    (t3-shell-ui-update blocks)
    (buffer-string)))

(defun t3-redraw-unit--here ()
  (buffer-substring-no-properties (point) (line-end-position)))

;; Whatever a redraw edits in place must look as if it had been drawn afresh.
(ert-deftest t3-shell-redraw-equals-a-fresh-drawing ()
  (random "redraw")
  (let* ((words ["alpha" "beta" "gamma\n" "\n" "x" " " "line one\n" "line two\n" "宽" "🌿" "- item\n"])
         (faces [bold italic (bold italic) nil nil])
         (piece (lambda ()
                  (let ((text (copy-sequence (aref words (random (length words))))))
                    (when-let* ((face (aref faces (random (length faces))))) (put-text-property 0 (length text) 'face face text))
                    (when (zerop (random 6)) (put-text-property 0 (length text) 't3-shell-code (format "%d" (random 3)) text))
                    text)))
         (text (lambda () (concat (apply #'concat (cl-loop repeat (random 12) collect (funcall piece))) "\n")))
         (change (lambda (string)
                   (pcase (random 4)
                     (0 string)
                     (1 (concat (substring string 0 -1) (funcall text)))
                     (2 (let ((at (random (length string))))
                          (concat (substring string 0 at) (funcall piece)
                                  (substring string (min (1- (length string)) (+ at (random 5)))))))
                     (_ (funcall text)))))
         (blocks '()))
    (t3-redraw-unit--with nil
      (dotimes (step 400)
        (setq blocks
              (append (cl-loop for (key . string) in blocks
                               unless (zerop (random 8)) collect (cons key (funcall change string)))
                      (when (zerop (random 2)) (list (cons (format "k%d" step) (funcall text))))))
        (when (zerop (random 10)) (setq blocks (reverse blocks)))
        (t3-shell-ui-update blocks)
        (should (equal-including-properties (t3-redraw-unit--contents blocks) (buffer-string)))
        (should (= t3-shell-ui--end (point-max)))
        (cl-loop with pos = (point-min)
                 for (key . string) in blocks for shown across t3-shell-ui--blocks
                 do (should (equal (list key pos) (list (car shown) (marker-position (nth 2 shown)))))
                 (cl-incf pos (length string)))))))

(ert-deftest t3-shell-redraw-keeps-the-region-and-the-reading-place ()
  (t3-redraw-unit--with '(("a" . "alpha beta\n\n"))
    (goto-char (point-min))
    (search-forward "beta")
    (push-mark (match-beginning 0) t t)
    (t3-shell-ui-update '(("a" . "alpha beta gamma\n\ndelta\n\n")))
    (should (equal "beta" (buffer-substring-no-properties (region-beginning) (region-end)))))
  ;; Text before, around and after the reading place changes at once.
  (t3-redraw-unit--with '(("g" . "▼ Ran 2 commands\n  one\n  two\n  three\n\n") ("w" . "Working 3s\n"))
    (goto-char (point-min))
    (search-forward "two")
    (goto-char (match-beginning 0))
    (t3-shell-ui-update '(("new" . "Before\n\n")
                          ("g" . "▼ Ran 3 commands, edited a file\n  one\n  more\n  two\n  three\n  four\n\n")
                          ("w" . "Working 4s\n")))
    (should (equal "two" (t3-redraw-unit--here)))
    ;; The place itself changes: stay as far into the change.
    (t3-shell-ui-update '(("new" . "Before\n\n") ("g" . "▼ Ran 3 commands\n  one\n  more\n  TWO!\n  three\n\n")))
    (should (equal "TWO!" (t3-redraw-unit--here)))))

(ert-deftest t3-shell-redraw-keeps-each-window ()
  (let ((lines (lambda (from to) (mapconcat (lambda (n) (format "line %d\n" n)) (number-sequence from to) ""))))
    (t3-redraw-unit--with (list (cons "a" (funcall lines 1 60)) (cons "b" "tail\n"))
      (let* ((other (split-window))
             (at (lambda (n) (save-excursion (goto-char (point-min)) (search-forward (format "line %d\n" n))
                                             (match-beginning 0))))
             (text-at (lambda (pos) (save-excursion (goto-char pos) (t3-redraw-unit--here)))))
        (set-window-start other (funcall at 30))
        (set-window-point other (funcall at 33))
        (goto-char (funcall at 10))
        (t3-shell-ui-update (list (cons "h" "history\n") (cons "a" (concat "new\n" (funcall lines 1 70))) (cons "b" "Tail\n")))
        (should (equal "line 10" (t3-redraw-unit--here)))
        (should (equal "line 30" (funcall text-at (window-start other))))
        (should (equal "line 33" (funcall text-at (window-point other))))))))

;; Rewound turns, or a new thread's introduction, take the start of a window with them.
(ert-deftest t3-shell-redraw-does-not-leave-a-window-below-the-transcript ()
  (let* ((lines (lambda (from to) (mapconcat (lambda (n) (format "line %d\n" n)) (number-sequence from to) "")))
         (first (cons "a" (funcall lines 1 20))) (last (cons "b" (funcall lines 21 60)))
         (at (lambda (text) (save-excursion (goto-char (point-min)) (search-forward text) (match-beginning 0))))
         (screen (lambda (window)
                   (buffer-substring-no-properties
                    (window-start window)
                    (save-excursion (goto-char (window-start window))
                                    (vertical-motion (window-body-height window) window) (point))))))
    (t3-redraw-unit--with (list first last)
      (let ((inhibit-read-only t))
        (save-excursion (goto-char (point-max)) (insert (propertize "T3> " 'rear-nonsticky t) "draft")))
      (let ((window (selected-window)))
        (set-window-start window (funcall at "line 40\n"))
        (set-window-point window (point-max))
        (t3-shell-ui-update (list first))
        (should (string-suffix-p "line 19\nline 20\nT3> draft" (funcall screen window)))
        (should (= (point-max) (window-point window)))
        ;; A short transcript shows from its first line.
        (t3-shell-ui-update (list (cons "c" "only\n")))
        (should (equal "only\nT3> draft" (funcall screen window)))
        ;; Where someone put the prompt at the top, a redraw leaves it there.
        (set-window-start window t3-shell-ui--end)
        (t3-shell-ui-update (list (cons "c" "only\nmore\n")))
        (should (= t3-shell-ui--end (window-start window)))
        ;; A buffer that changed while no window showed it.
        (t3-shell-ui-fill-window window)
        (should (equal "only\nmore\nT3> draft" (funcall screen window)))
        (set-window-start window (funcall at "more"))
        (t3-shell-ui-fill-window window)
        (should (equal "only\nmore\nT3> draft" (funcall screen window)))
        ;; A draft that fills the window by itself keeps its start.
        (save-excursion (goto-char (point-max)) (insert (funcall lines 1 60)))
        (set-window-start window t3-shell-ui--end)
        (t3-shell-ui-fill-window window)
        (should (= t3-shell-ui--end (window-start window)))))))

;; A page of the viewport has no prompt below it: its end is the end.
(ert-deftest t3-shell-redraw-follows-from-the-end-of-a-page ()
  (dolist (next '((("a" . "one\ntwo\n\n")) (("a" . "one more\n\n")) (("a" . "one\n\ntwo\n\n"))
                  (("a" . "one\n\n") ("b" . "two\n\n"))))
    (t3-redraw-unit--with '(("a" . "one\n\n"))
      (goto-char (point-max))
      (let ((other (split-window)))
        (set-window-point other (point-max))
        (t3-shell-ui-update next)
        (should (eobp))
        (should (= (point-max) (window-point other)))))))

;; `undo-equiv-table' knows undone changes by the conses of `buffer-undo-list'.
(ert-deftest t3-shell-redraw-between-two-undos ()
  (t3-redraw-unit--with '(("a" . "one\n"))
    (goto-char (point-max))
    (let ((inhibit-read-only t)) (insert (propertize "> " 'rear-nonsticky t)))
    (setq buffer-undo-list nil)
    (dolist (word '("aa " "bb " "cc "))
      (insert word)
      (undo-boundary))
    (let ((text "one") (input (lambda () (buffer-substring-no-properties (+ 2 t3-shell-ui--end) (point-max)))))
      (dolist (expected '("aa bb " "aa " ""))
        (setq last-command (if (equal expected "aa bb ") 'ignore 'undo) this-command 'undo)
        (undo)
        (undo-boundary)
        (setq text (concat text " more"))
        (t3-shell-ui-update (list (cons "a" (concat text "\n"))))
        (should (equal expected (funcall input))))
      (setq last-command 'ignore)
      (undo-redo)
      (should (equal "aa " (funcall input))))))

(ert-deftest t3-shell-redraw-while-narrowed-changes-the-whole-transcript ()
  (let ((blocks (lambda (last) (append (mapcar (lambda (n) (cons (format "k%d" n) (format "message number %d\n\n" n))) '(1 2 3 4))
                                       (list (cons "last" last))))))
    (t3-redraw-unit--with (funcall blocks "working\n")
      (goto-char (point-min))
      (search-forward "number 2")
      (narrow-to-region (line-beginning-position) (line-end-position))
      (t3-shell-ui-update (funcall blocks "done, at length\n"))
      (should (equal "message number 2" (buffer-string)))
      (widen)
      (should (equal (t3-redraw-unit--contents (funcall blocks "done, at length\n")) (buffer-string))))))

(ert-deftest t3-shell-redraw-narrowed-shell-still-reads-its-prompt ()
  (with-temp-buffer
    (t3-shell-mode)
    (let ((inhibit-read-only t)) (goto-char (point-min)) (insert "transcript\n"))
    (goto-char (point-max))
    (insert "my draft")
    (narrow-to-region (point-min) (+ 5 (point-min)))
    (should (equal "my draft" (t3-shell--input)))
    (t3-shell--set-input "another")
    (should (equal "trans" (buffer-string)))
    (should (equal "another" (t3-shell--input)))))

(provide 't3-shell-redraw-unit)
;;; t3-shell-redraw-unit.el ends here
