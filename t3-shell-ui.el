;;; t3-shell-ui.el --- Transcript blocks and fragments for T3 Shell -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; A T3 projection becomes an ordered list of blocks (KEY . STRING).  Blocks are
;; agent-shell style: user prompts, rendered agent Markdown, foldable tool-call
;; fragments grouped under activity headers ("Ran 3 commands, edited a file"),
;; thinking, plans, a permission box, question forms and the prompt queue.
;; `t3-shell-ui-update' diffs the new block list against what the buffer shows
;; and rewrites only from the first changed block, so streaming touches the tail.

;;; Code:

(require 'ansi-color)
(require 'cl-lib)
(require 'iso8601)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-markdown)
(require 't3-shell-figures)

(autoload 't3-shell--need-shell "t3-shell")
(autoload 't3-shell-secret-chips "t3-shell-secret")
(declare-function t3-shell-checkpoint-patch "t3-shell-lifecycle")
(declare-function t3-shell-export-plan "t3-shell-lifecycle")

(defgroup t3-shell-ui nil
  "Transcript rendering in T3 Shell."
  :group 't3-shell)

(defcustom t3-shell-tool-output-limit 6000
  "Characters of a tool's output shown in an expanded fragment (the tail is kept)."
  :type 'integer)

(defcustom t3-shell-expand-running-activity t
  "Whether the activity group of a running turn stays expanded."
  :type 'boolean)

(defface t3-shell-prompt '((t :inherit (bold font-lock-keyword-face)))
  "The input prompt and echoed user prompts.")
(defface t3-shell-user-input '((t :inherit bold))
  "Echoed user prompt text.")
(defface t3-shell-mention '((t :inherit link :underline nil))
  "A file mention or other context reference in a prompt.")
(defface t3-shell-fragment-label '((t :inherit bold))
  "Fragment kind labels such as Command or Edit.")
(defface t3-shell-fragment-title '((t :inherit font-lock-string-face))
  "Fragment titles: the command, file or pattern.")
(defface t3-shell-fragment-body '((t :inherit default))
  "Expanded fragment bodies.")
(defface t3-shell-dim '((t :inherit shadow))
  "Secondary text.")
(defface t3-shell-thinking '((t :inherit (italic shadow)))
  "Thinking text.")
(defface t3-shell-ok '((t :inherit success))
  "Completed status icons.")
(defface t3-shell-running '((t :inherit warning))
  "Running status icons.")
(defface t3-shell-failed '((t :inherit error))
  "Failed status icons.")
(defface t3-shell-added '((t :inherit diff-added :background unspecified))
  "Added-line counts.")
(defface t3-shell-removed '((t :inherit diff-removed :background unspecified))
  "Removed-line counts.")
(defface t3-shell-box '((t :inherit warning))
  "Permission and question box borders.")
(defface t3-shell-button '((t :inherit (bold link) :underline nil))
  "Inline buttons.")
(defface t3-shell-activity-settled '((t :inherit shadow))
  "Face for the labels of completed activity rows, such as Worked for."
  :group 't3-shell)
(defface t3-shell-error-box '((t :inherit error))
  "Error box borders.")

(defvar-local t3-shell-ui--blocks nil
  "Vector of (KEY TEXT MARKER) for the blocks currently shown.")
(defvar-local t3-shell-ui--folds nil
  "Hash table: fold key -> `open' or `closed' set by the user.")
(defvar-local t3-shell-ui--end nil
  "Marker at the end of the transcript (start of the prompt).")
(defvar-local t3-shell-ui--evil-overlay nil
  "Overlay shielding inline card keys during Evil modal states.")

