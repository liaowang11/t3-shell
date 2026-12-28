;;; t3-shell-viewport.el --- View and compose pages for T3 Shell -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; A port of agent-shell's viewport to T3 Shell.  Each shell can have one
;; viewport buffer, named after it with a " [viewport]" suffix, that shows one
;; interaction (a prompt and its response) per page:
;;
;; * View pages (`t3-shell-viewport-view-mode'): read the conversation one
;;   page at a time with `f' and `b'; folds, buttons, permission keys and links
;;   work as in the shell and act on the shell's session.  Pages come from the
;;   history the shell has loaded; `b' on the first loaded page asks T3 for the
;;   previous page of history, and nothing else does.
;; * The compose page (`t3-shell-viewport-compose-mode'): write a prompt with
;;   the shell's `@', `/' and `$' completion and attachments; `C-c C-c' sends it
;;   through the shell's own input, so drafts launch, busy keys follow the profile,
;;   built-in commands run and `t3-shell-compose-params-functions' apply exactly
;;   as from the shell.
;;
;; `C-c C-o' (`t3-shell-viewport-toggle') switches between a shell and its
;; viewport, keeping the place: from the shell's prompt it opens the compose
;; page with the unsent draft, from the transcript the page under point.
;;
;; The viewport follows the session through `t3-shell-subscribe-to': the last
;; page streams while the agent works, and the viewport dies with its shell.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell)
(require 't3-shell-markdown-preview)

(declare-function t3-shell-imenu-create-index "t3-shell")
(declare-function t3-shell-review-work "t3-shell-review")

(defgroup t3-shell-viewport nil
  "View and compose pages for T3 Shell."
  :group 't3-shell)

(defface t3-shell-viewport-prompt '((t :inherit font-lock-doc-face))
  "Face for the sent prompt on a viewport's view page."
  :group 't3-shell-viewport)

(defconst t3-shell-viewport--suffix " [viewport]"
  "Suffix of a viewport buffer's name, after its shell's name.")

;;;; State (kept across the view and compose modes)

(defvar-local t3-shell-viewport--shell nil "The shell buffer this viewport belongs to.")
(defvar-local t3-shell-viewport--session nil "The shell's session.")
(defvar-local t3-shell-viewport--subscription nil "Session event subscription token.")
(defvar-local t3-shell-viewport--page nil
  "The shown page's prompt item id, or nil to follow the newest page.")
(defvar-local t3-shell-viewport--pending-earlier nil
  "Pending history request as (FIRST-PAGE-ID . ORIGINAL-CURSOR), or nil.")
(defvar-local t3-shell-viewport--fold-table nil "This viewport's fold states (key -> open/closed).")
(defvar-local t3-shell-viewport--page-points nil "Alist of page id -> point last read there.")
(defvar-local t3-shell-viewport--page-starts nil "Alist of page id -> window-start last read there.")
(defvar-local t3-shell-viewport--tail-id nil "Last known prompt id of the newest page.")
(defvar-local t3-shell-viewport--pages-cache nil "Cached (KEY . PAGES) for `t3-shell-viewport-pages'.")
(defvar-local t3-shell-viewport--compose-snapshot nil
  "A parked compose draft: plist (:string :files :point).")
(defvar-local t3-shell-viewport--steered nil
  "The newest prompt's id when this viewport sent a steer, until the steer shows.")
