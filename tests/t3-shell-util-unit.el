;;; t3-shell-util-unit.el --- Shared list and prompt helpers -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 't3-shell-util)

(defun t3-shell-util-test--draw (rows)
  "Draw ROWS, a list of (KEY LINES)."
  (erase-buffer)
  (dolist (row rows)
    (dotimes (i (cadr row))
      (insert (propertize (format "%s line %d ........\n" (car row) i) 'key (car row))))))

(defun t3-shell-util-test--key () (get-text-property (point) 'key))

(ert-deftest t3-shell-util-wrapped-text-shows-no-fringe-arrows ()
  (with-temp-buffer
    (let ((others (copy-tree (default-value 'fringe-indicator-alist)))) ; nil without a window system
      (t3-shell-wrap-lines)
      (should (equal '(nil nil) (alist-get 'continuation fringe-indicator-alist)))
      (should (equal (alist-get 'truncation others) (alist-get 'truncation fringe-indicator-alist)))
      (should (equal others (default-value 'fringe-indicator-alist)))
      (should (and word-wrap word-wrap-by-category (not truncate-lines))))))

(ert-deftest t3-shell-util-redraw-keeps-each-window-on-its-row ()
  "Every window keeps its row, line in the row and column; a gone row keeps its line."
  (save-window-excursion
    (with-temp-buffer
      (let* ((buffer (current-buffer))
             (rows (mapcar (lambda (i) (list (intern (format "row%d" i)) 2)) (number-sequence 0 60))))
        (t3-shell-util-test--draw rows)
        (delete-other-windows)
        (set-window-buffer (selected-window) buffer)
        (let* ((one (selected-window)) (two (split-window)))
          (set-window-buffer two buffer)
          ;; ONE is selected, so its point is the buffer's: place it last.
          (dolist (spec `((,two row40 row41) (,one row20 row22)))
            (goto-char (point-min))
            (search-forward (format "%s line 0" (nth 1 spec)))
            (set-window-start (car spec) (line-beginning-position) t)
            (search-forward (format "%s line 1" (nth 2 spec)))
            (set-window-point (car spec) (- (point) 2)))
          (with-selected-window one
            (t3-shell-redraw #'t3-shell-util-test--key
              (t3-shell-util-test--draw (append '((new1 2) (new2 2)) (delq (assq 'row5 rows) (copy-sequence rows))))))
          ;; Reading positions moves the selected window's point, so collect them all first.
          (dolist (spec (mapcar (lambda (spec) (append spec (list (window-start (car spec))
                                                                  (window-point (car spec)))))
                                `((,one row20 row22) (,two row40 row41))))
            (pcase-let ((`(,_ ,start-row ,point-row ,start ,point) spec))
              (goto-char start)
              (should (looking-at (format "%s line 0" start-row)))
              (goto-char point)
              (should (looking-at " 1"))
              (should (looking-back (format "%s line" point-row) (line-beginning-position))))))))))

(ert-deftest t3-shell-util-redraw-falls-back-to-the-line ()
  "Point on a row that went away stays on the same line, and the buffer's own point survives."
  (with-temp-buffer
    (t3-shell-util-test--draw '((a 1) (b 1) (c 1) (d 1)))
    (goto-char (point-min)) (forward-line 1)
    (should (eq 'result
                (t3-shell-redraw #'t3-shell-util-test--key
                  (t3-shell-util-test--draw '((a 1) (c 1) (d 1)))
                  'result)))
    (should (looking-at "c line 0"))))

(ert-deftest t3-shell-util-redraw-keeps-the-top-visible ()
  "A window at the top of the list stays there, so a row added above shows."
  (save-window-excursion
    (with-temp-buffer
      (t3-shell-util-test--draw '((a 1) (b 1)))
      (set-window-buffer (selected-window) (current-buffer))
      (set-window-start (selected-window) (point-min))
      (t3-shell-redraw #'t3-shell-util-test--key
        (t3-shell-util-test--draw '((new 1) (a 1) (b 1))))
      (should (= (window-start) (point-min))))))

(ert-deftest t3-shell-util-read-choice-refuses-an-empty-answer ()
  "Default completion returns \"\" for a bare RET even with a required match."
  (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "")))
    (should-error (t3-shell-read-choice "Pick: " '("a" "b")) :type 'user-error))
  (cl-letf (((symbol-function 'completing-read) (lambda (_p _c _f require _i _h default) (should require) default)))
    (should (equal "b" (t3-shell-read-choice "Pick: " '("a" "b") nil "b")))))

(ert-deftest t3-shell-util-read-choice-keeps-the-order ()
  "Snooze times, efforts and actions stay in their order where completion sorts."
  (let (shown)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_p collection &rest _)
                 (let* ((metadata (completion-metadata "" collection nil))
                        (sort (or (completion-metadata-get metadata 'display-sort-function)
                                  (lambda (all) (sort all #'string<)))))
                   (setq shown (funcall sort (all-completions "" collection)))
                   (car shown)))))
      (should (equal "In 1 hour" (t3-shell-read-choice "Snooze until: " '("In 1 hour" "Tomorrow" "Custom…"))))
      (should (equal '("In 1 hour" "Tomorrow" "Custom…") shown)))
    ;; A caller's own completion properties stay.
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _) (plist-get completion-extra-properties :annotation-function))))
      (let ((completion-extra-properties '(:annotation-function ignore)))
        (should (eq 'ignore (t3-shell-read-choice "Pick: " '("a"))))))))

(ert-deftest t3-shell-util-evil-panel-keys ()
  "Panels get refresh and quit in Evil even when `g' is missing from the parent map."
  (let ((map (make-sparse-keymap)) bound)
    (define-key map "q" #'quit-window)
    (define-key map "m" #'mark-whole-buffer)
    (cl-letf (((symbol-function 'evil-define-key*)
               (lambda (_states _map key command) (push (cons (key-description key) command) bound))))
      (t3-shell--evil-panel-keys-1 map '("m"))
      (should (eq 'revert-buffer (alist-get "g r" bound nil nil #'equal)))
      (should (eq 'quit-window (alist-get "q" bound nil nil #'equal)))
      (should (eq 'mark-whole-buffer (alist-get "m" bound nil nil #'equal)))
      (define-key map "g" #'ignore)
      (setq bound nil)
      (t3-shell--evil-panel-keys-1 map nil)
      (should (eq 'ignore (alist-get "g r" bound nil nil #'equal)))
      ;; The keys are bound while the file loads, before it defines the commands.
      (define-key map "g" 't3-shell-util-unit-defined-later)
      (define-key map "q" 't3-shell-util-unit-defined-later)
      (setq bound nil)
      (t3-shell--evil-panel-keys-1 map nil)
      (should (eq 't3-shell-util-unit-defined-later (alist-get "g r" bound nil nil #'equal)))
      (should (eq 't3-shell-util-unit-defined-later (alist-get "q" bound nil nil #'equal))))))

(ert-deftest t3-shell-util-panels-keep-their-keys-from-evil-snipe ()
  "Every panel with a command on a key of evil-snipe is one where that is off."
  (dolist (library (directory-files (file-name-directory (locate-library "t3-shell")) nil "\\`t3-shell.*\\.el\\'"))
    (require (intern (file-name-sans-extension library))))
  (let (missing)
    (mapatoms
     (lambda (mode)
       (when-let* (((string-match-p "\\`t3-shell-.*-mode\\'" (symbol-name mode)))
                   (map (intern-soft (format "%s-map" mode)))
                   ((boundp map))
                   ((get mode 'derived-mode-parent))
                   ;; There T3 Shell leaves Evil's own keys alone.
                   ((not (memq mode '(t3-shell-viewport-view-mode t3-shell-mode))))
                   ((seq-some (lambda (key)
                                (let ((command (lookup-key (symbol-value map) key)))
                                  (and (symbolp command) command (string-prefix-p "t3-shell" (symbol-name command)))))
                              '("s" "S" "f" "F" "t" "T")))
                   ((not (provided-mode-derived-p mode t3-shell--no-snipe-modes))))
         (push mode missing))))
    (should-not missing))
  (defvar evil-snipe-disabled-modes)
  (let ((evil-snipe-disabled-modes '(magit-mode)))
    (provide 'evil-snipe)
    (should (memq 't3-shell-settings-mode evil-snipe-disabled-modes))
    (should (memq 'magit-mode evil-snipe-disabled-modes))))

(provide 't3-shell-util-unit)
;;; t3-shell-util-unit.el ends here
