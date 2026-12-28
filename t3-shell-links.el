;;; t3-shell-links.el --- Links, references, copy and quote for T3 Shell -*- lexical-binding: t; -*-

;;; Commentary:

;; T3 links and the copy/quote menu for T3 Shell, built on the session layer and the
;; helper's link methods (the same ones the old UI used).
;;
;; * Copy: `t3-shell-links-copy-thread-link' (hosted link plus T3's structured thread
;;   reference in the HTML clipboard flavor, as stock copies it), `-copy-message' (the user
;;   message at point with its context, or the full text of the response at point),
;;   `-copy-transcript' (the whole server transcript as JSON Lines, older pages included),
;;   `-copy-prompt-link' (a stock new-thread link for the prompt at point).
;; * Quote and reply: `t3-shell-links-quote' cites the selected text of a response in the
;;   prompt; `t3-shell-links-reply' puts a structured reference to the response at point at
;;   the head of the prompt.
;; * Paste: `t3-shell-links-yank' pastes the last kill, turning copied T3 thread links and
;;   references into context references; the send then carries them as `threadReferences'.
;;   `t3-shell-links-adopt-yank' does the same to text that C-y has just pasted.
;; * Open: `t3-shell-links-open' opens a T3 thread link (on the server it names, when that
;;   server is connected), a new-thread prompt link (as an unsent draft), or an assistant
;;   quote (paging older history in until the quoted text is on screen).
;;   `t3-shell-links-open-at-point' opens the link at point, or a reference a sent prompt
;;   carries.  Markdown links in a shell follow T3 links in Emacs instead of the browser.
;; * `t3-shell-links-menu' offers all of these; `t3-shell-links-map' holds them for
;;   you to bind to a prefix, for example with (keymap-global-set "C-c l" t3-shell-links-map).
;;
;; Keys live in `t3-shell-mode-map' (C-c C-w menu, C-c M-w, C-c M-y, C-c C-x l).  Sends
;; pick up pasted references through `t3-shell-compose-params-functions'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell)

(declare-function t3-shell-reveal-message "t3-shell")
(declare-function pulse-momentary-highlight-region "pulse")
(defvar t3-shell--session)
(defvar t3-shell--input-start)
(defvar t3-shell-viewport--session)
(declare-function t3-shell-viewport--enter-compose "t3-shell-viewport")

