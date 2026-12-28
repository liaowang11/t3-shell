;;; t3-shell-util.el --- Shared list and prompt helpers -*- lexical-binding: t; -*-

;;; Commentary:

;; What every T3 Shell list and picker needs alike: a redraw that leaves each
;; window where it was, a completion prompt that refuses an empty answer, and
;; the Evil keys of a read-only panel.

;;; Code:

(require 'seq)

;;;; Text to read

(defun t3-shell-wrap-lines ()
  "Wrap this buffer's long lines at words, also in a narrow window.
Chinese and Japanese text wraps between its characters.  No fringe arrows:
these lines are paragraphs, as in `visual-line-mode'."
  (setq-local truncate-lines nil
              truncate-partial-width-windows nil
              word-wrap t
              word-wrap-by-category t
              fringe-indicator-alist (cons '(continuation nil nil)
                                           (assq-delete-all 'continuation (copy-sequence fringe-indicator-alist)))))

(defun t3-shell-token-count (count)
  "Show COUNT tokens in three digits, with the exact number in the help echo."
  (propertize
   (pcase-let ((`(,unit . ,size) (or (seq-find (lambda (scale) (>= count (* 0.9995 (cdr scale))))
                                               '(("B" . 1e9) ("M" . 1e6) ("K" . 1e3)))
                                     '("" . 1))))
     (if (= size 1) (number-to-string count)
       (let ((value (/ count size)))
         (concat (format (cond ((< value 9.995) "%.2f") ((< value 99.95) "%.1f") (t "%.0f")) value) unit))))
   'help-echo (let ((digits (number-to-string count)))
                (while (string-match "\\`\\([0-9]+\\)\\([0-9]\\{3\\}\\)" digits)
                  (setq digits (concat (match-string 1 digits) "," (match-string 2 digits) (substring digits (match-end 0)))))
                (concat digits " tokens"))))

;;;; JSON

