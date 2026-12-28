;;; t3-shell-consult.el --- Consult previews and line search for T3 Shell -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Native versions of agent-shell-vertico's Consult features for T3 Shell:
;;
;; * `t3-shell-consult-buffer': pick a T3 Shell buffer with a live preview.  A
;;   preview shows the shell, or its viewport when one already exists and
;;   `t3-shell-consult-preview-viewport' is set; it never creates a viewport and
;;   never opens a thread.  `t3-shell-consult-buffer-source' adds the same
;;   candidates to `consult-buffer'.
;; * `t3-shell-consult-line' and `t3-shell-consult-imenu': line search and an
;;   index of prompts, responses and tool fragments, over the whole loaded
;;   transcript of a shell, or over the page shown in a viewport (with
;;   \\[universal-argument], every loaded page).  A closed T3 fragment leaves its
;;   body out of the buffer, so candidates come from a render with every fold
;;   open; previewing or choosing a hit opens the folds around it (and turns the
;;   viewport to its page).  A preview's folds close again when it moves on.
;;
;; Consult is optional: without it the same commands read with
;; `completing-read' and jump without previews.  Nothing here fetches history:
;; search covers what the shell has loaded.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell)
(require 't3-shell-viewport)

(declare-function consult--read "consult")
(declare-function consult--buffer-preview "consult")
(defvar consult--buffer-display)

(defgroup t3-shell-consult nil
  "Consult integration for T3 Shell."
  :group 't3-shell)

(defcustom t3-shell-consult-preview-viewport t
  "Whether a buffer preview shows a shell's existing viewport instead of the shell.
A preview never creates a viewport."
  :type 'boolean)

(defvar t3-shell-consult-buffer-history nil "History of `t3-shell-consult-buffer'.")
(defvar t3-shell-consult-line-history nil "History of `t3-shell-consult-line'.")
(defvar t3-shell-consult-imenu-history nil "History of `t3-shell-consult-imenu'.")

(defun t3-shell-consult--available-p ()
  "Non-nil when Consult is loaded."
  (and (featurep 'consult) (fboundp 'consult--read)))

;;;; Buffers with previews

(defun t3-shell-consult--shown-buffer (name)
  "The buffer to show for shell buffer NAME: its existing viewport or the shell."
  (when-let* ((shell (get-buffer name)))
    (or (and t3-shell-consult-preview-viewport (t3-shell-viewport-buffer shell t))
        shell)))

