;;; t3-shell-markdown-preview.el --- Markdown drawn while you type it -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `t3-shell-markdown-preview-mode' shows the Markdown of a draft as a transcript shows it,
;; in the buffer where it is typed.  Markup is hidden, except around point.  The renderer of
;; the transcript, `t3-shell-markdown-inline', decides what is markup, so the two agree.
;; Everything is drawn with overlays: the text, which is what gets sent, never changes.
;; Tables, images and code fences stay as typed.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 't3-shell-markdown)

(defcustom t3-shell-markdown-preview-reveal-function #'t3-shell-markdown-preview-typing-p
  "Function that says whether the markup around point may show now.
It is called without arguments after each command.  By default markup shows
except in Evil's normal state, where the text stays still as you move."
  :type 'function
  :group 't3-shell-markdown)

(defconst t3-shell-markdown-preview--limit 10000
  "Characters above which the preview waits for a pause in typing.")
(defconst t3-shell-markdown-preview--delay 0.3 "Seconds of such a pause.")

(defvar-local t3-shell-markdown-preview--timer nil "Timer of the next redraw, or nil.")
(defvar-local t3-shell-markdown-preview--stale nil "Non-nil when the text changed since it was drawn.")
(defvar-local t3-shell-markdown-preview--revealed nil "Overlays of the constructs whose markup shows.")
(defvar-local t3-shell-markdown-preview--point nil "Where point was before the command.")
(defvar evil-state)

(defun t3-shell-markdown-preview-typing-p ()
  "Whether you are typing or selecting, not moving in Evil's normal state."
  (not (and (bound-and-true-p evil-local-mode) (memq evil-state '(normal motion operator)))))

;;;; Drawing

(defvar t3-shell-markdown-preview--hidden nil
  "Bool vector: whether the renderer dropped the character at each position.")

(defun t3-shell-markdown-preview--overlay (start end &rest properties)
  (let ((overlay (make-overlay start end nil t)))
    (overlay-put overlay 't3-shell-markdown-preview t)
    (overlay-put overlay 'evaporate t)
    (cl-loop for (property value) on properties by #'cddr do (overlay-put overlay property value))
    overlay))

(defun t3-shell-markdown-preview--source (string &optional end)
  "The buffer position of STRING's start, or of its END."
  (if end (1+ (get-text-property (1- (length string)) 't3-shell-markdown-source string))
    (get-text-property 0 't3-shell-markdown-source string)))

(defun t3-shell-markdown-preview--hide (start end &optional glyph)
  "Hide START to END, or show GLYPH there; return the overlay."
  (apply #'t3-shell-markdown-preview--overlay start end
         (if glyph (list 'display glyph 't3-shell-markdown-preview-glyph glyph)
           (list 'invisible 't3-shell-markdown-preview))))

(defun t3-shell-markdown-preview--element (start end parts)
  "Show the hidden PARTS while point is between START and END."
  (when parts
    (t3-shell-markdown-preview--overlay start end 't3-shell-markdown-preview-parts parts)))

(defun t3-shell-markdown-preview--face (string face)
  "Give STRING's place in the buffer FACE."
  (when (and face (not (string-empty-p string)))
    (t3-shell-markdown-preview--overlay (t3-shell-markdown-preview--source string)
                                        (t3-shell-markdown-preview--source string 'end) 'face face)))

(defun t3-shell-markdown-preview--inline (text faces)
  "Draw the inline Markdown of TEXT with FACES under its own."
  (let* ((t3-shell-markdown--constructs nil)
         (hidden t3-shell-markdown-preview--hidden)
         (each (lambda (string function)
                 (dotimes (i (length string))
                   (when-let* ((pos (get-text-property i 't3-shell-markdown-source string)))
                     (funcall function pos)))))
         (rendered (t3-shell-markdown-inline text))
         (length (length rendered)) (i 0))
    (dolist (face faces) (add-face-text-property 0 length face t rendered))
    ;; What the renderer dropped is markup.
    (funcall each text (lambda (pos) (aset hidden pos t)))
    (funcall each rendered (lambda (pos) (aset hidden pos nil)))
    (while (< i length)
      (let ((face (get-text-property i 'face rendered))
            (start (get-text-property i 't3-shell-markdown-source rendered)))
        (cl-incf i)
        (when start
          (let ((end (1+ start)))
            (while (and (< i length) (equal end (get-text-property i 't3-shell-markdown-source rendered))
                        (equal face (get-text-property i 'face rendered)))
              (cl-incf i) (cl-incf end))
            (when face (t3-shell-markdown-preview--overlay start end 'face face))))))
    ;; The innermost construct takes the markup, so an outer one shows only its own.
    (pcase-dolist (`(,start . ,end) (sort t3-shell-markdown--constructs :key (lambda (c) (- (cdr c) (car c)))))
      (let ((pos start) parts)
        (while (< pos end)
          (let ((from pos))
            (while (and (< pos end) (aref hidden pos)) (aset hidden pos nil) (cl-incf pos))
            (if (> pos from) (push (t3-shell-markdown-preview--hide from pos) parts) (cl-incf pos))))
        (t3-shell-markdown-preview--element start end parts)))
    (funcall each text (lambda (pos) (aset hidden pos nil)))))

(defun t3-shell-markdown-preview--item (line item items)
  "Draw the marker of LINE, the list ITEM innermost of ITEMS; return its text."
  (pcase-let* ((`(,_ ,marker ,text) item)
               (start (t3-shell-markdown-preview--source marker))
               (end (t3-shell-markdown-preview--source marker 'end))
               (bullet (memq (aref marker 0) '(?- ?* ?+)))
               (task (and bullet (string-match "\\`\\[\\([ xX]\\)\\][ \t]+" text)
                          (if (equal (match-string 1 text) " ") "☐" "☑")))
               (box (and task (+ 3 (t3-shell-markdown-preview--source text))))
               (glyph (t3-shell-markdown--bullet items (or task marker))))
    (when task (setq text (substring text (match-end 0))))
    (if (not bullet) (t3-shell-markdown-preview--face marker 't3-shell-markdown-bullet)
      (t3-shell-markdown-preview--element
       (t3-shell-markdown-preview--source line) (t3-shell-markdown-preview--source line 'end)
       (cons (t3-shell-markdown-preview--hide start end glyph)
             (and task (list (t3-shell-markdown-preview--hide end box))))))
    text))

(defun t3-shell-markdown-preview--quote (line faces)
  "Draw the bar of the quoted LINE over its `>'; return the text after it."
  (string-match t3-shell-markdown--quote-prefix line)
  (let* ((rest (substring line (match-end 0)))
         (mark (+ (t3-shell-markdown-preview--source line) (string-search ">" line))))
    (t3-shell-markdown-preview--element
     (t3-shell-markdown-preview--source line) (t3-shell-markdown-preview--source line 'end)
     (list (t3-shell-markdown-preview--hide
            mark (1+ mark) (propertize "▎" 'face `((:slant normal) t3-shell-markdown-quote ,@faces)))))
    rest))

(defun t3-shell-markdown-preview--blocks (lines faces)
  "Draw LINES, strings with their positions, with FACES under their own.
It tells blocks apart as `t3-shell-markdown--render-lines' does."
  (let* ((definitions (t3-shell-markdown--definitions-of lines))
         (t3-shell-markdown--definitions (append (nth 0 definitions) t3-shell-markdown--definitions))
         (index -1) (after-blank t) items para para-item item fence)
    (cl-flet ((flush ()
                (when para
                  (t3-shell-markdown-preview--inline (string-join (nreverse para) "\n") faces)
                  (setq para nil para-item nil))))
      (while lines
        (let* ((line (pop lines))
               (indented (and (not para) (t3-shell-markdown--indented line items))))
          (cl-incf index)
          (setq items (t3-shell-markdown--open-items items line after-blank)
                after-blank (string-blank-p line))
          (cond
           ((memq index (nth 2 definitions)) (flush))
           ((setq fence (t3-shell-markdown--fence line items))
            (flush)
            (let ((code (list line)) closed)
              (while (and lines (not closed))
                (setq closed (t3-shell-markdown--fence-close-p fence (car lines)))
                (push (pop lines) code)
                (cl-incf index))
              (when closed
                (t3-shell-markdown-preview--overlay
                 (t3-shell-markdown-preview--source line)
                 ;; The newline too, for the background.
                 (min (point-max) (1+ (t3-shell-markdown-preview--source (car code) 'end)))
                 'face 't3-shell-markdown-code-block))))
           (indented
            (setq items (cdr indented))
            (t3-shell-markdown-preview--face line 't3-shell-markdown-code-block))
           ((string-match-p t3-shell-markdown--quote-prefix line)
            (flush)
            (let ((quoted (list line)))
              (while (and lines (string-match-p t3-shell-markdown--quote-prefix (car lines)))
                (push (pop lines) quoted)
                (cl-incf index))
              (t3-shell-markdown-preview--blocks
               (mapcar (lambda (line) (t3-shell-markdown-preview--quote line faces)) (nreverse quoted))
               (cons 't3-shell-markdown-quote faces))))
           ;; A table, which hidden markup would put out of line.
           ((and (string-search "|" line) lines (t3-shell-markdown--separator-p (car lines))
                 (= (length (t3-shell-markdown--split-row line)) (length (t3-shell-markdown--split-row (car lines)))))
            (flush)
            (while (and lines (string-search "|" (car lines)) (not (string-blank-p (car lines))))
              (pop lines)
              (cl-incf index)))
           ((string-match (rx bos (repeat 0 3 " ") (group (repeat 1 6 "#"))
                              (+ blank) (group (*? nonl)) (? (+ blank) (+ "#")) (* blank) eos)
                          line)
            (let ((level (length (match-string 1 line))) (title (match-string 2 line))
                  (start (t3-shell-markdown-preview--source line)) (end (t3-shell-markdown-preview--source line 'end)))
              (flush)
              (unless (string-empty-p title)
                (let ((after (t3-shell-markdown-preview--source title 'end)))
                  (t3-shell-markdown-preview--element
                   start end
                   (cons (t3-shell-markdown-preview--hide start (t3-shell-markdown-preview--source title))
                         (and (< after end) (list (t3-shell-markdown-preview--hide after end))))))
                (t3-shell-markdown-preview--inline
                 title (cons (pcase level (1 't3-shell-markdown-h1) (2 't3-shell-markdown-h2) (_ 't3-shell-markdown-h3))
                             faces)))))
           ((string-match-p t3-shell-markdown--rule-regexp line)
            (flush)
            (t3-shell-markdown-preview--face line 't3-shell-markdown-rule))
           ((setq item (t3-shell-markdown--item line))
            (flush)
            (setq para (list (t3-shell-markdown-preview--item line item items)) para-item t))
           ((string-blank-p line) (flush))
           (t
            (when (and para-item (not (string-match-p "\\`[ \t]" line))) (flush))
            (push line para)))))
      (flush))))

(defun t3-shell-markdown-preview--text ()
  "The buffer's text with the position of each character on it.
Mentions and chips have a look of their own, so letters stand in for them."
  (let ((text (buffer-substring-no-properties (point-min) (point-max))) (pos (point-min)))
    (dotimes (i (length text))
      (put-text-property i (1+ i) 't3-shell-markdown-source (+ i (point-min)) text))
    (while (< pos (point-max))
      (let ((next (next-property-change pos nil (point-max))))
        (when (or (get-text-property pos 't3-shell-mention) (get-text-property pos 'display))
          (cl-loop for i from pos below next
                   unless (eq ?\n (char-after i)) do (aset text (- i (point-min)) ?a)))
        (setq pos next)))
    text))

(defun t3-shell-markdown-preview--clear ()
  (remove-overlays (point-min) (point-max) 't3-shell-markdown-preview t)
  (setq t3-shell-markdown-preview--revealed nil))

(defun t3-shell-markdown-preview--draw ()
  "Draw the preview of the whole buffer again."
  (when (timerp t3-shell-markdown-preview--timer) (cancel-timer t3-shell-markdown-preview--timer))
  (setq t3-shell-markdown-preview--timer nil t3-shell-markdown-preview--stale nil)
  (save-excursion
    (save-restriction
      (widen)
      (save-match-data
        (t3-shell-markdown-preview--clear)
        (let ((t3-shell-markdown-preview--hidden (make-bool-vector (1+ (point-max)) nil))
              ;; A link shows the label you type.
              (t3-shell-markdown-link-label-function nil)
              (t3-shell-markdown--definitions nil) (t3-shell-markdown--footnotes nil)
              (case-fold-search nil))
          (t3-shell-markdown-preview--blocks (split-string (t3-shell-markdown-preview--text) "\n") nil)))))
  (t3-shell-markdown-preview--reveal))

;;;; Following point and edits

(defun t3-shell-markdown-preview--at-point ()
  "The overlays of the constructs at point or in the region.
One that ends at point counts, so that it stays open as you type its end."
  (seq-filter (lambda (overlay) (overlay-get overlay 't3-shell-markdown-preview-parts))
              (seq-uniq
               (append (overlays-at (point))
                       (and (> (point) (point-min)) (overlays-at (1- (point))))
                       ;; Evil's selection covers the character after the region too.
                       (and (region-active-p)
                            (overlays-in (region-beginning) (min (point-max) (1+ (region-end)))))))))

(defun t3-shell-markdown-preview--show (element raw)
  "Show ELEMENT's markup when RAW, else hide it."
  (dolist (part (overlay-get element 't3-shell-markdown-preview-parts))
    (if-let* ((glyph (overlay-get part 't3-shell-markdown-preview-glyph)))
        (overlay-put part 'display (and (not raw) glyph))
      (overlay-put part 'invisible (and (not raw) 't3-shell-markdown-preview)))))

(defun t3-shell-markdown-preview--reveal ()
  "Show the markup around point and hide the rest."
  (let ((now (and (funcall t3-shell-markdown-preview-reveal-function) (t3-shell-markdown-preview--at-point))))
    (dolist (element t3-shell-markdown-preview--revealed)
      (unless (memq element now) (t3-shell-markdown-preview--show element nil)))
    (dolist (element now) (t3-shell-markdown-preview--show element t))
    (setq t3-shell-markdown-preview--revealed now)))

(defun t3-shell-markdown-preview--hidden-p (pos)
  (and (< pos (point-max)) (eq 't3-shell-markdown-preview (get-char-property pos 'invisible))))

(defun t3-shell-markdown-preview--leave-hidden ()
  "Move point off hidden markup, on in the direction it was going.
The cursor would show on the next visible character, and a command would act
on another."
  (when (t3-shell-markdown-preview--hidden-p (point))
    (let ((start (point)) (end (point)))
      (while (and (> start (pos-bol)) (t3-shell-markdown-preview--hidden-p (1- start))) (cl-decf start))
      (while (and (< end (pos-eol)) (t3-shell-markdown-preview--hidden-p end)) (cl-incf end))
      (goto-char (cond ((= start (pos-bol)) end)
                       ((or (= end (pos-eol)) (< (point) (or t3-shell-markdown-preview--point 0))) (1- start))
                       (t end))))))

(defun t3-shell-markdown-preview--before-command ()
  (setq t3-shell-markdown-preview--point (point)))

(defun t3-shell-markdown-preview--after-command ()
  ;; An error here would take the function off its hook.
  (with-demoted-errors "T3 Markdown preview: %S"
    (if (and t3-shell-markdown-preview--stale (<= (buffer-size) t3-shell-markdown-preview--limit))
        (t3-shell-markdown-preview--draw)
      (t3-shell-markdown-preview--reveal))
    (t3-shell-markdown-preview--leave-hidden)))

(defun t3-shell-markdown-preview--after-change (&rest _)
  "Have the preview drawn after this command, or soon when no command runs."
  (setq t3-shell-markdown-preview--stale t)
  (unless t3-shell-markdown-preview--timer
    (let ((buffer (current-buffer)))
      (setq t3-shell-markdown-preview--timer
            (funcall (if (current-idle-time) #'run-with-timer #'run-with-idle-timer)
                     t3-shell-markdown-preview--delay nil
                     (lambda ()
                       (when (buffer-live-p buffer)
                         (with-current-buffer buffer
                           (setq t3-shell-markdown-preview--timer nil)
                           (with-demoted-errors "T3 Markdown preview: %S" (t3-shell-markdown-preview--draw))))))))))

(defun t3-shell-markdown-preview--stop ()
  (t3-shell-markdown-preview-mode -1))

;;;###autoload
(define-minor-mode t3-shell-markdown-preview-mode
  "Show Markdown as it will look, in the buffer where you type it.
Bold, italics, code, links, headings, lists and quotes lose their markup and
get the faces they have in a transcript.  The markup around point shows, so
that you can edit it; see `t3-shell-markdown-preview-reveal-function'.  The
text itself never changes."
  :group 't3-shell-markdown
  (if t3-shell-markdown-preview-mode
      (progn
        (add-to-invisibility-spec 't3-shell-markdown-preview)
        (add-hook 'after-change-functions #'t3-shell-markdown-preview--after-change nil t)
        (add-hook 'pre-command-hook #'t3-shell-markdown-preview--before-command nil t)
        (add-hook 'post-command-hook #'t3-shell-markdown-preview--after-command nil t)
        ;; Overlays outlive a change of major mode.
        (add-hook 'change-major-mode-hook #'t3-shell-markdown-preview--stop nil t)
        (add-hook 'kill-buffer-hook #'t3-shell-markdown-preview--stop nil t)
        (t3-shell-markdown-preview--draw))
    (remove-hook 'after-change-functions #'t3-shell-markdown-preview--after-change t)
    (remove-hook 'pre-command-hook #'t3-shell-markdown-preview--before-command t)
    (remove-hook 'post-command-hook #'t3-shell-markdown-preview--after-command t)
    (remove-hook 'change-major-mode-hook #'t3-shell-markdown-preview--stop t)
    (remove-hook 'kill-buffer-hook #'t3-shell-markdown-preview--stop t)
    (when (timerp t3-shell-markdown-preview--timer) (cancel-timer t3-shell-markdown-preview--timer))
    (setq t3-shell-markdown-preview--timer nil)
    (save-restriction (widen) (t3-shell-markdown-preview--clear))
    (remove-from-invisibility-spec 't3-shell-markdown-preview)))

(provide 't3-shell-markdown-preview)
;;; t3-shell-markdown-preview.el ends here