(defvar-local t3-shell-viewport--position nil "(INDEX . TOTAL) of the page shown, 1-based.")
(defvar-local t3-shell-viewport--shown nil
  "(INPUTS . BLOCKS) of the earlier page shown, or nil.
INPUTS is `t3-shell-viewport--page-inputs' when it was drawn, BLOCKS the
`t3-shell-ui--blocks' it left.")

(dolist (var '(t3-shell-viewport--shell t3-shell-viewport--session t3-shell-viewport--subscription
               t3-shell-viewport--page t3-shell-viewport--pending-earlier t3-shell-viewport--fold-table
               t3-shell-viewport--page-points t3-shell-viewport--page-starts t3-shell-viewport--tail-id
               t3-shell-viewport--pages-cache
               t3-shell-viewport--compose-snapshot t3-shell-compose--temp-dir))
  (put var 'permanent-local t))

;;;; Buffers

(defun t3-shell-viewport-buffer (shell &optional existing-only)
  "SHELL's viewport buffer; create it unless EXISTING-ONLY."
  (or (seq-find (lambda (buffer) (eq (buffer-local-value 't3-shell-viewport--shell buffer) shell))
                (buffer-list))
      (unless existing-only
        (let ((session (or (t3-shell-buffer-session shell) (t3-shell--need-shell)))
              (buffer (generate-new-buffer (concat (buffer-name shell) t3-shell-viewport--suffix))))
          (with-current-buffer buffer
            (setq t3-shell-viewport--shell shell
                  t3-shell-viewport--session session
                  t3-shell-viewport--fold-table (make-hash-table :test #'equal)
                  default-directory (buffer-local-value 'default-directory shell))
            (setq t3-shell-viewport--subscription
                  (t3-shell-subscribe-to :session session
                                         :on-event (lambda (event)
                                                     (when (buffer-live-p buffer)
                                                       (with-current-buffer buffer (t3-shell-viewport--on-event event))))))
            (t3-shell-viewport-view-mode))
          buffer))))

(defun t3-shell-viewport--live-shell ()
  "This viewport's shell buffer; signal when it is gone."
  (if (buffer-live-p t3-shell-viewport--shell) t3-shell-viewport--shell
    (user-error "This viewport's shell is gone")))

(defun t3-shell-viewport--ensure ()
  "Signal a user error unless this is a viewport, on either page; return nil."
  (unless (and (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
               t3-shell-viewport--session)
    (user-error "Not in a T3 viewport")))

(defun t3-shell-viewport--context-env ()
  "This viewport's server, for `t3-shell-context-environment-function'."
  (and t3-shell-viewport--session (t3-shell-session-env t3-shell-viewport--session)))

(defun t3-shell-viewport--actions-hint (map)
  "The mode line's hint naming the key of `t3-shell-actions' in MAP."
  (concat "  " (substring-no-properties (substitute-command-keys (format "\\<%s>\\[t3-shell-actions]" map)))
          " Actions"))

(defun t3-shell-viewport--shell-of-current ()
  "The shell buffer of the current shell or viewport buffer."
  (cond ((derived-mode-p 't3-shell-mode) (current-buffer))
        (t3-shell-viewport--shell (t3-shell-viewport--live-shell))
        (t (t3-shell--need-shell))))

(defun t3-shell-viewport--discard-clipboard ()
  "Release unsent clipboard files in this viewport, not the shell's directory."
  (dolist (file t3-shell-compose--files)
    ;; Stash restores have their own ownership rules and :temp-dir.
    (unless (plist-get file :temp-dir)
      (t3-shell-compose--cleanup-temp-file file))))

(defun t3-shell-viewport--kill ()
  (when t3-shell-viewport--subscription
    (t3-shell-unsubscribe t3-shell-viewport--subscription)
    (setq t3-shell-viewport--subscription nil))
  (t3-shell-compose-keep-drafts t3-shell-viewport--session t3-shell-viewport--compose-snapshot)
  (dolist (file (plist-get t3-shell-viewport--compose-snapshot :files))
    (t3-shell-compose--cleanup-temp-file file))
  (setq t3-shell-viewport--compose-snapshot nil t3-shell-compose--history nil)
  (t3-shell-viewport--discard-clipboard)
  (t3-shell-compose-cleanup))

(defun t3-shell-viewport--on-event (event)
  (pcase (plist-get event :event)
    ("clean-up" (let ((kill-buffer-query-functions nil)) (kill-buffer (current-buffer))))
    ("title-changed"
     (when (buffer-live-p t3-shell-viewport--shell)
       ;; The shell may hear of its new title only after this page.
       (with-current-buffer t3-shell-viewport--shell (t3-shell--rename))
       (rename-buffer (concat (buffer-name t3-shell-viewport--shell) t3-shell-viewport--suffix) t)
       ;; A draft sent elsewhere runs in another checkout.
       (setq default-directory (buffer-local-value 'default-directory t3-shell-viewport--shell)))
     (force-mode-line-update))
    ((or "projection" "worktree-setup")
     (t3-shell-schedule-render t3-shell-viewport--session #'t3-shell-viewport--update))
    ((or "state-changed" "history-paged" "connection" "thread-deleted" "error" "answers-picked"
         "item-detail" "provider-banners" "notices-changed" "shelf-changed" "branch-changed")
     (when (derived-mode-p 't3-shell-viewport-view-mode)
       (t3-shell-viewport--render))
     (force-mode-line-update))))

(defun t3-shell-viewport--update ()
  "Show the session's new projection.
An earlier page whose inputs are unchanged keeps its text; only the page count
and header can have changed, and those it already shows."
  (when (derived-mode-p 't3-shell-viewport-view-mode)
    (let ((shown t3-shell-viewport--shown))
      (if (and shown (eq (cdr shown) t3-shell-ui--blocks)
               (equal (car shown) (t3-shell-viewport--page-inputs))
               ;; A linked thread can be renamed independently of this projection.
               (cl-every (lambda (turn) (t3-shell-ui--turn-current-p turn t3-shell-ui--markdown-cache))
                         (caar shown)))
          (t3-shell-rendered t3-shell-viewport--session)
        (t3-shell-viewport--render))))
  (force-mode-line-update))

;;;; Pages

(defun t3-shell-viewport--block-item (text)
  "The item of the transcript row in block TEXT, or nil."
  (when-let* ((pos (text-property-not-all 0 (length text) 't3-shell-row nil text)))
    (alist-get 'item (get-text-property pos 't3-shell-row text))))

(defun t3-shell-viewport--shell-view (session)
  "SESSION's shell tool visibility and Zen reveal, as (VISIBILITY . REVEALED).
Both are set per shell buffer; its viewport pages follow them."
  (let ((shell (t3-shell-session-buffer session)))
    (if (buffer-live-p shell)
        (cons (buffer-local-value 't3-shell-ui-tool-visibility shell)
              (buffer-local-value 't3-shell-ui-revealed-message shell))
      (cons t3-shell-ui-tool-visibility t3-shell-ui-revealed-message))))

(defun t3-shell-viewport--page-start-p (item prompt)
  "Whether ITEM starts a page.  PROMPT began the current page, if any.
A steer stays on the page of the turn it joined."
  (not (and prompt
            (member (alist-get 'inputIntent item) '("steer" "promoted_queued_to_steer"))
            (member (alist-get 'runId item) (list nil (alist-get 'runId prompt))))))

(defun t3-shell-viewport--page-style ()
  "Widths and label functions used by cached page blocks."
  (list (t3-shell-ui--table-width) (bound-and-true-p t3-shell-links-card-width)
        t3-shell-ui-prompt-chips-function t3-shell-ui-fold-background-updates t3-shell-markdown-link-label-function))

(defun t3-shell-viewport--page-inputs ()
  "Everything the earlier page shown reads from its session, or nil.
The first element holds cached turns for checking live link labels.
The rest includes its number and count, its rows and those of the prior
page (whose last block can space its first), every row and record of
their runs, and the projection data and settings their blocks consult.  Nil
when following the newest page, or when the shown page cannot be found."
  (when-let* ((id t3-shell-viewport--page)
              ((not t3-shell-viewport--pending-earlier))
              ((not t3-shell-ui-all-open))
              (session t3-shell-viewport--session)
              (projection (t3-shell-session-projection session)))
    (let* ((view (t3-shell-viewport--shell-view session))
           (zen (eq (car view) 'zen))
           ids page before current found last-unassigned prompt)
      ;; Rows before the first prompt join the first page.
      (dolist (row (alist-get 'visibleTurnItems projection))
        (let ((item (alist-get 'item row)))
          ;; Zen treats all answers without a run as one run.  Only its
          ;; final id matters here, so streaming its text can still skip.
          (when (and zen (not (alist-get 'runId item)) (equal (alist-get 'type item) "assistant_message"))
            (setq last-unassigned (alist-get 'id item)))
          (when (and (equal (alist-get 'type item) "user_message")
                     (t3-shell-viewport--page-start-p item prompt))
            (setq prompt item)
            (when ids
              (cond ((equal (car ids) id) (setq page current found t))
                    ((not found) (setq before current)))
              (setq current nil))
            (push (alist-get 'id item) ids))
          (unless found (push row current))))
      (when (and ids (equal (car ids) id)) (setq page current found t))
      (setq ids (nreverse ids))
      (when (and found (= 1 (seq-count (lambda (each) (equal each id)) ids)))
        (let* ((rows (append before page))
               (runs (delete-dups (delq nil (mapcar (lambda (row) (alist-get 'runId (alist-get 'item row))) rows))))
               (records (seq-filter (lambda (run) (member (alist-get 'id run) runs))
                                    (alist-get 'runs projection))))
          ;; Leading rows may form a separate turn before the first prompt.
          (list (when-let* ((table (cddr t3-shell-ui--turn-cache)))
                  (cl-loop for row in rows
                           for turn = (gethash (alist-get 'id (alist-get 'item row)) table)
                           when turn collect turn))
                (seq-position ids id) (length ids) page before records last-unassigned
                ;; Rows of those runs on later pages change their timing and Zen answers.
                (seq-filter (lambda (row) (member (alist-get 'runId (alist-get 'item row)) runs))
                            (alist-get 'visibleTurnItems projection))
                (alist-get 'id (car (last (seq-filter (lambda (run) (t3-shell-string (alist-get 'startedAt run)))
                                                      (alist-get 'runs projection)))))
                (delq nil (mapcar (lambda (run)
                                    (and (member (alist-get 'status run) '("preparing" "starting" "running" "waiting"))
                                         (alist-get 'id run)))
                                  (alist-get 'runs projection)))
                (alist-get 'runtimeRequests projection) (alist-get 'sentMessages projection)
                (alist-get 'htmlRenders projection) (alist-get 'displayToolFailures projection)
                (t3-shell-session-history session) (t3-shell-session-status session)
                (t3-shell-session-title session) (t3-shell-env-label (t3-shell-session-env session))
                (gethash session t3-shell--child-approval-keys) (t3-shell-session-picks session)
                (t3-shell-compose-draft-files session)
                (t3-shell-session-details session) view
                (t3-shell-ui--fold-settings) (t3-shell-viewport--page-style)))))))

(defun t3-shell-viewport--compute-pages (session)
  "Build SESSION's interaction pages as a list of (ID . BLOCKS), oldest first."
  (let* ((projection (t3-shell-session-projection session))
         (working (eq (t3-shell-session-status session) 'working))
         (t3-shell-ui-show-prompt-prefix nil)
         (view (t3-shell-viewport--shell-view session))
         (t3-shell-ui-tool-visibility (car view))
         (t3-shell-ui-revealed-message (cdr view))
         (blocks (and projection (t3-shell-ui-blocks projection (t3-shell-session-history session) working session)))
         (pages '()) (current nil) (id nil) (leading '()) prompt)
    (dolist (block blocks)
      (cond
       ((equal (car block) "history"))
       ((when-let* ((item (t3-shell-viewport--block-item (cdr block)))
                    ((equal (alist-get 'type item) "user_message"))
                    ((t3-shell-viewport--page-start-p item prompt)))
          (setq prompt item))
        (when id (push (cons id (nreverse current)) pages))
        ;; `current' is built newest first; rows before the first prompt lead its page.
        (setq id (car block) current (cons block leading) leading nil))
       (id (push block current))
       (t (push block leading))))
    (cond (id (push (cons id (nreverse current)) pages))
          (leading (push (cons "" (nreverse leading)) pages)))
    (nreverse pages)))

(defun t3-shell-viewport-pages (session)
  "SESSION's loaded interactions as a list of (ID . BLOCKS), oldest first.
ID is the prompt's item id; BLOCKS are the transcript blocks of the prompt, its
response and any steers that joined its turn, rendered with the current buffer's
folds.  Rows before the first loaded prompt join the first page.  The newest
page carries the queue.  Live notices are added at draw time, not cached."
  (if (and (derived-mode-p 't3-shell-viewport-view-mode)
           (eq session t3-shell-viewport--session)
           (not t3-shell-ui-all-open))
      (let* ((proj (t3-shell-session-projection session))
             (hist (t3-shell-session-history session))
             (status (t3-shell-session-status session))
             (folds (t3-shell-ui--fold-settings))
             ;; A child can settle or lose its provider without a new parent projection.
             (children (gethash session t3-shell--child-approval-keys))
             (view (t3-shell-viewport--shell-view session))
             (picks (t3-shell-session-picks session))
             (details (t3-shell-session-details session))
             (files (t3-shell-compose-draft-files session))
             (style (t3-shell-viewport--page-style))
             (cached-key (car t3-shell-viewport--pages-cache)))
        (if (and t3-shell-viewport--pages-cache
                 (eq (nth 0 cached-key) proj)
                 (eq (nth 1 cached-key) hist)
                 (eq (nth 2 cached-key) status)
                 (equal (nth 3 cached-key) folds)
                 (eq (nth 4 cached-key) children)
                 (equal (nth 5 cached-key) style)
                 (equal (nth 6 cached-key) view)
                 (eq (nth 7 cached-key) picks)
                 (eq (nth 8 cached-key) details)
                 (equal (nth 9 cached-key) files)
                 t3-shell-ui--turn-cache
                 (catch 'stale
                   (maphash (lambda (_id turn)
                              (unless (t3-shell-ui--turn-current-p turn t3-shell-ui--markdown-cache)
                                (throw 'stale nil)))
                            (cddr t3-shell-ui--turn-cache))
                   t))
            (cdr t3-shell-viewport--pages-cache)
          (let ((pages (t3-shell-viewport--compute-pages session)))
            (setq t3-shell-viewport--pages-cache (cons (list proj hist status folds children style view picks details files) pages))
            pages)))
    (t3-shell-viewport--compute-pages session)))

(defun t3-shell-viewport--index (pages)
  "Index in PAGES of the page to show."
  (or (and t3-shell-viewport--page
           ;; A steer that led a page joins an earlier one when more history loads.
           (seq-position pages t3-shell-viewport--page (lambda (page id) (assoc id (cdr page)))))
      (max 0 (1- (length pages)))))

(defun t3-shell-viewport--more-history-p ()
  (t3-shell-truthy (alist-get 'hasMoreHistory (t3-shell-session-history t3-shell-viewport--session))))

(defun t3-shell-viewport-position ()
  "The page shown as (INDEX . TOTAL), counting loaded pages from 1."
  t3-shell-viewport--position)

;;;; Rendering a page

(defun t3-shell-viewport--question ()
  "The question at point for `t3-shell-question-override'.
The shell's point may be on another one."
  (or t3-shell-question-override (get-text-property (point) 't3-shell-question) 'none))

(defun t3-shell-viewport--in-shell (command shell)
  "A command that runs COMMAND in SHELL, where its session lives."
  (lambda ()
    (interactive)
    (let ((t3-shell-question-override (t3-shell-viewport--question)))
      (with-current-buffer shell
        (save-excursion (call-interactively command))))))

(defconst t3-shell-viewport--row-commands
  '(t3-shell-fork-at-point t3-shell-rewind-at-point t3-shell-checkpoint-patch t3-shell-open-row-thread)
  "Thread commands that act on the message at point.")

(defun t3-shell-viewport--thread-map ()
  "`t3-shell-thread-map' with each command run in this viewport's shell.
A command that acts on the message at point gets this page's message."
  (let ((shell (t3-shell-viewport--live-shell))
        (map (make-sparse-keymap)))
    (map-keymap
     (lambda (event command)
       (when (commandp command)
         (define-key map (vector event)
                     (lambda ()
                       (interactive)
                       ;; The shell's point is elsewhere: hand over the row point is on here.
                       (let ((t3-shell-row-override (t3-shell-row-at-point)))
                         (when (and (memq command t3-shell-viewport--row-commands) (not t3-shell-row-override))
                           (user-error "Put point on a message of a view page first"))
                         (with-current-buffer shell
                           (save-excursion (call-interactively command))))))))
     t3-shell-thread-map)
    map))

(defun t3-shell-viewport-thread-commands ()
  "Read the next key of `t3-shell-thread-map' and run its command on this thread.
The command runs in the thread's shell, as \\`C-c C-x' does there."
  (interactive (t3-shell-viewport--ensure) t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  ;; Hand a prefix argument on to the command, as a prefix keymap does.
  (setq prefix-arg current-prefix-arg)
  (set-transient-map (t3-shell-viewport--thread-map) nil nil (t3-shell-thread-commands-message)))

(defun t3-shell-viewport--shell-map (map shell)
  "A copy of MAP whose commands run in SHELL.
Fold and button commands stay: the view mode remaps them to page-aware ones."
  (let ((new (make-sparse-keymap)))
    (map-keymap (lambda (event binding)
                  (cond ((memq binding '(t3-shell-ui-press t3-shell-ui-toggle))
                         (define-key new (vector event) binding))
                        ((keymapp binding)
                         (define-key new (vector event) (t3-shell-viewport--shell-map binding shell)))
                        ((commandp binding)
                         (define-key new (vector event) (t3-shell-viewport--in-shell binding shell)))))
                map)
    new))

(defun t3-shell-viewport--in-shell-fn (fn shell)
  "Wrap FN so it executes inside SHELL."
  (lambda (&rest args)
    (let ((t3-shell-question-override (t3-shell-viewport--question)))
      (with-current-buffer shell
        (save-excursion (apply fn args))))))

(defun t3-shell-viewport--adapt (text shell)
  "TEXT with its request and queue keys acting on SHELL's session."
  (let ((text (copy-sequence text)) (pos 0) (end (length text)))
    (while (< pos end)
      (let ((next (next-single-property-change pos 'keymap text end))
            (map (get-text-property pos 'keymap text)))
        (when (and map (or (get-text-property pos 't3-shell-request text)
                           (get-text-property pos 't3-shell-queue text)))
          (put-text-property pos next 'keymap (t3-shell-viewport--shell-map map shell) text))
        (setq pos next)))
    (setq pos 0)
    (while (< pos end)
      (let ((next (next-single-property-change pos 't3-shell-request-actions text end))
            (actions (get-text-property pos 't3-shell-request-actions text)))
        (when actions
          (put-text-property
           pos next 't3-shell-request-actions
           ;; `options' holds the choices' labels, not a command.
           (mapcar (lambda (entry) (if (eq (car entry) 'options) entry
                                     (cons (car entry) (t3-shell-viewport--in-shell-fn (cdr entry) shell))))
                   actions)
           text))
        (setq pos next)))
    text))

(defun t3-shell-viewport--inset (text)
  "Set TEXT's prompt and response in the reading column; return TEXT.
Indent them by `t3-shell-ui--inset' with display prefixes, leaving fold
arrows, notices and tool output in their own columns, and show the prompt
in `t3-shell-viewport-prompt'.  Modifies TEXT, a copy made for this page."
  (let ((end (length text)) (pos 0))
    (while (< pos end)
      (let ((next (next-single-property-change pos 't3-shell-turn text end)))
        (when (get-text-property pos 't3-shell-turn text)
          (t3-shell-ui-prefix-lines text t3-shell-ui--inset pos next)
          (let ((at pos))
            (while (< at next)
              (let ((stop (next-single-property-change at 'face text next))
                    (face (get-text-property at 'face text)))
                (when (memq 't3-shell-user-input (ensure-list face))
                  (put-text-property at stop 'face
                                     (if (consp face)
                                         (cl-substitute 't3-shell-viewport-prompt 't3-shell-user-input face)
                                       't3-shell-viewport-prompt)
                                     text))
                (setq at stop)))))
        (setq pos next)))
    ;; Rendered Markdown, unless it is output inside a tool's fold.
    (setq pos 0)
    (while (< pos end)
      (let ((next (next-single-property-change pos 't3-shell-markdown-doc text end)))
        (when (and (get-text-property pos 't3-shell-markdown-doc text)
                   (not (get-text-property pos 't3-shell-fold-body text)))
          (t3-shell-ui-prefix-lines text t3-shell-ui--inset pos next))
        (setq pos next)))
    text))

(defun t3-shell-viewport--property-equal (start end prop value)
  "First position in START..END whose PROP is `equal' to VALUE, or nil."
  (let ((pos start) found)
    (while (and (not found) pos (< pos end))
      (if (equal (get-text-property pos prop) value)
          (setq found pos)
        (setq pos (next-single-property-change pos prop nil end))))
    found))

(defun t3-shell-viewport--block-start (key)
  "Start of the shown block KEY in the current buffer, or nil."
  (seq-some (lambda (block) (and (equal (car block) key) (marker-position (nth 2 block))))
            (append t3-shell-ui--blocks nil)))

(defun t3-shell-viewport--block-bounds (key)
  "Return (START . END) for shown block KEY in the current buffer, or nil."
  (when t3-shell-ui--blocks
    (let ((n (length t3-shell-ui--blocks))
          (i 0)
          found)
      (while (and (not found) (< i n))
        (let ((block (aref t3-shell-ui--blocks i)))
          (when (equal (car block) key)
            (let ((start (marker-position (nth 2 block)))
                  (end (if (< (1+ i) n)
                           (marker-position (nth 2 (aref t3-shell-ui--blocks (1+ i))))
                         (marker-position t3-shell-ui--end))))
              (when (and start end)
                (setq found (cons start end))))))
        (cl-incf i))
      found)))

(defun t3-shell-viewport--prompt-prefix-range (start end)
  "Return (P0 . P1) of a `t3-shell-prompt-prefix' run in [START, END), or nil."
  (when (< start end)
    (when-let* ((p0 (if (get-text-property start 't3-shell-prompt-prefix)
                        start
                      (next-single-property-change start 't3-shell-prompt-prefix nil end)))
                ((and (< p0 end) (get-text-property p0 't3-shell-prompt-prefix))))
      (cons p0 (next-single-property-change p0 't3-shell-prompt-prefix nil end)))))

(defun t3-shell-viewport--block-pos (key offset)
  "Buffer position for (KEY . OFFSET) in the current buffer, or nil."
  (when-let* ((bounds (t3-shell-viewport--block-bounds key)))
    (pcase-let ((`(,start . ,end) bounds))
      (let ((pos (+ start offset)))
        (when-let* ((range (t3-shell-viewport--prompt-prefix-range start end)))
          (pcase-let* ((`(,p0 . ,p1) range)
                       (pre (- p0 start)))
            (when (>= offset pre)
              (setq pos (+ p1 (- offset pre))))))
        (min pos (max (point-min) (1- t3-shell-ui--end)))))))

(defun t3-shell-viewport--newest-prompt (pages)
  "The id of the last prompt or steer in PAGES, or nil."
  (car (seq-find (lambda (block)
                   (equal "user_message" (alist-get 'type (t3-shell-viewport--block-item (cdr block)))))
                 (reverse (cdr (car (last pages)))))))

(defun t3-shell-viewport--render (&optional goto)
  "Show the current page.  GOTO is `top', `remembered' or (KEY . OFFSET)."
  (t3-shell-rendered t3-shell-viewport--session)
  (let* ((session t3-shell-viewport--session)
         (shell t3-shell-viewport--shell)
         (pages (t3-shell-viewport-pages session)))
    ;; An earlier history page arrived: show the interaction before the one shown.
    (when t3-shell-viewport--pending-earlier
      (let* ((pending t3-shell-viewport--pending-earlier)
             (history (t3-shell-session-history session))
             (at (seq-position pages (car pending) (lambda (p id) (assoc id (cdr p)))))
             ;; A steer that led the page shown has joined the page of its turn.
             (joined (and at (not (equal (car pending) (car (nth at pages)))))))
        (cond ((and at (or joined (> at 0)))
               (setq t3-shell-viewport--page (car (nth (if joined at (1- at)) pages))
                     t3-shell-viewport--pending-earlier nil
                     goto 'top)
               (message nil))
              ;; History is paged by item/byte count, not by interaction.
              ;; A completed chunk may contain only tool/assistant items.
              ((and (not (t3-shell-truthy (alist-get 'loading history)))
                    (or (not (t3-shell-viewport--more-history-p))
                        (not (equal (cdr pending) (alist-get 'historyCursor history)))))
               (setq t3-shell-viewport--pending-earlier nil)))))
    ;; The steer just sent has arrived: show it where it joined its page.
    (when t3-shell-viewport--steered
      (let ((newest (t3-shell-viewport--newest-prompt pages)))
        (cond ((or goto t3-shell-viewport--page) (setq t3-shell-viewport--steered nil))
              ((not (equal newest t3-shell-viewport--steered))
               (setq t3-shell-viewport--steered nil goto (cons newest 0))))))
    (let* ((index (t3-shell-viewport--index pages))
           (page (nth index pages))
           (newest (= index (max 0 (1- (length pages))))))
      (setq t3-shell-viewport--position (and pages (cons (1+ index) (length pages))))
      (when newest (setq t3-shell-viewport--tail-id (car page)))
      (t3-shell-ui-update
       (append
        (cond (page (mapcar (lambda (block)
                              (cons (car block) (t3-shell-viewport--inset (t3-shell-viewport--adapt (cdr block) shell))))
                            (cdr page)))
              ((not (t3-shell-session-failure session))
               (list (cons "empty" (propertize "  No interactions yet.  Press r to write a prompt.\n" 'face 't3-shell-dim)))))
        (when newest (t3-shell--status-blocks session t))))
      (pcase goto
        ('top (goto-char (point-min)))
        ('remembered
         (let* ((key (or (car page) t3-shell-viewport--tail-id))
                (pos (and key (alist-get key t3-shell-viewport--page-points nil nil #'equal))))
           (goto-char (if (and pos (<= (point-min) pos (point-max))) pos (point-min)))))
        (`(,key . ,offset)
         (goto-char (or (t3-shell-viewport--block-pos key offset) (point-min)))))
      (when goto
        (let* ((key (or (car page) t3-shell-viewport--tail-id))
               (start (and (eq goto 'remembered) key
                           (alist-get key t3-shell-viewport--page-starts nil nil #'equal))))
          (dolist (window (get-buffer-window-list nil nil t))
            (set-window-point window (point))
            (set-window-start window
                              (if (and start (<= (point-min) start (point-max)))
                                  start
                                (save-excursion (goto-char (point-min)) (point)))
                              t))))
      (when (or (bound-and-true-p evil-local-mode) (overlayp t3-shell-ui--evil-overlay))
        (t3-shell-ui-sync-evil-overlay))
      (setq t3-shell-viewport--shown
            (when-let* ((inputs (and page (< index (1- (length pages))) (t3-shell-viewport--page-inputs))))
              (cons inputs t3-shell-ui--blocks)))
      (force-mode-line-update))))

;;;; View mode

(defun t3-shell-viewport--follow-link (dest)
  (if (string-prefix-p "#" dest)
      (t3-shell-markdown-open-destination dest default-directory)
    (let ((shell (t3-shell-viewport--live-shell))
          (t3-shell--file-link-source-thread
           (or (t3-shell-get (get-text-property (point) 't3-shell-row) 'sourceThreadId)
               (t3-shell-session-thread-id t3-shell-viewport--session))))
      (with-current-buffer shell
        (funcall (or t3-shell-markdown-link-function #'t3-shell--follow-link) dest)))))

(defvar-keymap t3-shell-viewport-view-mode-map
  :doc "Keymap for `t3-shell-viewport-view-mode'."
  "<remap> <t3-shell-ui-toggle>" #'t3-shell-viewport-toggle-fold
  "<remap> <t3-shell-ui-press>" #'t3-shell-viewport-press
  "RET" #'t3-shell-viewport-return
  "TAB" #'t3-shell-ui-next-item
  "<tab>" #'t3-shell-ui-next-item
  "<backtab>" #'t3-shell-ui-previous-item
  "S-TAB" #'t3-shell-ui-previous-item
  "n" #'t3-shell-ui-next-item
  "p" #'t3-shell-ui-previous-item
  "f" #'t3-shell-viewport-next-page
  "b" #'t3-shell-viewport-previous-page
  "<" #'t3-shell-viewport-first-page
  ">" #'t3-shell-viewport-last-page
  "r" #'t3-shell-viewport-reply
  "R" #'t3-shell-viewport-quote-reply
  "F" #'t3-shell-viewport-follow-up
  "q" #'quit-window
  "C-c C-c" #'t3-shell-viewport-interrupt
  "C-c C-a" #'t3-shell-jump-to-request
  "C-c /" #'t3-shell-find
  "C-c C-w" #'t3-shell-links-menu
  "C-c M-w" #'t3-shell-links-copy-message
  "C-c M-c" #'t3-shell-copy-block
  "C-c ?" #'t3-shell-viewport-help
  "C-c M-f" #'t3-shell-figures-toggle
  "C-c C-o" #'t3-shell-viewport-toggle
  "C-c C-v" #'t3-shell-set-model
  "C-c C-t" #'t3-shell-set-effort
  "C-c C-s" #'t3-shell-set-option
  "C-c C-r" #'t3-shell-set-runtime-mode
  "C-c C-m" #'t3-shell-set-interaction-mode
  "C-<tab>" #'t3-shell-cycle-interaction-mode
  "C-c C-x" #'t3-shell-viewport-thread-commands
  "C-c ." #'t3-shell-actions
  "C-c C-i" #'t3-shell-details
  "?" #'t3-shell-viewport-help)

(define-derived-mode t3-shell-viewport-view-mode special-mode "T3 Viewport"
  "Read a T3 Shell conversation one interaction per page.

\\{t3-shell-viewport-view-mode-map}"
  (let ((inhibit-read-only t)) (erase-buffer))
  (setq-local t3-shell-ui--end (point-min-marker))
  (add-hook 'window-size-change-functions #'t3-shell-ui--resize nil t)
  (setq-local t3-shell-ui--blocks nil)
  (setq-local t3-shell-ui--folds (or t3-shell-viewport--fold-table (make-hash-table :test #'equal)))
  (setq-local t3-shell-markdown-link-function #'t3-shell-viewport--follow-link)
  (t3-shell-wrap-lines)
  (setq-local t3-shell-ui--inset "  ")
  (setq-local font-lock-defaults '(nil t))
  (setq-local filter-buffer-substring-function #'t3-shell-ui-filter-substring)
  (setq-local mode-line-process (t3-shell-viewport--actions-hint 't3-shell-viewport-view-mode-map))
  (setq-local header-line-format
              '((:eval (t3-shell-viewport--header-line-format))))
  (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-viewport-refresh)))
  (setq-local t3-shell-context-environment-function #'t3-shell-viewport--context-env)
  (setq-local imenu-create-index-function #'t3-shell-imenu-create-index)
  (setq-local t3-shell-ui-item-boundary-function #'t3-shell-viewport--item-boundary)
  (add-hook 'window-selection-change-functions #'t3-shell--visit-shown nil t)
  (add-hook 'window-buffer-change-functions #'t3-shell--visit-shown nil t)
  (add-hook 'kill-buffer-hook #'t3-shell-viewport--kill nil t))

;;;; Header

(defcustom t3-shell-viewport-key-hints nil
  "Whether the viewport's header line shows key hints.
The hints follow what the page offers: reading, composing, a pending
request or a running turn.  They show the keys that run each command in
the viewport, as Evil and your own bindings leave them; a command with
no key is left out.  They are off by default, which leaves the header to
the destination, status and send settings; the help command lists the
keys.  The compose page's submit keys show either way."
  :type 'boolean
  :group 't3-shell-viewport)

(defvar-local t3-shell-viewport--hints-cache nil
  "Recently resolved hints as (CONTEXT MAPS HINTS UNBOUND), newest first.
HINTS are (COMMAND KEY LABEL) entries.  UNBOUND lists commands without keys.")

(defvar-local t3-shell-viewport--header-cache nil
  "Last header as (INPUTS . STRING), INPUTS compared with `equal'.")

(defun t3-shell-viewport--header-maps ()
  "The keymaps active in this viewport, without those of the text at point.
Overlays that cover the whole page, as the Evil card shield does, count."
  (let ((pos (or (text-property-any (point-min) (point-max) 'keymap nil) (point-min))))
    (current-active-maps t pos)))

(defun t3-shell-viewport--maps-eq (a b)
  "Non-nil when keymap lists A and B hold the same keymaps in order."
  (while (and a b (eq (car a) (car b)))
    (setq a (cdr a) b (cdr b)))
  (and (null a) (null b)))

(defun t3-shell-viewport--key-valid-p (maps key command)
  "Non-nil when KEY still runs COMMAND under MAPS."
  (let ((binding (lookup-key maps key)))
    (or (eq binding command)
        (and (symbolp binding) binding (eq (command-remapping binding nil maps) command)))))

(defun t3-shell-viewport--resolve-hints (context specs)
  "Resolve SPECS, (COMMAND . LABEL) pairs, to (COMMAND KEY LABEL) entries.
Keys come from the maps active in this buffer; a command without one is
dropped.  The result is reused while CONTEXT and the maps are the same and
every key still runs its command, so a rebinding shows at once."
  (let* ((maps (t3-shell-viewport--header-maps))
         (cache (assoc context t3-shell-viewport--hints-cache)))
    (if (and cache
             (t3-shell-viewport--maps-eq (nth 1 cache) maps)
             (seq-every-p (lambda (hint) (t3-shell-viewport--key-valid-p maps (nth 1 hint) (nth 0 hint)))
                          (nth 2 cache))
             (not (seq-some (lambda (command) (where-is-internal command maps t)) (nth 3 cache))))
        (nth 2 cache)
      (let (hints unbound)
        (dolist (spec specs)
          (if-let* ((key (where-is-internal (car spec) maps t)))
              (push (list (car spec) key (cdr spec)) hints)
            (push (car spec) unbound)))
        (setq hints (nreverse hints)
              t3-shell-viewport--hints-cache
              (seq-take (cons (list context maps hints unbound) (delq cache t3-shell-viewport--hints-cache)) 8))
        hints))))

(defun t3-shell-viewport--hint-string (hint)
  "HINT, a (COMMAND KEY LABEL) entry, as shown in the header."
  (concat (propertize (key-description (nth 1 hint)) 'face 'help-key-binding)
          (propertize (concat ": " (nth 2 hint)) 'face 't3-shell-dim)))

(defun t3-shell-viewport--hint-context ()
  "What decides this page's key hints, as a list of symbols."
  (let* ((session t3-shell-viewport--session)
         (shell (and (buffer-live-p t3-shell-viewport--shell) t3-shell-viewport--shell))
         (status (t3-shell-session-status session))
         (pending (or (eq status 'blocked)
                      (seq-some (lambda (r) (equal "pending" (alist-get 'status r)))
                                (alist-get 'runtimeRequests (t3-shell-session-projection session)))))
         (compose (derived-mode-p 't3-shell-viewport-compose-mode))
         (busy (and shell (with-current-buffer shell (t3-shell--busy-key-actions)))))
    (list (if compose 'compose 'view)
          (cond (pending 'pending) ((eq status 'working) 'running) (t 'idle))
          (and busy (car busy))
          (and (not compose) t3-shell-viewport--page 'earlier))))

(defun t3-shell-viewport--hint-specs (context)
  "The (COMMAND . LABEL) hints for CONTEXT, most useful first."
  (pcase-let ((`(,mode ,state ,primary ,earlier) context))
    (if (eq mode 'compose)
        (append (when (eq state 'running)
                  '((t3-shell-viewport-compose-queue . "queue")))
                '((t3-shell-viewport-compose-previous-input . "history")
                  (t3-shell-viewport-previous-page . "view")
                  (t3-shell-viewport-help . "help")))
      (append
       (pcase state
         ('pending '((t3-shell-jump-to-request . "request")
                     (t3-shell-request-accept . "accept")
                     (t3-shell-request-decline . "decline")))
         ('running `((t3-shell-viewport-interrupt . "interrupt")
                     (t3-shell-viewport-follow-up . ,(if (eq primary 'queue) "queue" "steer")))))
       '((t3-shell-ui-next-item . "next")
         (t3-shell-viewport-next-page . "next page")
         (t3-shell-viewport-previous-page . "previous page"))
       (when earlier '((t3-shell-viewport-last-page . "latest")))
       (unless (memq state '(pending running))
         '((t3-shell-viewport-follow-up . "follow up")))
       '((t3-shell-viewport-reply . "reply")
         (t3-shell-viewport-help . "help"))))))

(defun t3-shell-viewport--header-width ()
  "Columns for the header of the window showing it, or nil."
  (let ((window (selected-window)))
    (and (eq (window-buffer window) (current-buffer)) (window-width window))))

(defconst t3-shell-viewport--view-steps
  '(progress title checkout no-checkout pr no-place hints no-title short-attention access model attention)
  "What a view page's header gives up, in turn.
A reader keeps the status, the settings and any hints it asked for longer
than where the thread runs; see `t3-shell--header-steps'.")

(defun t3-shell-viewport--header-line (&optional width)
  "The viewport's header line, fitted to WIDTH columns when non-nil.
It names the page, where the thread runs, its title, send settings and
status and, on a view page, the page's position, which always shows.
The parts and their order are the shell header's.  Key hints follow the
context when `t3-shell-viewport-key-hints' is set."
  (when-let* ((session t3-shell-viewport--session))
    (let* ((compose (derived-mode-p 't3-shell-viewport-compose-mode))
           (sep (propertize " ➤ " 'face 't3-shell-dim))
           (context (and t3-shell-viewport-key-hints (t3-shell-viewport--hint-context)))
           (pos t3-shell-viewport--position)
           (request (and compose (t3-shell-viewport--request-label session)))
           (base (t3-shell--header-parts session))
           (parts
            (append
             (list :head (concat " " (propertize (if compose "Compose" "View") 'face 'bold) sep)
                   ;; A reader's line starts with the place; a composer's says where it sends.
                   :to (if compose "To: " "")
                   ;; The provider and a Default mode need no room here.
                   :settings (seq-remove (lambda (cell)
                                           (pcase (car cell)
                                             ('provider t)
                                             ('interaction (not (plist-get base :plan)))))
                                         (plist-get base :settings))
                   :hints (append (and compose (t3-shell-viewport--submit-hints request))
                                  (and context
                                       (mapcar #'t3-shell-viewport--hint-string
                                               (t3-shell-viewport--resolve-hints
                                                context (t3-shell-viewport--hint-specs context)))))
                   :files (and compose (mapcar (lambda (f) (file-name-nondirectory (plist-get f :path)))
                                               t3-shell-compose--files))
                   :position (and (not compose)
                                  (concat (if t3-shell-viewport--pending-earlier
                                              (propertize "loading earlier… " 'face 't3-shell-dim)
                                            "")
                                          (if pos (format "%d/%d%s" (car pos) (cdr pos)
                                                          (if (t3-shell-viewport--more-history-p) "+" ""))
                                            "0/0"))))
             base))
           ;; `equal' ignores text properties; every button's state is also a value here.
           (inputs (list width compose parts)))
      (if (equal inputs (car t3-shell-viewport--header-cache))
          (cdr t3-shell-viewport--header-cache)
        (let* ((steps (cond ((not compose) t3-shell-viewport--view-steps)
                            ;; A submission that answers or declines is not an ordinary send.
                            ;; Give up the other hints first and the primary action last.
                            (request (append (make-list (max 0 (1- (length (plist-get parts :hints)))) 'hint)
                                             (remq 'hints t3-shell--header-steps) '(hint)))))
               (header (t3-shell--header-layout width parts steps)))
          (setq t3-shell-viewport--header-cache (cons inputs header))
          header)))))

(defun t3-shell-viewport--header-line-format ()
  "The header line of the window being drawn, fitted to its width."
  (let* ((width (t3-shell-viewport--header-width))
         (t3-shell--header-drawing (and width t)))
    (t3-shell-mode-line-escape (t3-shell-viewport--header-line width))))

(defun t3-shell-viewport--remember-point ()
  (when (and (derived-mode-p 't3-shell-viewport-view-mode) t3-shell-viewport--position)
    (let* ((pages (t3-shell-viewport-pages t3-shell-viewport--session))
           (page (nth (t3-shell-viewport--index pages) pages))
           (key (or (car page) t3-shell-viewport--tail-id))
           (win (get-buffer-window (current-buffer) t)))
      (when key
        (setf (alist-get key t3-shell-viewport--page-points nil nil #'equal) (point))
        (when win
          (setf (alist-get key t3-shell-viewport--page-starts nil nil #'equal) (window-start win)))))))

(defun t3-shell-viewport--enter-view (&optional goto)
  "Switch this viewport to view mode and show its page, placing point by GOTO."
  (unless (derived-mode-p 't3-shell-viewport-view-mode) (t3-shell-viewport-view-mode))
  (t3-shell-viewport--render (or goto 'top)))

(defun t3-shell-viewport--ensure-view ()
  "Signal a user error unless this is a viewport's view page; return nil."
  (t3-shell-viewport--ensure)
  (unless (derived-mode-p 't3-shell-viewport-view-mode) (user-error "Not on a view page")))

(defun t3-shell-viewport--go (index pages)
  (t3-shell-viewport--remember-point)
  (setq t3-shell-viewport--page (if (= index (1- (length pages))) nil (car (nth index pages))))
  (t3-shell-viewport--render 'remembered))

(defun t3-shell-viewport-next-page (&optional n)
  "Show the next interaction.
With a prefix argument N, move N pages."
  (interactive (progn (t3-shell-viewport--ensure-view) (list (prefix-numeric-value current-prefix-arg)))
               t3-shell-viewport-view-mode)
  (t3-shell-viewport--ensure-view)
  (let* ((n (or n 1))
         (pages (t3-shell-viewport-pages t3-shell-viewport--session))
         (index (t3-shell-viewport--index pages)))
    (cond ((< n 0) (t3-shell-viewport-previous-page (- n)))
          ((>= index (1- (length pages))) (user-error "Last page"))
          (t (t3-shell-viewport--go (min (1- (length pages)) (+ index n)) pages)))))

(defun t3-shell-viewport-previous-page (&optional n)
  "Show the previous interaction.
With a prefix argument N, move N pages.  From the compose page, return to the
page last read.  On the first loaded page, ask T3 for the previous page of
history when it has one."
  (interactive (progn (t3-shell-viewport--ensure) (list (prefix-numeric-value current-prefix-arg)))
               t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-viewport--ensure)
  (let ((n (or n 1)))
    (cond
     ((derived-mode-p 't3-shell-viewport-compose-mode)
      (t3-shell-viewport--park-draft)
      (t3-shell-viewport--enter-view 'remembered))
     ((< n 0) (t3-shell-viewport-next-page (- n)))
     (t
      (let* ((session t3-shell-viewport--session)
             (pages (t3-shell-viewport-pages session))
             (index (t3-shell-viewport--index pages)))
        (cond
         ((> index 0) (t3-shell-viewport--go (max 0 (- index n)) pages))
         (t3-shell-viewport--pending-earlier (message "Loading earlier messages…"))
         ((t3-shell-viewport--more-history-p)
          (let ((viewport (current-buffer))
                (pending (cons (caar pages) (alist-get 'historyCursor (t3-shell-session-history session)))))
            (setq t3-shell-viewport--pending-earlier pending)
            (force-mode-line-update)
            (message "Loading earlier messages…")
            (t3-shell-session-call session "history" nil
                                   (lambda (_result failure)
                                     (when failure
                                       (message "T3: %s" failure)
                                       (when (buffer-live-p viewport)
                                         (with-current-buffer viewport
                                           (when (eq t3-shell-viewport--pending-earlier pending)
                                             (setq t3-shell-viewport--pending-earlier nil)
                                             (force-mode-line-update)))))))))
         (t (user-error "First page"))))))))

(defun t3-shell-viewport-first-page ()
  "Show the first loaded interaction."
  (interactive nil t3-shell-viewport-view-mode)
  (t3-shell-viewport--ensure-view)
  (let ((pages (t3-shell-viewport-pages t3-shell-viewport--session)))
    (when pages (t3-shell-viewport--go 0 pages))))

(defun t3-shell-viewport-last-page ()
  "Show the newest interaction, and keep following it."
  (interactive nil t3-shell-viewport-view-mode)
  (t3-shell-viewport--ensure-view)
  (let ((pages (t3-shell-viewport-pages t3-shell-viewport--session)))
    (when pages (t3-shell-viewport--go (1- (length pages)) pages))))

(defun t3-shell-viewport--show-request-page ()
  "Show the page containing the latest pending request, if any."
  (let* ((pages (t3-shell-viewport-pages t3-shell-viewport--session))
         (index (cl-position-if
                 (lambda (page)
                   (seq-some (lambda (block)
                               (let ((text (cdr block)))
                                 (text-property-not-all 0 (length text) 't3-shell-request nil text)))
                             (cdr page)))
                 pages :from-end t)))
    (when index
      ;; A history reply should not take us away from the request.
      (setq t3-shell-viewport--pending-earlier nil)
      (when (or (derived-mode-p 't3-shell-viewport-compose-mode)
                (/= index (t3-shell-viewport--index pages)))
        ;; Do not leave the composer unless there really is a card to visit.
        (when (derived-mode-p 't3-shell-viewport-compose-mode)
          (t3-shell-viewport--park-draft)
          (t3-shell-viewport-view-mode))
        (t3-shell-viewport--go index pages)))))

(defun t3-shell-viewport--item-boundary (direction)
  "Continue item motion in DIRECTION (1 or -1) onto the adjacent page.
Forward lands on the next page's first item, back on the previous page's
last; back on the first loaded page asks T3 for earlier history.
Return non-nil after moving, nil while waiting for history."
  (let* ((pages (t3-shell-viewport-pages t3-shell-viewport--session))
         (index (t3-shell-viewport--index pages)))
    (cond
     ((> direction 0)
      (when (>= index (1- (length pages))) (user-error "No more items"))
      (t3-shell-viewport--go (1+ index) pages)
      (goto-char (point-min))
      (unless (t3-shell-ui--item-start-p (point))
        (goto-char (or (t3-shell-ui--next-item-pos t) (point-min)))))
     ((> index 0)
      (t3-shell-viewport--go (1- index) pages)
      (goto-char t3-shell-ui--end)
      (goto-char (or (t3-shell-ui--next-item-pos nil) (point-min))))
     ((or t3-shell-viewport--pending-earlier (t3-shell-viewport--more-history-p))
      (t3-shell-viewport-previous-page))
     (t (user-error "No more items")))
    (when (or (> direction 0) (> index 0))
      (dolist (window (get-buffer-window-list nil nil t))
        (set-window-point window (point)))
      t)))

(defun t3-shell-viewport-refresh ()
  "Redraw the page shown."
  (interactive nil t3-shell-viewport-view-mode)
  (t3-shell-viewport--ensure-view)
  (setq t3-shell-viewport--pages-cache nil)
  (t3-shell-ui-invalidate-cache)
  (t3-shell-viewport--render))

(defun t3-shell-viewport-toggle-fold (&optional event)
  "Expand or collapse the fragment at point (or at mouse EVENT) on this page."
  (interactive (progn (t3-shell-viewport--ensure-view) (list last-nonmenu-event)) t3-shell-viewport-view-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (let ((key (t3-shell-ui--fold-at-point)))
    (unless key (user-error "Nothing to fold here"))
    (let* ((default (let ((pos (or (t3-shell-viewport--property-equal (point-min) t3-shell-ui--end 't3-shell-fold key) (point))))
                      (get-text-property pos 't3-shell-fold-default)))
           (closed (t3-shell-ui--folded-p key default)))
      (when closed (t3-shell-ui-forget-failed-detail t3-shell-viewport--session key))
      (puthash key (if closed 'open 'closed) t3-shell-ui--folds)
      (setq t3-shell-viewport--pages-cache nil)
      (t3-shell-viewport--render)
      (when-let* ((pos (t3-shell-viewport--property-equal (point-min) t3-shell-ui--end 't3-shell-fold key))
                  ;; A long text goes on where it was cut.
                  ((not (and closed (get-text-property pos 't3-shell-fold-row)))))
        (goto-char pos)))))

(defun t3-shell-viewport-press (&optional event)
  "Run the button at point in the shell, where its session lives.
With mouse EVENT, run the button at the click."
  (interactive (progn (t3-shell-viewport--ensure-view) (list last-nonmenu-event)) t3-shell-viewport-view-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (let ((action (get-text-property (point) 't3-shell-action)))
    (unless action (user-error "No button here"))
    ;; The shell's point is elsewhere: hand the action the row this button is on.
    (let ((t3-shell-row-override (t3-shell-row-at-point))
          (t3-shell-question-override (t3-shell-viewport--question)))
      (with-current-buffer (t3-shell-viewport--live-shell)
        (save-excursion (if (commandp action) (call-interactively action) (funcall action)))))))

(defun t3-shell-viewport-return ()
  "Act on the button, fold or link at point."
  (interactive (t3-shell-viewport--ensure-view) t3-shell-viewport-view-mode)
  (cond ((get-text-property (point) 't3-shell-action) (t3-shell-viewport-press))
        ((or (get-text-property (point) 't3-shell-fold) (get-text-property (point) 't3-shell-fold-body))
         (t3-shell-viewport-toggle-fold))
        ((get-text-property (point) 't3-shell-link) (t3-shell-markdown-follow-link))
        (t (user-error "Nothing to act on here"))))

(defun t3-shell-viewport-interrupt ()
  "Reject the permission at point, or stop this thread's running turn."
  (interactive (t3-shell-viewport--ensure) t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((shell (t3-shell-viewport--live-shell)))
    ;; The permission's actions know the owner; the shell's point does not.
    (if (t3-shell--permission-at-point-p) (t3-shell-request-decline)
      (with-current-buffer shell
        (save-excursion (goto-char (point-max)) (call-interactively #'t3-shell-interrupt))))))

(defconst t3-shell-viewport--help-commands
  '((view
     (t3-shell-ui-next-item . "Next item; past the last, the next page")
     (t3-shell-ui-previous-item . "Previous item; past the first, the previous page")
     (t3-shell-viewport-next-page . "Next page")
     (t3-shell-viewport-previous-page . "Previous page; on the first, load earlier history")
     (t3-shell-viewport-first-page . "First loaded page")
     (t3-shell-viewport-last-page . "Newest page, and follow it")
     (t3-shell-viewport-return . "Act on the button, fold or link at point")
     (t3-shell-viewport-reply . "Compose a reply; with a region, quote it")
     (t3-shell-viewport-quote-reply . "Compose a reply quoting the region or response")
     (t3-shell-viewport-follow-up . "Follow up from the minibuffer")
     (t3-shell-jump-to-request . "Go to the pending request")
     (t3-shell-find . "Search this thread")
     (t3-shell-links-menu . "Copy, quote or open a link at point")
     (t3-shell-links-copy-message . "Copy the message at point")
     (t3-shell-copy-block . "Copy the code block or table at point")
     (t3-shell-figures-toggle . "Toggle the image or diagram at point")
     (t3-shell-request-accept . "Accept the request at point")
     (t3-shell-request-decline . "Decline the request at point")
     (t3-shell-viewport-interrupt . "Reject the permission at point or stop the turn")
     (t3-shell-viewport-refresh . "Redraw the page")
     (t3-shell-set-model . "Model")
     (t3-shell-set-effort . "Reasoning effort")
     (t3-shell-set-option . "Another model option")
     (t3-shell-set-runtime-mode . "Permissions")
     (t3-shell-set-interaction-mode . "Interaction mode: default or plan")
     (t3-shell-viewport-thread-commands . "Thread commands: fork, rename, project, checkout…")
     (t3-shell-viewport-toggle . "Switch to the shell")
     (t3-shell-actions . "Actions")
     (t3-shell-details . "Thread details"))
    (compose
     (t3-shell-viewport-compose-submit . "Submit, as RET at the shell prompt")
     (t3-shell-viewport-compose-alternate-submit . "Submit with the alternate action")
     (t3-shell-viewport-compose-queue . "Queue behind the running turn")
     (t3-shell-viewport-compose-cancel . "Discard the draft")
     (t3-shell-jump-to-request . "Go to the pending request; the draft is kept")
     (t3-shell-stash . "Stash the draft or restore a stashed one")
     (t3-shell-viewport-compose-previous-input . "Previous prompt; the draft is kept")
     (t3-shell-viewport-compose-next-input . "Next prompt, back to the draft")
     (t3-shell-recall-input . "Search earlier prompts")
     (t3-shell-viewport-previous-page . "Back to reading; the draft is kept")
     (t3-shell-attach-file . "Attach a file")
     (t3-shell-paste-image . "Paste an image")
     (t3-shell-attach-screenshot . "Attach a screenshot")
     (t3-shell-detach . "Remove an attachment")
     (t3-shell-dictate . "Dictate into the draft")
     (t3-shell-set-model . "Model")
     (t3-shell-set-effort . "Reasoning effort")
     (t3-shell-set-option . "Another model option")
     (t3-shell-set-runtime-mode . "Permissions")
     (t3-shell-set-interaction-mode . "Interaction mode: default or plan")
     (t3-shell-viewport-thread-commands . "Thread commands: fork, rename, project, checkout…")
     (t3-shell-viewport-toggle . "Switch to the shell")
     (t3-shell-actions . "Actions")
     (t3-shell-details . "Thread details")))
  "Commands `t3-shell-viewport-help' describes, per page kind.")

(defun t3-shell-viewport-help (&optional raw)
  "Describe the keys of this viewport page as they are bound here.
Keys that Evil or your own bindings shadow are left out; commands with no
key are listed last.  With a prefix argument (RAW), describe the mode's keymap
instead."
  (interactive (progn (t3-shell-viewport--ensure) (list current-prefix-arg))
               t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let ((compose (derived-mode-p 't3-shell-viewport-compose-mode)))
    (if raw
        (describe-keymap (if compose 't3-shell-viewport-compose-mode-map 't3-shell-viewport-view-mode-map))
      (let* ((maps (t3-shell-viewport--header-maps))
             (rows (mapcar (lambda (entry)
                             (cons (mapconcat #'key-description (where-is-internal (car entry) maps) ", ")
                                   (cdr entry)))
                           (alist-get (if compose 'compose 'view) t3-shell-viewport--help-commands)))
             (width (apply #'max 0 (mapcar (lambda (row) (string-width (car row))) rows)))
             (help-key (where-is-internal #'t3-shell-viewport-help maps t))
             (footer (if help-key
                         (format "C-u %s describes the whole keymap.\n" (key-description help-key))
                       "")))
        (with-help-window (help-buffer)
          (with-current-buffer standard-output
            (insert (if compose "Compose page" "View page") " keys, as bound here\n\n")
            (dolist (row (append (seq-remove (lambda (row) (string-empty-p (car row))) rows)
                                 (seq-filter (lambda (row) (string-empty-p (car row))) rows)))
              (insert (if (string-empty-p (car row))
                          (propertize (string-pad "(no key)" width) 'face 't3-shell-dim)
                        (propertize (string-pad (car row) width) 'face 'help-key-binding))
                      "  " (cdr row) "\n"))
            (insert "\n" footer)))))))

;;;; Compose mode

(defcustom t3-shell-viewport-markdown-preview t
  "Whether the compose page shows Markdown as a transcript does while you type.
See `t3-shell-markdown-preview-mode'."
  :type 'boolean
  :group 't3-shell)

(defun t3-shell-viewport--fresh-p ()
  "Non-nil when /clear made this thread's next message start a fresh session."
  (and (buffer-live-p t3-shell-viewport--shell)
       (buffer-local-value 't3-shell-compose--fresh t3-shell-viewport--shell)))

(defun t3-shell-viewport--request-label (session)
  "What submitting the compose draft will do to SESSION's pending requests."
  (when (and (t3-shell-session-thread-id session)
             (seq-some (lambda (r) (equal (alist-get 'status r) "pending"))
                       (alist-get 'runtimeRequests (t3-shell-session-projection session)))
             (not (and (t3-shell--slash-input-p)
                       (let ((text (t3-shell--input)))
                         (or (t3-shell-compose-builtin-at-submit text session) (t3-shell-compose-side-question text))))))
    ;; Match `t3-shell-send-input': files cannot be feedback.
    (if-let* ((item (t3-shell--pending-question session)))
        (if (t3-shell-ui-question-closed-p (car (alist-get 'questions item))) "options only" "answer")
      (when-let* ((approvals (t3-shell--pending-approvals session)))
        (cond ((and (not t3-shell-compose--files)
                    (t3-shell-truthy (t3-shell-get (car approvals) 'responseCapability 'supportsFeedback)))
               "decline with feedback")
              ((cdr approvals) "decline all and send")
              (t "decline and send"))))))

(defun t3-shell-viewport--submit-hints (request)
  "Name the submit and cancel keys, including the action on a pending REQUEST.
While the agent works, name what each submit key does: steer or queue."
  (let* ((resumes (and (not request) (t3-shell-agent-empty-prompt-resumes-p t3-shell-viewport--session)))
         (actions (and (not request) (not resumes) (buffer-live-p t3-shell-viewport--shell)
                       (not (t3-shell--slash-input-p))
                       (with-current-buffer t3-shell-viewport--shell
                         (t3-shell--busy-key-actions))))
         (specs (if actions
                    `((t3-shell-viewport-compose-submit . ,(symbol-name (car actions)))
                      (t3-shell-viewport-compose-alternate-submit . ,(symbol-name (cdr actions))))
                  `((t3-shell-viewport-compose-submit
                     . ,(or request
                            (cond ((t3-shell-viewport--fresh-p) "submit to a fresh session")
                                  (resumes "resume the stopped turn")
                                  (t "submit"))))))))
    (mapcar #'t3-shell-viewport--hint-string
            (t3-shell-viewport--resolve-hints (cons 'submit (mapcar #'cdr specs))
                                              (append specs '((t3-shell-viewport-compose-cancel . "cancel")))))))

(defvar t3-shell-viewport-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'t3-shell-viewport-compose-submit)
    (define-key map (kbd "M-RET") #'t3-shell-viewport-compose-alternate-submit)
    (define-key map (kbd "M-<return>") #'t3-shell-viewport-compose-alternate-submit)
    (define-key map (kbd "C-c C-q") #'t3-shell-viewport-compose-queue)
    (define-key map (kbd "C-c C-a") #'t3-shell-jump-to-request)
    (define-key map (kbd "C-c M-s") #'t3-shell-stash)
    (define-key map (kbd "C-c C-k") #'t3-shell-viewport-compose-cancel)
    (define-key map (kbd "C-c C-p") #'t3-shell-viewport-previous-page)
    (define-key map (kbd "M-p") #'t3-shell-viewport-compose-previous-input)
    (define-key map (kbd "M-n") #'t3-shell-viewport-compose-next-input)
    (define-key map (kbd "M-r") #'t3-shell-recall-input)
    (define-key map (kbd "C-c M-y") #'t3-shell-links-yank)
    (define-key map (kbd "C-c C-o") #'t3-shell-viewport-toggle)
    (define-key map (kbd "C-c C-v") #'t3-shell-set-model)
    (define-key map (kbd "C-c C-t") #'t3-shell-set-effort)
    (define-key map (kbd "C-c C-s") #'t3-shell-set-option)
    (define-key map (kbd "C-c C-r") #'t3-shell-set-runtime-mode)
    (define-key map (kbd "C-c C-m") #'t3-shell-set-interaction-mode)
    (define-key map (kbd "C-<tab>") #'t3-shell-cycle-interaction-mode)
    (define-key map (kbd "C-c C-x") #'t3-shell-viewport-thread-commands)
    (t3-shell-compose-bind-attachment-keys map)
    (define-key map (kbd "C-c .") #'t3-shell-actions)
    (define-key map (kbd "C-c C-i") #'t3-shell-details)
    (define-key map (kbd "C-c ?") #'t3-shell-viewport-help)
    map)
  "Keymap for `t3-shell-viewport-compose-mode'.")

(define-derived-mode t3-shell-viewport-compose-mode text-mode "T3 Compose"
  "Write a prompt for a T3 Shell session.

\\{t3-shell-viewport-compose-mode-map}"
  (setq buffer-read-only nil)
  (let ((inhibit-read-only t)) (erase-buffer))
  ;; The shell's completion reads the input from `t3-shell--input-start'.
  (setq-local t3-shell--input-start (point-min-marker))
  (setq-local t3-shell-compose--clipboard-owner t3-shell-viewport--shell)
  (setq-local mode-line-process (t3-shell-viewport--actions-hint 't3-shell-viewport-compose-mode-map))
  (setq-local header-line-format
              '((:eval (t3-shell-viewport--header-line-format))))
  (setq-local t3-shell-context-environment-function #'t3-shell-viewport--context-env)
  (t3-shell-compose-setup-attachments)
  (t3-shell-compose-continue-lists)
  (when t3-shell-viewport-markdown-preview (t3-shell-markdown-preview-mode 1))
  (add-hook 'post-self-insert-hook #'t3-shell--check-branch-shown nil t)
  (add-hook 'post-command-hook #'t3-shell-suggest-update nil t)
  (add-hook 'completion-at-point-functions #'t3-shell-viewport--completion-at-point nil t)
  (add-hook 'window-selection-change-functions #'t3-shell--visit-shown nil t)
  (add-hook 'window-buffer-change-functions #'t3-shell--visit-shown nil t)
  (add-hook 'kill-buffer-hook #'t3-shell-viewport--kill nil t))

(defun t3-shell-viewport--completion-at-point ()
  "The shell's `@', `/' and `$' completion, for this viewport's session."
  ;; `t3-shell--session' stays unset here: commands that see it redraw a shell.
  (let ((t3-shell--session t3-shell-viewport--session))
    (t3-shell-compose-completion-at-point)))

(defun t3-shell-viewport--park-draft ()
  "Keep the compose page's draft for later."
  (when (derived-mode-p 't3-shell-viewport-compose-mode)
    (let ((text (t3-shell-prompt-text)))
      (setq t3-shell-viewport--compose-snapshot
            (and (or (not (string-blank-p text)) t3-shell-compose--files)
                 (list :string text :files t3-shell-compose--files :point (point)))
            t3-shell-compose--files nil))))

(defun t3-shell-viewport-park-files ()
  "Put the files staged in this view page with the parked draft."
  (setq t3-shell-viewport--compose-snapshot
        (list :string (or (plist-get t3-shell-viewport--compose-snapshot :string) "")
              :files (append (plist-get t3-shell-viewport--compose-snapshot :files) t3-shell-compose--files)
              :point (or (plist-get t3-shell-viewport--compose-snapshot :point) 1))
        t3-shell-compose--files nil))

(defun t3-shell-viewport--park-text (text &optional files)
  "Keep TEXT and FILES for the next compose page if no draft is parked."
  (unless t3-shell-viewport--compose-snapshot
    (setq t3-shell-viewport--compose-snapshot (list :string text :files files :point (1+ (length text))))))

(defun t3-shell-viewport-take-back (viewport composition)
  "Restore the refused COMPOSITION in VIEWPORT.
Return nil when VIEWPORT is gone or already has another draft."
  (when (buffer-live-p viewport)
    (with-current-buffer viewport
      (let ((string (plist-get composition :string)) (files (plist-get composition :files)))
        (cond
         ((derived-mode-p 't3-shell-viewport-view-mode) (t3-shell-viewport--park-text string files))
         ((and (zerop (buffer-size)) (null t3-shell-compose--files))
          (insert string)
          (setq t3-shell-compose--files files)
          (force-mode-line-update)
          t))))))

(defun t3-shell-viewport--edit-in-shell-p (shell)
  "Whether SHELL's prompt holds an edit of a queued prompt, not a draft."
  (or (buffer-local-value 't3-shell-compose--editing shell)
      (buffer-local-value 't3-shell-compose--opening-edit shell)))

(defun t3-shell-viewport--take-shell-draft (shell)
  "Take the unsent prompt out of SHELL and return it, or nil.
It is a plist (:string :files :history :point); see
`t3-shell-viewport--add-draft'."
  (with-current-buffer shell
    (let ((string (t3-shell-prompt-text)))
      (unless (or (t3-shell-viewport--edit-in-shell-p shell)
                  (and (string-blank-p string) (null t3-shell-compose--files) (null t3-shell-compose--history)))
        (prog1 (list :string string :files t3-shell-compose--files :history t3-shell-compose--history
                     :point (and (t3-shell--in-input-p) (1+ (- (point) t3-shell--input-start))))
          (setq t3-shell-compose--files nil t3-shell-compose--history nil)
          (t3-shell--set-input "")
          (t3-shell-rerender))))))

(defun t3-shell-viewport--add-draft (draft)
  "Put DRAFT in this composer, a shell or a compose page, after what it holds.
DRAFT is a plist (:string :files :history :point) or nil.  POINT counts from
the start of STRING, and only matters when this composer was empty."
  (when draft
    (let* ((string (or (plist-get draft :string) ""))
           (held (t3-shell--input))
           (history (plist-get draft :history))
           (inhibit-read-only t))
      (save-restriction
        (widen)
        ;; The shell and the page can both show the same recalled prompt.
        (unless (or (string-blank-p string) (equal held (substring-no-properties string)))
          (goto-char (point-max))
          (unless (string-empty-p held) (insert "\n\n"))
          (insert string)))
      (setq t3-shell-compose--files (append t3-shell-compose--files (plist-get draft :files)))
      ;; Editing a recalled prompt still leaves a draft behind it. Only a
      ;; second history cycle in the receiving buffer needs to give way.
      (when history
        (t3-shell-compose--history-end)
        (setq t3-shell-compose--history history))
      (when-let* (((string-empty-p held)) (point (plist-get draft :point)))
        (goto-char (min (+ t3-shell--input-start point -1) (point-max)))))))

(defun t3-shell-viewport--give-draft (shell)
  "Move this viewport's draft, shown or parked, to SHELL's prompt.
Do nothing while a queued prompt is edited there."
  (unless (t3-shell-viewport--edit-in-shell-p shell)
    (t3-shell-viewport--park-draft)
    (let ((draft (and (or t3-shell-viewport--compose-snapshot t3-shell-compose--history)
                      (append (list :history t3-shell-compose--history) t3-shell-viewport--compose-snapshot))))
      (setq t3-shell-viewport--compose-snapshot nil t3-shell-compose--history nil)
      (when (derived-mode-p 't3-shell-viewport-compose-mode) (t3-shell-viewport--enter-view 'remembered))
      (when draft
        (with-current-buffer shell
          (t3-shell-viewport--add-draft draft)
          (t3-shell-rerender))))))

(defun t3-shell-viewport--enter-compose (&optional quote)
  "Show the compose page with the thread's draft, then QUOTE.
The draft is the parked one and what the shell's prompt holds."
  (t3-shell-viewport--remember-point)
  (let ((snapshot t3-shell-viewport--compose-snapshot)
        (active (derived-mode-p 't3-shell-viewport-compose-mode))
        (typed (t3-shell-viewport--take-shell-draft (t3-shell-viewport--live-shell))))
    (unless active (t3-shell-viewport-compose-mode))
    (setq t3-shell-viewport--compose-snapshot nil)
    (t3-shell-viewport--add-draft snapshot)
    (t3-shell-viewport--add-draft typed)
    (when quote
      (goto-char (point-max))
      (unless (= (point-min) (point-max)) (insert "\n\n"))
      (insert (t3-shell-viewport--block-quote quote) "\n\n"))
    ;; Undo would bring back the page that was here before.
    (unless active (setq buffer-undo-list nil))
    (force-mode-line-update)))

(defun t3-shell-viewport--block-quote (text)
  (mapconcat (lambda (line) (concat "> " line)) (split-string (string-trim text) "\n") "\n"))

(defun t3-shell-viewport--submit-key (alternate)
  (let ((queue (with-current-buffer (t3-shell-viewport--live-shell)
                 (t3-shell--key-queues-p alternate))))
    (t3-shell-viewport-compose-send (and queue "queue"))))

(defun t3-shell-viewport-compose-submit ()
  "Submit with the primary key action, as RET at the shell prompt."
  (interactive (t3-shell-viewport--ensure-compose) t3-shell-viewport-compose-mode)
  (if (not (t3-shell-agent-empty-prompt-resumes-p t3-shell-viewport--session))
      (t3-shell-viewport--submit-key nil)
    (t3-shell-resume-turn)
    (t3-shell-viewport--enter-view 'remembered)))

(defun t3-shell-viewport-compose-alternate-submit ()
  "Submit with the alternate key action, as M-RET in the shell."
  (interactive (t3-shell-viewport--ensure-compose) t3-shell-viewport-compose-mode)
  (t3-shell-viewport--submit-key t))

(defun t3-shell-viewport--check-no-edit (shell)
  "Signal while SHELL's prompt holds an edit of a queued prompt."
  (when (t3-shell-viewport--edit-in-shell-p shell)
    (user-error "Finish editing the queued prompt first")))

(defun t3-shell-viewport--dispatch (shell string files mode)
  "Send STRING and FILES through SHELL's own input with MODE.
A draft in SHELL is there again afterwards.  Refuse while SHELL edits a queued
prompt.  When the send is refused later, take STRING out of SHELL and signal."
  (t3-shell-viewport--check-no-edit shell)
  (with-current-buffer shell
    (when (equal mode "queue") (t3-shell--require-thread-id t3-shell--session))
    (let ((aside (t3-shell-viewport--take-shell-draft shell))
          (t3-shell-compose--dispatch (list shell)))
      (unwind-protect
          (progn
            (t3-shell--set-input string)
            (setq t3-shell-compose--files files)
            (condition-case err
                (t3-shell-send-input mode)
              ((error quit)
               (when (buffer-live-p shell)
                 (setq t3-shell-compose--files nil)
                 (t3-shell--set-input ""))
               (signal (car err) (cdr err)))))
        (when (and aside (buffer-live-p shell))
          (with-current-buffer shell
            (t3-shell-viewport--add-draft aside)
            (t3-shell-rerender)))))))

(defun t3-shell-viewport-compose-send (&optional mode)
  "Send the compose page's prompt through the shell, independent of key profiles.
MODE `queue' queues it behind the running turn.  A lone built-in command such
as /secret runs here instead, and you stay on the page."
  (interactive (progn (t3-shell-viewport--ensure-compose) nil) t3-shell-viewport-compose-mode)
  (t3-shell-viewport--ensure-compose)
  (let ((builtin (t3-shell-compose-builtin-at-submit (t3-shell--input) t3-shell-viewport--session)))
    (if (or (not builtin) (member builtin '("side" "btw"))) (t3-shell-viewport--send-draft mode)
      (with-current-buffer (t3-shell-viewport--live-shell)
        (t3-shell-lifecycle-check-rewind)
        (t3-shell-viewport--check-no-edit (current-buffer)))
      (t3-shell--set-input "")
      (t3-shell-compose-run-builtin builtin))))

(defun t3-shell-viewport--send-draft (mode)
  "Send the compose page's prompt as `t3-shell-viewport-compose-send' does.
MODE is as there."
  (t3-shell-compose-check-keys)
  (let ((shell (t3-shell-viewport--live-shell))
        (viewport (current-buffer))
        (string (t3-shell-prompt-text))
        (files t3-shell-compose--files)
        (steered (and (not mode) (eq (t3-shell-session-status t3-shell-viewport--session) 'working)
                      (t3-shell-viewport--newest-prompt (t3-shell-viewport-pages t3-shell-viewport--session))))
        refused)
    (when (and (string-blank-p string) (null files)) (user-error "Type a prompt first"))
    ;; A file made of the prompt belongs to this page, not to the shell.
    (unless (and (not mode) (t3-shell--pending-question t3-shell-viewport--session)) (t3-shell-compose-check-length))
    ;; Transfer before dispatch, which can invoke hooks or wait for input.
    (setq t3-shell-compose--files nil)
    (condition-case err
        (let ((t3-shell-compose-origin viewport))
          (t3-shell-viewport--dispatch shell string files mode)
          (setq refused (eq t3-shell-compose-origin 'refused)))
      ((error quit)
       ;; If submission was refused, leave the draft in one live composer.
       (when (buffer-live-p viewport)
         (with-current-buffer viewport (setq t3-shell-compose--files files)))
       (signal (car err) (cdr err))))
    (when (buffer-live-p viewport)
      (with-current-buffer viewport
        (if refused (setq t3-shell-compose--files files)
          (setq t3-shell-viewport--compose-snapshot nil t3-shell-viewport--page nil)
          (t3-shell-compose--history-end)
          (let ((inhibit-read-only t)) (erase-buffer))
          (t3-shell-viewport--enter-view (if steered 'remembered 'top))
          (setq t3-shell-viewport--steered steered))))))

(defun t3-shell-viewport-compose-queue ()
  "Queue the compose page's prompt behind the running turn."
  (interactive (t3-shell-viewport--ensure-compose) t3-shell-viewport-compose-mode)
  (t3-shell-viewport-compose-send "queue"))

(defun t3-shell-viewport-compose-cancel ()
  "Discard the compose page's draft and return to reading.
After /clear, first keep the current session and the draft."
  (interactive nil t3-shell-viewport-compose-mode)
  (t3-shell-viewport--ensure-compose)
  (if (t3-shell-viewport--fresh-p)
      (progn (with-current-buffer t3-shell-viewport--shell (t3-shell-cancel-edit))
             (force-mode-line-update))
    (t3-shell-viewport--discard-draft)))

(defun t3-shell-viewport--discard-draft ()
  "Ask, then drop the compose page's draft and return to reading."
  (when (and (or t3-shell-compose--files (not (string-blank-p (t3-shell-prompt-text)))
                 (not (string-blank-p (or (plist-get t3-shell-compose--history :draft) ""))))
             (not (y-or-n-p "Discard this draft? ")))
    (user-error "Kept the draft"))
  (t3-shell-compose-cleanup)
  (t3-shell-viewport--discard-clipboard)
  (setq t3-shell-compose--files nil t3-shell-viewport--compose-snapshot nil
        t3-shell-compose--history nil)
  (t3-shell-viewport--enter-view 'remembered))

(defun t3-shell-viewport-reply ()
  "Write a prompt on the compose page.
On a view page with an active region, quote the region in the draft."
  (interactive nil t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-viewport--ensure)
  (if (and (derived-mode-p 't3-shell-viewport-view-mode) (use-region-p))
      (t3-shell-viewport-quote-reply)
    (t3-shell-viewport--enter-compose)))

(defun t3-shell-viewport-quote-reply ()
  "Write a prompt that quotes the region, or this page's response."
  (interactive nil t3-shell-viewport-view-mode)
  (t3-shell-viewport--ensure-view)
  (let ((text (if (use-region-p)
                  (buffer-substring-no-properties (region-beginning) (region-end))
                (let* ((pages (t3-shell-viewport-pages t3-shell-viewport--session))
                       (ids (mapcar #'car (cdr (nth (t3-shell-viewport--index pages) pages)))))
                  ;; The Markdown as written: links, tables and code keep their markup.
                  (mapconcat (lambda (row)
                               (let ((item (alist-get 'item row)))
                                 (if (and (equal (alist-get 'type item) "assistant_message")
                                          (member (alist-get 'id item) ids))
                                     (concat (string-trim (or (t3-shell-string (alist-get 'text item)) "")) "\n\n")
                                   "")))
                             (alist-get 'visibleTurnItems (t3-shell-session-projection t3-shell-viewport--session)))))))
    (when (string-blank-p text) (user-error "Nothing to quote"))
    (t3-shell-viewport--enter-compose text)))

;;;; Prompt history on the compose page

(defun t3-shell-viewport--ensure-compose ()
  "Signal a user error unless this is a viewport's compose page; return nil."
  (t3-shell-viewport--ensure)
  (unless (derived-mode-p 't3-shell-viewport-compose-mode) (user-error "Not on the compose page")))

(defun t3-shell-viewport-compose-previous-input (n)
  "Replace the draft with the Nth previous prompt of this thread.
The unsent draft is kept: \\[t3-shell-viewport-compose-next-input] past the
newest prompt brings it back."
  (interactive (progn (t3-shell-viewport--ensure-compose) (list (prefix-numeric-value current-prefix-arg)))
               t3-shell-viewport-compose-mode)
  (t3-shell-viewport--ensure-compose)
  (t3-shell-compose-history-move n t3-shell-viewport--session))

(defun t3-shell-viewport-compose-next-input (n)
  "Replace the draft with the Nth next prompt, ending at the unsent draft.
On an empty page, take the suggested next prompt shown there."
  (interactive (progn (t3-shell-viewport--ensure-compose) (list (prefix-numeric-value current-prefix-arg)))
               t3-shell-viewport-compose-mode)
  (t3-shell-viewport--ensure-compose)
  (unless (and (= n 1) (t3-shell-suggest-accept))
    (t3-shell-viewport-compose-previous-input (- n))))

;;;; Following up from the minibuffer

(defvar t3-shell-viewport--follow-up-history nil
  "Minibuffer history while reading a follow-up: this thread's prompts.")

(defun t3-shell-viewport--follow-up-target (shell)
  "Return SHELL's follow-up action, thread ID and targeted request IDs."
  (with-current-buffer shell
    (let* ((session t3-shell--session)
           (thread (t3-shell-session-thread-id session))
           (question (and thread (t3-shell--pending-question session)))
           (approvals (and thread (not question) (t3-shell--pending-approvals session))))
      (cond (question (list 'answer thread (alist-get 'requestId question)
                            (alist-get 'id (car (alist-get 'questions question)))))
            (approvals (cons 'decline (cons thread (mapcar (lambda (r) (alist-get 'id r)) approvals))))
            (t (list (or (car (t3-shell--busy-key-actions)) 'send) thread))))))

(defun t3-shell-viewport--follow-up-prompt (action)
  "The minibuffer prompt naming the follow-up ACTION."
  (pcase action
    ('answer "Answer: ")
    ('decline "Decline and reply: ")
    ('queue "Queue: ")
    ('steer "Steer: ")
    ('send "Follow up: ")))

(defun t3-shell-viewport-follow-up (&optional text)
  "Send a short follow-up TEXT, read in the minibuffer, keeping this page in view.
It goes through the shell like the compose page's submit key: while the
agent works it steers or queues as the busy-key profile says, and with a
pending question or approval it answers it.  The thread's draft stays as it
is.  A refusal restores TEXT to an empty draft or saves it separately."
  (interactive nil t3-shell-viewport-view-mode)
  (t3-shell-viewport--ensure-view)
  (let* ((shell (t3-shell-viewport--live-shell))
         (viewport (current-buffer))
         (target (t3-shell-viewport--follow-up-target shell)))
    (unless text
      (t3-shell-viewport--check-no-edit shell)
      (let ((t3-shell-viewport--follow-up-history (t3-shell-compose-prompt-history t3-shell-viewport--session)))
        (setq text (read-string (t3-shell-viewport--follow-up-prompt (car target)) nil
                                't3-shell-viewport--follow-up-history))))
    (when (string-blank-p text) (user-error "Type a follow-up first"))
    (let* ((draft (list :string text :origin viewport :thread (cadr target)))
           (recover (lambda () (t3-shell-compose-recover shell draft))))
      (condition-case err
          (progn
            (t3-shell-viewport--ensure-view)
            (unless (and (eq shell (t3-shell-viewport--live-shell))
                         (equal target (t3-shell-viewport--follow-up-target shell)))
              (user-error "The thread or follow-up action changed while you were typing"))
            (let ((t3-shell-compose-origin viewport))
              (t3-shell-viewport--dispatch shell text nil (and (eq (car target) 'queue) "queue"))
              (when (eq t3-shell-compose-origin 'refused) (funcall recover))))
        (quit (funcall recover) (signal (car err) (cdr err)))
        (error (user-error "%s; %s" (error-message-string err)
                           (or (funcall recover) "the follow-up is kept on the compose page")))))))

;;;; Shell commands, run from the viewport

(define-obsolete-function-alias 't3-shell-viewport-compose-recall #'t3-shell-recall-input "0.4.0")
(define-obsolete-function-alias 't3-shell-viewport-queue #'t3-shell-queue "0.4.0")
(define-obsolete-function-alias 't3-shell-viewport-review-work #'t3-shell-review-work "0.4.0")

;;;; Entry points and the shell <-> viewport toggle

(defun t3-shell-viewport--page-of-key (pages key)
  (seq-find (lambda (page) (assoc key (cdr page))) pages))

(defun t3-shell-viewport--block-key-at (pos)
  "(KEY . OFFSET) of the transcript block holding POS in the current buffer.
OFFSET excludes any shell `T3> ' prompt prefix so shell <-> viewport toggles
land on the same character of a prompt."
  (when-let* ((i (t3-shell-ui--block-at pos))
              (block (aref t3-shell-ui--blocks i))
              (start (marker-position (nth 2 block)))
              (end (if (< (1+ i) (length t3-shell-ui--blocks))
                       (marker-position (nth 2 (aref t3-shell-ui--blocks (1+ i))))
                     (marker-position t3-shell-ui--end))))
    (let ((offset (- pos start)))
      (when-let* ((range (t3-shell-viewport--prompt-prefix-range start end)))
        (pcase-let ((`(,p0 . ,p1) range))
          (cond ((>= pos p1) (setq offset (- offset (- p1 p0))))
                ((> pos p0) (setq offset (- p0 start))))))
      (cons (car block) offset))))

(defun t3-shell-viewport--show (viewport)
  "Show VIEWPORT, switching in place from a T3 buffer or routing elsewhere."
  (if (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
      (progn
        (when (functionp t3-shell-before-display-function)
          (funcall t3-shell-before-display-function viewport))
        (switch-to-buffer viewport))
    (t3-shell--display-buffer viewport)))

(defun t3-shell-viewport--show-location (location)
  "Show the page holding LOCATION, a (KEY . OFFSET), or the newest page.
Point goes to LOCATION when a page holds it."
  (t3-shell-viewport--park-draft)
  (unless (derived-mode-p 't3-shell-viewport-view-mode) (t3-shell-viewport-view-mode))
  (let* ((pages (t3-shell-viewport-pages t3-shell-viewport--session))
         (page (and location (t3-shell-viewport--page-of-key pages (car location)))))
    (t3-shell-viewport--remember-point)
    (setq t3-shell-viewport--page (and page (not (eq page (car (last pages)))) (car page)))
    (t3-shell-viewport--render (if page location 'top))))

(defun t3-shell-viewport-show-shell-point (viewport)
  "Show in VIEWPORT the page holding its shell's point, as a search left it.
A compose page is left alone."
  (when (buffer-live-p viewport)
    (with-current-buffer viewport
      (when (and (derived-mode-p 't3-shell-viewport-view-mode) (buffer-live-p t3-shell-viewport--shell))
        (let (parents location)
          (with-current-buffer t3-shell-viewport--shell
            (setq parents (list (get-text-property (point) 't3-shell-work-parent)
                                (get-text-property (point) 't3-shell-fold-text))
                  location (t3-shell-viewport--block-key-at (point))))
          (when location
            ;; Search revealed this work in the shell.  The viewport keeps
            ;; its own folds, which determine which blocks its pages contain.
            (dolist (parent (delq nil parents)) (puthash parent 'open t3-shell-ui--folds))
            (t3-shell-viewport--show-location location)))))))

;;;###autoload
(defun t3-shell-viewport-view (&optional location)
  "Show this shell's viewport on its newest page; return the viewport buffer.
LOCATION (KEY . OFFSET) shows the page with that transcript block instead."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((shell (t3-shell-viewport--shell-of-current))
         (viewport (t3-shell-viewport-buffer shell)))
    (with-current-buffer viewport
      (t3-shell-viewport--park-draft)
      (unless (derived-mode-p 't3-shell-viewport-view-mode) (t3-shell-viewport-view-mode))
      (let ((page (and location (t3-shell-viewport--page-of-key (t3-shell-viewport-pages t3-shell-viewport--session)
                                                                (car location)))))
        (when page
          (let ((pages (t3-shell-viewport-pages t3-shell-viewport--session)))
            (setq t3-shell-viewport--page (if (eq page (car (last pages))) nil (car page)))))
        (when (and location (not page)) (setq location nil))
        (unless location (setq t3-shell-viewport--page nil))
        (t3-shell-viewport--render (or location 'top))))
    (t3-shell-viewport--show viewport)
    viewport))

;;;###autoload
(defun t3-shell-viewport-compose ()
  "Write a prompt for this shell on its viewport's compose page.
Return the viewport."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((shell (t3-shell-viewport--shell-of-current))
         (viewport (t3-shell-viewport-buffer shell)))
    (with-current-buffer viewport (t3-shell-viewport--enter-compose))
    (t3-shell-viewport--show viewport)
    viewport))

;;;###autoload
(defun t3-shell-viewport-toggle ()
  "Switch between a T3 Shell and its viewport, keeping the place.
From the shell's prompt, open the compose page; from the transcript, the page
under point.  From a view page, return to the shell at the same place; from the
compose page, to its prompt.  The unsent draft goes where you can write it."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (cond
   ((derived-mode-p 't3-shell-mode)
    (if (t3-shell--in-input-p)
        (let ((viewport (t3-shell-viewport-buffer (current-buffer))))
          (t3-shell-viewport--check-no-edit (current-buffer))
          (with-current-buffer viewport (t3-shell-viewport--enter-compose))
          (switch-to-buffer viewport))
      (t3-shell-viewport-view (t3-shell-viewport--block-key-at (point)))))
   ((derived-mode-p 't3-shell-viewport-view-mode)
    (let ((location (t3-shell-viewport--block-key-at (point)))
          (shell (t3-shell-viewport--live-shell)))
      (t3-shell-viewport--give-draft shell)
      (switch-to-buffer shell)
      (goto-char (or (and location (t3-shell-viewport--block-pos (car location) (cdr location)))
                     (point-max)))))
   ((derived-mode-p 't3-shell-viewport-compose-mode)
    (let ((shell (t3-shell-viewport--live-shell)))
      (t3-shell-viewport--give-draft shell)
      ;; The window remembers another place in the shell.
      (let ((pos (with-current-buffer shell (if (t3-shell--in-input-p) (point) (point-max)))))
        (switch-to-buffer shell)
        (goto-char pos))))
   (t (t3-shell--need-shell))))

(provide 't3-shell-viewport)
;;; t3-shell-viewport.el ends here