(defun t3-shell-consult--buffer-names ()
  (mapcar #'buffer-name (t3-shell-buffers)))

(defun t3-shell-consult--buffer-state ()
  "A Consult state function previewing T3 Shell buffers by name."
  (let ((preview (consult--buffer-preview)))
    (lambda (action cand)
      (let ((buffer (and cand (t3-shell-consult--shown-buffer cand))))
        (funcall preview action (and (eq action 'preview) buffer))
        (when (and (eq action 'return) buffer)
          (funcall consult--buffer-display buffer))))))

;;;###autoload
(defun t3-shell-consult-buffer (&optional other-window)
  "Switch to a T3 Shell buffer, previewing each one under Consult.
With a prefix argument (OTHER-WINDOW), display it in another window.
Unlike `t3-shell-other-buffer', this offers every shell, the current one
included, and shows a shell's existing viewport."
  (interactive "P")
  (let ((names (or (t3-shell-consult--buffer-names) (user-error "No T3 Shell buffers")))
        (display (if other-window #'switch-to-buffer-other-window #'switch-to-buffer)))
    (if (t3-shell-consult--available-p)
        ;; The state's `return' does the switch.
        (let ((consult--buffer-display display))
          (consult--read names :prompt "T3 Shell: " :require-match t :sort nil :category 'buffer
                         :state (t3-shell-consult--buffer-state) :history 't3-shell-consult-buffer-history))
      (let ((choice (t3-shell-read-choice "T3 Shell: " names nil nil 't3-shell-consult-buffer-history)))
        (funcall display (t3-shell-consult--shown-buffer choice))))))

(defvar t3-shell-consult-buffer-source
  (list :name "T3 Shell" :narrow ?3 :category 'buffer
        :state #'t3-shell-consult--buffer-state
        :items #'t3-shell-consult--buffer-names)
  "A `consult-buffer-sources' entry for T3 Shell buffers.")

;;;; Candidates from an all-open render

(defun t3-shell-consult--open-blocks (thunk)
  "Call THUNK with every fragment rendered open."
  (let ((t3-shell-ui-all-open t))
    (funcall thunk)))

(defun t3-shell-consult--block-lines (key text page)
  "Line records of block KEY with all-open TEXT, on viewport PAGE (or nil).
Each record is a plist: :line, :block, :page, :anchor (the fold header to
search from, or nil for the block start), :occurrence (of :line after the
anchor), :open (fold keys hiding the line), :header (the line's own fold key)
and :kind (`prompt', `response', `activity' or nil)."
  (let ((pos 0) (end (length text)) (stack '()) (counts (make-hash-table :test #'equal)) (records '())
        (type (alist-get 'type (t3-shell-viewport--block-item text))) (first t))
    (while (< pos end)
      (let* ((eol (or (string-search "\n" text pos) end))
             (line (substring-no-properties text pos eol)))
        ;; The row that folds a long text is not part of it.
        (unless (or (string-blank-p line) (get-text-property pos 't3-shell-fold-row text))
          (let* ((indent (- (length line) (length (string-trim-left line))))
                 (header (get-text-property (+ pos indent) 't3-shell-fold text))
                 ;; Fold bodies are indented by `line-prefix', not by spaces.
                 (prefix (get-text-property (+ pos indent) 'line-prefix text))
                 (column (+ indent (if (stringp prefix) (string-width prefix) 0))))
            ;; Fold headers nest by indentation: a group's children sit four columns in.
            (setq stack (seq-remove (lambda (entry) (>= (car entry) column)) stack))
            (let* ((anchor (or header (cdar stack)))
                   (count (puthash (cons anchor line) (1+ (gethash (cons anchor line) counts 0)) counts)))
              (push (list :line line :block key :page page :anchor anchor :occurrence count
                          :open (append (mapcar #'cdr stack)
                                        (delq nil (list (get-text-property (+ pos indent) 't3-shell-work-parent text)
                                                        (get-text-property (+ pos indent) 't3-shell-fold-text text))))
                          :header header
                          :kind (cond (header 'activity)
                                      ((and first (equal type "user_message")) 'prompt)
                                      ((and first (equal type "assistant_message")) 'response)))
                    records))
            (setq first nil)
            (when header (push (cons column header) stack))))
        (setq pos (1+ eol))))
    (nreverse records)))

(defun t3-shell-consult--target ()
  "The buffer searched: the current T3 Shell or viewport view buffer."
  (cond ((derived-mode-p 't3-shell-mode) (current-buffer))
        ((derived-mode-p 't3-shell-viewport-view-mode) (current-buffer))
        ((derived-mode-p 't3-shell-viewport-compose-mode) (user-error "Search a view page, not the compose page"))
        (t (user-error "Not in a T3 Shell or viewport buffer"))))

(defun t3-shell-consult--records (buffer &optional all-pages)
  "Line records of BUFFER's loaded transcript.
In a viewport, the page shown, or with ALL-PAGES every loaded page."
  (with-current-buffer buffer
    (if (derived-mode-p 't3-shell-viewport-view-mode)
        (let* ((pages (t3-shell-consult--open-blocks (lambda () (t3-shell-viewport-pages t3-shell-viewport--session))))
               (shown (t3-shell-viewport--index pages)))
          (cl-loop for page in pages for n from 0
                   when (or all-pages (= n shown))
                   append (cl-loop for block in (cdr page)
                                   append (t3-shell-consult--block-lines (car block) (cdr block) (cons n (car page))))))
      (let* ((session t3-shell--session)
             (projection (or (t3-shell-session-projection session) (user-error "Nothing loaded yet")))
             (blocks (t3-shell-consult--open-blocks
                      (lambda () (t3-shell-ui-blocks projection (t3-shell-session-history session)
                                                     (eq (t3-shell-session-status session) 'working))))))
        (cl-loop for block in blocks
                 unless (equal (car block) "history")
                 append (t3-shell-consult--block-lines (car block) (cdr block) nil))))))

;;;; Showing a record

(defun t3-shell-consult--rerender ()
  (if (derived-mode-p 't3-shell-viewport-view-mode)
      (t3-shell-viewport--render)
    (t3-shell-rerender)))

(defun t3-shell-consult--locate (record)
  "Position of RECORD's line in the current buffer, or nil."
  (when-let* ((start (t3-shell-viewport--block-start (plist-get record :block))))
    (let* ((index (t3-shell-ui--block-at start))
           (end (if (< (1+ index) (length t3-shell-ui--blocks))
                    (marker-position (nth 2 (aref t3-shell-ui--blocks (1+ index))))
                  (marker-position t3-shell-ui--end)))
           (anchor (plist-get record :anchor))
           (from (if anchor (t3-shell-viewport--property-equal start end 't3-shell-fold anchor) start))
           (case-fold-search nil))
      (when from
        (save-excursion
          (goto-char from)
          (goto-char (line-beginning-position))
          (when (re-search-forward (concat "^" (regexp-quote (plist-get record :line)) "$") end t
                                   (plist-get record :occurrence))
            (+ (match-beginning 0) (- (length (plist-get record :line))
                                      (length (string-trim-left (plist-get record :line)))))))))))

(defun t3-shell-consult--show (record &optional open-own mark)
  "Open the folds around RECORD, turn to its page and move point to it.
OPEN-OWN also opens the fragment RECORD heads.  MARK leaves the mark where point
was.  Return a function that undoes what this opened and changed."
  (let* ((folds t3-shell-ui--folds)
         (keys (append (plist-get record :open) (and open-own (plist-get record :header) (list (plist-get record :header)))))
         (saved (mapcar (lambda (key) (cons key (gethash key folds))) keys))
         (viewport (derived-mode-p 't3-shell-viewport-view-mode))
         (old-page (and viewport t3-shell-viewport--page))
         (buffer (current-buffer)))
    (dolist (key keys) (puthash key 'open folds))
    (when (and viewport (plist-get record :page))
      (let ((pages (t3-shell-viewport-pages t3-shell-viewport--session)))
        (setq t3-shell-viewport--page
              (if (= (car (plist-get record :page)) (1- (length pages))) nil (cdr (plist-get record :page))))))
    (t3-shell-consult--rerender)
    (when-let* ((pos (t3-shell-consult--locate record)))
      ;; Only now: the redraw kept point, but it would have moved a mark.
      (when mark (push-mark nil t))
      (goto-char pos)
      ;; Another window on this buffer is another reading place.
      (when-let* ((window (if (eq (window-buffer) buffer) (selected-window) (get-buffer-window buffer t))))
        (set-window-point window pos)
        (with-selected-window window (recenter))))
    (lambda ()
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (dolist (entry saved)
            (if (cdr entry) (puthash (car entry) (cdr entry) folds) (remhash (car entry) folds)))
          (when viewport (setq t3-shell-viewport--page old-page))
          (t3-shell-consult--rerender))))))

;;;; Reading

(defun t3-shell-consult--candidates (records format)
  "Candidate strings for RECORDS made by FORMAT, and a table string -> record."
  (let ((table (make-hash-table :test #'equal)) (n 0) (candidates '()))
    (dolist (record records)
      (let ((candidate (funcall format record (cl-incf n))))
        (puthash candidate record table)
        (push candidate candidates)))
    (cons (nreverse candidates) table)))

(defun t3-shell-consult--state (buffer table open-own)
  "A Consult state previewing records of TABLE in BUFFER.
OPEN-OWN is as for `t3-shell-consult--show'."
  (let ((undo nil)
        (point (with-current-buffer buffer (point)))
        (starts (mapcar (lambda (w) (cons w (window-start w))) (get-buffer-window-list buffer nil t))))
    (lambda (action candidate)
      (pcase action
        ('preview
         (when undo (funcall undo) (setq undo nil))
         (when-let* ((record (and candidate (gethash candidate table))))
           (with-current-buffer buffer
             (setq undo (t3-shell-consult--show record open-own)))))
        ('exit
         (when undo (funcall undo) (setq undo nil))
         (when (buffer-live-p buffer)
           (with-current-buffer buffer (goto-char (min point (point-max))))
           (dolist (entry starts)
             (when (window-live-p (car entry))
               (set-window-point (car entry) (with-current-buffer buffer (point)))
               (set-window-start (car entry) (cdr entry) t)))))))))

(defun t3-shell-consult--read (prompt buffer records format open-own history &optional group)
  "Read one of RECORDS of BUFFER with PROMPT and show it.
Under Consult the records are previewed. FORMAT makes the candidate strings;
OPEN-OWN and GROUP as elsewhere; HISTORY is the history variable."
  (unless records (user-error "Nothing to search"))
  (pcase-let* ((`(,candidates . ,table) (t3-shell-consult--candidates records format))
               (choice
                (if (t3-shell-consult--available-p)
                    (consult--read candidates :prompt prompt :require-match t :sort nil
                                   :category 't3-shell-line :history history
                                   :group (and group (lambda (candidate transform)
                                                       (if transform candidate
                                                         (funcall group (gethash candidate table)))))
                                   :state (t3-shell-consult--state buffer table open-own))
                  (completing-read prompt candidates nil t nil history))))
    (when-let* ((record (gethash choice table)))
      (with-current-buffer buffer
        (t3-shell-consult--show record open-own t)
        (point)))))

(defun t3-shell-consult--page-group (record)
  (if-let* ((page (plist-get record :page))) (format "Page %d" (1+ (car page))) "Transcript"))

;;;###autoload
(defun t3-shell-consult-line (&optional all-pages)
  "Go to a line of the loaded transcript, folded text included.
In a viewport, search the page shown; with ALL-PAGES (\\[universal-argument]),
every loaded page."
  (interactive "P" t3-shell-mode t3-shell-viewport-view-mode)
  (let* ((buffer (t3-shell-consult--target))
         (records (t3-shell-consult--records buffer all-pages)))
    (t3-shell-consult--read "Go to line: " buffer records
                            (lambda (record n) (format "%4d  %s" n (string-trim (plist-get record :line))))
                            nil 't3-shell-consult-line-history
                            (and all-pages #'t3-shell-consult--page-group))))

;;;###autoload
(defun t3-shell-consult-imenu (&optional all-pages)
  "Go to a prompt, response or tool fragment, opening the fragment.
In a viewport, the page shown; with ALL-PAGES (\\[universal-argument]), every loaded page."
  (interactive "P" t3-shell-mode t3-shell-viewport-view-mode)
  (let* ((buffer (t3-shell-consult--target))
         (records (seq-filter (lambda (record) (plist-get record :kind))
                              (t3-shell-consult--records buffer all-pages))))
    (t3-shell-consult--read "Go to item: " buffer records
                            (lambda (record n)
                              (format "%s  %s%s"
                                      (pcase (plist-get record :kind)
                                        ('prompt "Prompt  ") ('response "Response") (_ "Activity"))
                                      (string-trim (replace-regexp-in-string "\\`[▶▼▸▾ ]+" "" (plist-get record :line)))
                                      (propertize (format " %d" n) 'invisible t)))
                            t 't3-shell-consult-imenu-history
                            (lambda (record)
                              (concat (if all-pages (concat (t3-shell-consult--page-group record) " · ") "")
                                      (pcase (plist-get record :kind)
                                        ('prompt "Prompts") ('response "Responses") (_ "Activity")))))))

;;;###autoload
(defun t3-shell-consult-setup ()
  "Use T3 Shell's `consult-line' and `consult-imenu' in shells and viewports."
  (dolist (map (list t3-shell-mode-map t3-shell-viewport-view-mode-map))
    (define-key map [remap consult-line] #'t3-shell-consult-line)
    (define-key map [remap consult-imenu] #'t3-shell-consult-imenu)
    (define-key map [remap imenu] #'t3-shell-consult-imenu)))

(provide 't3-shell-consult)
;;; t3-shell-consult.el ends here