(defconst t3-shell-ui--card-keys
  '("y" "!" "n" "v" "o" "d" "s" "e" "r")
  "Printable card keys yielded to Evil modal states.
Not the digits: on a question they choose, which is worth more than a count.")

(defun t3-shell-ui--evil-modal-state ()
  "Active Evil modal state symbol that owns bare letters/digits, or nil."
  (and (bound-and-true-p evil-local-mode)
       (memq (bound-and-true-p evil-state) '(normal visual motion operator))
       (bound-and-true-p evil-state)))

(defun t3-shell-ui--evil-state-binding (state vec)
  "Evil STATE's command for key VEC, or nil.
Check active maps in `evil-mode-map-alist' first so major-mode Evil bindings
\(like `:n \"r\"' or `:n \"!\"') and minor-mode Evil maps win, then fall back to
the global state maps (including `evil-motion-state-map' under normal, visual
and operator states, which holds `v', `n' and `e')."
  (or (when (boundp 'evil-mode-map-alist)
        (cl-some (lambda (entry)
                   (when (and (consp entry) (boundp (car entry)) (symbol-value (car entry)))
                     (let* ((map (cdr entry))
                            (binding (and (keymapp map) (lookup-key map vec))))
                       (and binding (not (numberp binding)) binding))))
                 evil-mode-map-alist))
      (let ((maps (pcase state
                    ('normal '(evil-normal-state-map evil-motion-state-map))
                    ('visual '(evil-visual-state-map evil-motion-state-map))
                    ('operator '(evil-operator-state-map evil-motion-state-map))
                    ('motion '(evil-motion-state-map)))))
        (cl-some (lambda (sym)
                   (let* ((map (and (boundp sym) (symbol-value sym)))
                          (binding (and (keymapp map) (lookup-key map vec))))
                     (and binding (not (numberp binding)) binding)))
                 maps))))

(defun t3-shell-ui--evil-shield-map (state)
  "Keymap shielding card keys in Evil STATE while keeping RET and C-c active."
  (let ((map (make-sparse-keymap)))
    (dolist (key t3-shell-ui--card-keys)
      (let ((vec (kbd key)))
        (define-key map vec (or (t3-shell-ui--evil-state-binding state vec) #'ignore))))
    ;; This map hides the card's own; hand a question its digits.
    (dotimes (i 9)
      (let ((key (kbd (number-to-string (1+ i)))))
        (define-key map key
                    `(menu-item "" ignore
                                :filter ,(lambda (_)
                                           (when-let* ((card (get-text-property (point) 'keymap))
                                                       (command (lookup-key card key)))
                                             (and (commandp command) command)))))))
    map))

(defun t3-shell-ui--delete-evil-overlay ()
  "Delete this buffer's Evil card shield.
Also runs from `change-major-mode-hook': the overlay outlives
`kill-all-local-variables', which forgets `t3-shell-ui--evil-overlay', so a
viewport page that becomes a compose page would keep shielding every card key
\(`a', `y', `d', ...) with Evil's normal-state commands while typing in insert
state."
  (when (overlayp t3-shell-ui--evil-overlay)
    (delete-overlay t3-shell-ui--evil-overlay))
  (setq t3-shell-ui--evil-overlay nil)
  (remove-hook 'change-major-mode-hook #'t3-shell-ui--delete-evil-overlay t))

(defun t3-shell-ui-sync-evil-overlay ()
  "Shield inline card keys when Evil is active in a modal state."
  (let ((state (t3-shell-ui--evil-modal-state)))
    (if (not state)
        (t3-shell-ui--delete-evil-overlay)
      (if (overlayp t3-shell-ui--evil-overlay)
          (move-overlay t3-shell-ui--evil-overlay (point-min) (point-max))
        (setq t3-shell-ui--evil-overlay (make-overlay (point-min) (point-max) nil nil t))
        (overlay-put t3-shell-ui--evil-overlay 'priority 100)
        (add-hook 'change-major-mode-hook #'t3-shell-ui--delete-evil-overlay nil t))
      (overlay-put t3-shell-ui--evil-overlay 'keymap (t3-shell-ui--evil-shield-map state)))))

(defvar-keymap t3-shell-ui-fragment-map
  :doc "Keymap on fragment and group headers."
  "RET" #'t3-shell-ui-toggle
  "<mouse-1>" #'t3-shell-ui-toggle)

(defvar t3-shell-ui--fragment-link-map
  (make-composed-keymap t3-shell-markdown-link-map t3-shell-ui-fragment-map)
  "Keymap on a file named in a fragment header.")

(defvar-keymap t3-shell-ui-button-map
  :doc "Keymap on inline buttons."
  "RET" #'t3-shell-ui-press
  "<mouse-1>" #'t3-shell-ui-press)

;;;; Small builders

(defun t3-shell-ui--icon (status)
  (pcase status
    ((or "completed" "idle") (propertize "✓" 'face 't3-shell-ok))
    ((or "running" "pending" "waiting") (propertize "◔" 'face 't3-shell-running))
    ("mixed" (propertize "◐" 'face 'warning))
    ("failed" (propertize "✗" 'face 't3-shell-failed))
    ("cancelled" (propertize "⊘" 'face 't3-shell-dim))
    ("interrupted" (propertize "⏹" 'face 't3-shell-dim))
    ("declined" (propertize "–" 'face 't3-shell-dim))
    (_ (propertize "•" 'face 't3-shell-dim))))

(defun t3-shell-status-glyph (status &optional kind unread)
  "The glyph of a thread whose `t3-shell-row-status' is STATUS.
A blocked KIND `question' shows a question mark; UNREAD marks a finished
thread.  `unlisted' is the switcher's status for a draft."
  (pcase status
    ('working (propertize "◔" 'face 't3-shell-running))
    ('blocked (propertize (if (eq kind 'question) "?" "⚠") 'face 'warning))
    ('failed (propertize "✗" 'face 't3-shell-failed))
    ('limited (propertize "⏸" 'face 't3-shell-failed))
    ('stopped (propertize "⏹" 'face 't3-shell-dim))
    ('background (propertize "◑" 'face 't3-shell-running))
    ('new (propertize "○" 'face 't3-shell-dim))
    ('unlisted (propertize "▫" 'face 't3-shell-dim))
    (_ (propertize (if unread "●" "✓") 'face 't3-shell-ok))))

(defun t3-shell-time (value)
  "VALUE, an ISO 8601 time, as a Lisp time keeping its milliseconds, or nil.
`date-to-time' drops them; it is only the fallback."
  (when-let* (((stringp value)) (decoded (ignore-errors (iso8601-parse value t))))
    ;; Never feed malformed input to the permissive, timezone-dependent fallback.
    (or (ignore-errors (encode-time decoded)) (ignore-errors (date-to-time value)))))

(defun t3-shell-wake-time (row)
  "When snoozed ROW wakes, as a Lisp time.
It is nil without a time, `never' when only a hand wakes it: stock stores that
as the last second of the year 9999."
  (when-let* ((time (t3-shell-time (alist-get 'snoozedUntil row))))
    (if (time-less-p time (t3-shell-time "9999-12-31T23:59:59.000Z")) time 'never)))

(defun t3-shell-age (timestamp &optional now)
  "Compact age of ISO 8601 TIMESTAMP at NOW, such as now, 5m, 3h or 2d, or nil."
  (when-let* ((time (t3-shell-time timestamp)))
    (let ((seconds (max 0 (float-time (time-subtract (or now (current-time)) time)))))
      (cond ((< seconds 60) "now")
            ((< seconds 3600) (format "%dm" (/ seconds 60)))
            ((< seconds 86400) (format "%dh" (/ seconds 3600)))
            (t (format "%dd" (/ seconds 86400)))))))

(defun t3-shell-ui-button(label action &optional help)
  "A clickable [ LABEL ] string that runs ACTION (a command or function)."
  (propertize (concat "[ " label " ]") 'face 't3-shell-button 'mouse-face 'highlight
              'keymap t3-shell-ui-button-map 't3-shell-action action 'help-echo help
              'follow-link t 'rear-nonsticky t))

(defun t3-shell-ui-press (&optional event)
  "Run the action of the button at point or at mouse EVENT."
  (interactive (list last-nonmenu-event))
  (when (mouse-event-p event) (mouse-set-point event))
  (let ((action (get-text-property (point) 't3-shell-action)))
    (unless action (user-error "No button here"))
    (if (commandp action) (call-interactively action) (funcall action))))

(defun t3-shell-ui--first-line (text &optional limit)
  "The first line of TEXT, at most LIMIT columns, with … for what it leaves out."
  (let* ((lines (split-string (string-trim (or text "")) "\n"))
         (line (truncate-string-to-width (car lines) (or limit 100) nil nil "…")))
    (if (and (cdr lines) (not (string-suffix-p "…" line))) (concat line " …") line)))

(defun t3-shell-ui-prefix-lines (text prefix &optional start end)
  "Indent TEXT from START to END by PREFIX for display only; return TEXT.
PREFIX goes before each character's `line-prefix' and `wrap-prefix', so text
that already lays out its own prefixes nests inside.  The characters stay as
they are, so copying the text copies no indentation.  Modifies TEXT."
  (let ((end (or end (length text))))
    (dolist (prop '(line-prefix wrap-prefix))
      (let ((pos (or start 0)))
        (while (< pos end)
          (let ((next (next-single-property-change pos prop text end))
                (old (get-text-property pos prop text)))
            (put-text-property pos next prop (if (stringp old) (concat prefix old) prefix) text)
            (setq pos next)))))
    text))

(defun t3-shell-ui--tail (text)
  (let ((text (or text "")))
    (if (> (length text) t3-shell-tool-output-limit)
        (concat (propertize (format "… %d earlier characters hidden\n" (- (length text) t3-shell-tool-output-limit))
                            'face 't3-shell-dim)
                (substring text (- (length text) t3-shell-tool-output-limit)))
      text)))

(defun t3-shell-ui--output (text)
  "The end of command output TEXT as a terminal leaves it."
  (t3-shell-ui-terminal-text (t3-shell-ui--tail text)))

(defun t3-shell-ui--terminal-links (text)
  "TEXT with the links a program wrote in it (OSC 8) as links.
Links other than web pages and files become plain text."
  (let ((pos 0) (from 0) dest parts)
    (cl-flet ((add (end)
                (let ((part (substring text from end)))
                  (when dest
                    (add-text-properties 0 (length part) (t3-shell-markdown--link-props dest) part))
                  (push part parts))))
      ;; Output that still runs can end inside a link's address.
      (while (string-match "\e\\]8;[^;\a\e]*;\\([^\a\e]*\\)\\(?:\a\\|\e\\\\\\|\\'\\)" text pos)
        (let ((url (match-string 1 text)))
          (add (match-beginning 0))
          (setq pos (match-end 0) from pos
                dest (cond ((string-match-p "\\`\\(?:https?\\|mailto\\):" url) url)
                           ;; It names the machine the command ran on, the thread's own.
                           ((string-match "\\`file://[^/]*\\(/.+\\)" url) (match-string 1 url))))))
      (add nil))
    (apply #'concat (nreverse parts))))

(defun t3-shell-ui-terminal-text (text)
  "Command output TEXT as a terminal leaves it.
Colors become faces, links can be followed, and a rewritten line shows its last
state."
  (when (string-search "\e" text)
    (setq text (let ((ansi-color-context nil)) (ansi-color-apply (t3-shell-ui--terminal-links text))))
    (let ((pos 0))
      (while (< pos (length text))
        (let ((next (next-single-property-change pos 'font-lock-face text (length text))))
          (when-let* ((face (get-text-property pos 'font-lock-face text)))
            (add-face-text-property pos next face nil text)
            (remove-text-properties pos next '(font-lock-face nil) text))
          (setq pos next)))))
  (if (string-search "\r" text)
      ;; A regexp would run out of stack on a long line.
      (with-temp-buffer
        (insert text)
        (goto-char (point-min))
        (while (search-forward "\r" nil t)
          (let ((from (1- (point))))
            (skip-chars-forward "\r")
            (delete-region (if (memq (char-after) '(nil ?\n)) from (pos-bol)) (point))))
        (buffer-string))
    text))

(defvar t3-shell-ui-all-open nil
  "Non-nil while rendering every fragment open, as a transcript search does.
Such renders reuse no cached turn and leave the caches as they were.")

(defun t3-shell-ui--folded-p (key default-closed)
  (and (not t3-shell-ui-all-open)
       (pcase (and t3-shell-ui--folds (gethash key t3-shell-ui--folds))
         ('open nil) ('closed t) (_ default-closed))))

(defun t3-shell-ui--fold-header (key icon label title right default-closed arrow &optional face)
  "Build a clickable header for a fragment or a whole turn.
FACE, when non-nil, replaces the label and title faces."
  (let ((header (concat (propertize arrow 'face 't3-shell-dim)
                         (when icon (concat icon " ")) (propertize label 'face (or face 't3-shell-fragment-label))
                         (if (t3-shell-string title)
                             (concat "  " (propertize title 'face (or face 't3-shell-fragment-title)))
                           "")
                         (if (t3-shell-string right) (concat "  " right) "")
                         ;; The newline belongs to the header, so RET at its end still folds.
                         "\n")))
    (add-text-properties 0 (length header)
                         (list 't3-shell-fold key 't3-shell-fold-default default-closed
                               'keymap t3-shell-ui-fragment-map 'mouse-face 'highlight
                               'help-echo "RET: expand or collapse")
                         header)
    ;; A file named in the title opens; the rest of the row folds.
    (when-let* ((start (text-property-not-all 0 (length header) 't3-shell-link nil header)))
      (add-text-properties
       start (next-single-property-change start 't3-shell-link header)
       (list 'keymap t3-shell-ui--fragment-link-map 'mouse-face '(highlight)
             'help-echo "RET: open this file"
             'face (list '(:underline t) (get-text-property start 'face header)))
       header))
    header))

(defun t3-shell-ui-fragment (key icon label title right body &optional default-closed face)
  "A foldable fragment string.
KEY identifies its fold state; ICON, LABEL and TITLE build the header,
RIGHT is a right-hand annotation and BODY the expandable text, indented
by display prefixes.  FACE, when non-nil, replaces the header's faces."
  (let* ((has-body (and body (not (string-empty-p body))))
         (closed (and has-body (t3-shell-ui--folded-p key default-closed)))
         (arrow (cond ((not has-body) "  ") (closed "▶ ") (t "▼ ")))
         (header (t3-shell-ui--fold-header key icon label title right default-closed arrow face)))
    (concat header
            (if (or closed (not has-body)) ""
              (let* ((end (length body))
                     ;; Keep the final child header or output's newline properties.
                     (text (if (string-suffix-p "\n" body)
                               (progn
                                 (while (and (> end 1) (= (aref body (- end 2)) ?\n))
                                   (cl-decf end))
                                 (substring body 0 end))
                             (concat body "\n")))
                     (pos 0))
                (t3-shell-ui-prefix-lines text "    ")
                ;; Nested output keeps its own fold target and item boundary.
                (while (< pos (length text))
                  (let ((next (next-single-property-change pos 't3-shell-fold-body text (length text))))
                    (unless (get-text-property pos 't3-shell-fold-body text)
                      (put-text-property pos next 't3-shell-fold-body key text))
                    (setq pos next)))
                text)))))

;;;; Long prompts, plans and replaced updates

(defconst t3-shell-ui--long-lines 16
  "A prompt of this many lines, or paragraphs that fill as many, is folded.
About what stock measures: twice the part that stays in view.")

(defun t3-shell-ui--long-cut (text)
  "Where to cut TEXT when it is long: after about half of the least long text."
  (let ((pos 0) (lines 0) cut)
    (while (and pos (< pos (length text)))
      (let* ((end (or (string-search "\n" text pos) (length text)))
             (rows (max 1 (ceiling (- end pos) 80)))
             (room (- (/ t3-shell-ui--long-lines 2) lines)))
        (when (and (not cut) (>= rows room))
          (setq cut (if (= rows room) end
                      ;; Within a paragraph, cut after a word.
                      (let ((at (min end (+ pos (* room 80)))))
                        (1+ (or (cl-position-if (lambda (c) (memq c '(?\s ?\n))) text :start pos :end at :from-end t)
                                (1- at)))))))
        (setq lines (+ lines rows) pos (1+ end))))
    (and (>= lines t3-shell-ui--long-lines) cut)))

(defun t3-shell-ui--fold-text (key text pad more)
  "TEXT, a long part's start or all of it, with the row that folds it as KEY.
PAD indents the row, and MORE says what opening it shows."
  (let* ((closed (t3-shell-ui--folded-p key t))
         (row (concat (propertize pad 'face 't3-shell-dim)
                      (t3-shell-ui--fold-header key nil (if closed more "Show less") nil nil t (if closed "▶ " "▼ ")
                                                't3-shell-dim))))
    (t3-shell-markdown-note (list 'fold key t closed))
    ;; Search, and the toggle command in the text, find its fold.
    (concat (propertize text 't3-shell-fold-text key)
            (propertize row 't3-shell-fold key 't3-shell-fold-default t 't3-shell-fold-row t))))

(defun t3-shell-ui--fold-at-point ()
  "The key of the fold at point, on its row or in its text.
Move to the start of a row that ends a cut text: its next line comes there."
  (when (get-text-property (point) 't3-shell-fold-row) (goto-char (line-beginning-position)))
  (or (get-text-property (point) 't3-shell-fold)
      (get-text-property (point) 't3-shell-fold-body)
      (get-text-property (point) 't3-shell-fold-text)))

(defun t3-shell-ui-open-long (id)
  "Unfold the long prompt, plan or replaced update ID, as a jump to it does.
Return non-nil when it was folded."
  (let ((folded nil))
    (dolist (key (list (concat "prompt:" id) (concat "plan:" id) (concat "i:" id)))
      (when (and (t3-shell-ui--fold-pos key) (t3-shell-ui--folded-p key t))
        (puthash key 'open t3-shell-ui--folds)
        (setq folded t)))
    folded))

(defun t3-shell-ui--plan-long-p (markdown)
  "Non-nil when stock folds a proposed plan of MARKDOWN."
  (or (> (length markdown) 900) (> (length (split-string markdown "\n")) 20)))

(defun t3-shell-ui--plan-start (markdown)
  "The first ten lines with text of MARKDOWN, as stock's folded plan."
  (let ((shown 0))
    (string-trim-right
     (mapconcat #'identity
                (cl-loop for line in (split-string markdown "\n")
                         while (or (string-blank-p line) (<= (cl-incf shown) 10))
                         collect line)
                "\n"))))

(defcustom t3-shell-ui-fold-background-updates nil
  "Whether a newer reply folds the short background update before it.
Those are replies to a finished subagent or a watched pull request.  Answers to
your messages and longer updates stay open.  Stock's Labs setting \"Fold
background updates\"."
  :type 'boolean
  :group 't3-shell)

(defun t3-shell-ui--wake-p (item)
  "Non-nil when notification ITEM made the agent go on by itself."
  (pcase (t3-shell-get item 'source 'kind)
    ("monitor" t)
    ((or "subagent" "delegated_task") (not (member (alist-get 'outcome item) '("updated" "unknown"))))))

(defun t3-shell-ui--replaced-updates (rows runs-by-id)
  "Ids of the brief background updates in turn ROWS that a later reply replaced.
RUNS-BY-ID maps run ids to runs.  This is stock's
`selectSupersededTurnFoldUpdateIds': the first answer never counts, and a run
replaces nothing before it ends."
  (let (replaced answered in-wake replied run-updates earlier last-run)
    (cl-flet ((end-run ()
                (when replied
                  (setq replaced (append earlier replaced) earlier run-updates run-updates nil replied nil))))
      (dolist (row rows)
        (let* ((item (alist-get 'item row)) (text (string-trim (or (alist-get 'text item) ""))))
          (pcase (alist-get 'type item)
            ("notification" (when (t3-shell-ui--wake-p item) (end-run) (setq in-wake answered)))
            ("user_input_request" (setq answered nil in-wake nil replied nil run-updates nil earlier nil))
            ((and "assistant_message"
                  (guard (not (or (string-empty-p text) (equal (alist-get 'phase item) "commentary")
                                  (equal (alist-get 'delivery item) "async")))))
             (setq answered t replied t last-run (alist-get 'runId item))
             (when (and in-wake (< (length text) 400) (not (string-match-p "!\\[[^]]*\\]" text)))
               (push (alist-get 'id item) run-updates))))))
      (when (or (null last-run)
                (not (member (alist-get 'status (gethash last-run runs-by-id)) '("preparing" "queued" "starting" "running" "waiting"))))
        (end-run)))
    replaced))

;;;; Tool items

(defun t3-shell-ui--settled-face (status)
  "`t3-shell-activity-settled' when STATUS is finished without failing."
  (and (member status '("completed" "idle" "cancelled" "interrupted" "declined")) 't3-shell-activity-settled))

(defun t3-shell-ui--tool-status (item)
  "How tool ITEM ended, which its status alone does not always say.
A command that ran to its end may have failed: its exit code decides, else what
T3 read in its output.  One you did not allow is declined, not stopped."
  (let ((status (alist-get 'status item)) (exit (alist-get 'exitCode item)))
    (cond ((and (equal status "completed") (equal "command_execution" (alist-get 'type item))
                (if (integerp exit) (not (zerop exit)) (t3-shell-truthy (alist-get 'outputIndicatesFailure item))))
           "failed")
          ((and (member status '("cancelled" "interrupted")) (equal "declined" (alist-get 'toolNonExecutionKind item)))
           "declined")
          (t status))))

(defconst t3-shell-ui--tool-types
  '("command_execution" "file_change" "file_search" "web_search" "dynamic_tool" "subagent" "reasoning"))

(defun t3-shell-ui--tool-image-p (block)
  "Non-nil when T3 serves output BLOCK as an image (stock's readToolOutputImage)."
  (and (consp block) (consp (car block)) (equal "image" (alist-get 'type block))
       (let ((source (alist-get 'source block)))
         (and (or (null source) (equal "base64" (alist-get 'type source)))
              (member (or (alist-get 'media_type source) (alist-get 'mimeType block))
                      '("image/png" "image/jpeg" "image/gif" "image/webp"))))))

(defun t3-shell-ui--tool-text (value images)
  "The text of a tool's output VALUE, or nil when it holds more than text.
Providers wrap it in content blocks; this is stock's textFromBlocks.  IMAGES
maps the blocks T3 serves as images to the text that stands for them."
  (cond
   ((stringp value) value)
   ((vectorp value) (t3-shell-ui--tool-text (append value nil) images))
   ((and (consp value) (consp (car value)) (symbolp (caar value)))
    (let ((type (alist-get 'type value)) (content (alist-get 'content value)))
      (cond
       ((equal type "text") (let ((text (alist-get 'text value))) (and (stringp text) text)))
       ((equal type "content") (and content (t3-shell-ui--tool-text content images)))
       ((equal type "image") (or (alist-get value images) "[image]"))
       ((equal type "resource_link") (alist-get 'uri value))
       ((and content (null (seq-remove (lambda (cell) (memq (car cell) '(content isError is_error _meta structuredContent)))
                                       value)))
        (t3-shell-ui--tool-text content images)))))
   ((consp value)
    (let ((parts (mapcar (lambda (part) (t3-shell-ui--tool-text part images)) value)))
      (and (not (memq nil parts)) (string-join (remove "" parts) "\n"))))))

(defun t3-shell-ui--tool-input (item)
  "The input of tool ITEM as a line of JSON, or nothing."
  (let ((text (t3-shell-ui--json-preview (alist-get 'input item))))
    (if (member text '("" "{}")) "" (concat (propertize text 'face 't3-shell-dim) "\n"))))

(defun t3-shell-ui--tool-result (item)
  "The output of tool ITEM: its text and its images, or else its JSON."
  (let* ((output (alist-get 'output item))
         (blocks (or (and (consp output) (consp (car output)) (symbolp (caar output)) (alist-get 'content output))
                     output))
         (images (and (sequencep blocks) (not (stringp blocks))
                      (seq-take (seq-filter #'t3-shell-ui--tool-image-p (append blocks nil)) 8))))
    (t3-shell-ui--output
     (or (t3-shell-ui--tool-text
          output
          (seq-map-indexed
           (lambda (block index)
             (let ((label (format "[image %d]" (1+ index)))
                   ;; Of an image that the agent read from a file, T3 keeps only the path.
                   (path (t3-shell-string (alist-get 'viewedImagePath item))))
               (cons block (propertize label 'face 't3-shell-dim
                                       't3-shell-figure
                                       (if path (list 'image (url-hexify-string path (cons ?/ url-unreserved-chars)) label)
                                         (list 'attachment (list (alist-get 'threadId item) (alist-get 'id item) index)
                                               label))))))
           images))
         (t3-shell-ui--json-preview output)))))

(defun t3-shell-ui--json-preview (value)
  (cond ((stringp value) value)
        ((null value) "")
        (t (let ((text (condition-case nil (t3-shell-json-text (t3-shell-json-ready value))
                         (error (format "%S" value)))))
             (if (> (length text) 2000) (concat (substring text 0 2000) "…") text)))))

(defvar t3-shell-ui--checkout nil
  "The checkout of the thread being rendered, as its host names it, or nil.
It ends in a slash.")

(defun t3-shell-ui--session-checkout (session)
  "The value of `t3-shell-ui--checkout' for SESSION."
  (when-let* ((session)
              (dir (or (t3-shell-string (alist-get 'worktreePath (t3-shell-session-thread session)))
                       (t3-shell-string (alist-get 'workspaceRoot (t3-shell-project (t3-shell-session-env session)
                                                                                    (t3-shell-session-project-id session))))))
              ((string-match-p "[^/]" dir)))
    (concat (string-remove-suffix "/" dir) "/")))

(defun t3-shell-ui--in-checkout (text)
  "TEXT with the paths of files in the checkout relative to it."
  (if t3-shell-ui--checkout (string-replace t3-shell-ui--checkout "" text) text))

(defun t3-shell-ui--file-link (path &optional line)
  "PATH, a file of the thread, as a link that opens it, at LINE if given.
A file in the checkout shows its path in there."
  (let ((dest (concat (replace-regexp-in-string
                       ;; A link's path is percent-decoded, and may end in a position.
                       "[%#]\\|:[0-9]+" (lambda (text) (format "%%%02X%s" (aref text 0) (substring text 1))) path t t)
                      (if line (format ":%d" line) ""))))
    (propertize (t3-shell-ui--in-checkout path)
                'face 't3-shell-markdown-link 't3-shell-link dest 'mouse-face 'highlight 'follow-link t
                'keymap t3-shell-markdown-link-map 'help-echo (format "Open %s" path))))

(defun t3-shell-ui--patch-link (path)
  "PATH on a changed-files card, as a link to its part of the turn's diff."
  (propertize path 'face 't3-shell-markdown-link 'mouse-face 'highlight 'follow-link t
              'keymap t3-shell-ui-button-map 'help-echo (format "Show the changes in %s" path)
              't3-shell-action (lambda () (t3-shell-checkpoint-patch nil nil path))))

;;;; Tool results on demand

;; T3 streams tool items without their output or diff and says so (`outputOmitted'; for an
;; edit it does not say).  As stock's inspector does, ask for them once somebody opens the item.

(defvar t3-shell-ui--wanted-details nil
  "Rows whose results an open fragment of the render in progress lacks.")

(defun t3-shell-ui--detail-omitted-p (item)
  "Non-nil when T3 has more of tool ITEM than it streamed."
  (pcase (alist-get 'type item)
    ("command_execution" (t3-shell-truthy (alist-get 'outputOmitted item)))
    ("dynamic_tool" (or (t3-shell-truthy (alist-get 'outputOmitted item))
                        (let ((input (alist-get 'input item)))
                          (and (consp input) (stringp (alist-get 'summary input))
                               (t3-shell-truthy (alist-get 'truncated input))))))
    ("file_change" (not (or (alist-get 'diffStr item) (alist-get 'oldStr item) (alist-get 'newStr item))))))

(defun t3-shell-ui--detail-revision (item)
  "What tells one version of ITEM's results from the next.
A running tool's are asked for once, since each of its updates is a new version;
\\[t3-shell-command-output] follows a command."
  (if (and (member (alist-get 'status item) '("running" "pending" "waiting"))
           (not (equal (alist-get 'type item) "file_change")))
      "live"
    (or (alist-get 'updatedAt item) "")))

(defun t3-shell-ui--detail (session item)
  "What SESSION knows of ITEM's results, as (STATE ITEM).
STATE is `loaded', `loading', `failed' or nil, and ITEM what T3 last sent; the
results of an earlier version stay until the new ones arrive.  A failure or a
lost reply counts until the server reconnects."
  (pcase (cdr (assoc (alist-get 'id item) (t3-shell-session-details session)))
    (`(,revision ,generation ,state ,full)
     (list (and (equal revision (t3-shell-ui--detail-revision item))
                (or (eq state 'loaded)
                    (eql generation (t3-shell-env-connect-generation (t3-shell-session-env session))))
                state)
           full))))

(defun t3-shell-ui--set-detail (session item state full)
  "Record STATE and FULL for ITEM of SESSION.
The list is new each time, for the caches to compare."
  (let ((id (alist-get 'id item)))
    (setf (t3-shell-session-details session)
          (cons (list id (t3-shell-ui--detail-revision item)
                      (t3-shell-env-connect-generation (t3-shell-session-env session)) state full)
                (assoc-delete-all id (copy-sequence (t3-shell-session-details session)))))))

(defun t3-shell-ui-load-detail (session row)
  "Ask T3 for the full item of SESSION's ROW, unless it is known or on its way.
Subscribers hear \"item-detail\" when it arrives."
  (let* ((item (alist-get 'item row))
         (known (t3-shell-ui--detail session item)))
    (when (and (null (car known)) (t3-shell-env-ready-p (t3-shell-session-env session)))
      (t3-shell-ui--set-detail session item 'loading (cadr known))
      (t3-shell-request
       (t3-shell-session-env session) "turn-item"
       `((threadId . ,(or (alist-get 'sourceThreadId row) (t3-shell-session-thread-id session)))
         (openThreadId . ,(t3-shell-session-thread-id session))
         (itemId . ,(or (alist-get 'sourceItemId row) (alist-get 'id item))))
       (lambda (result failure)
         (t3-shell-ui--set-detail session item (if failure 'failed 'loaded)
                                  (if failure (cadr known) (alist-get 'item result)))
         (t3-shell--emit "item-detail" session))))))

(defun t3-shell-ui-forget-failed-detail (session key)
  "Let the fragment KEY of SESSION, just opened, ask again for its results.
Only results that failed to load are asked for again."
  (when (and session (string-prefix-p "i:" key))
    (let ((entry (assoc (substring key 2) (t3-shell-session-details session))))
      (when (eq 'failed (nth 3 entry))
        (setf (t3-shell-session-details session) (remq entry (t3-shell-session-details session)))))))

(defun t3-shell-ui--with-detail (session item)
  "ITEM with the results T3 sent SESSION on demand, and a note in their place.
Return (ITEM NOTE)."
  (if (not (and session (t3-shell-ui--detail-omitted-p item))) (list item nil)
    (pcase-let* ((`(,state ,full) (t3-shell-ui--detail session item))
                 (parts (seq-filter (lambda (cell) (memq (car cell) '(input output diffStr oldStr newStr))) full))
                 (edit (equal (alist-get 'type item) "file_change"))
                 (omits-output (t3-shell-truthy (alist-get 'outputOmitted item)))
                 (complete (cond (edit (or (assq 'diffStr parts) (assq 'oldStr parts) (assq 'newStr parts)))
                                 (omits-output (assq 'output parts))
                                 (t (assq 'input parts)))))
      ;; What T3 streams of a tool's output is a summary for programs.
      (list (append parts (and omits-output (not complete) '((output))) item)
            (cond
             ((or complete t3-shell-ui-all-open) nil)
             (t (propertize (concat (pcase state
                                      ('failed (if edit "Could not load the change; close and open this to try again"
                                                 "Could not load the output; close and open this to try again"))
                                      ('loaded (if edit "The agent reported no diff for this change"
                                                 "The output is no longer available"))
                                      (_ (if edit "Loading the change…" "Loading the output…")))
                                    "\n")
                            'face (if (eq state 'failed) 'warning 't3-shell-dim))))))))

(defun t3-shell-ui--diff (item)
  (let ((diff (or (alist-get 'diffStr item)
                  (let ((old (alist-get 'oldStr item)) (new (alist-get 'newStr item)))
                    (when (or old new)
                      (concat (mapconcat (lambda (l) (concat "-" l)) (split-string (or old "") "\n") "\n") "\n"
                              (mapconcat (lambda (l) (concat "+" l)) (split-string (or new "") "\n") "\n")))))))
    (when diff
      (when t3-shell-ui--checkout
        ;; Only a file's headers name its path.
        (setq diff (replace-regexp-in-string
                    (concat "^--- " (regexp-quote t3-shell-ui--checkout) "\\(.*\n[+][+][+] \\)" (regexp-quote t3-shell-ui--checkout))
                    "--- \\1" diff t)))
      (t3-shell-markdown-fontify (t3-shell-ui--tail diff) "diff"))))

(defun t3-shell-ui--counts (item)
  (let ((add (alist-get 'additions item)) (del (alist-get 'deletions item)))
    (when (or add del)
      (concat (propertize (format "+%d" (or add 0)) 'face 't3-shell-added) " "
              (propertize (format "-%d" (or del 0)) 'face 't3-shell-removed)))))

(defvar t3-shell-ui-t3-tool-labels nil
  "Stock's names for T3's own MCP tools, from the helper.
An alist TOOL -> [action running completed detail].")

(defun t3-shell-ui--t3-tool (name)
  "The T3 MCP tool NAME stands for, or nil (stock parseT3McpToolName)."
  (when (stringp name)
    (let* ((case-fold-search t)
           (label (string-trim (replace-regexp-in-string "[ \t\n]+complete\\(?:d\\)?[ \t\n]*\\'" "" name)))
           (known (lambda (tool) (and tool (assoc-string tool t3-shell-ui-t3-tool-labels) tool))))
      (cond
       ((string-match "\\`mcp__\\(.+?\\)__\\(.+\\)\\'" label)
        (and (member (downcase (match-string 1 label)) '("t3-code" "t3_code" "t3code" "t3-code-direct" "t3_code_direct"))
             (funcall known (match-string 2 label))))
       ((string-match "\\`\\(?:t3[-_]code[-_]direct\\|t3-code\\|t3_code\\|t3code\\)\\(?:[.:/]\\|[ \t]*·[ \t]*\\)\\(.+\\)\\'" label)
        (funcall known (match-string 1 label)))
       ((string-match "\\`\\(?:mcp[-_]\\{1,2\\}\\)?t3[-_ ]?code\\(?:__\\|[-_.:/ ]\\)\\(.+\\)\\'" label)
        (funcall known (match-string 1 label)))
       (t (funcall known label))))))

(defun t3-shell-ui--t3-tool-sentence (tool status)
  "Stock's work-log sentence for T3 TOOL in STATUS, e.g. \"Asking for a secret\"."
  (let* ((labels (append (cdr (assoc-string tool t3-shell-ui-t3-tool-labels)) nil))
         (action (nth 0 labels)) (running (nth 1 labels)) (completed (nth 2 labels)) (detail (nth 3 labels)))
    (when (and action running completed detail)
      (concat (pcase status
                ("completed" completed)
                ("failed" (concat "Failed to " (downcase action)))
                ("declined" (concat "Declined to " (downcase action)))
                ((or "stopped" "cancelled" "interrupted") (concat "Stopped " (downcase running)))
                (_ running))
              " " detail))))

(defun t3-shell-ui--subagent-title (title)
  "Stock's display TITLE for a subagent.
No \"Subagent:\" prefix, and a /root/ path as its name."
  (when title
    (let* ((case-fold-search t)
           (title (replace-regexp-in-string "\\`Subagent:[ \t]*" "" title t)))
      (if (string-match "\\`/root/\\(?:[^/]+/\\)*\\([^/]+\\)/?\\'" title)
          (let ((name (string-trim (replace-regexp-in-string "[_ \t]+" " " (match-string 1 title)))))
            (if (string-empty-p name) title (upcase-initials name)))
        title))))

(defun t3-shell-ui--subagent-detail (detail)
  "Stock's one-line card DETAIL for a subagent, or nil."
  (when (and (stringp detail) (not (let ((case-fold-search t)) (string-match-p "\\`Child task ended with status\\b" detail))))
    (let ((text (thread-last detail
                             (replace-regexp-in-string "!?\\[\\([^]]+\\)\\]([^)]*)" "\\1")
                             (replace-regexp-in-string "`" "")
                             (replace-regexp-in-string "^[ \t]*[-*][ \t]+" "")
                             (replace-regexp-in-string "[ \t\n\r]+" " ")
                             string-trim)))
      (unless (string-empty-p text) text))))

(defun t3-shell-ui--shell-word (text start)
  "The shell word of TEXT from START to its end, without quotes, or nil.
Nil when a quote does not close, or when TEXT goes on after the word."
  (let ((pos start) (end (length text)) (parts nil))
    (while (and pos (< pos end))
      (pcase (aref text pos)
        (?' (let ((close (string-search "'" text (1+ pos))))
              (when close (push (substring text (1+ pos) close) parts))
              (setq pos (and close (1+ close)))))
        (?\" (cl-incf pos)
             (let (closed next)
               (while (and (not closed) (setq next (string-match-p "[\"\\]" text pos)))
                 (push (substring text pos next) parts)
                 (if (eq ?\" (aref text next)) (setq closed t pos (1+ next))
                   (let ((char (and (< (1+ next) end) (aref text (1+ next)))))
                     (push (pcase char
                             ('nil "") (?\n "")
                             ((or ?\" ?\\ ?$ ?`) (string char))
                             (_ (string ?\\ char)))
                           parts)
                     (setq pos (min end (+ 2 next))))))
               (unless closed (setq pos nil))))
        (?\\ (if (< (1+ pos) end) (push (string (aref text (1+ pos))) parts))
             (setq pos (and (< (1+ pos) end) (+ 2 pos))))
        ((or ?\s ?\t ?\n ?\; ?& ?| ?< ?> ?\( ?\) ?$ ?`) (setq pos nil))
        (_ (let ((next (or (string-match-p "[] \t\n'\"\\;&|<>()$`]" text pos) end)))
             (setq next (max next (1+ pos)))
             (push (substring text pos next) parts) (setq pos next)))))
    (and pos (apply #'concat (nreverse parts)))))

(defun t3-shell-ui-command-text (command)
  "COMMAND as a person would type it: without the shell that Codex wraps it in.
Stock's commandDisplayText.  A request that waits for an answer shows the
command as it was sent instead."
  (let* ((text (string-trim (or command "")))
         ;; The shell and its options are short; a script can be huge.
         (start (substring text 0 (min 1000 (length text)))))
    (or (and (let ((case-fold-search nil))
               (string-match "\\`\\(?:[^ \t\n'\"\\]*/\\)?\\(?:ba\\|z\\|fi\\|da\\|k\\)?sh\\(?: +-[eilux]+\\)* +-[eilux]*c +" start))
             (t3-shell-string (string-trim (or (t3-shell-ui--shell-word text (match-end 0)) ""))))
        text)))

(defun t3-shell-ui-tool-label (item)
  "Return (LABEL TITLE RIGHT BODY) describing tool ITEM."
  (let ((type (alist-get 'type item))
        (title (t3-shell-string (alist-get 'title item))))
    (pcase type
      ("command_execution"
       (let ((exit (alist-get 'exitCode item)) (command (t3-shell-ui-command-text (alist-get 'input item))))
         (list "Command" (t3-shell-ui--first-line command)
               (and (integerp exit) (propertize (format "exit %d" exit) 'face
                                                (if (zerop exit) 't3-shell-dim 't3-shell-failed)))
               (concat (propertize (concat "$ " command "\n") 'face 't3-shell-dim)
                       (t3-shell-ui--output (alist-get 'output item))))))
      ("file_change"
       (list "Edit"
             (when-let* ((file (t3-shell-string (alist-get 'fileName item))))
               (let ((diff (alist-get 'diffStr item)))
                 (t3-shell-ui--file-link file (and (stringp diff)
                                                   (string-match "^@@ -[0-9,]+ \\+\\([0-9]+\\)" diff)
                                                   (string-to-number (match-string 1 diff))))))
             (t3-shell-ui--counts item) (t3-shell-ui--diff item)))
      ("file_search"
       (list "Search" (or (alist-get 'pattern item) title)
             (when-let* ((results (alist-get 'results item))) (propertize (format "%d results" (length results)) 'face 't3-shell-dim))
             (mapconcat (lambda (result)
                          (let ((path (or (alist-get 'path result) (alist-get 'file result) ""))
                                (line (alist-get 'line result)))
                            (concat (t3-shell-ui--file-link path line)
                                    (if line (propertize (format ":%d" line) 'face 't3-shell-dim) "")
                                    (if-let* ((preview (alist-get 'preview result))) (concat "  " (propertize (string-trim preview) 'face 't3-shell-dim)) "")
                                    "\n")))
                        (alist-get 'results item) "")))
      ("web_search"
       (list "Web search" (string-join (alist-get 'patterns item) ", ") nil
             (mapconcat (lambda (result)
                          (concat (or (alist-get 'title result) "") "\n  "
                                  (if-let* ((url (alist-get 'url result))) (t3-shell-markdown-inline url) "") "\n"))
                        (alist-get 'results item) "")))
      ("subagent"
       (list "Agent" (or (t3-shell-ui--subagent-title title) (t3-shell-ui--first-line (alist-get 'prompt item) 80))
             (when-let* ((detail (t3-shell-ui--subagent-detail
                                  (if (member (alist-get 'status item) '("completed" "failed" "cancelled"))
                                      (or (t3-shell-string (alist-get 'result item)) (alist-get 'progress item))
                                    (or (t3-shell-string (alist-get 'progress item)) (alist-get 'result item))))))
               (propertize (truncate-string-to-width detail 60 nil nil "…") 'face 't3-shell-dim))
             (concat (t3-shell-markdown-render (or (alist-get 'prompt item) ""))
                     (when-let* ((progress (t3-shell-string (alist-get 'progress item))))
                       (concat "\n" (propertize progress 'face 't3-shell-dim) "\n"))
                     (when-let* ((result (t3-shell-string (alist-get 'result item))))
                       (concat "\n" (t3-shell-markdown-render result)))
                     ;; Stock lists subagent threads only under their parent; open one from here.
                     (when-let* ((child (t3-shell-string (alist-get 'childThreadId item))))
                       (concat "\n" (t3-shell-ui-button "Open agent thread" (lambda () (t3-shell-open-child-thread child))) "\n")))))
      ("reasoning"
       (list "Thinking" nil nil (propertize (or (alist-get 'text item) "") 'face 't3-shell-thinking)))
      ((guard (t3-shell-ui--t3-tool (alist-get 'toolName item)))
       (list "T3" (t3-shell-ui--t3-tool-sentence (t3-shell-ui--t3-tool (alist-get 'toolName item)) (t3-shell-ui--tool-status item)) nil
             (concat (t3-shell-ui--tool-input item) (t3-shell-ui--tool-result item))))
      (_
       (list (t3-shell-ui--in-checkout (or title (alist-get 'toolName item) "Tool"))
             (let* ((input (alist-get 'input item))
                    ;; It may be of any type, and T3 sends a very long one as a cut string.
                    (detail (if (consp input)
                                (seq-some (lambda (key) (alist-get key input))
                                          '(command file_path path pattern url description))
                              input)))
               ;; T3 titles some tools with it already: "Read a.el".
               (unless (and title (stringp detail) (string-search detail title))
                 (t3-shell-ui--first-line (and (stringp detail) (t3-shell-ui--in-checkout detail)) 80)))
             nil
             (concat (t3-shell-ui--tool-input item) (t3-shell-ui--tool-result item)))))))

(defun t3-shell-ui-activity-summary (items)
  "Summarize tool ITEMS as agent-shell does: \"Ran 2 commands, edited a file\"."
  (let ((counts '()))
    (dolist (item items)
      (let ((kind (pcase (alist-get 'type item)
                    ("command_execution" 'command) ("file_change" 'edit) ("file_search" 'search)
                    ("web_search" 'web) ("subagent" 'agent) ("reasoning" 'thought)
                    (_ (let ((name (downcase (or (alist-get 'toolName item) (alist-get 'title item) ""))))
                         (cond ((or (string-prefix-p "t3_" name) (t3-shell-ui--t3-tool name)) 'tool)
                               ((string-match-p "\\(?:\\`\\|[^a-z]\\)\\(?:read\\|view\\)\\(?:file\\)?\\(?:[^a-z]\\|\\'\\)" name) 'read)
                               ((string-match-p "todo" name) 'todo)
                               (t 'tool)))))))
        (setf (alist-get kind counts) (1+ (alist-get kind counts 0)))))
    (let ((parts (delq nil
                       (mapcar (lambda (spec)
                                 (pcase-let ((`(,kind ,verb ,one ,many) spec))
                                   (when-let* ((n (alist-get kind counts)))
                                     (format "%s %s" verb (if (= n 1) one (format "%d %s" n many))))))
                               '((command "ran" "a command" "commands") (edit "edited" "a file" "files")
                                 (read "read" "a file" "files") (search "searched" "once" "times")
                                 (web "searched the web" "once" "times") (agent "ran" "an agent" "agents")
                                 (todo "updated" "the plan" "plans") (tool "used" "a tool" "tools")
                                 (thought "thought" "once" "times"))))))
      (if parts (concat (capitalize (substring (car parts) 0 1)) (substring (string-join parts ", ") 1)) "Worked"))))

;;;; Requests

(defun t3-shell-ui--pending-request (projection request-id)
  (seq-find (lambda (request) (and (equal (alist-get 'id request) request-id)
                                   (equal (alist-get 'status request) "pending")))
            (alist-get 'runtimeRequests projection)))

(defun t3-shell-ui--indent (line)
  "LINE indented by two columns, where it also continues if it wraps."
  (let ((line (concat "  " line)))
    (unless (text-property-not-all 0 (length line) 'wrap-prefix nil line)
      (put-text-property 0 (length line) 'wrap-prefix "  " line))
    line))

(defun t3-shell-ui--box (title lines &optional face)
  "A rounded box with TITLE over LINES.
Its border is no wider than the window, so only long LINES wrap."
  (t3-shell-markdown-note (list 'width (t3-shell-ui--table-width)))
  (let* ((face (or face 't3-shell-box))
         (width (max 40 (+ 6 (string-width title))
                     (apply #'max 0 (mapcar (lambda (l) (+ 4 (string-width l))) lines))))
         (width (min width (max (+ 6 (string-width title)) (1- (or (t3-shell-ui--table-width) (1+ width))))))
         ;; A graphical frame can draw a glyph such as ⚠ wider than its columns.
         (columns (if (display-graphic-p) (ceiling (string-pixel-width title) (frame-char-width)) (string-width title)))
         (dashes (max 0 (- width columns 4)))
         (top (concat "╭─ " title " " (make-string dashes ?─) "╮"))
         (bottom (concat "╰" (make-string (+ columns dashes 3) ?─) "╯")))
    (concat (propertize top 'face face) "\n"
            (mapconcat (lambda (line) (concat (t3-shell-ui--indent line) "\n")) lines "")
            (propertize bottom 'face face) "\n")))

(defun t3-shell-ui--button-lines (buttons)
  "BUTTONS on as few lines of a box as fit the window, none of them broken."
  (let ((room (- (or (t3-shell-ui--table-width) most-positive-fixnum) 2)) lines)
    (dolist (button buttons)
      (if (and lines (<= (+ (string-width (car lines)) 1 (string-width button)) room))
          (setcar lines (concat (car lines) " " button))
        (push button lines)))
    (nreverse lines)))

;; Only keys the buttons name: a card can appear while the user types a prompt.
(defconst t3-shell-ui--decision-keys
  '(("accept" "y") ("acceptForSession" "!") ("acceptAlways" "!")
    ("decline" "n" "C-c C-c") ("cancel" "C-c C-k")))

(defun t3-shell-ui--decision-keys (decision options)
  "The keys that answer DECISION on a card with OPTIONS, the shown one first.
A lasting permission keeps off the key that says this session beside it."
  (if (and (equal decision "acceptAlways") (assoc "acceptForSession" options))
      '("+")
    (cdr (assoc decision t3-shell-ui--decision-keys))))

(defconst t3-shell-ui--undrawn
  (concat "[\0-\x08\x0B-\x1F\x7F\u0080-\u009F\u00AD\u034F\u061C\u115F\u1160\u17B4\u17B5\u180B-\u180F"
          "\u200B-\u200F\u2028-\u202E\u2060-\u206F\u3164\uFE00-\uFE0F\uFEFF\uFFA0\uFFF0-\uFFFB"
          "\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0000-\U000E0FFF]")
  "Characters that draw as nothing or a blank box, or turn the text beside them.")

(defun t3-shell-ui--in-emoji-p (text at)
  "Whether the undrawn character of TEXT at AT only holds an emoji together."
  (let* ((before (and (> at 0) (aref text (1- at))))
         (after (and (< (1+ at) (length text)) (aref text (1+ at))))
         (picture (lambda (char) (and char (or (>= char #x1F000) (<= #x2190 char #x2BFF))))))
    (pcase (aref text at)
      (#x200D (and (or (funcall picture before) (eql before #xFE0F)) (funcall picture after)))
      ((or #xFE0E #xFE0F) (or (funcall picture before) (eql after #x20E3))))))

(defun t3-shell-ui--name-undrawn (text)
  "TEXT with each character a screen would not draw replaced by its name.
Those inside an emoji stay.  This follows stock's ApprovalText."
  (let ((start 0) parts)
    (while-let ((at (string-match t3-shell-ui--undrawn text start)))
      (push (substring text start at) parts)
      (push (if (t3-shell-ui--in-emoji-p text at) (substring text at (1+ at))
              (propertize (format "<%s>" (or (cdr (assq (aref text at) '((?\r . "\\r") (?\b . "\\b") (?\e . "\\e"))))
                                             (format "U+%04X" (aref text at))))
                          'face 'warning))
            parts)
      (setq start (1+ at)))
    (if parts (apply #'concat (nreverse (cons (substring text start) parts))) text)))

(defun t3-shell-ui--json-lines (value)
  "The lines that show the JSON VALUE, with its text as it is and not escaped."
  (pcase value
    ('nil '("{}")) ("" '("\"\"")) (:null '("null")) (:false '("false")) ('t '("true"))
    ((pred stringp) (split-string value "\n"))
    ((pred consp) (mapcan #'t3-shell-ui--json-entry value))
    ('[] '("[]"))
    ((pred vectorp) (mapcan (lambda (one)
                              (let ((lines (t3-shell-ui--json-lines one)))
                                (cons (concat "- " (car lines)) (mapcar (lambda (line) (concat "  " line)) (cdr lines)))))
                            value))
    (_ (list (format "%s" value)))))

(defun t3-shell-ui--json-entry (entry)
  "The lines that show ENTRY, a name and its value in a JSON object."
  (let ((lines (t3-shell-ui--json-lines (cdr entry))))
    (if (or (cdr lines) (consp (cdr entry)) (and (vectorp (cdr entry)) (not (equal (cdr entry) []))))
        (cons (format "%s:" (car entry)) (mapcar (lambda (line) (concat "  " line)) lines))
      (list (format "%s: %s" (car entry) (car lines))))))

(defun t3-shell-ui--json-arguments (text)
  "The arguments that TEXT gives as a JSON object, or nil if it is other text."
  (and (string-prefix-p "{" text)
       (ignore-errors (json-parse-string text :object-type 'alist :null-object :null :false-object :false))))

(defun t3-shell-ui--request-tool (item)
  "The tool that the title of approval ITEM names, or nil."
  (when-let* ((title (t3-shell-string (alist-get 'title item)))
              ((string-match "\\`\\(?:Allow \\(\\S-+\\)\\?\\|\\(\\S-+\\)\\)\\'" title)))
    (or (match-string 1 title) (match-string 2 title))))

(defun t3-shell-ui-request-what (item)
  "What approval ITEM asks for, with the colon or question mark that ends it."
  (let* ((kind (alist-get 'requestKind item))
         (title (t3-shell-string (alist-get 'title item)))
         (prompt (t3-shell-string (alist-get 'prompt item)))
         (tool (t3-shell-ui--request-tool item))
         (what (cond ((alist-get 'pushHooks item) "Run this repository's push hooks?")
                     ((or (null title) (null prompt) (equal title prompt)) nil)
                     ((null tool) title)
                     ((and (equal kind "command") (not (member tool '("bash" "shell" "exec" "command"))))
                      (concat "Use " tool))))
         (what (or what
                   (pcase kind
                     ("command" "Run command") ("file-read" "Read file") ("file-change" "Change files")
                     ("mcp-elicitation" "Answer a tool request") ("permission" "Allow an app permission")
                     (_ (or kind "Tool request"))))))
    (concat (t3-shell-ui--name-undrawn what) (unless (string-match-p "[?:.!]\\'" what) ":"))))

(defun t3-shell-ui-request-text (item &optional brief)
  "What approval ITEM would do, as text to read before an answer.
Some agents send a tool's arguments as JSON.  Those show without its
escapes, the command or file first; the request's own view has them as sent.
With BRIEF, leave out what is beside that command or file: other
arguments, the shell around a command, and where Codex runs it."
  (let* ((text (or (t3-shell-string (alist-get 'prompt item)) (t3-shell-string (alist-get 'title item)) ""))
         (hooks (alist-get 'pushHooks item))
         (arguments (t3-shell-ui--json-arguments text))
         (main (seq-some (lambda (key) (let ((entry (assq key arguments))) (and (t3-shell-string (cdr entry)) entry)))
                         '(command cmd path file_path filePath url pattern query code)))
         ;; Files show their path in the checkout, as elsewhere; View has it all.
         (place (if (member (alist-get 'requestKind item) '("file-read" "file-change")) #'t3-shell-ui--in-checkout #'identity)))
    (t3-shell-ui--name-undrawn
     (cond
      (hooks
       (string-join `(,(format "Branch: %s" (alist-get 'branch hooks))
                      ,@(mapcar (lambda (file) (format "Hook file: %s" file)) (alist-get 'files hooks))
                      ,@(mapcar (lambda (hook) (format "Configured hook: %s  %s" (alist-get 'name hook) (alist-get 'command hook)))
                                (alist-get 'commands hooks)))
                    "\n"))
      (arguments
       (string-join (append (when main (list (funcall place (cdr main))))
                            (unless (and brief main) (mapcan #'t3-shell-ui--json-entry (remq main arguments))))
                    "\n"))
      ((and brief (equal "command" (alist-get 'requestKind item)))
       (if (string-match "\\(?:\ncwd [^\n]+\\)\\(\nnetwork [^\n]+\\)?\\'" text)
           (let ((network (match-string 1 text)))
             (concat (t3-shell-ui-command-text (substring text 0 (match-beginning 0))) network))
         (t3-shell-ui-command-text text)))
      (t (funcall place text))))))

(defun t3-shell-ui-request-notes (item)
  "Lines that say who asks for approval ITEM, and why.
As stock does, they also explain a request in a thread with full access."
  (append
   (mapcar (lambda (text) (propertize (t3-shell-ui--name-undrawn text) 'face 't3-shell-dim))
           (delq nil (list (t3-shell-string (alist-get 'appName item))
                           (t3-shell-string (alist-get 'reason item))
                           (pcase (alist-get 'fullAccessOverride item)
                             ("ask_rule" "Full access skips approvals, but an ask rule in the agent's own settings matches this action. Remove or narrow that rule to stop these requests.")
                             ("provider_check" "Full access skips approvals, but the agent still stops for a few safety checks of its own that no setting can skip.")))))
   (cl-loop for option in (append (alist-get 'options item) nil)
            for warning = (t3-shell-string (alist-get 'warning option))
            when warning collect (propertize (format "%s: %s" (alist-get 'label option) warning) 'face 'warning))))

;; T3 0.1.17 keeps the answer itself only while a request waits.
(defconst t3-shell-ui--undecided-drivers '("pi" "opencode" "muse")
  "Agents whose adapters finish a request the same way for a yes and a no.")

(defun t3-shell-ui--undecided-p (item)
  "Non-nil when a completed request ITEM does not say what the answer was."
  (let ((driver (t3-shell-get item 'nativeItemRef 'driver)))
    (and (member driver t3-shell-ui--undecided-drivers)
         ;; OpenCode 2 cancels a refused request.  Only OpenCode 1 lists no options.
         (not (and (equal driver "opencode") (alist-get 'options item))))))

(defun t3-shell-ui--request-lines (detail where)
  "The first lines of request DETAIL for its card.
When there are more, say how many, and WHERE to read them: nobody should
approve text that was cut without a word."
  (let* ((lines (split-string (string-trim detail) "\n")) (hidden (- (length lines) 12)))
    (append (mapcar (lambda (line)
                      (add-face-text-property 0 (length line) 't3-shell-fragment-title t line)
                      line)
                    (seq-take lines 12))
            (when (> hidden 0)
              (list (propertize (format "… %d more line%s: %s" hidden (if (= hidden 1) "" "s") where) 'face 'warning))))))

(defun t3-shell-ui--approval-buttons (options respond)
  (mapcar (lambda (option)
            (let ((decision (car option)))
              (t3-shell-ui-button (format "%s (%s)" (cdr option) (car (t3-shell-ui--decision-keys decision options)))
                                  (lambda () (funcall respond decision)))))
          options))

(defun t3-shell-ui--permission-card (box id options respond view &optional child)
  "Attach the actions actually offered by OPTIONS to BOX for request ID.
RESPOND and VIEW retain the exact local or CHILD thread destination."
  (let ((map (make-sparse-keymap))
        (actions (list (cons 'view view))))
    (set-keymap-parent map t3-shell-ui-button-map)
    (dolist (option options)
      (let ((decision (car option)))
        (dolist (key (t3-shell-ui--decision-keys decision options))
          (define-key map (kbd key) (lambda () (interactive) (funcall respond decision))))))
    (dolist (key (if child '("o" "v") '("v")))
      (define-key map (kbd key) (lambda () (interactive) (funcall view))))
    ;; Semantic shortcuts use the best supported option, independent of display order.
    (dolist (group '((accept "accept") (accept-always "acceptForSession" "acceptAlways")
                     (decline "decline" "cancel")))
      (when-let* ((decision (seq-find (lambda (d) (assoc d options)) (cdr group))))
        (push (cons (car group) (lambda () (funcall respond decision))) actions)))
    (add-text-properties 0 (length box)
                         (list 't3-shell-request id 't3-shell-request-kind (if child 'child-permission 'permission)
                               't3-shell-request-actions actions 'keymap map)
                         box)
    box))

(defun t3-shell-ui-request-gone-p (request)
  "Non-nil when nothing waits for the answer to approval REQUEST any more.
T3 keeps such a request pending until its run ends."
  (not (member (t3-shell-get request 'responseCapability 'type) '(nil "live"))))

(defun t3-shell-ui-approval-block (item pending &optional owner)
  "Permission box for ITEM.  PENDING is its runtime request; OWNER labels it."
  (let* ((what (t3-shell-ui-request-what item))
         (detail (t3-shell-ui-request-text item (not pending)))
         (request-id (alist-get 'requestId item)))
    (if (not pending)
        (t3-shell-ui--notice
         (format "%s%s %s"
                 (pcase (alist-get 'status item)
                   ((and "completed" (guard (t3-shell-ui--undecided-p item)))
                    "• Answered · ")
                   ("completed" "✓ Allowed · ")
                   ;; Declined, or withdrawn with its turn.
                   ("cancelled" "✗ Not allowed · ")
                   (_ "⚠ "))
                 what (t3-shell-ui--first-line detail 90)))
      (let* ((gone (t3-shell-ui-request-gone-p pending))
             (options (and (not gone) (t3-shell-ui--approval-options item)))
             (respond (lambda (decision) (t3-shell-respond request-id decision)))
             (view (lambda () (t3-shell-view-request request-id)))
             (keyed (t3-shell-ui--approval-buttons options respond))
             (body (append (when owner (list (concat "Responds in: " owner)))
                    (list (propertize what 'face 'bold))
                    (t3-shell-ui--request-lines detail "View (v) shows all")
                    (t3-shell-ui-request-notes item)
                    (list "")
                    (t3-shell-ui--button-lines (cons (t3-shell-ui-button "View (v)" view) keyed))
                    (list (if gone
                              (propertize "Provider process is gone. Interrupt or restart the run to respond." 'face 'warning)
                            ;; Stock's composer placeholder while an approval is pending.
                            (propertize (if (t3-shell-truthy (alist-get 'supportsFeedback (alist-get 'responseCapability pending)))
                                            "Or type feedback at the prompt to decline this request."
                                          "Or type a message at the prompt to decline and redirect the agent.")
                                        'face 't3-shell-dim)))))
             (box (t3-shell-ui--box "⚠ Tool Permission ⚠" body)))
        (t3-shell-ui--permission-card box request-id options respond view)))))

(declare-function t3-shell-open-thread "t3-shell")

(defun t3-shell-ui--approval-options (item)
  (if (assq 'options item)
      (mapcar (lambda (o) (cons (alist-get 'decision o) (alist-get 'label o))) (alist-get 'options item))
    '(("accept" . "Allow") ("acceptForSession" . "Always Allow") ("decline" . "Reject"))))

(defun t3-shell-ui-child-respond (env thread-id request-id decision)
  "Answer the approval REQUEST-ID of child THREAD-ID on ENV with DECISION.
Answer from its parent."
  (t3-shell-requests-check-key)
  (t3-shell-thread-call env thread-id "respond" `((requestId . ,request-id) (decision . ,decision))
                        (lambda (_result failure) (when failure (message "T3: %s" failure)))))

(defun t3-shell-ui-child-approval-block (env row request item)
  "Stock's \"Approval needed from TITLE\" card for ROW's REQUEST on ENV.
It is shown in its parent. ITEM is the child's approval item, or nil before its
detail arrives."
  (let* ((id (alist-get 'id row))
         (request-id (alist-get 'id request))
         (title (or (t3-shell-string (alist-get 'title row)) "a subagent"))
         (live (equal "live" (alist-get 'type (alist-get 'responseCapability request))))
         (options (and live (t3-shell-ui--approval-options item)))
         ;; Closures can outlive a projection (e.g. a parked viewport).  Never
         ;; reuse an old card against a replacement environment at the same URL.
         (owner-id (t3-shell-env-id env))
         (check-owner (lambda ()
                        (unless (and (equal owner-id (t3-shell-env-id env)) (t3-shell-env-ready-p env))
                          (user-error "The child thread's server changed or is offline; reopen its request"))))
         (respond (lambda (decision)
                    (funcall check-owner)
                    (let* ((child (t3-shell-find-session env id))
                           (pair (and child (seq-find (lambda (p) (equal request-id (alist-get 'id (car p))))
                                                     (t3-shell-pending-approvals (t3-shell-session-projection child))))))
                      (unless (and pair (equal "live" (t3-shell-get (car pair) 'responseCapability 'type))
                                   (assoc decision (t3-shell-ui--approval-options (cdr pair))))
                        (user-error "That child approval or decision is no longer available")))
                    (t3-shell-ui-child-respond env id request-id decision)))
         (open (lambda () (funcall check-owner) (t3-shell-open-thread env id t)))
         (body (append
                (list (propertize (t3-shell-ui-request-what (or item `((requestKind . ,(alist-get 'kind request))))) 'face 'bold))
                (when item (t3-shell-ui--request-lines (t3-shell-ui-request-text item) "Open thread (o) shows all"))
                (unless live
                  (list (propertize "Provider process is gone. Interrupt or restart the child thread to respond." 'face 'warning)))
                (t3-shell-ui-request-notes item)
                (list "")
                (t3-shell-ui--button-lines (append (t3-shell-ui--approval-buttons options respond)
                                                   (list (t3-shell-ui-button "Open thread (o)" open))))))
         (box (t3-shell-ui--box (concat "⚠ Approval needed from " title " ⚠")
                                (cons (concat "Responds in: " (t3-shell-request-owner-label env row)) body))))
    (t3-shell-ui--permission-card box request-id options respond open t)))

(defun t3-shell-ui--child-approval-blocks (projection &optional owner)
  "Cards for the approvals the children of PROJECTION's thread wait on.
OWNER is the rendering session, if known.  This is stock's ChildThreadApprovals."
  (when-let* ((session (or owner (seq-find (lambda (s) (eq (t3-shell-session-projection s) projection)) t3-shell--sessions)))
              (id (t3-shell-session-thread-id session)))
    (mapcar (lambda (approval)
              (pcase-let ((`(,env ,row ,request ,item) approval))
                (cons (format "child:%S" (list (t3-shell-env-url env) (alist-get 'id row) (alist-get 'id request)))
                      (concat (t3-shell-ui-child-approval-block env row request item) "\n"))))
            (t3-shell-child-approvals (t3-shell-session-env session) id))))

(defun t3-shell-request--invoke-action (action-name &rest keys)
  "Invoke semantic ACTION-NAME or the first binding of KEYS on the request card."
  (unless (get-text-property (point) 't3-shell-request)
    (user-error "Point is not on a pending T3 request"))
  (let* ((actions (get-text-property (point) 't3-shell-request-actions))
         (action (and action-name (alist-get action-name actions)))
         (map (get-text-property (point) 'keymap))
         (fn (or action
                 (and (keymapp map)
                      (cl-some (lambda (key)
                                 (let ((cmd (lookup-key map (kbd key))))
                                   (and (commandp cmd) cmd)))
                               keys)))))
    (unless fn
      (user-error "That action is not available on this T3 request"))
    (if (commandp fn) (call-interactively fn) (funcall fn))))

(defun t3-shell-request-accept ()
  "Accept the pending approval or answer the question card at point."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode)
  (t3-shell-request--invoke-action 'accept "y"))

(defun t3-shell-request-accept-always ()
  "Always allow the pending approval card at point for this session."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode)
  (t3-shell-request--invoke-action 'accept-always "!"))

(defun t3-shell-request-decline ()
  "Decline the pending approval or dismiss the question card at point."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode)
  (t3-shell-request--invoke-action 'decline "n" "d"))

(defun t3-shell-request-view ()
  "View details or open the child thread for the pending request at point."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode)
  (t3-shell-request--invoke-action 'view "v" "o"))

(defun t3-shell-request-answer-digit (n)
  "Select option N (1-9) on the pending single-choice question card at point.
Interactively, choose the option by its label."
  (interactive
   (progn
     (unless (get-text-property (point) 't3-shell-request)
       (user-error "Point is not on a pending T3 request"))
     (let ((labels (alist-get 'options (get-text-property (point) 't3-shell-request-actions))))
       (unless labels (user-error "This T3 request has no options to choose from"))
       (list (1+ (seq-position labels (completing-read "Option: " labels nil t))))))
   t3-shell-mode t3-shell-viewport-view-mode)
  (unless (get-text-property (point) 't3-shell-request)
    (user-error "Point is not on a pending T3 request"))
  (let* ((actions (get-text-property (point) 't3-shell-request-actions))
         (digit-fn (alist-get 'digit actions)))
    (if digit-fn
        (funcall digit-fn n)
      (t3-shell-request--invoke-action nil (number-to-string n)))))

(defvar t3-shell-ui--context-reference-regexp)
(defun t3-shell-ui--answer-text (value)
  "One answer VALUE as text.
VALUE is a string, a list of answers, or an object holding `answers'."
  (cond ((stringp value) (replace-regexp-in-string t3-shell-ui--context-reference-regexp "\\1" value t))
        ((and (consp value) (assq 'answers value)) (t3-shell-ui--answer-text (alist-get 'answers value)))
        ((or (vectorp value) (and (proper-list-p value) (seq-every-p #'stringp value)))
         (string-join (seq-remove #'string-empty-p (mapcar #'t3-shell-ui--answer-text value)) ", "))
        (t "")))

(defun t3-shell-ui--settled-question (item)
  "Stock's row for a settled user-input ITEM.
The question text and its answer, else \"Input requested\"."
  (let* ((qa (alist-get 'questionAnswer item))
         (squash (lambda (s) (string-trim (replace-regexp-in-string "[ \t\n]+" " " s))))
         (questions (seq-remove #'string-empty-p (mapcar (lambda (c) (funcall squash (or (cdr c) ""))) (alist-get 'questionTextById qa))))
         (answers (seq-remove #'string-empty-p (mapcar (lambda (c) (t3-shell-ui--answer-text (cdr c))) (alist-get 'answers qa))))
         (files (mapcar (lambda (a) (alist-get 'name a))
                        (apply #'append (mapcar (lambda (c) (append (cdr c) nil)) (alist-get 'attachmentsByQuestionId qa))))))
    (concat "  "
            (cond ((not qa) (propertize "◌ Input requested" 'face 't3-shell-dim))
                  (t (concat (propertize (concat "◌ " (if questions (string-join questions " · ") "Answered questions"))
                                         'face 't3-shell-dim)
                             (cond (answers (concat " " (funcall squash (string-join answers " · "))))
                                   (files (concat " " (string-join files ", ")))
                                   (t "")))))
            "\n\n")))

(defun t3-shell-ui-question-closed-p (question)
  "Non-nil when QUESTION takes only its options, not an answer of your own."
  (eq :false (alist-get 'allowCustomAnswer question)))

(defun t3-shell-ui--question-lines (question request-id single picked)
  "Lines of QUESTION on the card of REQUEST-ID.
SINGLE means its card asks nothing else and takes one answer, so choosing an
option sends it.  Else an option is marked, and PICKED lists those that are."
  (let* ((id (alist-get 'id question))
         (marks (if (t3-shell-truthy (alist-get 'multiSelect question)) '("☑ " . "☐ ") '("● " . "○ ")))
         (header (t3-shell-string (alist-get 'header question)))
         (least (alist-get 'minSelections question))
         (draft (t3-shell-string (alist-get 'initialAnswer question)))
         (lines (list (concat (and header (concat (propertize header 'face 'bold) "  ")) (alist-get 'question question)
                              (if (eq :false (alist-get 'required question)) (propertize "  Optional" 'face 't3-shell-dim) "")
                              (if (and least (> least 1)) (propertize (format "  Choose at least %d" least) 'face 't3-shell-dim) "")))))
    (when draft (push (propertize (concat "  Suggested: " (t3-shell-ui--first-line draft 120)) 'face 't3-shell-dim) lines))
    (cl-loop for option in (alist-get 'options question)
             for n from 1
             do (let* ((n n) (label (alist-get 'label option)) (on (member label picked)))
                  (push (concat (propertize (format "  %d. " n) 'face 't3-shell-markdown-bullet)
                                (cond (single "") (on (propertize (car marks) 'face 't3-shell-button)) (t (cdr marks)))
                                (propertize label 'face 't3-shell-button 'mouse-face 'highlight
                                            't3-shell-action (if single (lambda () (t3-shell-answer-digit request-id n))
                                                               (lambda () (t3-shell-pick-answer request-id id n))))
                                (if-let* ((d (t3-shell-string (alist-get 'description option)))
                                          ;; Some agents fill it with the label.
                                          ((not (equal (string-trim d) (string-trim label)))))
                                    (propertize (concat " — " d) 'face 't3-shell-dim) ""))
                        lines)
                  (when-let* ((preview (t3-shell-string (alist-get 'preview option))))
                    (dolist (line (t3-shell-ui--capped-lines (format "preview:%s:%s:%d" request-id id n) preview))
                      (push (concat "     │ " (propertize line 'face 't3-shell-markdown-code)) lines)))))
    (mapcar (lambda (line) (propertize line 't3-shell-question id)) (nreverse lines))))

(defun t3-shell-ui--question-digits (box from to keymap actions options choose)
  "Let the digits on BOX from FROM to TO call CHOOSE with a number.
Add them to KEYMAP and ACTIONS, for as many as there are OPTIONS, up to 9."
  (let ((map (make-sparse-keymap)) (labels (seq-take (mapcar (lambda (o) (alist-get 'label o)) options) 9)))
    (set-keymap-parent map keymap)
    (dotimes (i (length labels))
      (let ((n (1+ i)))
        (define-key map (kbd (number-to-string n)) (lambda () (interactive) (funcall choose n)))))
    (add-text-properties
     from to
     (list 'keymap map
           't3-shell-request-actions
           `(,@actions (options . ,labels)
                       (digit . ,(lambda (n)
                                   (unless (<= 1 n (length labels))
                                     (user-error "That action is not available on this T3 request"))
                                   (funcall choose n)))))
     box)))

(defun t3-shell-ui-question-block (item pending &optional owner picks files)
  "Question form for ITEM.  PENDING is its runtime request; OWNER labels it.
PICKS maps the ids of its questions to the labels chosen so far, and FILES are
the names of the staged attachments."
  (let ((questions (append (alist-get 'questions item) nil))
        (request-id (alist-get 'requestId item)))
    (if (not pending)
        (t3-shell-ui--settled-question item)
      (let* ((single (and (= (length questions) 1) (not (t3-shell-truthy (alist-get 'multiSelect (car questions))))))
             (picked (lambda (question) (cdr (assoc (alist-get 'id question) picks))))
             (lines (mapcan (lambda (question)
                              (append (t3-shell-ui--question-lines question request-id single (funcall picked question))
                                      (list "")))
                            questions))
             (options (seq-some (lambda (question) (alist-get 'options question)) questions))
             (open (seq-remove #'t3-shell-ui-question-closed-p questions))
             ;; T3 closes a question only when the agent does not wait on it.
             (dismiss (and (equal "message" (t3-shell-get pending 'responseCapability 'type))
                           (lambda () (t3-shell-dismiss-question request-id))))
             (buttons (t3-shell-ui--button-lines
                       (cons (propertize (t3-shell-ui-button "Answer (y)" (lambda () (t3-shell-answer request-id)))
                                         't3-shell-request-answer t)
                             (and dismiss (list (t3-shell-ui-button "Dismiss (d)" dismiss))))))
             (hint (cond ((and single options (t3-shell-ui-question-closed-p (car questions))) "Press a number.")
                         ((and single options) "Press a number, or type your own answer at the prompt.")
                         (single "Type your answer at the prompt.")
                         (options "Press numbers to choose, then answer.")))
             (box (t3-shell-ui--box "? Question" (append (when owner (list (concat "Answer goes to: " owner)))
                                                         lines
                                                         (and files
                                                              (list (concat (propertize "◈ " 'face 't3-shell-dim) (string-join files "  ")
                                                                            (propertize (cond ((null open) "  stays with your draft: only the options answer this")
                                                                                              ((null (cdr questions)) "  goes with your answer")
                                                                                              ((cdr open) "  goes with the question at point")
                                                                                              (t (concat "  goes with the answer to: " (alist-get 'question (car open)))))
                                                                                        'face 't3-shell-dim))))
                                                         buttons
                                                         (and hint (list (propertize hint 'face 't3-shell-dim))))))
             (map (make-sparse-keymap))
             (actions `((accept . ,(lambda () (t3-shell-answer request-id)))
                        ,@(and dismiss `((decline . ,dismiss))))))
        (set-keymap-parent map t3-shell-ui-button-map)
        (define-key map (kbd "y") (lambda () (interactive) (t3-shell-answer request-id)))
        (when dismiss (define-key map (kbd "d") (lambda () (interactive) (funcall dismiss))))
        (add-text-properties 0 (length box) (list 't3-shell-request request-id 't3-shell-request-kind 'question
                                                  't3-shell-request-actions actions 'keymap map)
                             box)
        (if single
            (t3-shell-ui--question-digits box 0 (length box) map actions options
                                          (lambda (n) (t3-shell-answer-digit request-id n)))
          ;; A number answers the question at point, else the first one still open.
          (when-let* ((open (or (seq-find (lambda (question)
                                            (and (alist-get 'options question) (not (funcall picked question))))
                                          questions)
                                (seq-find (lambda (question) (alist-get 'options question)) questions))))
            (t3-shell-ui--question-digits box 0 (length box) map actions (alist-get 'options open)
                                          (lambda (n) (t3-shell-pick-answer request-id (alist-get 'id open) n))))
          (dolist (question questions)
            (let* ((id (alist-get 'id question)) (pos 0))
              (while (setq pos (text-property-any pos (length box) 't3-shell-question id box))
                (let ((next (next-single-property-change pos 't3-shell-question box (length box))))
                  (t3-shell-ui--question-digits box pos next map actions (alist-get 'options question)
                                                (lambda (n) (t3-shell-pick-answer request-id id n)))
                  (setq pos next))))))
        box))))

;;;; Blocks

(defconst t3-shell-ui--context-reference-regexp
  "!?\\[\\([^]\n]*\\)\\](t3-context://v1/\\([a-z-]+\\)/\\([^)\n]+\\))"
  "A composer context reference in prompt text: [LABEL](t3-context://v1/KIND/ID).")

(defun t3-shell-ui--context-chips (text records)
  "TEXT with its context references shown as chips, using the message's RECORDS.
A file mention reads @path and opens the file; other references show their
label, and a stored key its name."
  (replace-regexp-in-string
   t3-shell-ui--context-reference-regexp
   (lambda (match)
     (let* ((label (match-string 1 match))
            (kind (match-string 2 match))
            (id (match-string 3 match))
            (record (seq-find (lambda (r) (equal (alist-get 'contextId r) id)) records))
            (path (and (equal kind "mention") (alist-get 'path record))))
       (if path
           (apply #'propertize (concat "@" path)
                  (append (t3-shell-markdown--link-props path) '(face t3-shell-mention)))
         (propertize (concat "@" label) 'face 't3-shell-mention 'help-echo (format "%s reference" kind)))))
   (t3-shell-secret-chips text) t t))

(defvar t3-shell-ui-prompt-chips-function #'t3-shell-ui--context-chips
  "Function of (TEXT RECORDS) showing a sent prompt's context references.
`t3-shell-links' replaces it to make the chips and quote cards clickable.")

(defconst t3-shell-ui-attachment-only-prompt
  "[User attached one or more files without additional text. Respond using the conversation context and the attached files.]"
  "Stock ATTACHMENT_ONLY_BOOTSTRAP_PROMPT.
The text an attachment-only prompt sends.")

(defun t3-shell-ui-strip-bootstrap (text)
  "TEXT without stock's attachment-only prompt.
This is stock's stripAttachmentOnlyBootstrapPrompt."
  (let ((case-fold-search t))
    (if (equal (replace-regexp-in-string "\\`Ultrathink:[ \t\n]*" "" text) t3-shell-ui-attachment-only-prompt)
        (string-trim-right (substring text 0 (- (length text) (length t3-shell-ui-attachment-only-prompt))))
      text)))

(defvar t3-shell-ui-show-prompt-prefix t
  "Non-nil to prefix echoed user prompts with `T3> '.
`t3-shell-viewport' binds this to nil on view pages so prompts appear without
a shell prefix, matching `agent-shell' viewports.")

(defun t3-shell-ui--with-time (text label time)
  "TEXT whose first line says in its help LABEL and TIME, an ISO 8601 time.
\\[display-local-help] shows it at point.  Links and buttons keep their own help."
  (if-let* ((time (t3-shell-time time)))
      (let ((help (concat label (format-time-string " %a %F %T" time)))
            (end (or (string-search "\n" text) (length text)))
            (pos 0))
        (while (< pos end)
          (let ((next (next-single-property-change pos 'help-echo text end)))
            (unless (get-text-property pos 'help-echo text) (put-text-property pos next 'help-echo help text))
            (setq pos next)))
        text)
    text))

(defun t3-shell-ui--model-switch (item)
  "What the model change recorded on user message ITEM changed, or nil.
Stock's resolveModelSwitchChange: the model, its effort, or both."
  (when-let* ((switch (alist-get 'modelSwitch item)))
    (let* ((effort (lambda (selection)
                     (seq-some (lambda (option)
                                 (and (member (alist-get 'id option) '("reasoningEffort" "effort" "reasoning" "variant" "reasoning_effort"
                                                                     "thinking_level" "thought_level" "thinking"))
                                      (t3-shell-string (alist-get 'value option))))
                               (alist-get 'options selection))))
           (from (alist-get 'from switch)) (to (alist-get 'to switch))
           (old (alist-get 'model from)) (new (alist-get 'model to))
           (old-effort (funcall effort from)) (new-effort (funcall effort to))
           (effort-changed (and old-effort new-effort (not (equal old-effort new-effort)))))
      (cond ((not (equal old new))
             (if effort-changed (format "%s %s → %s %s" old old-effort new new-effort) (format "%s → %s" old new)))
            (effort-changed (format "Effort %s → %s" old-effort new-effort))))))

(defun t3-shell-ui--sender (item)
  "Who sent user message ITEM when you did not, or nil.
Stock's resolveUserMessagePresentation."
  (let ((guest (t3-shell-string (t3-shell-get item 'context 'guest 'name))) (linked (alist-get 'linkedSender item)))
    (cond
     (guest (format "From %s, a guest" guest))
     ((t3-shell-string (alist-get 'scheduledTaskId item)) "From a scheduled task")
     ((not (equal "agent" (alist-get 'createdBy item))) nil)
     ((equal "server" (alist-get 'creationSource item)) "From T3 Code")
     (t
      (let* ((session (or t3-shell--session (bound-and-true-p t3-shell-viewport--session)))
             (env (if linked (t3-shell-env-by-id (alist-get 'environmentId linked)) (and session (t3-shell-session-env session))))
             (id (t3-shell-string (or (alist-get 'threadId linked) (alist-get 'senderThreadId item))))
             (row (and env id (t3-shell-row env id)))
             (title (or (t3-shell-string (alist-get 'title row)) (t3-shell-string (alist-get 'title linked)))))
        (cond ((null id) "From an agent")
              (row (concat "From the agent of "
                           (propertize (t3-shell--one-line (or title "Untitled")) 'face 't3-shell-markdown-link 'mouse-face 'highlight
                                       'keymap t3-shell-ui-button-map 'follow-link t 'help-echo "Open that thread"
                                       't3-shell-action (lambda () (t3-shell-open-thread env id t)))))
              (title (concat "From the agent of " (t3-shell--one-line title)))
              (t "From the agent of another thread")))))))

(defun t3-shell-ui--sender-key (item)
  "What the sender line of prompt ITEM shows now, for the caches.
The other thread's title, and whether it opens here, change on their own."
  (when-let* ((sender (t3-shell-ui--sender item)))
    (cons (substring-no-properties sender)
          (and (text-property-not-all 0 (length sender) 't3-shell-action nil sender) t))))

(defun t3-shell-ui--user-block (item)
  (let* ((text (t3-shell-ui-strip-bootstrap (or (t3-shell-get item 'context 'guest 'text) (alist-get 'text item) "")))
         (records (append (alist-get 'records (alist-get 'context item)) nil))
         (files (mapcar (lambda (a)
                          (let ((id (alist-get 'id a)))
                            ;; Stock's attachment chip opens the file; RET or a click here does too.
                            (if (t3-shell-string id)
                                (propertize (alist-get 'name a) 'face 't3-shell-markdown-link 'mouse-face 'highlight
                                            'keymap t3-shell-ui-button-map 'follow-link t 't3-shell-attachment id
                                            't3-shell-action (lambda () (t3-shell-open-attachment id))
                                            't3-shell-figure (and (t3-shell-figures-image-attachment-p a)
                                                                  (list 'attachment id (alist-get 'name a)))
                                            'help-echo "Open this attachment")
                              (alist-get 'name a))))
                        (alist-get 'attachments item)))
         (prompt (if t3-shell-ui-show-prompt-prefix
                     (propertize "T3> " 'face 't3-shell-prompt 't3-shell-prompt-prefix t)
                   ""))
         (meta-pad (if t3-shell-ui-show-prompt-prefix "     " "  "))
         (body (funcall t3-shell-ui-prompt-chips-function
                (propertize (string-trim-right text) 'face 't3-shell-user-input) records))
         (fold (concat "prompt:" (alist-get 'id item)))
         (cut (t3-shell-ui--long-cut body))
         (more (format "Show all %d lines" (length (split-string body "\n")))))
    (concat (if (t3-shell-truthy (alist-get 'freshContext item))
                ;; Stock FreshSessionRow: /clear started a new provider session here.
                (propertize "  ── New session ──\n" 'face 't3-shell-dim)
              "")
            (let* ((shown (if (and cut (t3-shell-ui--folded-p fold t))
                              (concat (string-trim-right (substring body 0 cut))
                                      (if (eq (aref body cut) ?\n) "" "…"))
                            body))
                   (text (propertize (t3-shell-ui--with-time (concat prompt shown "\n") "Sent"
                                                             (or (alist-get 'startedAt item) (alist-get 'updatedAt item)))
                                     't3-shell-turn t)))
              (if cut (t3-shell-ui--fold-text fold text meta-pad (if (string-search "\n" body) more "Show all")) text))
            (if files (concat (propertize (concat meta-pad "◈ ") 'face 't3-shell-dim) (string-join files ", ") "\n") "")
            (if-let* ((sender (t3-shell-ui--sender item)))
                (let ((line (concat meta-pad "⇠ " sender "\n")))
                  (add-face-text-property 0 (length line) 't3-shell-dim t line)
                  line)
              "")
            (if-let* ((change (t3-shell-ui--model-switch item)))
                (propertize (concat meta-pad "⇄ " change "\n") 'face 't3-shell-dim 'help-echo "This prompt changed the model")
              "")
            ;; Stock UserMessageIntentMarker.
            (if (member (alist-get 'inputIntent item) '("steer" "promoted_queued_to_steer"))
                (propertize (if (equal (alist-get 'status item) "pending")
                                (concat meta-pad "↪ Steer · waiting to be read\n")
                              (concat meta-pad "↪ Steer\n"))
                            'face 't3-shell-dim
                            'help-echo (if (equal (alist-get 'status item) "pending")
                                           "Waiting for the agent to read this. It reads steers between steps, after a running command finishes."
                                         (if (equal (alist-get 'inputIntent item) "promoted_queued_to_steer")
                                             "Originally queued, then promoted to steer the active turn"
                                           "Sent while the agent worked; it steered the running turn")))
              "")
            "\n")))

(defun t3-shell-ui--notice (text &optional face)
  (propertize (concat (propertize (t3-shell-ui--indent text) 'face (or face 't3-shell-dim)) "\n") 't3-shell-notice t))

(defun t3-shell-ui--space-notices (blocks)
  "Add a blank line where a run of one-line notices meets a full block.
What follows the last block, such as the prompt, counts as one."
  (let ((previous nil))
    (cl-loop for (block . more) on blocks
             for text = (cdr block)
             for notice = (and (> (length text) 0) (get-text-property 0 't3-shell-notice text))
             collect (cond ((and previous (not notice) (not (string-prefix-p "\n" text)))
                            (cons (car block) (concat "\n" text)))
                           ((and notice (not more)) (cons (car block) (concat text "\n")))
                           (t block))
             do (setq previous notice))))

(defun t3-shell-ui--plan-block (item)
  (let ((steps (alist-get 'steps item)))
    (concat (propertize "  ☰ Plan" 'face 't3-shell-fragment-label) "\n"
            (mapconcat (lambda (step)
                         (concat "    "
                                 (pcase (alist-get 'status step)
                                   ("completed" (propertize "☑" 'face 't3-shell-ok))
                                   ("running" (propertize "◔" 'face 't3-shell-running))
                                   (_ (propertize "☐" 'face 't3-shell-dim)))
                                 " "
                                 (if (equal (alist-get 'status step) "completed")
                                     (propertize (alist-get 'text step) 'face '(:strike-through t :inherit shadow))
                                   (alist-get 'text step))
                                 "\n"))
                       steps "")
            "\n")))

(declare-function t3-shell-force-stop "t3-shell")
(declare-function t3-shell-requests-mcp-sign-in "t3-shell-requests")

(defun t3-shell-ui--capped-lines (key text)
  "The lines of TEXT, those after the eighth folded away under KEY."
  (let* ((lines (split-string (string-trim-right text) "\n")) (hidden (- (length lines) 8)))
    (append (seq-take lines 8)
            (when (> hidden 0)
              (butlast
               (split-string (t3-shell-ui-fragment key nil (format "%d more line%s" hidden (if (= hidden 1) "" "s")) nil nil
                                                   (string-join (nthcdr 8 lines) "\n") t)
                             "\n"))))))

(defun t3-shell-ui--error-block (item)
  "The row of error ITEM: a box when it ended something.
A provider's retry that still runs, worked or was stopped is a notice."
  (let* ((failure (alist-get 'failure item))
         (message (or (alist-get 'message failure) (alist-get 'detail failure) "The provider reported an error."))
         (retry (alist-get 'retry item))
         (tries (when-let* ((n (alist-get 'attempt retry)))
                  (if (numberp (alist-get 'maxAttempts retry)) (format "%d/%d" n (alist-get 'maxAttempts retry)) (format "%d" n))))
         (retries (when-let* ((n (alist-get 'attempt retry))) (if (= n 1) "1 retry" (format "%d retries" n))))
         (status (alist-get 'status item))
         (page (t3-shell-string (alist-get 'verificationUrl failure))))
    (cond
     ((and tries (equal status "running"))
      (let ((delay (alist-get 'retryDelayMs retry)))
        (t3-shell-ui--notice (format "↻ Retrying the provider (%s)%s: %s" tries
                                     (if (and (numberp delay) (> delay 0)) (concat " in " (t3-shell-ui-format-duration delay)) "")
                                     (t3-shell-ui--first-line message 120))
                             'warning)))
     ((and tries (equal status "completed"))
      (t3-shell-ui--notice (concat "✓ The provider recovered after " retries)))
     ((and tries (member status '("cancelled" "interrupted")))
      (t3-shell-ui--notice (format "⏹ Provider retry stopped (%s)" tries)))
     (t
      (concat
       (t3-shell-ui--box (propertize (if tries (concat "✗ Error after " retries) "✗ Error")
                                     'face 't3-shell-error-box)
                         (append (t3-shell-ui--capped-lines (concat "error:" (alist-get 'id item)) message)
                                 ;; Google holds an account back until its owner confirms on this page.
                                 (and page (list (t3-shell-ui-button "Verify Google account" (lambda () (browse-url page)) page))))
                         't3-shell-error-box)
       "\n")))))

(defun t3-shell-ui-format-tokens (n)
  "N tokens in short: 950, 9.4k, 180k or 1.2m."
  (cond ((< n 1000) (format "%d" n))
        ((< n 9950) (format "%.1fk" (/ n 1000.0)))
        ((< n 999500) (format "%dk" (round n 1000)))
        (t (format "%.1fm" (/ n 1000000.0)))))

(defun t3-shell-ui--compaction (item)
  "The notice of compaction ITEM."
  (let ((before (alist-get 'beforeTokenCount item)) (after (alist-get 'afterTokenCount item)))
    (pcase (alist-get 'status item)
      ("failed"
       (let ((why (t3-shell-string (alist-get 'summary item))))
         (t3-shell-ui--notice
          (concat "✗ Could not compact the conversation"
                  (and why (concat ": " (t3-shell-ui--first-line (string-remove-prefix "Error during compaction: " why) 160))))
          't3-shell-failed)))
      ((or "cancelled" "interrupted") (t3-shell-ui--notice "⏹ Compaction stopped"))
      ((or "running" "pending" "waiting") (t3-shell-ui--notice "⇣ Compacting the conversation…"))
      (_ (let ((said (concat "Conversation compacted"
                             (if (and (numberp before) (numberp after))
                                 (format " · %s → %s tokens" (t3-shell-ui-format-tokens before) (t3-shell-ui-format-tokens after))
                               ""))))
           (if-let* ((summary (t3-shell-string (alist-get 'summary item))))
               (concat (t3-shell-ui-fragment (concat "i:" (alist-get 'id item)) "⇣" said nil nil
                                             (t3-shell-ui--output summary) t 't3-shell-dim)
                       "\n")
             (t3-shell-ui--notice (concat "⇣ " said))))))))

(defun t3-shell-ui--handoff (item)
  "The notice of handoff ITEM: the thread's context goes to another model."
  (let ((to (or (t3-shell-string (alist-get 'toModel item)) "another model"))
        (from (t3-shell-string (alist-get 'model (car (append (alist-get 'fromModelSelections item) nil))))))
    (pcase (alist-get 'status item)
      ("failed" (t3-shell-ui--notice (format "✗ Could not hand off to %s" to) 't3-shell-failed))
      ((or "running" "pending" "waiting") (t3-shell-ui--notice (format "⇄ Handing off to %s…" to)))
      (_ (t3-shell-ui--notice (format "⇄ Handed off %sto %s" (if from (format "from %s " from) "") to))))))

(defun t3-shell-ui--stoppable-run (projection)
  "The id of the run of PROJECTION that a stop is for.  Stock's presentRunStop.
That is the active run, else the last one that started."
  (let ((latest (lambda (statuses keep)
                  (car (seq-reduce (lambda (best run)
                                     (let ((ordinal (or (alist-get 'ordinal run) 0)))
                                       (if (and (eq keep (and (member (alist-get 'status run) statuses) t)) (> ordinal (cdr best)))
                                           (cons (alist-get 'id run) ordinal)
                                         best)))
                                   (alist-get 'runs projection) '(nil . -1))))))
    (or (funcall latest '("preparing" "starting" "running") t) (funcall latest '("queued") nil))))

(defun t3-shell-ui--stop-request (item projection)
  "The notice of stop request ITEM in PROJECTION.
When the agent does not answer the stop, offer to kill its processes."
  (let ((run-id (alist-get 'runId item)))
    (if (or (not (t3-shell-string (alist-get 'unresponsiveAt item)))
            (equal "cancelled" (alist-get 'status item))
            (not (member (t3-shell-ui--stoppable-run projection) (list nil run-id)))
            (seq-some (lambda (row)
                        (let ((other (alist-get 'item row)))
                          (and (equal "run_interrupt_result" (alist-get 'type other)) (equal run-id (alist-get 'runId other)))))
                      (alist-get 'visibleTurnItems projection)))
        (t3-shell-ui--notice (concat "⏹ " (alist-get 'message item)))
      (propertize
       (concat (t3-shell-ui--notice "⚠ The agent does not answer the stop. Its machine may be short on memory." 'warning)
               "  " (t3-shell-ui-button "Force stop" (lambda () (t3-shell-force-stop run-id)) "Kill the agent's processes") "\n")
       't3-shell-notice t))))

(defvar t3-shell-ui--mcp-signed-in (make-hash-table :test #'equal)
  "When each MCP server, a key (THREAD-ID . SERVER), was last signed in to here.
T3 keeps its notice as it was, so each client remembers, as T3's own does.")

(defun t3-shell-ui--mcp-signed-in-p (item)
  "Non-nil when the sign-in that notice ITEM asks for has happened since."
  (when-let* ((at (gethash (cons (alist-get 'threadId item) (t3-shell-get item 'mcpSignIn 'server)) t3-shell-ui--mcp-signed-in))
              (asked (t3-shell-time (alist-get 'updatedAt item))))
    (not (time-less-p at asked))))

(defun t3-shell-ui--system-notice (item)
  "The notice of ITEM.
When an MCP server needs a sign-in, offer it."
  (let ((text (t3-shell-ui--notice (or (alist-get 'message item) (alist-get 'title item) "")))
        (server (t3-shell-string (t3-shell-get item 'mcpSignIn 'server)))
        (provider-thread (t3-shell-string (alist-get 'providerThreadId item))))
    (cond
     ((not (and server provider-thread)) text)
     ((t3-shell-ui--mcp-signed-in-p item) (t3-shell-ui--notice (format "✓ Signed in to %s" server)))
     (t
      (propertize (concat text "  " (t3-shell-ui-button "Sign in" (lambda () (t3-shell-requests-mcp-sign-in server provider-thread
                                                                                                             (t3-shell-string (alist-get 'threadId item))))
                                                        (format "Sign in to %s in your browser" server))
                          "\n")
                  't3-shell-notice t)))))

(defvar t3-shell-ui-checkpoint-files-shown 8 "How many changed files a checkpoint card lists.")

(defun t3-shell-ui--checkpoint-block (item)
  "Stock's changed-files card: \"N changed files +A −D\" and one line per file."
  (let* ((files (append (alist-get 'files item) nil))
         (total (alist-get 'filesTotal item))
         (count (or (alist-get 'count total) (length files)))
         (sum (lambda (key) (or (alist-get key total) (apply #'+ (mapcar (lambda (f) (or (alist-get key f) 0)) files)))))
         (counts (lambda (a d) (concat (propertize (format "+%d" a) 'face 't3-shell-added) " "
                                       (propertize (format "−%d" d) 'face 't3-shell-removed))))
         (lines (mapcar (lambda (f)
                          (concat (t3-shell-ui--patch-link (alist-get 'path f)) " "
                                  (funcall counts (or (alist-get 'additions f) 0) (or (alist-get 'deletions f) 0)) "\n"))
                        files))
         (hidden (- (length files) t3-shell-ui-checkpoint-files-shown)))
    (when (> count 0)
      (concat
       (propertize (format "  ◇ %d changed file%s " count (if (= count 1) "" "s")) 'face 't3-shell-dim)
       (funcall counts (funcall sum 'additions) (funcall sum 'deletions))
       "  "
       (t3-shell-ui-button "View diff" #'t3-shell-checkpoint-patch "Inspect this turn's recorded changes")
       "\n"
       (mapconcat (lambda (line) (concat "      " line)) (seq-take lines t3-shell-ui-checkpoint-files-shown) "")
       (if (> hidden 0)
           (t3-shell-ui-prefix-lines
            (t3-shell-ui-fragment (concat "files:" (alist-get 'id item)) nil
                                  (format "%d more file%s" hidden (if (= hidden 1) "" "s")) nil nil
                                  (string-join (nthcdr t3-shell-ui-checkpoint-files-shown lines)) t)
            "    ")
         "")
       (if (> count (length files))
           (propertize (format "      … %d more: View diff shows all\n" (- count (length files))) 'face 't3-shell-dim)
         "")
       "\n"))))

(autoload 't3-shell-queue-act "t3-shell-queue")

(defun t3-shell-ui-queue-delivery (projection)
  "How to send a queued prompt now: `start', `steer' or nil.
Use the active run in PROJECTION, as T3 does.  The helper checks whether
that run and its provider can accept the particular prompt."
  (let ((thread (alist-get 'thread projection)))
    (unless (or (t3-shell-string (alist-get 'archivedAt thread)) (t3-shell-string (alist-get 'deletedAt thread)))
      (let ((active (cl-find-if (lambda (run) (member (alist-get 'status run) '("preparing" "starting" "running" "waiting")))
                                (alist-get 'runs projection) :from-end t)))
        (cond ((not active) 'start)
              ((not (equal (alist-get 'status active) "waiting")) 'steer))))))

(defun t3-shell-ui-queue-before (queued run-id direction)
  "The run that RUN-ID of QUEUED goes before when it moves `up' or `down'.
DIRECTION says which.  `:null' is the end of the queue; nil means that it is
already first or last."
  (let* ((ids (mapcar (lambda (entry) (alist-get 'id (car entry))) queued))
         (index (seq-position ids run-id)))
    (cond ((null index) nil)
          ((eq direction 'up) (and (> index 0) (nth (1- index) ids)))
          ((< (1+ index) (length ids)) (or (nth (+ 2 index) ids) :null)))))

(defun t3-shell-ui--queue-place (pos)
  "The (RUN-ID . OFFSET) of the queued prompt that POS is on, or nil."
  (when-let* (((< pos (point-max))) (run-id (get-text-property pos 't3-shell-queue)) ((stringp run-id)))
    (cons run-id (- pos (if (t3-shell-ui--run-start-p pos 't3-shell-queue) pos
                          (previous-single-property-change pos 't3-shell-queue nil (point-min)))))))

(defun t3-shell-ui--queue-position (place)
  "Where PLACE, a `t3-shell-ui--queue-place', is now, or nil when it is gone."
  (when place
    (save-excursion
      (goto-char (point-min))
      (when-let* ((match (text-property-search-forward 't3-shell-queue (car place) #'equal)))
        (min (+ (prop-match-beginning match) (cdr place)) (1- (prop-match-end match)))))))

(defun t3-shell-ui--queue-block (projection)
  (let* ((queued (t3-shell--queued-entries projection))
         (delivery (and queued (t3-shell-ui-queue-delivery projection)))
         (held (and (eq delivery 'start)
                    (seq-some (lambda (entry) (t3-shell-truthy (alist-get 'queueHeld (car entry)))) queued))))
    (when queued
      (let* ((header-map (when held
                           (let ((m (make-sparse-keymap)))
                             (set-keymap-parent m t3-shell-ui-button-map)
                             (define-key m (kbd "r") (lambda () (interactive) (t3-shell-queue-action "resume" nil)))
                             m)))
             (lines
              (cl-loop for (run . message) in queued
                       for n from 1
                       collect
                       (let* ((run-id (alist-get 'id run))
                              (map (make-sparse-keymap))
                              (send (lambda () (interactive) (t3-shell-queue-act (current-buffer) run-id delivery)))
                              (remove (lambda () (interactive) (t3-shell-queue-act (current-buffer) run-id 'remove)))
                              (up (lambda () (interactive) (t3-shell-queue-act (current-buffer) run-id 'up)))
                              (down (lambda () (interactive) (t3-shell-queue-act (current-buffer) run-id 'down)))
                              (line (concat "    "
                                            (propertize (format "%d. " n) 'face 't3-shell-markdown-bullet)
                                            (t3-shell-ui--first-line (alist-get 'text message) 70) "  "
                                            (when delivery
                                              (concat (t3-shell-ui-button (if (eq delivery 'start) "Start (s)" "Steer (s)") send) " "))
                                            (t3-shell-ui-button "Edit (e)" (lambda () (t3-shell-queue-edit run-id))) " "
                                            (t3-shell-ui-button "Remove (d)" remove)
                                            (if (t3-shell-ui-queue-before queued run-id 'up)
                                                (concat " " (t3-shell-ui-button "↑" up "Move up (M-<up>)")) "")
                                            (if (t3-shell-ui-queue-before queued run-id 'down)
                                                (concat " " (t3-shell-ui-button "↓" down "Move down (M-<down>)")) "")
                                            "\n")))
                         (set-keymap-parent map t3-shell-ui-button-map)
                         (when delivery (define-key map (kbd "s") send))
                         (define-key map (kbd "e") (lambda () (interactive) (t3-shell-queue-edit run-id)))
                         (define-key map (kbd "d") remove)
                         (define-key map (kbd "M-<up>") up)
                         (define-key map (kbd "M-<down>") down)
                         (when held
                           (define-key map (kbd "r") (lambda () (interactive) (t3-shell-queue-action "resume" nil))))
                         (add-text-properties 0 (length line) (list 't3-shell-queue run-id 'keymap map) line)
                         line)))
             (header (concat (propertize (format "  ◷ Queued (%d)" (length queued)) 'face 't3-shell-fragment-label)
                             (if held
                                 (concat "  " (t3-shell-ui-button "Resume queue (r)" (lambda () (t3-shell-queue-action "resume" nil))))
                               "")
                             "\n")))
        (when header-map
          (add-text-properties 0 (length header) (list 't3-shell-queue t 'keymap header-map) header))
        (concat header (mapconcat #'identity lines ""))))))

(declare-function t3-shell-open-attachment "t3-shell")
(declare-function t3-shell-open-html-render "t3-shell")
(declare-function t3-shell-requests-secret-card "t3-shell-requests")
(declare-function t3-shell-requests-link-card "t3-shell-requests")
(declare-function t3-shell-requests-feedback-card "t3-shell-requests")
(declare-function t3-shell-requests-move-card "t3-shell-requests")
(declare-function t3-shell-open-child-thread "t3-shell")

;;;; Turn timing (stock MessagesTimeline "Worked for", TimelineWorkGroupRows "Working for")

(defun t3-shell-ui--iso-seconds (iso)
  "ISO 8601 time ISO as float seconds, keeping fractions.
`date-to-time' drops them."
  (float-time (encode-time (iso8601-parse iso t))))

(defun t3-shell-ui-format-duration (ms)
  "Stock's formatDuration (shared/orchestrationTimingCopy.ts) for MS milliseconds."
  (cond
   ((or (not (numberp ms)) (< ms 0)) "0ms")
   ((< ms 1000) (format "%dms" (max 1 (round ms))))
   ((< ms 10000) (let ((s (/ (round ms 100) 10.0))) (if (= s (ffloor s)) (format "%ds" s) (format "%.1fs" s))))
   (t (let* ((total (round ms 1000)) (h (/ total 3600)) (m (/ (% total 3600) 60)) (s (% total 60)))
        (cond ((< total 60) (format "%ds" total))
              ((= h 0) (format "%dm %ds" m s))
              ((> m 0) (format "%dh %dm %ds" h m s))
              ((> s 0) (format "%dh %ds" h s))
              (t (format "%dh" h)))))))

(defun t3-shell-ui-working-seconds (start &optional now)
  "Stock's running-turn timer label for a run that started at ISO time START."
  (let ((seconds (max 0 (floor (- (or now (float-time)) (t3-shell-ui--iso-seconds start))))))
    (if (< seconds 60) (format "%ds" seconds) (t3-shell-ui-format-duration (* seconds 1000)))))

(defun t3-shell-ui--run-timing (run-id run latest rows-or-items)
  "The finished turn RUN-ID's timing line, or nil.
This is stock's MessagesTimeline fold rows.  RUN is its run record or nil,
LATEST non-nil for the thread's latest run, ROWS-OR-ITEMS the visible turn
rows or pre-filtered non-user items for RUN-ID.  The latest run uses its own
start and end; older turns run from their first entry to the end of their last;
an older interrupted turn gets no row."
  (unless (member (alist-get 'status run) '("running" "starting" "queued"))
    (t3-shell-ui--finished-run-timing run-id run latest rows-or-items)))

(defun t3-shell-ui--finished-run-timing (run-id run latest rows-or-items)
  "`t3-shell-ui--run-timing' of RUN-ID once RUN is no longer running.
RUN, LATEST and ROWS-OR-ITEMS are as there."
  (let* ((status (alist-get 'status run))
         (items (if (or (null rows-or-items) (assq 'item (car rows-or-items)))
                    (seq-filter (lambda (item) (and (equal (alist-get 'runId item) run-id)
                                                   (not (equal (alist-get 'type item) "user_message"))))
                                (mapcar (lambda (row) (alist-get 'item row)) rows-or-items))
                  rows-or-items))
         ;; Turn items carry startedAt/completedAt/updatedAt; a message ends when last updated.
         (item-start (lambda (item) (or (t3-shell-string (alist-get 'startedAt item)) (t3-shell-string (alist-get 'updatedAt item)))))
         (item-end (lambda (item) (if (equal (alist-get 'type item) "assistant_message")
                                      (t3-shell-string (alist-get 'updatedAt item))
                                    (or (t3-shell-string (alist-get 'completedAt item)) (funcall item-start item)))))
         (ms (cond
              ((and latest (t3-shell-string (alist-get 'startedAt run)) (t3-shell-string (alist-get 'completedAt run)))
               (* 1000 (- (t3-shell-ui--iso-seconds (alist-get 'completedAt run))
                          (t3-shell-ui--iso-seconds (alist-get 'startedAt run)))))
              ((and (not latest) (equal status "interrupted")) nil)
              (t (let ((first (and items (funcall item-start (car items))))
                       (ends (delq nil (mapcar item-end items))))
                   (and first ends
                        (* 1000 (- (apply #'max (mapcar #'t3-shell-ui--iso-seconds ends))
                                   (t3-shell-ui--iso-seconds first)))))))))
    (cond
     ((member status '("running" "starting" "queued")) nil)
     ((and latest (equal status "interrupted"))
      (if ms (format "You stopped after %s" (t3-shell-ui-format-duration ms)) "You stopped this response"))
     (ms (format "Worked for %s" (t3-shell-ui-format-duration ms))))))

(defcustom t3-shell-ui-tool-visibility 'show-all
  "Which tool calls a shell shows, as stock's \"Tool calls in chat\" setting.
Hide successful keeps failures; Hide all hides every command, edit and search;
Zen shows only prompts and final answers.  Approvals, questions and errors
always show.  Set it per buffer with `t3-shell-set-tool-visibility'."
  :type '(choice (const :tag "Show all" show-all) (const :tag "Hide successful" hide-successful)
                 (const :tag "Hide all" hide-all) (const :tag "Zen" zen))
  :group 't3-shell)
(make-variable-buffer-local 't3-shell-ui-tool-visibility)

(defvar-local t3-shell-ui-revealed-message nil
  "Message or item id that Zen shows anyway.
That is the target of the last quote or search jump. Stock's revealedMessageId.")

(defconst t3-shell-ui--zen-types
  '("user_message" "proposed_plan" "compaction" "fork" "handoff" "link_request" "secret_request"
    "feedback_request" "handoff_request"
    "run_interrupt_request" "run_interrupt_result" "user_input_request" "approval_request" "error"
    "system_notice" "notification" "checkpoint" "todo_list")
  "Rows Zen keeps besides final answers.")

(defun t3-shell-ui--workspace-preparation-p (item)
  "Non-nil when ITEM is stock's workspace preparation step.
This is stock's turnItemIsWorkspacePreparation."
  (pcase (alist-get 'type item)
    ("command_execution" (equal (alist-get 'input item) "Preparing workspace"))
    ("error" (and (equal (alist-get 'status item) "cancelled")
                  (equal (alist-get 'code (alist-get 'failure item)) "workspace_preparation_failed")))))

(defun t3-shell-ui--drop-repeated-errors (rows)
  "ROWS without each answer that the error after it repeats word for word.
Claude Code gives an API error as its answer and as the turn's failure."
  (let (kept)
    (dolist (row rows)
      (let* ((item (alist-get 'item row)) (before (alist-get 'item (car kept)))
             (message (and (equal (alist-get 'type item) "error") (alist-get 'message (alist-get 'failure item)))))
        (when (and (t3-shell-string message)
                   (equal (alist-get 'type before) "assistant_message")
                   (equal (alist-get 'runId before) (alist-get 'runId item))
                   ;; T3 0.1.19 prefixes this failure with the provider name.
                   (let ((answer (string-trim (or (t3-shell-string (alist-get 'text before)) "")))
                         (failure (string-trim message)))
                     (or (equal failure answer) (equal failure (concat "Claude Code: " answer))))
                   ;; Someone jumped to it from a search.
                   (not (and t3-shell-ui-revealed-message
                             (member t3-shell-ui-revealed-message (list (alist-get 'id before) (alist-get 'messageId before))))))
          (pop kept))
        (push row kept)))
    (nreverse kept)))

(defun t3-shell-ui--visible-rows (rows projection)
  "ROWS that `t3-shell-ui-tool-visibility' shows for PROJECTION.
Like stock, workspace preparation is hidden unless it deferred work."
  (setq rows (seq-remove (lambda (row) (let ((item (alist-get 'item row)))
                                         (and (t3-shell-ui--workspace-preparation-p item)
                                              (not (t3-shell-truthy (alist-get 'deferredWork item))))))
                         rows))
  (let ((mode t3-shell-ui-tool-visibility)
        (failures (append (alist-get 'displayToolFailures projection) nil)))
    (if (eq mode 'show-all) rows
      (let ((finals (make-hash-table :test #'equal)))
        (when (eq mode 'zen)
          ;; A run's final answer is its last assistant message once the run is no longer active.
          (let ((active (delq nil (mapcar (lambda (run) (and (member (alist-get 'status run) '("preparing" "starting" "running" "waiting"))
                                                             (alist-get 'id run)))
                                          (alist-get 'runs projection))))
                (last (make-hash-table :test #'equal)))
            (dolist (row rows)
              (let ((item (alist-get 'item row)))
                (when (equal (alist-get 'type item) "assistant_message")
                  (puthash (or (alist-get 'runId item) 'none) (alist-get 'id item) last))))
            (maphash (lambda (run id) (unless (member run active) (puthash id t finals))) last)))
        (seq-filter
         (lambda (row)
           (let* ((item (alist-get 'item row)) (type (alist-get 'type item))
                  (tool (member type t3-shell-ui--tool-types))
                  (failed (or (equal (t3-shell-ui--tool-status item) "failed") (member (alist-get 'sourceItemId row) failures))))
             (pcase mode
               ('hide-successful (or (not tool) failed (not (equal (alist-get 'status item) "completed"))))
               ('hide-all (not tool))
               ('zen (or (member type t3-shell-ui--zen-types)
                         (gethash (alist-get 'id item) finals)
                         (and t3-shell-ui-revealed-message
                              (member t3-shell-ui-revealed-message (list (alist-get 'id item) (alist-get 'messageId item))))))
               (_ t))))
         rows)))))

(defvar-local t3-shell-ui--inset ""
  "Display-only indentation of prompts and responses in this buffer.
Viewport view pages set it; the shell leaves its transcript flush left.")

(defvar-local t3-shell-ui--render-width nil
  "Table width used for the last transcript render.")

(defun t3-shell-ui--table-width ()
  "Fit tables to the narrowest window displaying this transcript.
Leave room for the display-only `t3-shell-ui--inset'.  A transcript that no
window shows keeps the width it had."
  (if-let* ((windows (get-buffer-window-list nil nil t)))
      (max 1 (- (apply #'min (mapcar #'window-body-width windows)) 1 (string-width t3-shell-ui--inset)))
    t3-shell-ui--render-width))

(defun t3-shell-ui--resize (_window)
  "Reflow a displayed transcript when its available width changes."
  (unless (equal t3-shell-ui--render-width (t3-shell-ui--table-width))
    (if (derived-mode-p 't3-shell-mode)
        (t3-shell-rerender)
      (t3-shell-viewport--render))))

(declare-function t3-shell-viewport--render "t3-shell-viewport")

(defvar-local t3-shell-ui--markdown-cache nil
  "Last render's Markdown and prompt entries by item, see `t3-shell-ui--cached'.")
(defvar-local t3-shell-ui--markdown-style nil
  "Rendering settings used for the buffer's Markdown cache.")

(defun t3-shell-ui--notes-current-p (notes)
  "Non-nil when what a render read, `t3-shell-markdown-notes' NOTES, is unchanged."
  (cl-every (pcase-lambda (`(,kind . ,note))
              (pcase kind
                ('width (equal (car note) t3-shell-ui--render-width))
                ('fold (eq (nth 2 note) (t3-shell-ui--folded-p (car note) (cadr note))))
                (_ (equal-including-properties
                    (nth 2 note) (funcall t3-shell-markdown-link-label-function (car note) (cadr note))))))
            notes))

(defun t3-shell-ui--noting-labeler ()
  "`t3-shell-markdown-link-label-function', noting each label it gives."
  (when-let* ((labeler t3-shell-markdown-link-label-function))
    (lambda (dest label)
      (let ((result (funcall labeler dest label)))
        (t3-shell-markdown-note (list 'label dest label result))
        result))))

(defun t3-shell-ui--cached (id key previous next render)
  "The string for item ID made from KEY, reusing its entry in PREVIOUS.
Otherwise call RENDER with the entry's last `t3-shell-markdown-state' if it
is otherwise current, or nil; it returns (STRING . STATE).  Keep the entry,
\(KEY STRING NOTES STATE), in NEXT."
  (let* ((cached (and previous (gethash id previous)))
         (current (and cached (t3-shell-ui--notes-current-p (nth 2 cached))))
         (entry (if (and current (equal key (car cached))) cached
                  (let* ((t3-shell-markdown-notes nil)
                         (made (funcall render (and current (nth 3 cached)))))
                    (list key (car made) t3-shell-markdown-notes (cdr made))))))
    (puthash id entry next)
    (nth 1 entry)))

(defun t3-shell-ui--cached-markdown (id text previous next)
  "Render TEXT under ID, reusing its entry in PREVIOUS and retaining it in NEXT.
Cache only the Markdown, not the row metadata, folds, approvals, or buttons.
Text that only grew is rendered from where it grew."
  (t3-shell-ui--cached
   id text previous next
   (lambda (state)
     (let* ((t3-shell-markdown-state state)
            (t3-shell-markdown-doc-id id)
            (t3-shell-markdown-link-label-function (t3-shell-ui--noting-labeler))
            (t3-shell-markdown-details-function
             (lambda (path summary body open)
               (let ((key (format "details:%s:%S" id path)))
                 (t3-shell-markdown-note (list 'fold key (not open) (t3-shell-ui--folded-p key (not open))))
                 (t3-shell-ui-fragment key nil summary nil nil body (not open)))))
            (rendered (t3-shell-markdown-render text)))
       (cons rendered t3-shell-markdown-state)))))

(defun t3-shell-ui--cached-prompt (item previous next)
  "The block of prompt ITEM, reusing its entry in PREVIOUS and keeping it in NEXT."
  (t3-shell-ui--cached
   (list 'prompt (alist-get 'id item))
   ;; Copy the item: callers may still edit this projection in place.
   (list (copy-tree item) t3-shell-ui-show-prompt-prefix t3-shell-ui-prompt-chips-function
         (t3-shell-ui--sender-key item)
         (bound-and-true-p t3-shell-links-card-width))
   previous next
   (lambda (_state)
     (let ((t3-shell-markdown-link-label-function (t3-shell-ui--noting-labeler)))
       (list (t3-shell-ui--user-block item))))))

(defun t3-shell-ui--work-items (items)
  "Return work in a completed run, keeping the last nonempty answer visible.
Without an answer leave the whole run visible.  Never fold request cards,
errors, proposed plans or changed-file summaries."
  (let ((answer (seq-find (lambda (item)
                            (and (equal (alist-get 'type item) "assistant_message")
                                 (t3-shell-string (alist-get 'text item))))
                          (reverse items))))
    (when answer
      (seq-filter (lambda (item)
                    (let ((type (alist-get 'type item)))
                      (and (not (eq item answer))
                           (or (member type t3-shell-ui--tool-types)
                               (member type '("todo_list" "assistant_message")))
                           (or (equal type "todo_list")
                               (not (member (alist-get 'status item) '("running" "pending" "waiting")))))))
                  items))))

(defun t3-shell-ui--turn-blocks (rows context)
  "Blocks of ROWS, one turn of a transcript, newest last.
CONTEXT is a plist of the whole render's state: :projection, :working (non-nil
only for the newest turn while it runs), :final (non-nil for the newest turn),
:owner, :picks, :pages, :sent, :runs-by-id, :items-by-run, :latest-run,
:worked and :timed (tables of run ids), and the Markdown generations
:previous and :next."
  (let* ((projection (plist-get context :projection))
         (working (plist-get context :working))
         (owner (plist-get context :owner))
         (pages (plist-get context :pages))
         (sent (plist-get context :sent))
         (runs-by-id (plist-get context :runs-by-id))
         (items-by-run (plist-get context :items-by-run))
         (latest-run (plist-get context :latest-run))
         (worked (plist-get context :worked))
         (timed (plist-get context :timed))
         (previous-markdown (plist-get context :previous))
         (next-markdown (plist-get context :next))
         (session (plist-get context :session))
         (replaced (and t3-shell-ui-fold-background-updates (t3-shell-ui--replaced-updates rows runs-by-id)))
         (parents (make-hash-table :test #'equal))
         (rows-by-id (make-hash-table :test #'equal))
         (blocks '())
         (group '()))
    (cl-labels
        ((flush (&optional last)
           (when group
             (let* ((items (nreverse group))
                    (key (concat "g:" (alist-get 'id (car items))))
                    (statuses (mapcar #'t3-shell-ui--tool-status items))
                    (running (seq-intersection statuses '("running" "pending" "waiting")))
                    (failed (seq-count (lambda (status) (equal status "failed")) statuses))
                    (stopped (seq-count (lambda (status) (member status '("interrupted" "cancelled"))) statuses))
                    (declined (seq-count (lambda (status) (equal status "declined")) statuses))
                    (status (cond (running "running")
                                  ((seq-every-p (lambda (s) (equal s (car statuses))) statuses) (car statuses))
                                  (t "mixed")))
                    (default-closed (not (and last working running t3-shell-expand-running-activity)))
                    (children (mapconcat
                               (lambda (item)
                                 (pcase-let* ((`(,item ,note) (t3-shell-ui--with-detail session item))
                                              (`(,label ,title ,right ,body) (t3-shell-ui-tool-label item)))
                                   (when note
                                     (setq body (concat body note))
                                     (unless (or t3-shell-ui-all-open
                                                 (and (> (length items) 1) (t3-shell-ui--folded-p key default-closed))
                                                 (t3-shell-ui--folded-p (concat "i:" (alist-get 'id item)) t))
                                       (push (gethash (alist-get 'id item) rows-by-id) t3-shell-ui--wanted-details)))
                                   (t3-shell-ui-fragment (concat "i:" (alist-get 'id item))
                                                         (t3-shell-ui--icon (t3-shell-ui--tool-status item))
                                                         label title right body t
                                                         (t3-shell-ui--settled-face (t3-shell-ui--tool-status item)))))
                               items "")))
               (if (= (length items) 1)
                   (push (cons key (concat children "\n")) blocks)
                 (push (cons key
                             (concat (t3-shell-ui-fragment
                                      key (t3-shell-ui--icon status) (t3-shell-ui-activity-summary items) nil
                                      (and (equal status "mixed")
                                           (string-join (delq nil (list (and (> failed 0) (format "%d failed" failed))
                                                                        (and (> stopped 0) (format "%d stopped" stopped))
                                                                        (and (> declined 0) (format "%d declined" declined))))
                                                        ", "))
                                      children default-closed
                                      (t3-shell-ui--settled-face status))
                                     "\n"))
                       blocks))
               (when-let* ((parent (gethash (alist-get 'id (car items)) parents)))
                 (put-text-property 0 (length (cdar blocks)) 't3-shell-work-parent parent (cdar blocks)))
               (setq group nil)))))
      (dolist (row rows)
        (let* ((item (alist-get 'item row))
               (type (alist-get 'type item))
               (id (alist-get 'id item))
               (source (alist-get 'sourceItemId row))
               (run-id (alist-get 'runId item)))
          ;; Work after a prompt, a steer included, never hides behind a
          ;; header above it: that header may be on an earlier viewport page.
          (when (equal type "user_message") (clrhash parents))
          ;; The turn's time leads its work, as stock's fold row does.
          (when-let* (run-id
                      ((not (equal type "user_message")))
                      ((not (gethash run-id timed)))
                      ((gethash run-id worked))
                      (line (t3-shell-ui--run-timing run-id (gethash run-id runs-by-id)
                                                     (equal run-id latest-run) (gethash run-id items-by-run))))
            (puthash run-id t timed)
            (flush)
            (let* ((key (concat "t:" run-id))
                   (work (and (equal (alist-get 'status (gethash run-id runs-by-id)) "completed")
                              (eq t3-shell-ui-tool-visibility 'show-all)
                              (t3-shell-ui--work-items (gethash run-id items-by-run)))))
              (dolist (entry work) (puthash (alist-get 'id entry) key parents))
              (push (cons key (if work
                                  (concat (t3-shell-ui--fold-header
                                           key nil line nil nil t (if (t3-shell-ui--folded-p key t) "▶ " "▼ ")
                                           't3-shell-activity-settled)
                                          "\n")
                                (t3-shell-ui--notice line)))
                    blocks)))
          (cond
           ((and (equal type "dynamic_tool") source (cdr (assoc-string source pages)))
            ;; Stock frames an html_render result as its page; Emacs opens a local copy.
            (flush)
            (let ((page (cdr (assoc-string source pages))))
              (push (cons id (concat (propertize (format "  ▣ HTML page: %s  " (or (t3-shell-string (alist-get 'title page)) "HTML"))
                                                 'face 't3-shell-fragment-label)
                                     (t3-shell-ui-button "Open rendered page" (lambda () (t3-shell-open-html-render source))
                                                         "Download the page and open the local copy in a browser")
                                     "\n\n"))
                    blocks)))
           ((and (equal type "dynamic_tool") source (cdr (assoc-string source sent)))
            (flush)
            (push (cons id (concat (t3-shell-ui--cached-markdown id (cdr (assoc-string source sent)) previous-markdown next-markdown) "\n")) blocks))
           ((and (equal type "command_execution") (string-match-p "workspace-preparation" (or id "")))
            (flush)
            (push (cons id (t3-shell-ui--notice (concat (t3-shell-ui--icon (alist-get 'status item)) " "
                                                        (or (t3-shell-string (alist-get 'input item)) "Preparing workspace"))))
                  blocks))
           ((and (gethash id parents) (t3-shell-ui--folded-p (gethash id parents) t))
            (flush))
           ((member type t3-shell-ui--tool-types)
            (when (and group (not (equal run-id (alist-get 'runId (car group))))) (flush))
            (puthash id row rows-by-id)
            (push item group))
           (t
            (flush)
            (when-let* ((text
                         (pcase type
                           ("user_message" (t3-shell-ui--cached-prompt item previous-markdown next-markdown))
                           ("assistant_message"
                            (let ((text (alist-get 'text item)))
                              (when (t3-shell-string text)
                                (let ((block (concat (t3-shell-ui--cached-markdown id text previous-markdown next-markdown) "\n")))
                                  (when (member id replaced)
                                    (setq block (concat (t3-shell-ui-fragment (concat "i:" id) nil (t3-shell-ui--first-line text 90)
                                                                              nil nil block t 't3-shell-dim)
                                                        "\n")))
                                  ;; A growing answer's time would change with every chunk.
                                  (if (equal (alist-get 'status item) "completed")
                                      (t3-shell-ui--with-time block "Answered" (alist-get 'updatedAt item))
                                    block)))))
                           ("proposed_plan"
                            (concat (propertize "  ☰ Proposed plan" 'face 't3-shell-fragment-label)
                                    "  "
                                    (t3-shell-ui-button "Export plan" #'t3-shell-export-plan
                                                        "Copy, download, or save this proposed plan")
                                    "  "
                                    (t3-shell-ui-button "Copy plan" (lambda () (t3-shell-export-plan "Copy to clipboard"))
                                                        "Copy this plan's Markdown")
                                    "\n\n"
                                    (let* ((markdown (or (alist-get 'markdown item) "")) (fold (concat "plan:" id))
                                           (long (t3-shell-ui--plan-long-p markdown)) (closed (and long (t3-shell-ui--folded-p fold t)))
                                           (text (concat (t3-shell-ui--cached-markdown
                                                          (if closed (concat "start:" id) id)
                                                          (if closed (t3-shell-ui--plan-start markdown) markdown)
                                                          previous-markdown next-markdown)
                                                         "\n")))
                                      (if long (concat (t3-shell-ui--fold-text fold text "  " "Show the whole plan") "\n") text))))
                           ("todo_list" (t3-shell-ui--plan-block item))
                           ("approval_request"
                            (t3-shell-ui-approval-block item (t3-shell-ui--pending-request projection (alist-get 'requestId item)) owner))
                           ("user_input_request"
                            (t3-shell-ui-question-block item (t3-shell-ui--pending-request projection (alist-get 'requestId item)) owner
                                                        (cdr (assoc (alist-get 'requestId item) (plist-get context :picks)))
                                                        (plist-get context :staged)))
                           ("error" (t3-shell-ui--error-block item))
                           ("checkpoint" (t3-shell-ui--checkpoint-block item))
                           ("run_interrupt_request" (t3-shell-ui--stop-request item projection))
                           ("run_interrupt_result" (t3-shell-ui--notice (concat "⏹ " (alist-get 'message item))))
                           ("notification"
                            ;; Stock's work row for a background outcome: its summary, and what it
                            ;; reported when opened.
                            (let ((icon (pcase (alist-get 'outcome item) ("completed" "✓") ("failed" "✗") (_ "–")))
                                  (summary (or (t3-shell-string (alist-get 'summary item)) (alist-get 'message item) ""))
                                  (detail (t3-shell-string (alist-get 'detail item))))
                              (when detail
                                (setq summary (string-replace detail (t3-shell-ui-command-text detail) summary)))
                              (if (and detail (not (equal (string-trim detail) (string-trim summary))))
                                  (concat (t3-shell-ui-fragment (concat "i:" id) icon (t3-shell-ui--first-line summary 90) nil nil
                                                                (t3-shell-ui--output detail) t 't3-shell-dim)
                                          "\n")
                                (t3-shell-ui--notice (concat icon " " summary)))))
                           ("system_notice" (t3-shell-ui--system-notice item))
                           ("compaction" (t3-shell-ui--compaction item))
                           ("handoff" (t3-shell-ui--handoff item))
                           ("fork" (t3-shell-ui--notice (concat "⑂ " (or (t3-shell-string (alist-get 'title item)) "Forked"))))
                           ("thread_created" (t3-shell-ui--notice (format "⑂ Started thread with %s" (alist-get 'targetModel item))))
                           ("secret_request" (t3-shell-requests-secret-card item (alist-get 'visibility row)))
                           ("link_request" (t3-shell-requests-link-card item (alist-get 'visibility row)))
                           ("feedback_request" (t3-shell-requests-feedback-card item (alist-get 'visibility row)))
                           ("handoff_request" (t3-shell-requests-move-card item (alist-get 'visibility row))))))
              ;; At-point commands (fork, rewind) read the visible row back from the text.
              (push (cons id (propertize text 't3-shell-work-parent (gethash id parents)
                                         't3-shell-row
                                         `((sourceThreadId . ,(alist-get 'sourceThreadId row))
                                           (sourceItemId . ,(alist-get 'sourceItemId row))
                                           (item . ((id . ,id) (type . ,type) (status . ,(alist-get 'status item))
                                                    (runId . ,(alist-get 'runId item))
                                                    ,@(when-let* ((intent (alist-get 'inputIntent item)))
                                                        `((inputIntent . ,intent))))))))
                    blocks))))))
      ;; The next turn's prompt clears `parents' before it flushes this group.
      (unless (plist-get context :final) (clrhash parents))
      (flush t))
    (nreverse blocks)))

(defvar-local t3-shell-ui--turn-cache nil
  "Blocks of the last render's turns, as (SETTINGS MARKDOWN . TABLE).
SETTINGS are the render settings they depend on and MARKDOWN the Markdown
generation they registered in.  TABLE maps a turn's first item id to
\(KEY BLOCKS TIMED ENTRIES NOTES): KEY is everything the turn's blocks were
built from, TIMED the run ids it timed, ENTRIES its cached items by id and
NOTES what its other rows read, see `t3-shell-ui--notes-current-p'.")

(defun t3-shell-ui--turn-current-p (entry previous-markdown)
  "Check ENTRY against PREVIOUS-MARKDOWN and what its render read."
  (and (cl-every (lambda (cell)
                   (and (eq (gethash (car cell) previous-markdown) (cdr cell))
                        (t3-shell-ui--notes-current-p (nth 2 (cdr cell)))))
                 (nth 3 entry))
       (t3-shell-ui--notes-current-p (nth 4 entry))))

(defun t3-shell-ui-invalidate-cache ()
  "Forget this buffer's rendered Markdown and turn blocks, and reload its images.
Call it when something a render read has changed behind its back; then redraw."
  (setq t3-shell-ui--turn-cache nil t3-shell-ui--markdown-cache nil)
  (t3-shell-figures-reload-images))

(defun t3-shell-ui--turns (rows)
  "ROWS split into turns, each starting at a prompt, oldest first.
Rows before the first prompt form a turn of their own."
  (let ((turns '()) (turn '()))
    (dolist (row rows)
      (when (and turn (equal (alist-get 'type (alist-get 'item row)) "user_message"))
        (push (nreverse turn) turns)
        (setq turn nil))
      (push row turn))
    (when turn (push (nreverse turn) turns))
    (nreverse turns)))

(defun t3-shell-ui--worked-runs (rows pages sent)
  "Table of the run ids in ROWS that did tool work.
Stock folds a turn's work under its time; a turn with no tool work gets no row.
PAGES and SENT are the projection's html pages and sent messages by source."
  (let ((worked (make-hash-table :test #'equal)))
    (dolist (row rows)
      (let ((item (alist-get 'item row)))
        (when-let* (((member (alist-get 'type item) t3-shell-ui--tool-types))
                    ((not (string-match-p "workspace-preparation" (or (alist-get 'id item) ""))))
                    ;; Pages and send_to_user messages are not tool work.
                    ((let ((source (alist-get 'sourceItemId row)))
                       (not (and (stringp source)
                                 (or (cdr (assoc-string source pages)) (cdr (assoc-string source sent)))))))
                    (run (alist-get 'runId item)))
          (puthash run t worked))))
    worked))

(defun t3-shell-ui--turn-key (rows context)
  "Everything the blocks of turn ROWS read from CONTEXT besides render settings."
  (let ((runs '()) (sources '()) (requests '()) (details '()) (session (plist-get context :session)))
    (dolist (row rows)
      (let* ((item (alist-get 'item row))
             (run (alist-get 'runId item))
             (source (alist-get 'sourceItemId row)))
        (when (and session (t3-shell-ui--detail-omitted-p item))
          (push (cons (t3-shell-env-ready-p (t3-shell-session-env session)) (t3-shell-ui--detail session item)) details))
        (when (and run (not (member run runs))) (push run runs))
        (when (stringp source)
          (when-let* ((entry (or (assoc-string source (plist-get context :pages))
                                 (assoc-string source (plist-get context :sent)))))
            (push entry sources)))
        (pcase (alist-get 'type item)
          ("user_message" (push (t3-shell-ui--sender-key item) details))
          ("system_notice" (push (t3-shell-ui--mcp-signed-in-p item) details))
          ("run_interrupt_request" (push (t3-shell-ui--stoppable-run (plist-get context :projection)) details)))
        (when (member (alist-get 'type item) '("approval_request" "user_input_request"))
          (push (list (t3-shell-ui--pending-request (plist-get context :projection) (alist-get 'requestId item))
                      (plist-get context :staged)
                      (cdr (assoc (alist-get 'requestId item) (plist-get context :picks))))
                requests))))
    (list rows
          (mapcar (lambda (run)
                    (list run (gethash run (plist-get context :runs-by-id))
                          (equal run (plist-get context :latest-run))
                          (gethash run (plist-get context :items-by-run))
                          (gethash run (plist-get context :worked))
                          (gethash run (plist-get context :timed))))
                  runs)
          sources requests details (and requests (plist-get context :owner))
          (plist-get context :working) (plist-get context :final))))

(defun t3-shell-ui--fold-settings ()
  "This buffer's fold overrides as a sorted alist."
  (let (pairs)
    (when (hash-table-p t3-shell-ui--folds)
      (maphash (lambda (k v) (push (cons k v) pairs)) t3-shell-ui--folds))
    (sort pairs (lambda (a b) (string< (format "%s" (car a)) (format "%s" (car b)))))))

(defun t3-shell-ui--answers-for-another-p (session)
  "Whether SESSION's thread works for another thread, perhaps on another server."
  (let ((thread (or (t3-shell-session-row session) (t3-shell-session-thread session))))
    (or (t3-shell-row-parent (t3-shell-session-env session) thread)
        (t3-shell-row-delegator (t3-shell-session-env session) thread))))

(defun t3-shell-ui-blocks (projection history &optional working session)
  "Turn PROJECTION into a list of (KEY . STRING) blocks.
HISTORY is paging metadata; WORKING is non-nil while a turn runs.
SESSION, when supplied, gives the request cards of a subagent, side chat or
delegated task their owner.
Turns whose rows and settings are unchanged since this buffer's last render
reuse their blocks."
  (let* ((owner (when (and session (t3-shell-ui--answers-for-another-p session)
                           (seq-some (lambda (r) (equal "pending" (alist-get 'status r)))
                                     (alist-get 'runtimeRequests projection)))
                  (t3-shell-request-owner-label (t3-shell-session-env session)
                                               `((title . ,(t3-shell-session-title session))))))
         (t3-shell-markdown-table-width (t3-shell-ui--table-width))
         (style (list t3-shell-markdown-fontify-limit t3-shell-markdown-languages
                      t3-shell-markdown-link-label-function t3-shell-markdown-link-map
                      custom-enabled-themes))
         (caching (not t3-shell-ui-all-open))
         ;; Entries recheck their folds, so an all-open render may read them too.
         (previous-markdown (and (equal style t3-shell-ui--markdown-style)
                                 t3-shell-ui--markdown-cache))
         ;; One generation, so unloaded/replaced history does not retain old strings.
         (next-markdown (make-hash-table :test #'equal))
         (rows (t3-shell-ui--drop-repeated-errors
                (t3-shell-ui--visible-rows (alist-get 'visibleTurnItems projection) projection)))
         (sent (alist-get 'sentMessages projection))
         (pages (alist-get 'htmlRenders projection))
         (runs (alist-get 'runs projection))
         (runs-by-id (let ((ht (make-hash-table :test #'equal)))
                       (dolist (r (append runs nil)) (puthash (alist-get 'id r) r ht))
                       ht))
         (items-by-run (let ((ht (make-hash-table :test #'equal)))
                         (dolist (row rows)
                           (let ((item (alist-get 'item row)))
                             (when-let* ((rid (alist-get 'runId item))
                                         ((not (equal (alist-get 'type item) "user_message"))))
                               (push item (gethash rid ht)))))
                         (maphash (lambda (k v) (puthash k (nreverse v) ht)) ht)
                         ht))
         (latest-run (alist-get 'id (car (last (seq-filter (lambda (r) (t3-shell-string (alist-get 'startedAt r))) runs)))))
         (timed (make-hash-table :test #'equal))
         (t3-shell-ui--wanted-details nil)
         (t3-shell-ui--checkout (t3-shell-ui--session-checkout session))
         (context (list :projection projection :session session :owner owner :pages pages :sent sent
                        :picks (and session (t3-shell-session-picks session))
                        :staged (mapcar (lambda (file) (file-name-nondirectory (plist-get file :path)))
                                        (and session (fboundp 't3-shell-compose-draft-files) (t3-shell-compose-draft-files session)))
                        :runs-by-id runs-by-id :items-by-run items-by-run :latest-run latest-run
                        :worked (t3-shell-ui--worked-runs rows pages sent) :timed timed
                        :previous previous-markdown))
         ;; Render settings a turn's blocks depend on beyond its own rows.
         (settings (list style t3-shell-ui--checkout (t3-shell-ui--fold-settings) t3-shell-ui-show-prompt-prefix
                         t3-shell-ui-tool-visibility t3-shell-ui-fold-background-updates t3-shell-expand-running-activity
                         t3-shell-tool-output-limit t3-shell-ui-checkpoint-files-shown
                         t3-shell-ui-t3-tool-labels t3-shell-ui-prompt-chips-function
                         (bound-and-true-p t3-shell-links-card-width)))
         (cache t3-shell-ui--turn-cache)
         (old (and caching previous-markdown cache
                   (equal (car cache) settings) (eq (cadr cache) previous-markdown)
                   (cddr cache)))
         (table (make-hash-table :test #'equal))
         (turns (t3-shell-ui--turns rows))
         (blocks '()))
    (setq t3-shell-ui--render-width t3-shell-markdown-table-width)
    (when (or (t3-shell-truthy (alist-get 'hasMoreHistory history)) (alist-get 'historyCursor history))
      (push (cons "history"
                  (concat (if (t3-shell-truthy (alist-get 'loading history))
                              (propertize "  ◔ Loading earlier messages…" 'face 't3-shell-dim)
                            (t3-shell-ui-button "Earlier messages" #'t3-shell-load-earlier "Load the previous page of history"))
                          "\n\n"))
            blocks))
    (while turns
      (let* ((turn (pop turns))
             (id (alist-get 'id (alist-get 'item (car turn))))
             (turn-context (append (list :working (and working (null turns)) :final (null turns))
                                   context))
             (key (t3-shell-ui--turn-key turn turn-context))
             (entry (and old (gethash id old))))
        (unless (and entry (equal (car entry) key)
                     (t3-shell-ui--turn-current-p entry previous-markdown))
          (let* ((entries (make-hash-table :test #'equal))
                 ;; Tool rows render some Markdown outside the cache.
                 (t3-shell-markdown-notes nil)
                 (t3-shell-markdown-link-label-function (t3-shell-ui--noting-labeler))
                 (built (t3-shell-ui--turn-blocks turn (append (list :next entries) turn-context)))
                 cells)
            (maphash (lambda (k v) (push (cons k v) cells)) entries)
            ;; Copy the key: callers may still edit this projection in place.
            (setq entry (list (copy-tree key t) built
                              (delq nil (mapcar (lambda (run) (and (not (nth 5 run)) (gethash (car run) timed)
                                                                   (car run)))
                                                (nth 1 key)))
                              cells t3-shell-markdown-notes))))
        (dolist (run (nth 2 entry)) (puthash run t timed))
        (dolist (cell (nth 3 entry)) (puthash (car cell) (cdr cell) next-markdown))
        (puthash id entry table)
        (setq blocks (append (reverse (nth 1 entry)) blocks))))
    (when-let* ((queue (t3-shell-ui--queue-block projection)))
      (push (cons "queue" (concat queue "\n")) blocks))
    (dolist (card (t3-shell-ui--child-approval-blocks projection session)) (push card blocks))
    (when caching
      (setq t3-shell-ui--markdown-style style t3-shell-ui--markdown-cache next-markdown
            t3-shell-ui--turn-cache (cons settings (cons next-markdown table)))
      (dolist (row t3-shell-ui--wanted-details) (t3-shell-ui-load-detail session row)))
    (t3-shell-ui--space-notices (t3-shell-ui--drop-repeated-notices (nreverse blocks)))))

(defun t3-shell-ui--drop-repeated-notices (blocks)
  "BLOCKS without a notice that repeats the one before it.
For example an interrupt request and its result."
  (let ((previous nil))
    (seq-remove (lambda (block)
                  (prog1 (and previous (get-text-property 0 't3-shell-notice (cdr block))
                              (equal (substring-no-properties (cdr block)) previous))
                    (setq previous (and (get-text-property 0 't3-shell-notice (cdr block))
                                        (substring-no-properties (cdr block))))))
                blocks)))

;;;; Applying blocks to the buffer

(defun t3-shell-ui--mirror-faces (string)
  "Copy STRING's `face' runs to `font-lock-face' and return STRING.
Global Font Lock strips plain `face' properties; `font-lock-face' survives it."
  (let ((pos 0) (end (length string)))
    (while (< pos end)
      (let ((next (next-single-property-change pos 'face string end))
            (face (get-text-property pos 'face string)))
        (when (and face (not (get-text-property pos 'font-lock-face string)))
          (put-text-property pos next 'font-lock-face face string))
        (setq pos next))))
  string)

(defun t3-shell-ui--shift-undo (delta)
  "Shift positions in `buffer-undo-list' by DELTA, in place.
Do this after the transcript above the input changed.  Every undo entry belongs
to the input, which lies after the rewritten transcript.  Changing the entries
in place keeps the list's own conses, by which `undo-equiv-table' and
`pending-undo-list' know what was undone."
  (unless (or (eq buffer-undo-list t) (zerop delta))
    (let ((tail buffer-undo-list)
          (range (lambda (cell)
                   (cl-incf (car cell) delta)
                   (cl-incf (cdr cell) delta))))
      (while tail
        (pcase (car tail)
          ((pred integerp) (cl-incf (car tail) delta))
          ((and entry `(,(pred integerp) . ,(pred integerp))) (funcall range entry))
          ((and entry `(,(pred stringp) . ,(and pos (pred integerp))))
           (setcdr entry (if (< pos 0) (- pos delta) (+ pos delta))))
          ((and entry `(nil ,_ ,_ ,(pred integerp) . ,(pred integerp)))
           (funcall range (nthcdr 3 entry)))
          ((and entry `(apply ,(pred integerp) ,(pred integerp) ,(pred integerp) . ,_))
           (cl-incf (nth 2 entry) delta)
           (cl-incf (nth 3 entry) delta)))
        (setq tail (cdr tail))))))

(defun t3-shell-ui--block-at (pos)
  "Index of the block containing POS, or nil."
  (when t3-shell-ui--blocks
    (let ((found nil))
      (cl-loop for i from (1- (length t3-shell-ui--blocks)) downto 0
               when (<= (marker-position (nth 2 (aref t3-shell-ui--blocks i))) pos)
               do (setq found i) and return nil)
      found)))

;;;;; Text that did not change

;; A redraw keeps every character it can: what stays in the buffer keeps point,
;; the region, window starts and markers on the text they were on.

(defun t3-shell-ui--common-prefix (a b)
  "The number of characters strings A and B start with alike."
  (let ((result (compare-strings a nil nil b nil nil)))
    (if (eq result t) (length a) (1- (abs result)))))

(defun t3-shell-ui--common-suffix (a b limit)
  "The number of characters, at most LIMIT, strings A and B end with alike."
  (let ((low 0) (high limit) (a-end (length a)) (b-end (length b)))
    (while (< low high)
      (let ((middle (- high (/ (- high low) 2))))
        (if (eq t (compare-strings a (- a-end middle) nil b (- b-end middle) nil))
            (setq low middle)
          (setq high (1- middle)))))
    low))

(defun t3-shell-ui--unique-lines (text)
  "Map each nonblank line that TEXT holds once to its position."
  (let ((lines (make-hash-table :test #'equal)) (pos 0))
    (while (< pos (length text))
      (let* ((end (1+ (or (string-search "\n" text pos) (1- (length text)))))
             (line (substring-no-properties text pos end)))
        (unless (string-blank-p line)
          (puthash line (if (gethash line lines) 'repeated pos) lines))
        (setq pos end)))
    lines))

(defun t3-shell-ui--common-lines (old new)
  "The lines strings OLD and NEW each hold once, in an order both have.
Each is (OLD-POS NEW-POS LENGTH).  This is a patience diff's anchor step."
  (let ((positions (t3-shell-ui--unique-lines new)) pairs piles)
    (maphash (lambda (line at)
               (let ((to (gethash line positions)))
                 (when (and (integerp at) (integerp to)) (push (list at to (length line)) pairs))))
             (t3-shell-ui--unique-lines old))
    ;; The longest run of pairs ascending in both: each pile's top is a pair and
    ;; the best chain before it.  PILES holds the pile tops, last pile first.
    (dolist (pair (sort pairs :key #'car))
      (let ((cell piles) (after nil))
        (while (and cell (> (cadr (caar cell)) (cadr pair)))
          (setq after cell cell (cdr cell)))
        (let ((chain (cons pair (car cell))))
          (if after (setcar after chain) (push chain piles)))))
    (reverse (car piles))))

(defun t3-shell-ui--hunks (old new)
  "What turns string OLD into NEW: a list of (FROM TO NEW-FROM NEW-TO)."
  (let* ((shorter (min (length old) (length new)))
         (prefix (t3-shell-ui--common-prefix old new))
         (suffix (t3-shell-ui--common-suffix old new (- shorter prefix)))
         (old-end (- (length old) suffix)) (new-end (- (length new) suffix))
         (from prefix) (to prefix) hunks
         (add (lambda (old-to new-to)
                (when (or (< from old-to) (< to new-to))
                  (let* ((a (substring old from old-to)) (b (substring new to new-to))
                         (start (t3-shell-ui--common-prefix a b))
                         (end (t3-shell-ui--common-suffix a b (- (min (length a) (length b)) start))))
                    (when (or (< (+ start end) (length a)) (< (+ start end) (length b)))
                      (push (list (+ from start) (- old-to end) (+ to start) (- new-to end)) hunks)))))))
    (when (and (< from old-end) (< to new-end))
      (pcase-dolist (`(,at ,new-at ,length)
                     (t3-shell-ui--common-lines (substring old from old-end) (substring new to new-end)))
        (funcall add (+ prefix at) (+ prefix new-at))
        (setq from (+ prefix at length) to (+ prefix new-at length))))
    (funcall add old-end new-end)
    (nreverse hunks)))

(defun t3-shell-ui--decorate (string)
  "A copy of STRING as the transcript shows it: read-only, faces and tables fixed."
  (let ((string (t3-shell-markdown-align-tables (t3-shell-ui--mirror-faces (copy-sequence string)))))
    (add-text-properties 0 (length string) '(read-only t front-sticky (read-only) rear-nonsticky nil) string)
    string))

(defun t3-shell-ui-filter-substring (beg end &optional delete)
  "The text from BEG to END for a kill or copy, deleting it when DELETE.
Transcript text is plain, so it takes no faces, links or indentation to
another buffer.  Input text keeps its properties: they hold references."
  (let* ((input (bound-and-true-p t3-shell--input-start))
         (plain (if input (max 0 (- (min end input) beg)) (- end beg)))
         (text (if delete (delete-and-extract-region beg end) (buffer-substring beg end))))
    (set-text-properties 0 plain nil text)
    text))

(defvar t3-shell-ui--places nil
  "Markers for point, mark and each window during `t3-shell-ui-update'.")

(defun t3-shell-ui--replace (from to text)
  "Replace the buffer text from FROM to TO with TEXT.
A place inside it keeps its distance from FROM.  Text added before a whole
line moves places at that line along with it."
  (let ((lost (cl-loop for place in t3-shell-ui--places
                       when (< from place to)
                       collect (cons place (min (+ from (max 0 (1- (length text)))) (marker-position place))))))
    (goto-char from)
    (if (and (= from to) (bolp)) (insert-before-markers text) (insert text))
    (delete-region (point) (+ (point) (- to from)))
    (pcase-dolist (`(,place . ,pos) lost) (set-marker place pos))))

(defun t3-shell-ui--restyle (start old from new to length)
  "Give LENGTH characters of the block at START the text properties of NEW.
They are shown with OLD's properties, start at FROM in OLD and at TO in NEW,
and are the same characters in both."
  (let ((pos 0) (part (lambda (string at pos end) (substring string (+ at pos) (+ at end)))))
    (while (< pos length)
      (let ((end (min length (+ pos 4096))))
        ;; The common case, compared whole.
        (unless (equal-including-properties (funcall part old from pos end) (funcall part new to pos end))
          (while (< pos end)
            (let* ((next (min (- (next-property-change (+ from pos) old (+ from end)) from)
                              (- (next-property-change (+ to pos) new (+ to end)) to)))
                   (text (funcall part new to pos next)))
              (unless (equal-including-properties (funcall part old from pos next) text)
                (set-text-properties (+ start to pos) (+ start to next)
                                     (text-properties-at 0 (t3-shell-ui--decorate text))))
              (setq pos next))))
        (setq pos end)))))

(defun t3-shell-ui--edit-block (start old new)
  "Turn the block OLD at START into NEW, leaving alone what they share."
  (let ((from 0) (to 0))
    (pcase-dolist (`(,old-from ,old-to ,new-from ,new-to) (t3-shell-ui--hunks old new))
      (t3-shell-ui--restyle start old from new to (- old-from from))
      (t3-shell-ui--replace (+ start new-from) (+ start new-from (- old-to old-from))
                            (t3-shell-ui--decorate (substring new new-from new-to)))
      (setq from old-to to new-to))
    (t3-shell-ui--restyle start old from new to (- (length old) from))))

(defun t3-shell-ui--apply-blocks (old new first)
  "Turn the blocks OLD on show into the vector NEW, alike before index FIRST.
Return the new value of `t3-shell-ui--blocks'."
  (let ((last-old (make-hash-table :test #'equal)) (last-new (make-hash-table :test #'equal))
        (i first) (j first) (old-count (length old)) (new-count (length new)) (shown '()) (homeless '())
        (pos (if (< first (length old)) (marker-position (nth 2 (aref old first)))
               (marker-position t3-shell-ui--end))))
    (cl-loop for n from first below old-count do (puthash (car (aref old n)) n last-old))
    (cl-loop for n from first below new-count do (puthash (car (aref new n)) n last-new))
    (while (or (< i old-count) (< j new-count))
      (let* ((block (and (< i old-count) (aref old i)))
             (next (and (< j new-count) (aref new j)))
             (same (and block next (equal (car block) (car next)))))
        (if (and block (not same)
                 (or (null next)
                     (< (gethash (car block) last-new -1) j)
                     ;; Both stay but changed places: this one goes and comes back.
                     (>= (gethash (car next) last-old -1) i)))
            (let ((end (+ pos (length (nth 1 block)))))
              ;; Places in a block that went stay where it was, before its successor.
              (dolist (place t3-shell-ui--places)
                (when (and (<= pos place) (< place end)) (push (cons place pos) homeless)))
              (t3-shell-ui--replace pos end "")
              (cl-incf i))
          (let ((text (cdr next)))
            (unless (and same (equal-including-properties (nth 1 block) text))
              (if same (t3-shell-ui--edit-block pos (nth 1 block) text)
                (t3-shell-ui--replace pos pos (t3-shell-ui--decorate text)))
              (t3-shell-figures-apply pos (+ pos (length text))))
            (push (cons next pos) shown)
            (cl-incf pos (length text))
            (when same (cl-incf i))
            (cl-incf j)))))
    (set-marker t3-shell-ui--end pos)
    (cl-loop for n from first below old-count do (set-marker (nth 2 (aref old n)) nil))
    (pcase-dolist (`(,place . ,at) homeless) (set-marker place at))
    (vconcat (seq-take (append old nil) first)
             (mapcar (lambda (entry) (list (caar entry) (cdar entry) (copy-marker (cdr entry))))
                     (nreverse shown)))))

;; The text a window starts on can go away: rewound turns, or a new thread's introduction.  The
;; start that Emacs keeps for a hidden buffer moves down with text added above it.  Either way
;; the transcript would be out of sight above empty lines.
(defun t3-shell-ui-fill-window (window)
  "If WINDOW has room left below the end of its buffer, show more from above."
  (with-current-buffer (window-buffer window)
    (save-excursion
      (goto-char (point-max))
      (vertical-motion (- 1 (window-body-height window)) window)
      (when (< (point) (window-start window)) (set-window-start window (point) t)))))

(defun t3-shell-ui-update (blocks)
  "Show BLOCKS, a list of (KEY . STRING), above the prompt.
Rewrite only the text that differs, so point, the region and every window
stay on the text they are on; one after the last line stays there.
One on a queued prompt stays on that prompt when the queue changes."
  (save-restriction
    (widen)
    (t3-shell-ui--update blocks)))

(defun t3-shell-ui--update (blocks)
  "Do `t3-shell-ui-update' with BLOCKS in a widened buffer."
  (let* ((old t3-shell-ui--blocks)
         (new (vconcat blocks))
         (first (let ((i 0))
                  (while (and (< i (length old)) (< i (length new))
                              (equal (car (aref new i)) (car (aref old i)))
                              (equal-including-properties (cdr (aref new i)) (nth 1 (aref old i))))
                    (cl-incf i))
                  i)))
    (unless (= first (length old) (length new))
      (let* ((inhibit-read-only t)
             (size (buffer-size))
             (end (marker-position t3-shell-ui--end))
             (point (point-marker))
             (queued (t3-shell-ui--queue-place point))
             (mark (and (mark t) (copy-marker (mark t))))
             (windows (mapcar (lambda (window)
                                (list window (copy-marker (window-start window)) (copy-marker (window-point window))
                                      (< (window-start window) end)
                                      (t3-shell-ui--queue-place (window-point window))))
                              (get-buffer-window-list nil nil t)))
             (t3-shell-ui--places (delq nil (append (list point mark) (mapcan (lambda (entry) (seq-take (cdr entry) 2))
                                                                              windows)))))
        (with-silent-modifications
          (setq t3-shell-ui--blocks (t3-shell-ui--apply-blocks old new first)))
        (t3-shell-ui--shift-undo (- (buffer-size) size))
        (goto-char (or (t3-shell-ui--queue-position queued) point))
        (when mark (set-marker (mark-marker) mark))
        (pcase-dolist (`(,window ,start ,window-point ,in-transcript ,queued) windows)
          (unless (= start (window-start window))
            (set-window-start window (save-excursion (goto-char start) (line-beginning-position)) t))
          (set-window-point window (or (t3-shell-ui--queue-position queued) window-point))
          (when (and in-transcript (>= (window-start window) t3-shell-ui--end))
            (t3-shell-ui-fill-window window)))
        (dolist (place t3-shell-ui--places) (set-marker place nil))))
    (when (or (bound-and-true-p evil-local-mode) (overlayp t3-shell-ui--evil-overlay))
      (t3-shell-ui-sync-evil-overlay))))

(defun t3-shell-ui--fold-pos (key)
  "Position of fold KEY's header; keys are strings, so compare with `equal'."
  (save-excursion
    (goto-char (point-min))
    (when-let* ((match (text-property-search-forward 't3-shell-fold key #'equal)))
      (and (< (prop-match-beginning match) t3-shell-ui--end) (prop-match-beginning match)))))

(defun t3-shell-ui-toggle (&optional event)
  "Expand or collapse the fragment at point (or at mouse EVENT)."
  (interactive (progn (unless (derived-mode-p 't3-shell-mode) (t3-shell--need-shell))
                      (list last-nonmenu-event))
               t3-shell-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (let ((key (t3-shell-ui--fold-at-point)))
    (unless key (user-error "Nothing to fold here"))
    (unless t3-shell-ui--folds (setq t3-shell-ui--folds (make-hash-table :test #'equal)))
    (let* ((default (save-excursion
                      (let ((pos (or (t3-shell-ui--fold-pos key) (point))))
                        (get-text-property pos 't3-shell-fold-default))))
           (closed (t3-shell-ui--folded-p key default)))
      (when closed (t3-shell-ui-forget-failed-detail t3-shell--session key))
      (puthash key (if closed 'open 'closed) t3-shell-ui--folds)
      (t3-shell-rerender)
      (when-let* ((pos (t3-shell-ui--fold-pos key))
                  ;; A long text goes on where it was cut.
                  ((not (and closed (get-text-property pos 't3-shell-fold-row)))))
        (goto-char pos)))))

(defvar-local t3-shell-ui-item-boundary-function nil
  "Function of (DIRECTION) called when item motion finds no further item.
DIRECTION is 1 going forward and -1 going back.  Return non-nil after
moving one item, or nil to stop while waiting for history.  Without a
boundary function, motion past the last item signals a user error.")

(defconst t3-shell-ui--item-properties
  '(t3-shell-request t3-shell-turn t3-shell-fold t3-shell-fold-body
    t3-shell-link t3-shell-action t3-shell-code-block t3-shell-figure
    t3-shell-row)
  "Text properties whose runs start items for `t3-shell-ui-next-item'.")

(defun t3-shell-ui--run-start-p (pos prop)
  "Non-nil when a run of non-nil PROP starts at POS."
  (when-let* ((value (get-text-property pos prop)))
    (or (= pos (point-min)) (not (eq value (get-text-property (1- pos) prop))))))

(defun t3-shell-ui--item-start-p (pos)
  "Non-nil when an item starts at POS.
Items are prompts, the start of each response, fragments and their
expanded output, links, buttons, code blocks, figures and pending
requests.  A request card is one item: nothing inside it stops."
  (if (get-text-property pos 't3-shell-request)
      (t3-shell-ui--run-start-p pos 't3-shell-request)
    (seq-some (lambda (prop)
                (and (t3-shell-ui--run-start-p pos prop)
                     ;; The row that names a file is the item, not the name too.
                     (not (and (eq prop 't3-shell-link) (get-text-property pos 't3-shell-fold)))
                     (or (not (eq prop 't3-shell-row))
                         (equal "assistant_message"
                                (alist-get 'type (alist-get 'item (get-text-property pos prop)))))))
              t3-shell-ui--item-properties)))

(defun t3-shell-ui--item-candidate (pos forward)
  "The nearest property change after POS (before it unless FORWARD), or nil."
  (let (best)
    (dolist (prop t3-shell-ui--item-properties)
      (let ((x (if forward
                   (next-single-property-change pos prop nil t3-shell-ui--end)
                 (previous-single-property-change pos prop nil (point-min)))))
        (when (and x (if forward (< pos x t3-shell-ui--end) (< x pos))
                   (or (null best) (if forward (< x best) (> x best))))
          (setq best x))))
    best))

(defun t3-shell-ui--next-item-pos (forward)
  "Start of the next item after point (before it unless FORWARD), or nil."
  (let ((pos (point)) found)
    (while (and (not found) (setq pos (t3-shell-ui--item-candidate pos forward)))
      (when (t3-shell-ui--item-start-p pos) (setq found pos)))
    found))

(defun t3-shell-ui--ensure-transcript ()
  "Signal a user error unless this is a shell or a viewport's view page."
  (unless (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode)
    (t3-shell--need-shell)))

(defun t3-shell-ui-next-item (&optional n)
  "Move to the next item: a prompt, response, fragment, link, button or request.
Code blocks, expanded tool output and figures are items too.  With N,
move N times (negative goes back).  Where there is no further item,
`t3-shell-ui-item-boundary-function' decides, as a viewport crossing
onto the adjacent page does."
  (interactive (progn (t3-shell-ui--ensure-transcript) (list (prefix-numeric-value current-prefix-arg)))
               t3-shell-mode t3-shell-viewport-view-mode)
  (let* ((n (or n 1)) (forward (> n 0)))
    (catch 'done
      (dotimes (_ (abs n))
        (if-let* ((pos (t3-shell-ui--next-item-pos forward)))
            (goto-char pos)
          (unless t3-shell-ui-item-boundary-function (user-error "No more items"))
          (unless (funcall t3-shell-ui-item-boundary-function (if forward 1 -1))
            (throw 'done nil)))))))

(defun t3-shell-ui-previous-item (&optional n)
  "Move to the previous item N times; see `t3-shell-ui-next-item'."
  (interactive (progn (t3-shell-ui--ensure-transcript) (list (prefix-numeric-value current-prefix-arg)))
               t3-shell-mode t3-shell-viewport-view-mode)
  (t3-shell-ui-next-item (- (or n 1))))

(declare-function t3-shell-respond "t3-shell")
(declare-function t3-shell-requests-check-key "t3-shell-requests")
(declare-function t3-shell-view-request "t3-shell")
(declare-function t3-shell-answer "t3-shell")
(declare-function t3-shell-answer-digit "t3-shell")
(declare-function t3-shell-pick-answer "t3-shell")
(declare-function t3-shell-dismiss-question "t3-shell")
(declare-function t3-shell-queue-action "t3-shell")
(declare-function t3-shell-queue-edit "t3-shell-compose")
(declare-function t3-shell-load-earlier "t3-shell")
(declare-function t3-shell-rerender "t3-shell")

(provide 't3-shell-ui)
;;; t3-shell-ui.el ends here