(defun t3-shell-json-ready (value)
  "VALUE, parsed with lists for arrays, made fit for `json-serialize' again.
An alist stays an object, any other list becomes an array, nil becomes null."
  (cond ((null value) :null)
        ((and (consp value) (consp (car value)) (symbolp (caar value)))
         (mapcar (lambda (pair) (cons (car pair) (t3-shell-json-ready (cdr pair)))) value))
        ((consp value) (vconcat (mapcar #'t3-shell-json-ready value)))
        (t value)))

(defun t3-shell-json-text (value)
  "VALUE as JSON to show or edit; `json-serialize' returns encoded bytes."
  (decode-coding-string (json-serialize value) 'utf-8 t))

;;;; Redraw

(defun t3-shell-redraw--row-start (key-function)
  "Move to the first line of the row at point, as KEY-FUNCTION names rows.
Return the number of lines moved."
  (beginning-of-line)
  (let ((key (funcall key-function)) (lines 0))
    (while (and key (not (bobp))
                (save-excursion (forward-line -1) (equal key (funcall key-function))))
      (forward-line -1)
      (setq lines (1+ lines)))
    lines))

(defun t3-shell-redraw--place (key-function position)
  "Describe POSITION as (KEY LINE-IN-ROW LINE COLUMN), rows named by KEY-FUNCTION."
  (save-excursion
    (goto-char position)
    (let ((column (current-column)) (line (count-lines (point-min) (line-beginning-position))))
      (beginning-of-line)
      (let ((key (funcall key-function)))
        (list key (t3-shell-redraw--row-start key-function) line column)))))

(defun t3-shell-redraw--find (key-function place)
  "Return the position of PLACE after a redraw, rows named by KEY-FUNCTION."
  (pcase-let ((`(,key ,offset ,line ,column) place))
    (save-excursion
      (goto-char (point-min))
      (while (and key (not (eobp)) (not (equal key (funcall key-function))))
        (forward-line 1))
      (if (or (null key) (eobp))
          (progn (goto-char (point-min)) (forward-line line))
        ;; The row may have fewer lines now: stay inside it.
        (while (and (> offset 0)
                    (save-excursion (and (zerop (forward-line 1)) (equal key (funcall key-function)))))
          (forward-line 1)
          (setq offset (1- offset))))
      (move-to-column column)
      (point))))

(defun t3-shell-redraw--call (key-function draw)
  "Call DRAW, then put point and every window back; see `t3-shell-redraw'."
  (let* ((buffer (current-buffer))
         (place (t3-shell-redraw--place key-function (point)))
         (windows (mapcar (lambda (window)
                            (let ((start (window-start window)))
                              (list window
                                    (t3-shell-redraw--place key-function (window-point window))
                                    (and (> start (point-min))
                                         (t3-shell-redraw--place key-function start)))))
                          (get-buffer-window-list buffer nil t))))
    (prog1 (funcall draw)
      (goto-char (t3-shell-redraw--find key-function place))
      (pcase-dolist (`(,window ,point ,start) windows)
        (set-window-start window (if start (t3-shell-redraw--find key-function start) (point-min)) t)
        (set-window-point window (t3-shell-redraw--find key-function point))))))

(defmacro t3-shell-redraw (key-function &rest body)
  "Run BODY, which redraws the current buffer, leaving every window where it was.
KEY-FUNCTION is called with point at the start of a line.  It returns the
identity of the row there, or nil for a line that belongs to no row.
Neighbouring lines with `equal' identities are one row.
Point, and each window's point and start, stay on their row, or on
their line when the row is gone.  A window that showed
the top of the buffer still does.  Return the value of BODY."
  (declare (indent 1) (debug t))
  `(t3-shell-redraw--call ,key-function (lambda () ,@body)))

;;;; Prompts

(defvar t3-shell--input-start)

(defun t3-shell-prompt-text ()
  "This composer's prompt with its text properties, also in a narrowed buffer."
  (save-restriction
    (widen)
    (buffer-substring t3-shell--input-start (point-max))))

(defun t3-shell-read-choice (prompt collection &optional predicate default history)
  "Read one of COLLECTION with PROMPT, or signal a `user-error' if none is chosen.
COLLECTION keeps its order.  Default completion returns an empty string for
a bare RET even when a match is required, which callers would take for a
real answer.  PREDICATE, DEFAULT and HISTORY are as in `completing-read'."
  (let* ((completion-extra-properties
          (append completion-extra-properties
                  '(:display-sort-function identity :cycle-sort-function identity)))
         (choice (completing-read prompt collection predicate t nil history default)))
    (if (member choice '(nil "")) (user-error "Nothing chosen") choice)))

(defun t3-shell-shown ()
  "What the selected window shows, to tell later whether the user stayed there.
A viewport's pages share one buffer, so its mode counts too."
  (cons (window-buffer) (buffer-local-value 'major-mode (window-buffer))))

(defun t3-shell-distinct-choices (choices more)
  "CHOICES, an alist, with labels that repeat told apart.
MORE says of such a choice's value what follows its label."
  (let ((counts (make-hash-table :test #'equal)))
    (dolist (choice choices) (cl-incf (gethash (car choice) counts 0)))
    (mapcar (lambda (choice)
              (if (= 1 (gethash (car choice) counts)) choice
                (cons (format "%s (%s)" (car choice) (funcall more (cdr choice))) (cdr choice))))
            choices)))

(defun t3-shell-table-in-order (collection &optional category)
  "A completion table of COLLECTION that keeps its order.
CATEGORY, a symbol, names the kind of its candidates."
  (lambda (string predicate action)
    (if (eq action 'metadata)
        `(metadata ,@(and category `((category . ,category)))
                   (display-sort-function . identity) (cycle-sort-function . identity))
      (complete-with-action action collection string predicate))))

;;;; Evil

(defun t3-shell-refresh-key ()
  "The key that refreshes this panel, as its header names it."
  (if (bound-and-true-p evil-local-mode) "g r" "g"))

(declare-function evil-define-key* "ext:evil-core" (state keymap key def &rest bindings))

(defun t3-shell--evil-panel-keys-1 (map keys)
  "Bind KEYS of MAP, refresh and quit in Evil normal and motion states."
  (let ((refresh (lookup-key map "g")) (quit (lookup-key map "q")))
    (evil-define-key* '(normal motion) map (kbd "g r")
                      ;; evil-collection takes g out of `special-mode-map'.
                      ;; This runs while a file loads: its commands may not be defined yet.
                      (if (and refresh (symbolp refresh)) refresh #'revert-buffer))
    (evil-define-key* '(normal motion) map (kbd "q") (if (and quit (symbolp quit)) quit #'quit-window))
    (dolist (key keys)
      (evil-define-key* '(normal motion) map (kbd key) (lookup-key map (kbd key))))))

(defun t3-shell--evil-panel-keys (map &rest keys)
  "Make a read-only panel's KEYS in MAP available in Evil normal and motion states.
Quitting stays on q.  Use g r for refresh so g remains a navigation prefix."
  (with-eval-after-load 'evil
    (t3-shell--evil-panel-keys-1 map keys)))

(defconst t3-shell--no-snipe-modes
  '(t3-shell-browser-watch-mode t3-shell-connections-mode t3-shell-details-mode t3-shell-diff-mode
    t3-shell-forge-mode t3-shell-forge-detail-mode t3-shell-git-mode t3-shell-projects-mode
    t3-shell-settings-mode t3-shell-sidebar-mode)
  "Panels with a command of their own on s, S, f, F, t or T.")

(defvar evil-snipe-disabled-modes)
(with-eval-after-load 'evil-snipe
  ;; Its keys outrank those of a major mode.
  (dolist (mode t3-shell--no-snipe-modes) (add-to-list 'evil-snipe-disabled-modes mode)))

(provide 't3-shell-util)
;;; t3-shell-util.el ends here