(defgroup t3-shell-links nil
  "Links, references, copy and quote in T3 Shell."
  :group 't3-shell)

(defcustom t3-shell-links-goto-timeout 15
  "Seconds to wait for a linked message to appear after paging in older history."
  :type 'number)

;;;; Small helpers

(defun t3-shell-links--buffer-session (&optional buffer)
  "Session for BUFFER (a shell or viewport), defaulting to current buffer."
  (let ((buf (or buffer (current-buffer))))
    (or (t3-shell-buffer-session buf)
        (and (boundp 't3-shell-viewport--session)
             (buffer-local-value 't3-shell-viewport--session buf)))))

(defun t3-shell-links--session ()
  "This buffer's session, or a user error."
  (or (t3-shell-links--buffer-session (current-buffer)) (t3-shell--need-shell)))

(defun t3-shell-links--ensure (&optional with-compose)
  "Signal a user error unless this is a shell or a viewport's view page.
WITH-COMPOSE also accepts a viewport's compose page.  Return nil."
  (unless (apply #'derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode
                 (and with-compose '(t3-shell-viewport-compose-mode)))
    (t3-shell--need-shell)))

(defun t3-shell-links--live-session ()
  (let ((session (t3-shell-links--session)))
    (t3-shell--require-thread-id session)
    session))

(defun t3-shell-links--env-by-id (id)
  "The connected environment whose T3 environment id is ID, or nil."
  (seq-find (lambda (env) (equal (t3-shell-env-id env) id)) (t3-shell-connected-environments)))

(defun t3-shell-links--home-env ()
  "The environment to ask first.
That is the shell or viewport's server if connected, else the first one."
  (let ((session (t3-shell-links--buffer-session)))
    (or (and session (eq (t3-shell-env-state (t3-shell-session-env session)) 'connected)
             (t3-shell-session-env session))
        (car (t3-shell-connected-environments))
        (t3-shell-not-connected))))

(defun t3-shell-links--prompt-env ()
  "The server to open a prompt link on.
Use the shell or viewport's server if connected, else the current buffer's
server or one read from the connected servers."
  (let ((session (t3-shell-links--buffer-session)))
    (or (and session (eq (t3-shell-env-state (t3-shell-session-env session)) 'connected)
             (t3-shell-session-env session))
        (t3-shell-read-context-environment "Open the prompt link on: " nil t))))

(defun t3-shell-links--read-link (prompt &rest kinds)
  "Read a T3 link with PROMPT, offering the link at point or the last kill.
Either is offered only when its `t3-shell-links-link-kind' is one of KINDS."
  (let* ((kill (ignore-errors (substring-no-properties (current-kill 0 t))))
         (default (seq-find (lambda (link) (memq (t3-shell-links-link-kind link) kinds))
                            (list (t3-shell-links--link-at-point) (and kill (string-trim kill))))))
    (read-string (format-prompt prompt default) nil nil default)))

(defun t3-shell-links--deferred (function)
  "FUNCTION wrapped to run its arguments after the current helper callback returns.
Minibuffer reads and buffer switches stay out of process filters this way."
  (lambda (&rest args) (apply #'t3-shell--continue-later function args)))

(defun t3-shell-links--report (failure)
  (message "T3: %s" failure))

;;;; Rows and messages

(defun t3-shell-links--row-at-point ()
  "The transcript row at point: (sourceThreadId sourceItemId item).
Signal a user error when there is none."
  (or (t3-shell-row-at-point) (user-error "Point is not on a T3 message")))

(defun t3-shell-links--projected (session item-id)
  "SESSION's projected row (with the full item) whose item id is ITEM-ID."
  (seq-find (lambda (row) (equal item-id (alist-get 'id (alist-get 'item row))))
            (alist-get 'visibleTurnItems (t3-shell-session-projection session))))

(defun t3-shell-links--item-params (session row)
  "Helper params naming ROW's turn item, with SESSION's thread as the open one."
  `((threadId . ,(or (alist-get 'sourceThreadId row) (t3-shell-session-thread-id session)))
    (openThreadId . ,(t3-shell-session-thread-id session))
    (itemId . ,(alist-get 'id (alist-get 'item row)))))

(defun t3-shell-links--message (session row callback)
  "Call CALLBACK with (ITEM FAILURE): ROW's full item, text included.
The projection's copy is used when it has the text; otherwise T3 sends the item."
  (let* ((projected (alist-get 'item (t3-shell-links--projected session (alist-get 'id (alist-get 'item row))))))
    (if (and projected (stringp (alist-get 'text projected))
             (not (t3-shell-truthy (alist-get 'textOmitted projected))))
        (funcall callback projected nil)
      (t3-shell-request (t3-shell-session-env session) "turn-item" (t3-shell-links--item-params session row)
                        (lambda (result failure)
                          (let ((item (alist-get 'item result)))
                            (cond (failure (funcall callback nil failure))
                                  ((or (not (stringp (alist-get 'text item)))
                                       (t3-shell-truthy (alist-get 'textOmitted item)))
                                   (funcall callback nil "T3 did not return the message text"))
                                  (t (funcall callback item nil)))))))))

(defun t3-shell-links--response-row ()
  "The completed assistant response row at point, or a user error."
  (let* ((row (t3-shell-links--row-at-point))
         (item (alist-get 'item row)))
    (unless (equal "assistant_message" (alist-get 'type item))
      (user-error "Point is not on a T3 response"))
    (unless (equal "completed" (alist-get 'status item))
      (user-error "The response has not finished"))
    row))

(defun t3-shell-links--utf16-length (string)
  (/ (string-bytes (encode-coding-string string 'utf-16le)) 2))

;;;; Clipboard

(defun t3-shell-links--html-available-p (_selection _target value)
  (and (stringp value) (> (length value) 0) (get-text-property 0 't3-shell-links-html value)))

(defun t3-shell-links--html-convert (selection target value)
  "Give the HTML flavor of VALUE for SELECTION as TARGET."
  (when-let* ((html (t3-shell-links--html-available-p selection target value)))
    (cons target (encode-coding-string html 'utf-8))))

(defun t3-shell-links--own-converter-p (entry)
  "Non-nil when `selection-converter-alist' ENTRY is this module's.
That is its text/html converter."
  (and (consp entry) (consp (cdr entry)) (eq (cadr entry) 't3-shell-links--html-available-p)))

(defun t3-shell-links--kill (text &optional html)
  "Put TEXT on the kill ring.
HTML, when given, is offered as the clipboard's text/html. Stock T3 reads
structured context (thread and message references) from that flavor."
  (when html
    (unless (t3-shell-links--own-converter-p (assq 'text/html selection-converter-alist))
      (push '(text/html t3-shell-links--html-available-p . t3-shell-links--html-convert) selection-converter-alist))
    (when (eq window-system 'mac) (put 'text/html 'mac-pasteboard-data-type "public.html"))
    (setq text (propertize text 't3-shell-links-html html)))
  (kill-new text)
  text)

(defun t3-shell-links--kill-html (text)
  "The HTML flavor that goes with TEXT, from the kill itself or the GUI clipboard."
  (or (and (> (length text) 0)
           (get-text-property 0 't3-shell-links-html text))
      (and (display-graphic-p)
           (ignore-errors
             (when (equal (substring-no-properties text) (gui-get-selection 'CLIPBOARD))
               (gui-get-selection 'CLIPBOARD 'text/html))))))

;;;; Copy

(defun t3-shell-links-copy-thread-link-of (env thread-id &optional callback)
  "Copy THREAD-ID's hosted link on ENV with its structured reference.
CALLBACK, when given, receives (LINK FAILURE)."
  (t3-shell-thread-call env thread-id "thread-link" nil
                        (lambda (result failure)
                          (if failure
                              (if callback (funcall callback nil failure) (t3-shell-links--report failure))
                            (let ((link (alist-get 'text result)))
                              (t3-shell-links--kill link (alist-get 'html result))
                              (message "Copied %s" link)
                              (when callback (funcall callback link nil)))))))

(defun t3-shell-links-copy-thread-link (&optional id-only)
  "Copy this thread's link and reference.
With a prefix argument (ID-ONLY), copy the thread's id instead."
  (interactive (list (progn (t3-shell-links--ensure t) current-prefix-arg))
               t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((session (t3-shell-links--live-session)))
    (if id-only
        (let ((id (t3-shell-session-thread-id session)))
          (kill-new id)
          (message "Copied thread id %s" id))
      (t3-shell-links-copy-thread-link-of (t3-shell-session-check-server session) (t3-shell-session-thread-id session)))))

(defun t3-shell-links--copy-choices (session)
  "The values known for SESSION, with a link when its server is ready."
  (let ((env (t3-shell-session-env session)))
    (when (and (t3-shell-session-env-id session) (t3-shell-env-id env)
               (not (equal (t3-shell-session-env-id session) (t3-shell-env-id env))))
      (user-error "The server changed.  Reopen this thread"))
    (seq-remove (lambda (choice) (and (eq 'link (cdr choice)) (not (t3-shell-env-ready-p env))))
                (t3-shell-links-copy-values (t3-shell-session-thread-id session) (t3-shell--checkout-branch session)
                                            (t3-shell--context-workspace session)))))

(defun t3-shell-links-copy-values (id branch path)
  "What a thread with ID, BRANCH and PATH offers to copy: (LABEL . VALUE) pairs.
The link, which the server makes, is the symbol `link'."
  `(("Thread link" . link) ("Thread ID" . ,id)
    ,@(and branch `(("Branch" . ,branch))) ,@(and path `(("Checkout path" . ,path)))))

(defun t3-shell-links-copy-value (value)
  "Copy string VALUE and say so."
  (kill-new value)
  (message "Copied %s" value))

(defun t3-shell-links-copy ()
  "Copy this thread's link, ID, checkout branch or path."
  (interactive (t3-shell-links--ensure t) t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-links--live-session))
         (choices (t3-shell-links--copy-choices session))
         (choice (assoc (t3-shell-read-choice "Copy: " choices) choices)))
    (unless (and (eq session (t3-shell-links--live-session)) (member choice (t3-shell-links--copy-choices session)))
      (user-error "The thread or checkout changed.  Choose again"))
    (if (eq (cdr choice) 'link) (t3-shell-links-copy-thread-link)
      (t3-shell-links-copy-value (cdr choice)))))

(defun t3-shell-links-copy-transcript (&optional callback)
  "Copy this thread's full server transcript as JSON Lines.
Older history is included.  The view and point do not change.  CALLBACK
receives (TEXT FAILURE)."
  (interactive (t3-shell-links--ensure t) t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-session-call (t3-shell-links--live-session) "thread-transcript" nil
                         (lambda (text failure)
                           (if failure
                               (if callback (funcall callback nil failure) (t3-shell-links--report failure))
                             (kill-new text)
                             (message "Copied the full transcript as JSON Lines")
                             (when callback (funcall callback text nil))))))

(defun t3-shell-links-copy-message (&optional callback)
  "Copy the message at point.
A user message keeps its T3 context (mentions, references) in the HTML
clipboard flavor; a response is copied as its full Markdown text.
CALLBACK receives (TEXT FAILURE)."
  (interactive (t3-shell-links--ensure) t3-shell-mode t3-shell-viewport-view-mode)
  (let* ((session (t3-shell-links--live-session))
         (row (t3-shell-links--row-at-point))
         (done (lambda (text html failure)
                 (if failure
                     (if callback (funcall callback nil failure) (t3-shell-links--report failure))
                   (t3-shell-links--kill text html)
                   (message "Copied the message: %s" (t3-shell-links--flat (car (split-string (string-trim text) "\n")) 60))
                   (when callback (funcall callback text nil))))))
    (pcase (alist-get 'type (alist-get 'item row))
      ("user_message"
       (t3-shell-request (t3-shell-session-env session) "copy-user-message" (t3-shell-links--item-params session row)
                         (lambda (result failure)
                           (funcall done (alist-get 'text result) (alist-get 'html result) failure))))
      ("assistant_message"
       (t3-shell-links--response-row)
       (t3-shell-links--message session row
                                (lambda (item failure) (funcall done (alist-get 'text item) nil failure))))
      (_ (user-error "Point is not on a user message or response")))))

(defun t3-shell-links-copy-prompt-link (&optional with-context callback)
  "Copy a stock new-thread link that opens the prompt at point in a draft.
With a prefix argument (WITH-CONTEXT), the link also names this thread's
repository and model.  CALLBACK receives (LINK FAILURE)."
  (interactive (list (progn (t3-shell-links--ensure) current-prefix-arg)) t3-shell-mode t3-shell-viewport-view-mode)
  (let* ((session (t3-shell-links--live-session))
         (row (t3-shell-links--row-at-point))
         (fail (lambda (failure) (if callback (funcall callback nil failure) (t3-shell-links--report failure)))))
    (unless (equal "user_message" (alist-get 'type (alist-get 'item row)))
      (user-error "Point is not on a prompt"))
    (t3-shell-links--message
     session row
     (lambda (item failure)
       (if failure (funcall fail failure)
         (t3-shell-request (t3-shell-session-env session) "build-prompt-link"
                           `((text . ,(alist-get 'text item))
                             ,@(when with-context
                                 `((withContext . t) (threadId . ,(t3-shell-session-thread-id session))
                                   (openThreadId . ,(t3-shell-session-thread-id session)))))
                           (lambda (link failure)
                             (if failure (funcall fail failure)
                               (kill-new link)
                               (message "Copied %s" link)
                               (when callback (funcall callback link nil))))))))))

;;;; References in the prompt

(defun t3-shell-links--input-end-p ()
  "Non-nil when point is in the shell's input."
  (and t3-shell--input-start (>= (point) t3-shell--input-start)))

(defun t3-shell-links--view-page-p ()
  "Non-nil on a viewport's view page, which has no prompt of its own."
  (derived-mode-p 't3-shell-viewport-view-mode))

(defun t3-shell-links--check-input ()
  "Signal unless this buffer has a prompt or is a viewport's view page."
  (unless (or t3-shell--input-start (t3-shell-links--view-page-p))
    (user-error "No prompt here to insert into")))

(defun t3-shell-links--input-ready (buffer)
  "Make BUFFER ready to take text in its prompt; return BUFFER or nil.
A viewport's view page turns to its compose page, with any parked draft,
so a reply, quote or paste there lands in the compose draft."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and (not t3-shell--input-start) (t3-shell-links--view-page-p))
        (t3-shell-viewport--enter-compose))
      (and t3-shell--input-start buffer))))

(defun t3-shell-links--insert-reference (buffer position text records)
  "Insert TEXT carrying context RECORDS in BUFFER's input at POSITION.
A nil POSITION means the end."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((text (if records
                      (propertize text 't3-shell-links-records records
                                  'rear-nonsticky '(t3-shell-links-records))
                    text)))
        (save-excursion
          (save-restriction
            (widen)
            (goto-char (if position (max position t3-shell--input-start) (point-max)))
            (let ((start (point)))
              (insert text)
              (t3-shell-links--input-chips start (point) records))))
        (when (and position (= (point) position)) (goto-char (+ position (length text))))))))

(defconst t3-shell-links--input-reference-regexp
  "!?\\[\\([^]\n]*\\)\\](t3-context://v1/\\([a-z-]+\\)/\\([^)\n]+\\))"
  "A context reference in the input: [LABEL](t3-context://v1/KIND/ID).")

(defun t3-shell-links--record-label (record label)
  "What the chip of context RECORD reads; LABEL is its reference's own."
  (if-let* ((pull (alist-get 'pullRequest record)))
      (format "#%s %s" (alist-get 'number pull) (alist-get 'title pull))
    (concat "@" (or (alist-get 'title record) label))))

(defun t3-shell-links--input-chips (start end records)
  "Show the context references between START and END as stock's composer chips.
A reference RECORDS resolve reads @TITLE or #NUMBER TITLE; any other is
stock's dashed \"Unavailable context\" chip.  The text itself, which is what is
sent, is kept."
  (save-excursion
    (goto-char start)
    (while (re-search-forward t3-shell-links--input-reference-regexp end t)
      (let* ((label (match-string-no-properties 1))
             (id (match-string-no-properties 3))
             (record (seq-find (lambda (r) (equal (alist-get 'contextId r) id)) records)))
        (add-text-properties
         (match-beginning 0) (match-end 0)
         ;; Typing after the chip must not extend it.
         `(rear-nonsticky (t3-shell-links-records display help-echo)
           ,@(if record
               `(display ,(propertize (t3-shell-links--record-label record label) 'face 't3-shell-mention)
                         help-echo ,(format "%s reference: %s" (alist-get 'kind record) label))
               `(display ,(propertize (concat "◌ " label) 'face 't3-shell-dim)
                         help-echo ,(format "Unavailable context, %s" label)))))))))

(defun t3-shell-links-records (string)
  "The context records carried by STRING's text, without duplicates."
  (let ((pos 0) (end (length string)) records)
    (while (< pos end)
      (dolist (record (get-text-property pos 't3-shell-links-records string))
        (unless (seq-find (lambda (r) (equal (alist-get 'contextId r) (alist-get 'contextId record))) records)
          (push record records)))
      (setq pos (next-single-property-change pos 't3-shell-links-records string end)))
    (nreverse records)))

(defun t3-shell-links--references-params (composition)
  "Params for the context references COMPOSITION's text carries."
  (when-let* ((records (t3-shell-links-records (or (plist-get composition :string) ""))))
    `((threadReferences . ,(vconcat (mapcar #'t3-shell-json-ready records))))))

(add-hook 't3-shell-compose-params-functions #'t3-shell-links--references-params)

(defun t3-shell-links-adopt-yank (start end)
  "Turn T3 thread links and references just yanked from START to END to context.
T3 says what they name; until then, without a connection, or when the text
changed meanwhile, it stays as yanked."
  (let* ((text (buffer-substring-no-properties start end))
         (session (t3-shell-links--buffer-session (current-buffer)))
         (env (and session (t3-shell-session-env session))))
    (when (and (string-match-p (concat "t3-context://v1/\\|t3-thread://v[12]/"
                                       "\\|\\(?:t3code://\\|https://app\\.t3\\.codes/\\)threads/")
                               text)
               ;; Text from another prompt here brings its references along.
               (not (t3-shell-links-records (buffer-substring start end)))
               env (eq (t3-shell-env-state env) 'connected))
      (let ((html (t3-shell-links--kill-html (current-kill 0 t)))
            (start (copy-marker start))
            (end (copy-marker end)))
        (t3-shell-request
         env "paste-thread-context" `((text . ,text) ,@(when html `((html . ,html))))
         (lambda (result _failure)
           (when-let* (((buffer-live-p (marker-buffer start)))
                       (records (alist-get 'records result)))
             (with-current-buffer (marker-buffer start)
               (save-restriction
                 (widen)
                 (when (and t3-shell--input-start (>= start t3-shell--input-start)
                            (equal text (buffer-substring-no-properties start end)))
                   (delete-region start end)
                   (t3-shell-links--insert-reference (current-buffer) (marker-position start)
                                                     (alist-get 'text result) records)))))
           (set-marker start nil)
           (set-marker end nil)))))))

(defun t3-shell-links-yank (&optional callback)
  "Paste the last kill into the prompt, keeping T3 thread references.
Copied T3 thread links and references become context references that
the next send carries; nothing is sent.  CALLBACK receives (TEXT FAILURE)."
  (interactive (t3-shell-links--ensure t) t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-links--session))
         (env (t3-shell-session-env session))
         (kill (current-kill 0))
         (html (t3-shell-links--kill-html kill))
         (buffer (current-buffer))
         (mark (progn (t3-shell-links--check-input)
                      ;; A view page keeps its place; the text goes to the end of its draft.
                      (unless (t3-shell-links--view-page-p)
                        (unless (t3-shell-links--input-end-p) (goto-char (point-max)))
                        (point-marker)))))
    (unless (eq (t3-shell-env-state env) 'connected)
      (t3-shell-not-connected env))
    (t3-shell-request env "paste-thread-context"
                      `((text . ,(substring-no-properties kill)) ,@(when html `((html . ,html))))
                      (lambda (result failure)
                        (unwind-protect
                            (if failure
                                (if callback (funcall callback nil failure) (t3-shell-links--report failure))
                              (t3-shell-links--insert-reference (t3-shell-links--input-ready buffer)
                                                                (and mark (marker-position mark))
                                                                (alist-get 'text result) (alist-get 'records result))
                              (when callback (funcall callback (alist-get 'text result) nil)))
                          (when mark (set-marker mark nil)))))))

(defun t3-shell-links-reply (&optional callback)
  "Reply to the response at point: put a reference to it at the head of the prompt.
T3 stores the reply with a structured response record.  CALLBACK receives
\(RECORD FAILURE)."
  (interactive (t3-shell-links--ensure) t3-shell-mode t3-shell-viewport-view-mode)
  (t3-shell-links--check-input)
  (let* ((session (t3-shell-links--live-session))
         (row (t3-shell-links--response-row))
         (buffer (current-buffer))
         (fail (lambda (failure) (if callback (funcall callback nil failure) (t3-shell-links--report failure)))))
    (t3-shell-links--message
     session row
     (lambda (item failure)
       (if failure (funcall fail failure)
         (t3-shell-request (t3-shell-session-env session) "build-response-record"
                           `((threadId . ,(t3-shell-session-thread-id session))
                             (openThreadId . ,(t3-shell-session-thread-id session))
                             (itemId . ,(alist-get 'sourceItemId row))
                             (messageId . ,(alist-get 'messageId item))
                             (text . ,(alist-get 'text item)))
                           (lambda (result failure)
                             (if failure (funcall fail failure)
                               (let ((record (alist-get 'record result)))
                                 (when (t3-shell-links--input-ready buffer)
                                   (with-current-buffer buffer
                                     (t3-shell-links--insert-reference
                                      buffer t3-shell--input-start
                                      (concat (alist-get 'reference result) " ") (list record))
                                     (goto-char (point-max))))
                                 (message "Replying to: %s" (alist-get 'label record))
                                 (when callback (funcall callback record nil)))))))))))

(defun t3-shell-links-quote (start end &optional comment callback)
  "Quote the response text from START to END in the prompt as a T3 citation.
With a prefix argument, read a COMMENT to attach.  The selection must lie
in one response and not cross Markdown markup.  CALLBACK receives
\(CITATION FAILURE)."
  (interactive
   (progn (t3-shell-links--ensure)
          (unless (use-region-p) (user-error "Select text in a response"))
          ;; Output can move the text while the comment is typed.
          (list (copy-marker (region-beginning)) (copy-marker (region-end))
                (and current-prefix-arg (read-string "Comment on this quote: "))))
   t3-shell-mode t3-shell-viewport-view-mode)
  (t3-shell-links--check-input)
  (let* ((session (t3-shell-links--live-session))
         (row (save-excursion (goto-char start) (t3-shell-links--response-row)))
         (end-row (save-excursion (goto-char (max start (1- end))) (t3-shell-row-at-point)))
         (selected (buffer-substring-no-properties start end))
         (buffer (current-buffer))
         (fail (lambda (failure) (if callback (funcall callback nil failure) (t3-shell-links--report failure)))))
    (unless (equal (alist-get 'item row) (alist-get 'item end-row))
      (user-error "Select text in one response"))
    (when (string-blank-p selected) (user-error "Select text in a response"))
    (t3-shell-links--message
     session row
     (lambda (item failure)
       (let* ((text (alist-get 'text item))
              (at (and text (string-search selected text))))
         (cond
          (failure (funcall fail failure))
          ((null at) (funcall fail "Select plain text in one response; the selection crosses Markdown markup"))
          ((string-search selected text (1+ at))
           (funcall fail "The selected text appears more than once in the response; select a longer passage"))
          (t
           (let ((from (t3-shell-links--utf16-length (substring text 0 at))))
             (t3-shell-request
              (t3-shell-session-env session) "build-assistant-citation"
              `((threadId . ,(or (alist-get 'sourceThreadId row) (t3-shell-session-thread-id session)))
                (messageId . ,(alist-get 'messageId item))
                (text . ,text) (start . ,from) (end . ,(+ from (t3-shell-links--utf16-length selected)))
                ,@(and comment `((comment . ,comment))))
              (lambda (citation failure)
                (if failure (funcall fail failure)
                  (when (t3-shell-links--input-ready buffer)
                    (with-current-buffer buffer
                      (save-excursion
                        (save-restriction
                          (widen)
                          (goto-char (point-max))
                          (unless (or (= (point) t3-shell--input-start) (bolp)) (insert "\n"))
                          (insert citation)))))
                  (message "Quoted the selection in the prompt")
                  (when callback (funcall callback citation nil)))))))))))))

;;;; Going to a message, paging older history in

(defun t3-shell-links--message-position (session id)
  "Buffer position of the row for message or item ID in SESSION's buffer, or nil."
  (t3-shell-reveal-message (t3-shell-session-buffer session) id)
  (let ((items (delq nil (mapcar (lambda (row)
                                   (let ((item (alist-get 'item row)))
                                     (when (or (equal id (alist-get 'messageId item)) (equal id (alist-get 'id item))
                                               (equal id (alist-get 'sourceItemId row)))
                                       (alist-get 'id item))))
                                 (alist-get 'visibleTurnItems (t3-shell-session-projection session))))))
    (when items
      (with-current-buffer (t3-shell-session-buffer session)
        (let ((pos (point-min)) found)
          (while (and (not found) pos (< pos (point-max)))
            (let ((row (get-text-property pos 't3-shell-row)))
              (if (and row (member (alist-get 'id (alist-get 'item row)) items))
                  (setq found pos)
                (setq pos (next-single-property-change pos 't3-shell-row)))))
          found)))))

(defun t3-shell-links--wait (predicate seconds then)
  "Call THEN with PREDICATE's value once it is non-nil, or with nil after SECONDS."
  (let ((deadline (+ (float-time) seconds)) timer)
    (setq timer (run-at-time 0 0.1 (lambda ()
                                     (let ((value (funcall predicate)))
                                       (when (or value (> (float-time) deadline))
                                         (cancel-timer timer)
                                         (funcall then value))))))))

(defun t3-shell-links-goto-message (buffer id &optional callback)
  "Move point in shell BUFFER to message or item ID.
Page in older history as needed. CALLBACK receives (POSITION FAILURE)."
  (let* ((session (or (t3-shell-buffer-session buffer) (t3-shell--need-shell)))
         (fail (lambda (failure) (if callback (funcall callback nil failure) (t3-shell-links--report failure))))
         (land (lambda (pos)
                 (if (buffer-live-p buffer)
                     (progn
                       (with-current-buffer buffer
                         (goto-char pos)
                         (dolist (window (get-buffer-window-list buffer nil t)) (set-window-point window pos)))
                       (when callback (funcall callback pos nil)))
                   (funcall fail "Shell buffer was closed")))))
    (t3-shell-links--wait
     (lambda () (or (not (buffer-live-p buffer))
                    (t3-shell-session-opened session)
                    (t3-shell-session-failure session)))
     t3-shell-links-goto-timeout
     (lambda (_)
       (cond
        ((not (buffer-live-p buffer)) (funcall fail "Shell buffer was closed"))
        ((not (t3-shell-session-opened session)) (funcall fail (or (t3-shell-session-failure session) "The thread did not open")))
        ((t3-shell-links--message-position session id) (funcall land (t3-shell-links--message-position session id)))
        (t (t3-shell-session-call
            session "history" `((throughEntryId . ,id))
            (lambda (result failure)
              (cond
               (failure (funcall fail failure))
               ((not (buffer-live-p buffer)) (funcall fail "Shell buffer was closed"))
               (t (t3-shell-links--wait
                   (lambda () (or (not (buffer-live-p buffer))
                                  (t3-shell-links--message-position session id)))
                   (if (eq t (alist-get 'found result)) t3-shell-links-goto-timeout 1)
                   (lambda (ready)
                     (if (and ready (buffer-live-p buffer))
                         (funcall land ready)
                       (funcall fail (if (buffer-live-p buffer)
                                         (format "Message %s was not found in this thread" id)
                                       "Shell buffer was closed")))))))))))))))

;;;; Opening links

(defun t3-shell-links-link-kind (link)
  "What T3 LINK is: `citation', `prompt', `thread', or nil.
The value is nil when LINK is not a T3 link."
  (cond ((not (stringp link)) nil)
        ((string-prefix-p "t3-citation://" link) 'citation)
        ((string-match-p "\\`\\(?:t3code://\\|https://app\\.t3\\.codes/\\)new\\(?:[/?#]\\|\\'\\)" link) 'prompt)
        ((string-match-p "\\`\\(?:\\(?:t3code://\\|https://app\\.t3\\.codes/\\)threads/\\|t3-thread://v[12]/\\)" link) 'thread)))

(defun t3-shell-links-thread-link-label (destination _label)
  "The title of the thread a T3 thread link DESTINATION names.
The value is nil unless this Emacs knows it. Stock shows a thread link
\(t3-thread, hosted or t3code) as its thread's title. For
`t3-shell-markdown-link-label-function'."
  (when (and (stringp destination)
             (string-match (concat "\\`\\(?:t3-thread://v\\(?:1/\\([^/?#]+\\)\\|2/\\)"
                                   "\\|\\(?:t3code://\\|https://app\\.t3\\.codes/\\)threads/\\)"
                                   "\\(?:\\([^/?#]+\\)/\\([^/?#]+\\)\\)?")
                           destination)
             (or (match-beginning 1) (match-beginning 3)))
    (let* ((v1 (match-string 1 destination))
           (env-id (match-string 2 destination))
           (thread (url-unhex-string (or v1 (match-string 3 destination))))
           (env (if v1
                    (ignore-errors (t3-shell-links--home-env))
                  (t3-shell-links--env-by-id (url-unhex-string env-id))))
           (row (and env (t3-shell-row env thread))))
      (and row (t3-shell-string (alist-get 'title row))))))

(setq t3-shell-markdown-link-label-function #'t3-shell-links-thread-link-label)

(defun t3-shell-links--set-prompt (buffer text)
  "Put TEXT in shell BUFFER's input; ask before replacing other unsent text.
Return non-nil when the input now holds TEXT because of this call."
  (with-current-buffer buffer
    (let ((current (substring-no-properties (t3-shell-prompt-text))))
      (cond ((equal current text))
            ((or (string-blank-p current)
                 (yes-or-no-p "Replace the unsent prompt in this shell with the linked one? "))
             (save-restriction
               (widen)
               (let ((inhibit-read-only t))
                 (delete-region t3-shell--input-start (point-max))
                 (goto-char (point-max))
                 (insert text)))
             t)
            (t (message "Kept the unsent prompt") nil)))))

(defun t3-shell-links--hidden-notice (prompt)
  (when (> (or (alist-get 'hiddenCharacters prompt) 0) 0)
    (message "Removed hidden characters from the T3 prompt link")))

(defun t3-shell-links--open-thread (env thread-id prompt)
  "Show THREAD-ID of ENV, putting linked PROMPT (an alist with text) in its input."
  (let ((buffer (t3-shell-open-thread env thread-id t)))
    (when-let* ((text (alist-get 'text prompt)))
      (when (t3-shell-links--set-prompt buffer text) (t3-shell-links--hidden-notice prompt)))
    buffer))

(defun t3-shell-links-open-thread-link (link &optional callback env tried)
  "Open T3 thread LINK on the connected server it names.
A prompt in the link goes into the shell's input, unsent.  CALLBACK
receives (BUFFER FAILURE).  ENV is the server to ask first; TRIED lists
servers already asked.  Interactively, the thread link at point or the last
kill is the default."
  (interactive (list (t3-shell-links--read-link "T3 thread link" 'thread)))
  (let ((env (or env (t3-shell-links--home-env)))
        (fail (lambda (failure) (if callback (funcall callback nil failure) (t3-shell-links--report failure)))))
    (t3-shell-request
     env "resolve-thread-link" `((link . ,link))
     (t3-shell-links--deferred
      (lambda (target failure)
        (let ((owner (and (not failure) (alist-get 'environmentId target))))
          (cond
           (failure (funcall fail failure))
           ((alist-get 'threadId target)
            (let ((buffer (t3-shell-links--open-thread env (alist-get 'threadId target) (alist-get 'prompt target))))
              (when callback (funcall callback buffer nil))))
           ((and (t3-shell-links--env-by-id owner) (not (memq env tried)))
            (t3-shell-links-open-thread-link link callback (t3-shell-links--env-by-id owner) (cons env tried)))
           (t (funcall fail (t3-shell--not-connected owner))))))))))

(defun t3-shell-links-open-prompt-link (link &optional callback params env)
  "Open T3 new-thread prompt LINK as an unsent draft shell.
Nothing is created or sent.  The linked repository's project is used when this
server has it.  CALLBACK receives (BUFFER FAILURE).  PARAMS are extra request
params (answers to earlier questions) and ENV the server they were asked on.
Without ENV, use the shell's server, else the current buffer's, else read one.
Interactively, the prompt link at point or the last kill is the default."
  (interactive (list (t3-shell-links--read-link "T3 prompt link" 'prompt)))
  (let ((env (or env (t3-shell-links--prompt-env)))
        (fail (lambda (failure) (if callback (funcall callback nil failure) (t3-shell-links--report failure)))))
    (t3-shell-request
     env "prepare-prompt-link" `((link . ,link) ,@params)
     (t3-shell-links--deferred
      (lambda (result failure)
        (cond
         (failure (funcall fail failure))
         ((alist-get 'missingRepository result)
          (if (y-or-n-p (format "%s is not a project on %s.  Use the prompt without a project? "
                                (alist-get 'missingRepository result) (t3-shell-env-display-label env t)))
              (t3-shell-links-open-prompt-link link callback (cons '(withoutProject . t) params) env)
            (funcall fail "Opening the prompt link was cancelled (clone the repository in T3 to use it)")))
         ((alist-get 'threadId result)
          (let ((buffer (t3-shell-links--open-thread env (alist-get 'threadId result) (alist-get 'prompt result))))
            (when callback (funcall callback buffer nil))))
         ((alist-get 'confirmPullRequest result)
          (if (yes-or-no-p (format "Check out %s in a new T3 worktree? " (alist-get 'confirmPullRequest result)))
              (t3-shell-links-open-prompt-link
               link callback (cons `(projectId . ,(alist-get 'id (alist-get 'project result))) params) env)
            (funcall fail "Pull-request checkout was cancelled")))
         (t
          (let* ((project (alist-get 'id (alist-get 'project result)))
                 (selection (alist-get 'modelSelection (alist-get 'defaults (alist-get 'options result))))
                 (workspace (alist-get 'workspaceStrategy result))
                 (buffer (t3-shell-new env project
                                       (append (and selection (list :model-selection selection))
                                               (and workspace (list :workspace-strategy workspace))
                                               (when-let* ((url (alist-get 'pullRequestUrl result)))
                                                 (list :pull-request-url url)))
                                       t))
                 (prompt (alist-get 'prompt result)))
            (when-let* ((text (alist-get 'text prompt))) (t3-shell-links--set-prompt buffer text))
            (t3-shell-links--hidden-notice prompt)
            (when-let* ((notice (alist-get 'promptLinkNotice (alist-get 'options result)))) (message "%s" notice))
            (when callback (funcall callback buffer nil))))))))))

(defun t3-shell-links--land-on-quote (buffer pos citation)
  "Move point from POS in BUFFER to CITATION's quoted text within that response."
  (with-current-buffer buffer
    (let* ((end (or (next-single-property-change pos 't3-shell-row) (point-max)))
           (quote-text (alist-get 'text citation))
           (case-fold-search nil)
           (found (and (stringp quote-text)
                       (save-excursion (goto-char pos) (search-forward quote-text end t)))))
      (when found
        (goto-char (- found (length quote-text)))
        (dolist (window (get-buffer-window-list buffer nil t)) (set-window-point window (point)))
        (require 'pulse)
        (pulse-momentary-highlight-region (point) found))
      (point))))

(defun t3-shell-links-open-citation (href &optional callback)
  "Open assistant quote HREF: show its thread and move to the quoted text.
CALLBACK receives (POSITION FAILURE)."
  (let ((fail (lambda (failure) (if callback (funcall callback nil failure) (t3-shell-links--report failure)))))
    (t3-shell-request
     (t3-shell-links--home-env) "resolve-assistant-citation" `((href . ,href))
     (t3-shell-links--deferred
      (lambda (citation failure)
        (let ((env (and citation (t3-shell-links--env-by-id (alist-get 'environmentId citation)))))
          (cond
           (failure (funcall fail failure))
           ((null env) (funcall fail (t3-shell--not-connected (alist-get 'environmentId citation))))
           (t (let ((buffer (t3-shell-open-thread env (alist-get 'threadId citation) t)))
                (t3-shell-links-goto-message
                 buffer (alist-get 'messageId citation)
                 (lambda (pos failure)
                   (if failure (funcall fail failure)
                     (let ((at (t3-shell-links--land-on-quote buffer pos citation)))
                       (when callback (funcall callback at nil)))))))))))))))

;;;###autoload
(defun t3-shell-links-open (link &optional callback)
  "Open T3 LINK: a thread link, a new-thread prompt link or an assistant quote.
CALLBACK receives (RESULT FAILURE).  Interactively, the T3 link at point or
the last kill is the default."
  (interactive (list (t3-shell-links--read-link "T3 link" 'thread 'prompt 'citation)))
  (pcase (t3-shell-links-link-kind link)
    ('citation (t3-shell-links-open-citation link callback))
    ('prompt (t3-shell-links-open-prompt-link link callback))
    ('thread (t3-shell-links-open-thread-link link callback))
    (_ (user-error "Not a T3 link: %s" link))))

(defun t3-shell-links-open-reference (record &optional callback)
  "Open context RECORD.
A thread reference shows its thread, a response reference its response and a
pull request its page on the web.
CALLBACK receives (RESULT FAILURE)."
  (let ((fail (lambda (failure) (if callback (funcall callback nil failure) (t3-shell-links--report failure)))))
    (pcase (alist-get 'kind record)
      ("thread"
       (let ((env (t3-shell-links--env-by-id (alist-get 'environmentId record))))
         (if (not env) (funcall fail (t3-shell--not-connected (alist-get 'environmentId record)))
           (let ((buffer (t3-shell-open-thread env (alist-get 'threadId record) t)))
             (when callback (funcall callback buffer nil))))))
      ("response"
       (let* ((citation (alist-get 'citation record))
              (env (t3-shell-links--env-by-id (alist-get 'environmentId citation))))
         (if (not env) (funcall fail (t3-shell--not-connected (alist-get 'environmentId citation)))
           (let ((buffer (t3-shell-open-thread env (alist-get 'threadId citation) t)))
             (t3-shell-links-goto-message buffer (alist-get 'messageId citation) callback)))))
      ((guard (alist-get 'pullRequest record))
       (browse-url (alist-get 'url (alist-get 'pullRequest record))))
      (_ (funcall fail "This reference has nothing to open")))))

(defconst t3-shell-links--link-regexp
  (concat "\\(?:t3-citation://\\|t3-thread://\\|t3code://\\|https://app\\.t3\\.codes/\\)[^] \t\n)<>`\"]+")
  "A T3 link in plain text.")

(defun t3-shell-links--link-at-point ()
  "The T3 link at point.
That is a Markdown link's destination, or one written out on this line."
  (or (let ((dest (get-text-property (point) 't3-shell-link)))
        (and (t3-shell-links-link-kind dest) dest))
      (save-excursion
        (let ((here (point)) (end (line-end-position)) best)
          (goto-char (line-beginning-position))
          (while (and (re-search-forward t3-shell-links--link-regexp end t) (not (and best (> (match-beginning 0) here))))
            (when (or (null best) (<= (match-beginning 0) here))
              ;; The sentence's punctuation and markup after it are not the link's.
              (let ((text (buffer-substring-no-properties (line-beginning-position) (match-end 0)))
                    (from (- (match-beginning 0) (line-beginning-position))))
                (setq best (substring text from (save-match-data
                                                  (t3-shell-markdown--bare-url-end text from (length text))))))))
          (and (t3-shell-links-link-kind best) best)))))

(defun t3-shell-links--references-at-point ()
  "Thread and response records of the prompt at point."
  (when-let* ((session (t3-shell-links--buffer-session))
              (row (t3-shell-row-at-point))
              ((equal "user_message" (alist-get 'type (alist-get 'item row))))
              (projected (t3-shell-links--projected session (alist-get 'id (alist-get 'item row)))))
    (seq-filter (lambda (record) (member (alist-get 'kind record) '("thread" "response")))
                (alist-get 'records (alist-get 'context (alist-get 'item projected))))))

(defun t3-shell-links-open-at-point (&optional callback)
  "Open the T3 link at point.
Otherwise open a thread or response the prompt at point references. CALLBACK
receives (RESULT FAILURE)."
  (interactive)
  (if-let* ((chip (t3-shell-links--chip-at (point))))
      (if (car chip) (t3-shell-links-open-reference (car chip) callback)
        (t3-shell-links-open-citation (cdr chip) callback))
    (if-let* ((link (t3-shell-links--link-at-point)))
      (t3-shell-links-open link callback)
    (let ((records (t3-shell-links--references-at-point)))
      (pcase (length records)
        (0 (user-error "No T3 link or reference at point"))
        (1 (t3-shell-links-open-reference (car records) callback))
        (_ (let* ((labels (mapcar (lambda (r) (format "%s: %s" (alist-get 'kind r) (alist-get 'label r))) records))
                  (choices (cl-loop for label in labels for r in records for n from 1
                                    collect (cons (if (> (cl-count label labels :test #'equal) 1)
                                                      (format "%s (%d)" label n) label)
                                                  r)))
                  (choice (t3-shell-read-choice "Open reference: " choices)))
             (t3-shell-links-open-reference (cdr (assoc choice choices)) callback))))))))

;;;; References, replies and quotes in sent prompts

;; Stock draws a sent prompt's references as chips (UserMessageContextChips.tsx): a thread
;; reference is a chip with the thread's title, a response reference (a reply) is a card
;; previewing the response (ResponseReplyCard), and an assistant quote is a card with the quoted
;; passage and its comment (AssistantCitationEmbed).  Each opens its source.  Here they are
;; text with `t3-shell-links-chip-map': RET or a click opens what they name.

(defface t3-shell-links-card '((t :inherit (shadow italic)))
  "Reply and quote cards in sent prompts.")

(defface t3-shell-links-quote-mark '((t :inherit (bold t3-shell-links-card)))
  "The quoted passage in a quote card.")

(defcustom t3-shell-links-card-width 120
  "Characters of a response or quote a card in a sent prompt shows."
  :type 'integer)

(defvar t3-shell-links-chip-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'t3-shell-links-open-chip)
    (define-key map [mouse-1] #'t3-shell-links-open-chip)
    (define-key map [mouse-2] #'t3-shell-links-open-chip)
    (define-key map [follow-link] 'mouse-face)
    map)
  "Keymap on reference chips and quote cards in sent prompts.")

(defun t3-shell-links--flat (text width)
  "TEXT on one line, cut to WIDTH characters with an ellipsis."
  (let ((flat (replace-regexp-in-string "[ \t\n\r]+" " " (or text ""))))
    (if (> (length flat) width) (concat (substring flat 0 (max 0 (1- width))) "…") flat)))

(defun t3-shell-links--query (query)
  "QUERY (the part after `?') as an alist of decoded strings, keys interned."
  (mapcar (lambda (pair)
            (let ((kv (split-string pair "=")))
              (cons (intern (car kv))
                    (decode-coding-string
                     (url-unhex-string (string-replace "+" " " (string-join (cdr kv) "=")))
                     'utf-8))))
          (split-string query "&" t)))

(defun t3-shell-links-parse-citation (href)
  "The assistant quote HREF names, or nil.
The value is an alist like stock's parseAssistantCitationHref."
  (when (string-match "\\`t3-citation://v1/\\([^/?#]+\\)/\\([^/?#]+\\)/\\([^/?#]+\\)\\?\\([^#]*\\)\\'" href)
    (let* ((unhex (lambda (s) (decode-coding-string (url-unhex-string s) 'utf-8)))
           (parts (mapcar (lambda (n) (match-string n href)) '(1 2 3 4)))
           (ids (mapcar unhex (butlast parts)))
           (query (t3-shell-links--query (nth 3 parts))))
      (when (stringp (alist-get 'text query))
        `((environmentId . ,(nth 0 ids))
          (threadId . ,(nth 1 ids))
          (messageId . ,(nth 2 ids))
          (text . ,(alist-get 'text query))
          (prefix . ,(or (alist-get 'prefix query) ""))
          (suffix . ,(or (alist-get 'suffix query) ""))
          ,@(when-let* ((comment (alist-get 'comment query))) `((comment . ,comment))))))))

(defun t3-shell-links--chip (text help &rest props)
  "TEXT as a chip that opens what PROPS name; HELP is its help echo."
  (apply #'propertize text 'mouse-face 'highlight 'keymap t3-shell-links-chip-map 'follow-link t
         'help-echo help props))

(defun t3-shell-links--record-chip (label record)
  (t3-shell-links--chip (t3-shell-links--record-label record label)
                        (if (alist-get 'pullRequest record) "Open this pull request" "Open this thread") 'face 't3-shell-mention 't3-shell-links-record record))

(defun t3-shell-links--reply-card (record)
  "The card a reply shows for the response RECORD it replies to, a line of its own."
  (let* ((citation (alist-get 'citation record))
         (titles (mapconcat (lambda (s) (alist-get 'title s)) (alist-get 'subagents record) ", ")))
    (concat
     (t3-shell-links--chip
      (concat "↩ Replying to"
              (if (string-empty-p titles) "" (concat " " titles))
              ": " (t3-shell-links--flat (string-trim (or (alist-get 'text citation) (alist-get 'label record) ""))
                                         t3-shell-links-card-width))
      (format "Go to the response this replies to: %s" (alist-get 'label record))
      'face 't3-shell-links-card 't3-shell-links-record record)
     "\n")))

(defun t3-shell-links--quote-card (href citation)
  "The card an assistant quote HREF (parsed as CITATION) shows, lines of its own."
  (let* ((prefix (alist-get 'prefix citation))
         (suffix (alist-get 'suffix citation))
         (comment (alist-get 'comment citation))
         (card (concat (propertize "❝ " 'face 't3-shell-links-card)
                       (if (string-empty-p prefix) ""
                         (propertize (concat "…" (t3-shell-links--flat prefix most-positive-fixnum)) 'face 't3-shell-links-card))
                       (propertize (t3-shell-links--flat (alist-get 'text citation) t3-shell-links-card-width)
                                   'face 't3-shell-links-quote-mark)
                       (if (string-empty-p suffix) ""
                         (propertize (concat (t3-shell-links--flat suffix most-positive-fixnum) "…") 'face 't3-shell-links-card)))))
    (concat (t3-shell-links--chip card "Go to the quoted response" 't3-shell-links-citation href)
            "\n" (if comment (concat comment "\n") ""))))

(defconst t3-shell-links--prompt-reference-regexp
  (concat "\\[Assistant quote\\](\\(t3-citation://v1/[^ \t\n)]+\\))"
          "\\|\\[\\([^]\n]*\\)\\](t3-context://v1/\\(thread\\|response\\|review-comment\\)/\\([^)\n]+\\)) ?")
  "An assistant quote, or a reference that opens something, in prompt text.")

(defun t3-shell-links--block-start (out)
  "OUT (reversed pieces) ended at a line start.
This lets a card follow on its own line."
  (let ((text (string-trim-right (apply #'concat (reverse out)) "[ \t]+")))
    (if (or (string-empty-p text) (string-suffix-p "\n" text)) (list text) (list "\n" text))))

(defun t3-shell-links--prompt-chips (text records)
  "TEXT with its references and assistant quotes as chips and cards.
The references are thread and response references. RECORDS are the message's
context records; other references are left as they are."
  (let ((pos 0) out after-card)
    (while (string-match t3-shell-links--prompt-reference-regexp text pos)
      (let* ((start (match-beginning 0)) (end (match-end 0))
             (whole (match-string 0 text))
             (href (match-string 1 text))
             (label (match-string 2 text))
             (kind (match-string 3 text))
             (id (match-string 4 text))
             (record (and id (seq-find (lambda (r) (equal (alist-get 'contextId r) id)) records)))
             (citation (and href (t3-shell-links-parse-citation href))))
        (push (funcall (if after-card (lambda (s) (string-trim-left s "[ \t]+")) #'identity)
                       (substring text pos start))
              out)
        (setq after-card (or citation (and record (equal kind "response"))))
        (cond
         (citation (setq out (cons (t3-shell-links--quote-card href citation) (t3-shell-links--block-start out))))
         ((and record (equal kind "response"))
          (setq out (cons (t3-shell-links--reply-card record) (t3-shell-links--block-start out))))
         ((and record (or (equal kind "thread") (alist-get 'pullRequest record)))
          (push (t3-shell-links--record-chip label record) out)
          (when (string-suffix-p " " whole) (push " " out)))
         (t (push whole out)))
        (setq pos end)))
    (push (if after-card (string-trim-left (substring text pos) "[ \t]+") (substring text pos)) out)
    (string-trim-right (apply #'concat (nreverse out)) "\n+")))

(defun t3-shell-links--plain-links (text)
  "TEXT with Markdown links made clickable outside chips, as stock renders prompts."
  (let ((pos 0) (n (length text)) out)
    (while (< pos n)
      (let* ((chip (or (get-text-property pos 't3-shell-links-record text)
                       (get-text-property pos 't3-shell-links-citation text)
                       (get-text-property pos 't3-shell-link text)
                       (eq (get-text-property pos 'face text) 't3-shell-mention)))
             ;; A context chip can have a label but no live link.  Preserve
             ;; its face and help text when parsing the surrounding prose.
             (next (next-property-change pos text n)))
        (push (if chip (substring text pos next)
                (let ((face (get-text-property pos 'face text)))
                  (t3-shell-markdown-inline (substring-no-properties text pos next) face 'links-only)))
              out)
        (setq pos next)))
    (apply #'concat (nreverse out))))

(defun t3-shell-links-render-prompt (text records render-chips)
  "Sent prompt TEXT with its references (RECORDS) as chips.
Its Markdown links are live. RENDER-CHIPS draws the remaining references, such
as file mentions."
  (t3-shell-links--plain-links (funcall render-chips (t3-shell-links--prompt-chips text records) records)))

(setq t3-shell-ui-prompt-chips-function
      (lambda (text records) (t3-shell-links-render-prompt text records #'t3-shell-ui--context-chips)))

(defun t3-shell-links--chip-at (pos)
  "(RECORD . HREF) of the chip at POS, or nil."
  (let ((record (get-text-property pos 't3-shell-links-record))
        (href (get-text-property pos 't3-shell-links-citation)))
    (and (or record href) (cons record href))))

(defun t3-shell-links-open-chip (&optional event callback)
  "Open the reference chip or quote card at point, or at mouse EVENT.
CALLBACK receives (RESULT FAILURE)."
  (interactive (list last-nonmenu-event))
  (let* ((mouse (mouse-event-p event))
         (buffer (if mouse (window-buffer (posn-window (event-start event))) (current-buffer)))
         (pos (if mouse (posn-point (event-start event)) (point)))
         (chip (with-current-buffer buffer (t3-shell-links--chip-at pos))))
    (unless chip (user-error "No T3 reference here"))
    (with-current-buffer buffer
      (if (car chip)
          (t3-shell-links-open-reference (car chip) callback)
        (t3-shell-links-open-citation (cdr chip) callback)))))

;;;; Org links and bookmarks

;; An Org link `t3-shell:THREAD?env=ENV[&message=MESSAGE]' and a bookmark both name a thread by
;; its id and its server's T3 environment id; following one shows the live shell, or opens the
;; thread on that server when it is connected, and goes to the message, paging older history in.

(defun t3-shell-links--message-at-point ()
  "The message id of the transcript row at point, or nil."
  (when-let* ((row (t3-shell-row-at-point))
              (session (t3-shell-links--buffer-session (current-buffer))))
    (or (alist-get 'messageId (alist-get 'item row))
        (alist-get 'messageId (alist-get 'item (t3-shell-links--projected session (alist-get 'id (alist-get 'item row))))))))

(defun t3-shell-links--show (env thread-id message display)
  "Show THREAD-ID of ENV (popping to it when DISPLAY) and go to MESSAGE when given.
Return the shell buffer."
  (let ((buffer (t3-shell-open-thread env thread-id display)))
    (when message (t3-shell-links-goto-message buffer message))
    buffer))

;;;###autoload
(defun t3-shell-links-org-store ()
  "Store an Org link to this shell's thread, at the message at point."
  (when-let* (((derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode))
              (session (t3-shell-links--buffer-session (current-buffer)))
              (id (t3-shell-session-thread-id session)))
    (let ((message (t3-shell-links--message-at-point)))
      (org-link-store-props
       :type "t3-shell"
       :link (format "t3-shell:%s?env=%s%s" (url-hexify-string id)
                     (url-hexify-string (t3-shell-env-id (t3-shell-session-env session)))
                     (if message (concat "&message=" (url-hexify-string message)) ""))
       :description (or (t3-shell-session-title session) id)))))

;;;###autoload
(defun t3-shell-links-org-follow (path &optional _prefix)
  "Follow Org link PATH, `THREAD?env=ENV[&message=MESSAGE]'."
  (unless (string-match "\\`\\([^?]+\\)\\?\\(.*\\)\\'" path)
    (user-error "Not a T3 Shell link: %s" path))
  (let* ((thread (url-unhex-string (match-string 1 path)))
         (query (t3-shell-links--query (match-string 2 path)))
         (env-id (or (alist-get 'env query) (user-error "The T3 Shell link names no server")))
         (env (or (t3-shell-links--env-by-id env-id)
                  (t3-shell-not-connected env-id))))
    (t3-shell-links--show env thread (alist-get 'message query) t)))

(with-eval-after-load 'ol
  (declare-function org-link-set-parameters "ol")
  (org-link-set-parameters "t3-shell" :follow #'t3-shell-links-org-follow :store #'t3-shell-links-org-store))

(declare-function org-link-store-props "ol")
(declare-function bookmark-prop-get "bookmark")
(defvar bookmark-make-record-function)

(defun t3-shell-links-bookmark-make-record ()
  "A bookmark record for this shell's thread, at the message at point."
  (let* ((session (t3-shell-links--live-session))
         (env (t3-shell-session-env session))
         (message (t3-shell-links--message-at-point)))
    `(,(format "T3: %s" (or (t3-shell-session-title session) (t3-shell-session-thread-id session)))
      (handler . t3-shell-links-bookmark-jump)
      (thread . ,(t3-shell-session-thread-id session))
      (environment . ,(t3-shell-env-id env))
      (url . ,(t3-shell-env-url env))
      ,@(and message `((message . ,message))))))

;;;###autoload
(defun t3-shell-links-bookmark-jump (bookmark)
  "Show the T3 thread BOOKMARK names, on its server, at its message."
  (let* ((url (bookmark-prop-get bookmark 'url))
         (env (or (t3-shell-links--env-by-id (bookmark-prop-get bookmark 'environment))
                  (let ((by-url (and url (t3-shell-env-by-url url))))
                    (and by-url (eq 'connected (t3-shell-env-state by-url)) by-url))
                  (t3-shell-not-connected url))))
    (set-buffer (t3-shell-links--show env (bookmark-prop-get bookmark 'thread)
                                      (bookmark-prop-get bookmark 'message) nil))))

(defun t3-shell-links--install-bookmarks ()
  (setq-local bookmark-make-record-function #'t3-shell-links-bookmark-make-record))

(add-hook 't3-shell-mode-hook #'t3-shell-links--install-bookmarks)
(add-hook 't3-shell-viewport-view-mode-hook #'t3-shell-links--install-bookmarks)

;;;; Markdown links in shells follow T3 links here

(defvar-local t3-shell-links--fallback-follow nil
  "The shell's link function before this module wrapped it.")

(defun t3-shell-links--follow (dest)
  "Open DEST in Emacs when it is a T3 link, else as the shell would."
  (if (t3-shell-links-link-kind dest)
      (t3-shell-links-open dest)
    (funcall (or t3-shell-links--fallback-follow #'browse-url) dest)))

(defun t3-shell-links--install-follow ()
  "Make Markdown links in this shell open T3 links in Emacs."
  (unless (eq t3-shell-markdown-link-function #'t3-shell-links--follow)
    (setq t3-shell-links--fallback-follow t3-shell-markdown-link-function)
    (setq-local t3-shell-markdown-link-function #'t3-shell-links--follow)))

(add-hook 't3-shell-mode-hook #'t3-shell-links--install-follow)
(dolist (buffer (t3-shell-buffers))
  (with-current-buffer buffer (t3-shell-links--install-follow) (t3-shell-links--install-bookmarks)))

;;;; Menu and keys

(defconst t3-shell-links--menu
  '(("Copy message" . t3-shell-links-copy-message)
    ("Copy…" . t3-shell-links-copy)
    ("Copy full transcript (JSON Lines)" . t3-shell-links-copy-transcript)
    ("Copy prompt link" . t3-shell-links-copy-prompt-link)
    ("Quote region" . t3-shell-links-quote)
    ("Reply to this response" . t3-shell-links-reply)
    ("Paste with thread references" . t3-shell-links-yank)
    ("Open link or reference at point" . t3-shell-links-open-at-point))
  "Choices of `t3-shell-links-menu'.")

(defun t3-shell-links-menu ()
  "Choose a copy, quote, paste or open action for point."
  (interactive (t3-shell-links--ensure t) t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((choice (t3-shell-read-choice "Link action: " (mapcar #'car t3-shell-links--menu))))
    (call-interactively (alist-get choice t3-shell-links--menu nil nil #'equal))))

(defvar-keymap t3-shell-links-map
  :doc "Link, copy and quote commands, for binding under a prefix of your choice."
  "k" #'t3-shell-links-menu
  "w" #'t3-shell-links-copy-message
  "l" #'t3-shell-links-copy-thread-link
  "t" #'t3-shell-links-copy-transcript
  "p" #'t3-shell-links-copy-prompt-link
  "q" #'t3-shell-links-quote
  "r" #'t3-shell-links-reply
  "y" #'t3-shell-links-yank
  "o" #'t3-shell-links-open-at-point
  "O" #'t3-shell-links-open)

(defun t3-shell-links-unload-function ()
  "Undo the module's hooks."
  (remove-hook 't3-shell-compose-params-functions #'t3-shell-links--references-params)
  (remove-hook 't3-shell-mode-hook #'t3-shell-links--install-follow)
  (remove-hook 't3-shell-mode-hook #'t3-shell-links--install-bookmarks)
  (when (boundp 'org-link-parameters)
    (setq org-link-parameters (assoc-delete-all "t3-shell" org-link-parameters)))
  (setq t3-shell-ui-prompt-chips-function #'t3-shell-ui--context-chips)
  (when (eq t3-shell-markdown-link-label-function #'t3-shell-links-thread-link-label)
    (setq t3-shell-markdown-link-label-function nil))
  (dolist (buffer (t3-shell-buffers))
    (with-current-buffer buffer
      (when (eq t3-shell-markdown-link-function #'t3-shell-links--follow)
        (setq-local t3-shell-markdown-link-function t3-shell-links--fallback-follow))
      (kill-local-variable 'bookmark-make-record-function)))
  (setq selection-converter-alist
        (seq-remove #'t3-shell-links--own-converter-p selection-converter-alist))
  nil)

(provide 't3-shell-links)
;;; t3-shell-links.el ends here
