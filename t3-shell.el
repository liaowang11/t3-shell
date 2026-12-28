;;; t3-shell.el --- An agent-shell style frontend for T3 Code -*- lexical-binding: t; -*-

;; Author: Liao Wang <lwlw1988@gmail.com>
;; Version: 0.3.2
;; Package-Requires: ((emacs "30.1"))
;; Keywords: tools, ai
;; URL: https://github.com/liaowang11/t3-shell
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; T3 Shell gives every T3 Code thread a shell-like buffer: the transcript
;; scrolls above a persistent prompt, tool calls fold into fragments, and
;; approvals, questions and queued prompts appear inline.  It talks to T3 in
;; T3's own protocol through the bundled helper.
;;
;; Start with `M-x t3-shell'.  Configure servers in `t3-shell-servers'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'ring)
(require 'project)
(require 'transient)
(require 't3-shell-util)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-markdown)
(require 't3-shell-file)
(require 't3-shell-ui)
(require 't3-shell-compose)
(require 't3-shell-lifecycle)
(require 't3-shell-requests)
(require 't3-shell-limit)
(require 't3-shell-workspace)
(require 't3-shell-agent)
(require 't3-shell-guest)
(require 't3-shell-sending)
(require 't3-shell-suggest)
(require 't3-shell-context)

(autoload 't3-shell-actions "t3-shell-actions" nil t)
(autoload 't3-shell-connections "t3-shell-connections" nil t)
(autoload 't3-shell-queue "t3-shell-queue" nil t)
(autoload 't3-shell-recall-input "t3-shell-recall" nil t)
(autoload 't3-shell-recall-read "t3-shell-recall" nil t)
(autoload 't3-shell-find "t3-shell-recall" nil t)
(autoload 't3-shell-find-next "t3-shell-recall" nil t)
(autoload 't3-shell-find-previous "t3-shell-recall" nil t)
(autoload 't3-shell-stash "t3-shell-stash" nil t)
(autoload 't3-shell-settings "t3-shell-settings" nil t)
(autoload 't3-shell-command-output "t3-shell-output" nil t)
(autoload 't3-shell-stash-restore "t3-shell-stash" nil t)
(autoload 't3-shell-stash-delete "t3-shell-stash" nil t)
(autoload 't3-shell-resume-read "t3-shell-resume")
(autoload 't3-shell-links-menu "t3-shell-links" nil t)
(autoload 't3-shell-links-copy-message "t3-shell-links" nil t)
(autoload 't3-shell-links-copy "t3-shell-links" nil t)
(autoload 't3-shell-links-copy-thread-link "t3-shell-links" nil t)
(autoload 't3-shell-links-yank "t3-shell-links" nil t)
(autoload 't3-shell-links-adopt-yank "t3-shell-links")
(autoload 't3-shell-links--references-params "t3-shell-links")
(autoload 't3-shell-send-to-models "t3-shell-models" nil t)
(autoload 't3-shell-models-launch "t3-shell-models")
(defvar t3-shell-models-chosen)
(autoload 't3-shell-links-quote "t3-shell-links" nil t)
(autoload 't3-shell-links-reply "t3-shell-links" nil t)
(autoload 't3-shell-links-bookmark-jump "t3-shell-links")
(autoload 't3-shell-links-org-follow "t3-shell-links")
(autoload 't3-shell-links-org-store "t3-shell-links")
(declare-function org-link-set-parameters "ol")
;;;###autoload
(with-eval-after-load 'ol
  (org-link-set-parameters "t3-shell" :follow #'t3-shell-links-org-follow :store #'t3-shell-links-org-store))
(autoload 't3-shell-viewport-toggle "t3-shell-viewport" nil t)
(autoload 't3-shell-consult-setup "t3-shell-consult")
(declare-function evil-define-key* "evil-core")
(declare-function t3-shell-viewport--show-request-page "t3-shell-viewport" ())
(declare-function t3-shell-viewport-next-page "t3-shell-viewport")
(declare-function t3-shell-viewport-previous-page "t3-shell-viewport")
(declare-function t3-shell-viewport-reply "t3-shell-viewport")
(declare-function t3-shell-viewport-quote-reply "t3-shell-viewport")
(declare-function t3-shell-viewport-follow-up "t3-shell-viewport")
(declare-function t3-shell-sidebar-next-attention "t3-shell-sidebar")
(declare-function t3-shell-sidebar-delete "t3-shell-sidebar")
(declare-function t3-shell-sidebar-peek "t3-shell-sidebar")
(declare-function t3-shell-sidebar-jump-by-key "t3-shell-sidebar")
(declare-function t3-shell-sidebar-dispatch "t3-shell-sidebar")
(declare-function t3-shell-sidebar-new "t3-shell-sidebar")
(declare-function t3-shell-projects-new-thread "t3-shell-projects")
(declare-function t3-shell-sidebar-search "t3-shell-sidebar")
(declare-function t3-shell-sidebar-filter "t3-shell-sidebar")
(declare-function t3-shell-sidebar-undo "t3-shell-sidebar")
(defvar t3-shell-viewport-view-mode-map)
(defvar t3-shell-sidebar-mode-map)

(defcustom t3-shell-session-strategy 'prompt
  "What `t3-shell' does without a prefix argument.
`new' starts a new thread, `latest' reuses the project's most recent shell,
`prompt' asks with a picker of shells and recent threads."
  :type '(choice (const new) (const latest) (const prompt))
  :group 't3-shell)

(defcustom t3-shell-prompt "T3> "
  "The input prompt."
  :type 'string
  :group 't3-shell)

(defcustom t3-shell-busy-key-profile 't3-shell
  "How the two submit keys deliver ordinary prompts during a running turn.
In the shell the primary key is RET; in the viewport composer it is C-c C-c.
The alternate is M-RET in both.  The default steers now with the primary key
and queues with the alternate.  The Agent Shell preset reverses these two.
Neither preset changes an idle submission, request answer or explicit command."
  :type '(choice (const :tag "T3 Shell: steer, then queue" t3-shell)
                 (const :tag "Agent Shell: queue, then steer" agent-shell))
  :group 't3-shell)

(defcustom t3-shell-confirm-interrupt t
  "Whether \\[t3-shell-interrupt] asks before stopping a running turn."
  :type 'boolean
  :group 't3-shell)

(defcustom t3-shell-display-action '(display-buffer-same-window)
  "Display action used to show T3 Shell buffers."
  :type 'sexp
  :group 't3-shell)

(defcustom t3-shell-before-display-function nil
  "Optional function called with BUFFER right before displaying a T3 Shell buffer."
  :type '(choice (const :tag "None" nil) function)
  :group 't3-shell)

(autoload 't3-shell-details "t3-shell-details" nil t)
(autoload 't3-shell-subagents "t3-shell-details" nil t)
(defvar t3-shell-viewport--session)

(defun t3-shell--need-shell ()
  "Explain how to open a T3 buffer when a command needs one."
  (user-error "Open a T3 shell with M-x t3-shell"))

(defun t3-shell-current-session ()
  "Current thread or draft in a shell or either viewport."
  (or (and (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
           (bound-and-true-p t3-shell-viewport--session))
      (bound-and-true-p t3-shell--session)
      (t3-shell--need-shell)))

(defun t3-shell--require-shell ()
  "Return this shell's session; signal a `user-error' outside a T3 shell."
  (or (and (derived-mode-p 't3-shell-mode) (bound-and-true-p t3-shell--session))
      (t3-shell--need-shell)))

(defun t3-shell--context-env ()
  "The server of this buffer's thread or draft.
This is the shell's `t3-shell-context-environment-function'."
  (when-let* ((session (bound-and-true-p t3-shell--session))) (t3-shell-session-env session)))

(defvar-local t3-shell--session nil "This buffer's session.")
(defvar-local t3-shell--input-start nil "Marker at the start of the input text.")
(defvar-local t3-shell--input-ring nil "Previously sent prompts.")
(defvar-local t3-shell--buffer-subscriptions nil "Subscription tokens this buffer owns.")
(defvar-local t3-shell--launch-options nil "Cached launch options (models, defaults).")
(defvar-local t3-shell--options-stale nil "Non-nil once the cached launch options may be out of date.")
(defvar-local t3-shell--options-changes 0 "How often launch options went out of date.")
(defvar-local t3-shell--options-requested nil "Non-nil once launch options were requested for the header.")
(defvar-local t3-shell--base-buffer-name nil "Last un-uniquified buffer name requested for this shell.")
(defvar t3-shell--destination-loading) ; Defined with the draft destination code below.

;;;; Mode

;; Dictation sits with the thread commands; `C-c LETTER' is left to the user.
(keymap-set t3-shell-thread-map "V" #'t3-shell-dictate)

(defvar-keymap t3-shell-item-repeat-map
  :doc "Repeat \\`C-c C-n' and \\`C-c C-p' with \\`n' and \\`p'."
  :repeat t
  "n" #'t3-shell-ui-next-item
  "p" #'t3-shell-ui-previous-item
  "C-n" #'t3-shell-ui-next-item
  "C-p" #'t3-shell-ui-previous-item)

(defvar-keymap t3-shell-find-repeat-map
  :doc "After \\`C-c /', move between the matches with \\`n' and \\`p'."
  :repeat (:enter (t3-shell-find))
  "n" #'t3-shell-find-next
  "p" #'t3-shell-find-previous)

(defun t3-shell-reply-or-quote ()
  "Quote the region in the prompt, or reply to the response at point."
  (interactive nil t3-shell-mode)
  (call-interactively (if (use-region-p) #'t3-shell-links-quote #'t3-shell-links-reply)))

(defun t3-shell--transcript-key (command)
  "COMMAND above the prompt, nil in it: a `:filter' for keys that type there."
  (unless (and t3-shell--input-start (t3-shell--in-input-p)) command))

(defun t3-shell--tab-key (command)
  "COMMAND above the prompt; in it, completion where a token starts one."
  (or (t3-shell--transcript-key command)
      (and (t3-shell-compose-trigger) #'completion-at-point)))

(defvar t3-shell-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "TAB") '(menu-item "" t3-shell-ui-next-item :filter t3-shell--tab-key))
    (dolist (key '(("n" . t3-shell-ui-next-item) ("r" . t3-shell-reply-or-quote) ("p" . t3-shell-ui-previous-item)
                   ("S-TAB" . t3-shell-ui-previous-item) ("<backtab>" . t3-shell-ui-previous-item)))
      (define-key map (kbd (car key)) `(menu-item "" ,(cdr key) :filter t3-shell--transcript-key)))
    (define-key map (kbd "RET") #'t3-shell-return)
    (define-key map (kbd "M-RET") #'t3-shell-alternate-return)
    (define-key map (kbd "M-<return>") #'t3-shell-alternate-return)
    (define-key map (kbd "C-c C-c") #'t3-shell-interrupt)
    (define-key map (kbd "C-c C-m") #'t3-shell-set-interaction-mode)
    (define-key map (kbd "C-<tab>") #'t3-shell-cycle-interaction-mode)
    (define-key map (kbd "C-c C-v") #'t3-shell-set-model)
    (define-key map (kbd "C-c C-t") #'t3-shell-set-effort)
    (define-key map (kbd "C-c C-s") #'t3-shell-set-option)
    (define-key map (kbd "C-c C-r") #'t3-shell-set-runtime-mode)
    (define-key map (kbd "C-c C-e") #'t3-shell-load-earlier)
    (define-key map (kbd "C-c C-p") #'t3-shell-ui-previous-item)
    (define-key map (kbd "C-c C-n") #'t3-shell-ui-next-item)
    (define-key map (kbd "C-c C-a") #'t3-shell-jump-to-request)
    (define-key map (kbd "C-c C-q") #'t3-shell-queue)
    (define-key map (kbd "M-r") #'t3-shell-recall-input)
    (define-key map (kbd "C-c C-w") #'t3-shell-links-menu)
    (define-key map (kbd "C-c M-w") #'t3-shell-links-copy-message)
    (define-key map (kbd "C-c M-y") #'t3-shell-links-yank)
    (define-key map (kbd "C-c C-l") #'t3-shell-rerender)
    (define-key map (kbd "C-c C-o") #'t3-shell-viewport-toggle)
    (define-key map (kbd "C-c C-i") #'t3-shell-details)
    (define-key map (kbd "C-c M-v") #'t3-shell-set-tool-visibility)
    (define-key map (kbd "C-c M-s") #'t3-shell-stash)
    (define-key map (kbd "C-c C-u") #'t3-shell-command-output)
    (define-key map (kbd "C-c M-c") #'t3-shell-copy-block)
    (define-key map (kbd "C-c M-f") #'t3-shell-figures-toggle)
    (define-key map (kbd "M-p") #'t3-shell-previous-input)
    (define-key map (kbd "M-n") #'t3-shell-next-input)
    (t3-shell-compose-bind-attachment-keys map)
    (define-key map (kbd "C-c C-k") #'t3-shell-cancel-edit)
    (define-key map (kbd "C-c C-x") (cons "thread" t3-shell-thread-map))
    (define-key map (kbd "C-c /") #'t3-shell-find)
    (define-key map (kbd "C-c .") #'t3-shell-actions)
    (define-key map (kbd "C-c ?") #'t3-shell-help)
    map)
  "Keymap for `t3-shell-mode'.")

(put 't3-shell-actions :advertised-binding (kbd "C-c .")) ; the sidebar has . too

(define-derived-mode t3-shell-mode text-mode "T3"
  "Major mode for a T3 Code thread shell.

\\{t3-shell-mode-map}"
  (setq-local t3-shell-ui--end (point-min-marker))
  (add-hook 'window-size-change-functions #'t3-shell-ui--resize nil t)
  (setq-local t3-shell-ui--folds (make-hash-table :test #'equal))
  (setq-local t3-shell--input-ring (make-ring 100))
  (t3-shell-wrap-lines)
  (setq-local line-move-visual t)
  ;; Streamed output moves the prompt down: keep it on the last line, as comint does.
  (setq-local scroll-conservatively 101)
  (setq-local header-line-format '((:eval (t3-shell--header-line-format))))
  (setq-local mode-line-process
              `((:eval (t3-shell--mode-line-status))
                ,(substitute-command-keys "  \\<t3-shell-mode-map>\\[t3-shell-actions] Actions")))
  (setq-local t3-shell-context-environment-function #'t3-shell--context-env)
  (setq-local t3-shell-markdown-link-function #'t3-shell--follow-link)
  (setq-local font-lock-defaults '(nil t))
  (setq-local filter-buffer-substring-function #'t3-shell-ui-filter-substring)
  (setq-local imenu-create-index-function #'t3-shell-imenu-create-index)
  (add-hook 'kill-buffer-hook #'t3-shell--kill-buffer nil t)
  ;; This deletes the staged files, also those of the viewport that dies with the shell: do it last.
  (add-hook 'kill-buffer-hook #'t3-shell-compose-cleanup 50 t)
  (add-hook 'kill-buffer-hook #'t3-shell--keep-drafts -50 t)
  (add-hook 'completion-at-point-functions #'t3-shell-compose-completion-at-point nil t)
  (t3-shell-compose-setup-attachments)
  (t3-shell-compose-continue-lists)
  (add-hook 'window-selection-change-functions #'t3-shell--maybe-visit nil t)
  (add-hook 'window-buffer-change-functions #'t3-shell--maybe-visit nil t)
  (add-hook 'window-buffer-change-functions #'t3-shell-ui-fill-window nil t)
  (add-hook 'post-self-insert-hook #'t3-shell--check-branch-shown nil t)
  (add-hook 'post-command-hook #'t3-shell--update-busy-hint nil t)
  (add-hook 'post-command-hook #'t3-shell-suggest-update nil t)
  (t3-shell--insert-prompt))

(defun t3-shell--insert-prompt ()
  (let ((inhibit-read-only t))
    (goto-char (point-max))
    (set-marker t3-shell-ui--end (point))
    (set-marker-insertion-type t3-shell-ui--end nil)
    (insert (propertize t3-shell-prompt 'face 't3-shell-prompt 'font-lock-face 't3-shell-prompt
                        'read-only t 'front-sticky '(read-only)
                        ;; Nothing carries over to typed text: it is a field of its own.
                        'rear-nonsticky t 'field 'prompt 't3-shell-prompt t))
    (setq t3-shell--input-start (point-marker))
    (set-buffer-modified-p nil)
    (setq buffer-undo-list nil)))

(defun t3-shell--input ()
  (save-restriction
    (widen)
    (buffer-substring-no-properties t3-shell--input-start (point-max))))

(defun t3-shell--set-input (text)
  (save-restriction
    (widen)
    (let ((inhibit-read-only t))
      (delete-region t3-shell--input-start (point-max))
      (goto-char (point-max))
      (insert text))))

(defun t3-shell--in-input-p (&optional pos)
  (>= (or pos (point)) t3-shell--input-start))

;;;; Buffers

(defun t3-shell--buffer-name (session)
  (let* ((env (t3-shell-session-env session))
         (project (t3-shell-project-name env (t3-shell-session-project-id session)))
         (title (t3-shell-session-title session)))
    (format "T3 @ %s: %s" project (truncate-string-to-width title 40 nil nil "…"))))

(defun t3-shell-buffers ()
  "Live T3 Shell buffers, most recently used first."
  (seq-filter (lambda (buffer) (eq (buffer-local-value 'major-mode buffer) 't3-shell-mode)) (buffer-list)))

(defun t3-shell-buffer-session (buffer)
  "BUFFER's T3 Shell session, or nil."
  (and (buffer-live-p buffer) (buffer-local-value 't3-shell--session buffer)))

(defun t3-shell--session-buffer (session)
  "Return SESSION's buffer, creating it when needed."
  (if (t3-shell-session-live-p session)
      (t3-shell-session-buffer session)
    (let* ((base (t3-shell--buffer-name session))
           (buffer (generate-new-buffer base)))
      (with-current-buffer buffer
        (t3-shell-mode)
        (setq t3-shell--session session
              t3-shell--base-buffer-name base)
        (t3-shell--follow-directory)
        (setf (t3-shell-session-buffer session) buffer)
        (setq t3-shell--buffer-subscriptions
              (list (t3-shell-subscribe-to :session session :on-event #'t3-shell--on-session-event)))
        (t3-shell-compose-offer-stashed session)
        (t3-shell-rerender))
      buffer)))

(defun t3-shell--local-checkout (session)
  "The directory of SESSION's checkout if it is on this machine, or nil."
  (let ((env (t3-shell-session-env session)))
    (when-let* (((t3-shell-env-local-p env))
                (dir (or (alist-get 'worktreePath (t3-shell-session-thread session))
                         (alist-get 'workspaceRoot (t3-shell-project env (t3-shell-session-project-id session)))))
                ((file-directory-p dir)))
      dir)))

(defun t3-shell--directory (session)
  (file-name-as-directory (or (t3-shell--local-checkout session) default-directory)))

(defvar-local t3-shell--checkout nil "The checkout `default-directory' was last set to.")

(defun t3-shell--follow-directory ()
  "Go to the checkout of this shell's thread if it has another one now.
It becomes known only later for a restored shell or a new worktree.  A `cd'
of your own lasts as long as the checkout does."
  (when-let* (((t3-shell-session-p t3-shell--session))
              (dir (t3-shell--local-checkout t3-shell--session))
              ((not (equal dir t3-shell--checkout))))
    (setq t3-shell--checkout dir
          default-directory (file-name-as-directory dir))
    (when-let* (((featurep 't3-shell-viewport))
                (viewport (t3-shell-viewport-buffer (current-buffer) t)))
      (with-current-buffer viewport (setq default-directory (file-name-as-directory dir))))))

(defun t3-shell--keep-drafts ()
  "Save this shell's unsent drafts to the stash; the buffer is about to die."
  (t3-shell-compose-keep-drafts t3-shell--session))

(defun t3-shell--keep-all-drafts ()
  "Save the unsent drafts of every shell and viewport; Emacs is about to exit."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      ;; One that fails must not cost the others their drafts.
      (with-demoted-errors "T3: draft not saved: %S"
        (cond ((derived-mode-p 't3-shell-mode) (t3-shell--keep-drafts))
              ((derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
               (t3-shell-compose-keep-drafts (bound-and-true-p t3-shell-viewport--session)
                                             (bound-and-true-p t3-shell-viewport--compose-snapshot))))))))

(add-hook 'kill-emacs-hook #'t3-shell--keep-all-drafts)

(defun t3-shell--kill-buffer ()
  (t3-shell--working-timer nil)
  (when t3-shell--session
    (mapc #'t3-shell-unsubscribe t3-shell--buffer-subscriptions)
    (t3-shell-close-session t3-shell--session)))

;;;; Coalesced redraws

(defcustom t3-shell-render-delay 0.04
  "Seconds over which a transcript gathers streamed updates into one redraw.
While an agent streams, its shell and viewport redraw at most once per this
interval and always end on the newest update.  Requests, errors, state changes
and the turn's end redraw at once.  Zero redraws on every update."
  :type 'number
  :group 't3-shell)

(defvar t3-shell-render-synchronously noninteractive
  "Non-nil to redraw on every update, ignoring `t3-shell-render-delay'.
Batch sessions, such as tests, start with it on.")

(defvar-local t3-shell--render-timer nil "Timer of this buffer's pending redraw.")
(defvar-local t3-shell--render-time 0 "When this buffer last redrew, as a float time.")
(defvar-local t3-shell--render-mark nil "`t3-shell--render-mark' at the last redraw.")
(dolist (var '(t3-shell--render-timer t3-shell--render-time t3-shell--render-mark))
  (put var 'permanent-local t))

(defun t3-shell--render-mark (session)
  "What in SESSION must redraw at once when it changes.
Its pending requests, its children's approvals and its active runs."
  (let ((projection (t3-shell-session-projection session)))
    (list (delq nil (mapcar (lambda (request)
                              (and (equal (alist-get 'status request) "pending") (alist-get 'id request)))
                            (alist-get 'runtimeRequests projection)))
          (t3-shell-session-pending-cards session)
          (gethash session t3-shell--child-approval-keys)
          (delq nil (mapcar (lambda (run)
                              (and (member (alist-get 'status run) '("preparing" "starting" "running" "waiting"))
                                   (alist-get 'id run)))
                            (alist-get 'runs projection))))))

(defun t3-shell-rendered (session)
  "Note that this buffer just redrew SESSION: drop any pending redraw.
Renderers call this, so that an explicit redraw is never followed by a stale
scheduled one and the next streamed update counts from it."
  (when (timerp t3-shell--render-timer)
    (cancel-timer t3-shell--render-timer))
  (setq t3-shell--render-timer nil
        t3-shell--render-time (float-time)
        t3-shell--render-mark (and session (t3-shell--render-mark session))))

(defun t3-shell-schedule-render (session render)
  "Call RENDER in this buffer for SESSION's newest projection, soon.
Call it at once unless this buffer redrew less than `t3-shell-render-delay'
ago and SESSION's `t3-shell--render-mark' is unchanged; then call it once when
the interval ends, however many updates arrive meanwhile.  RENDER reads the
session when it runs and must call `t3-shell-rendered' when it redraws."
  (cond
   ((or t3-shell-render-synchronously (not (> t3-shell-render-delay 0))
        (not (equal t3-shell--render-mark (t3-shell--render-mark session))))
    (funcall render))
   ((timerp t3-shell--render-timer))
   (t
    (let ((wait (- (+ t3-shell--render-time t3-shell-render-delay) (float-time))))
      (if (<= wait 0)
          (funcall render)
        (setq t3-shell--render-timer
              (run-at-time wait nil #'t3-shell--run-scheduled-render (current-buffer) render)))))))

(defun t3-shell--run-scheduled-render (buffer render)
  "Call RENDER in BUFFER, if it is live, for its scheduled redraw."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq t3-shell--render-timer nil)
      (funcall render))))

(defun t3-shell-flush-render ()
  "Redraw now if this buffer has a redraw pending."
  (when (timerp t3-shell--render-timer)
    (let ((args (timer--args t3-shell--render-timer)))
      (cancel-timer t3-shell--render-timer)
      (apply #'t3-shell--run-scheduled-render args))))

(defun t3-shell--refresh ()
  "Redraw this shell and mark it visited when shown."
  (t3-shell-rerender)
  (t3-shell--maybe-visit))

(defun t3-shell--on-session-event (event)
  (let ((session (plist-get event :session)))
    (when (t3-shell-session-live-p session)
      (with-current-buffer (t3-shell-session-buffer session)
        (pcase (plist-get event :event)
          ("projection"
           (t3-shell--follow-directory)
           (t3-shell--follow-place session)
           (t3-shell-workspace-follow session)
           (t3-shell-compose-check-edit)
           (t3-shell-schedule-render session #'t3-shell--refresh))
          ("worktree-setup" (t3-shell-schedule-render session #'t3-shell-rerender))
          ((or "connection" "thread-deleted" "error")
           ;; The branch can have changed while this Emacs was away.
           (setq t3-shell--branch-checked 0)
           (t3-shell--refresh))
          ("provider-banners"
           ;; Their models may have changed too: T3 knows those of some only once it has checked them.
           (setq t3-shell--launch-options nil t3-shell--options-requested nil)
           (t3-shell--refresh)
           ;; And with them the default of a draft whose model nobody chose.
           (when (and (null (t3-shell-session-thread-id session)) (plist-get (t3-shell-session-draft session) :suggested-model))
             (t3-shell--load-draft-defaults session)))
          ((or "answers-picked" "item-detail" "notices-changed" "shelf-changed" "branch-changed") (t3-shell-rerender))
          ((or "state-changed" "title-changed")
           (t3-shell--rename)
           (t3-shell-rerender)
           (force-mode-line-update))
          ((or "permission-request" "question-request")
           ;; "state-changed" has just redrawn; only a redraw still pending needs one.
           (t3-shell-flush-render)
           (t3-shell--offer-request)))))))

(defun t3-shell--rename ()
  (when t3-shell--session
    (let ((name (t3-shell--buffer-name t3-shell--session)))
      (unless (equal name t3-shell--base-buffer-name)
        (setq t3-shell--base-buffer-name name)
        (rename-buffer name t)))))

(defun t3-shell-rerender (&optional interactive)
  "Redraw this buffer's transcript from its session.
Interactively (INTERACTIVE non-nil), first forget the rendering it caches."
  (interactive (list t) t3-shell-mode)
  (when interactive
    (t3-shell--require-shell)
    (t3-shell-ui-invalidate-cache))
  (when-let* ((session t3-shell--session))
    (t3-shell-rendered session)
    (let ((projection (t3-shell-session-projection session)))
      (t3-shell-ui-update
       (append
        (if projection
            (t3-shell-ui-blocks projection (t3-shell-session-history session)
                                (eq (t3-shell-session-status session) 'working) session)
          (list (cons "intro" (t3-shell--intro session))))
        (t3-shell--status-blocks session))))
    (t3-shell--update-busy-hint)
    (t3-shell-suggest-update)))

(defun t3-shell--intro (session)
  (cond
   ((t3-shell-session-failure session)
    (concat (propertize (concat "  " (t3-shell-session-failure session)) 'face 't3-shell-failed) "\n\n"))
   ((t3-shell-session-thread-id session)
    (propertize "  ◔ Opening thread…\n\n" 'face 't3-shell-dim))
   (t
    (let* ((env (t3-shell-session-env session))
           (side (plist-get (t3-shell-session-draft session) :side-parent))
           (parent (and side (t3-shell-string (alist-get 'title (t3-shell-row env side))))))
      (concat (propertize (if side "  New side chat" "  New T3 thread") 'face 't3-shell-fragment-label)
              (when parent (propertize (format " of \"%s\"" (t3-shell--one-line parent)) 'face 't3-shell-dim))
              (propertize (format " in %s on %s\n" (t3-shell-project-name env (t3-shell-session-project-id session))
                                  (t3-shell-env-label env))
                          'face 't3-shell-dim)
              (when-let* ((dir (plist-get (t3-shell-session-draft session) :directory-unmatched)))
                (propertize
                 (format "  No T3 project holds %s; %s.  Change it with %s.\n"
                         (abbreviate-file-name (directory-file-name dir))
                         (if (t3-shell-session-project-id session)
                             (format "using %s" (t3-shell-project-name env (t3-shell-session-project-id session)))
                           "this draft has no project")
                         (substitute-command-keys "\\[t3-shell-set-destination]"))
                 'face 'warning))
              (propertize (substitute-command-keys
                           "  Type a prompt and press RET to start it.  \\[t3-shell-actions] lists what you can do.\n\n")
                          'face 't3-shell-dim))))))

(defun t3-shell--provider-instance-id (session)
  "Provider instance id of SESSION's active model selection, or nil."
  (t3-shell-string (alist-get 'instanceId (car (t3-shell--settings session)))))

(defun t3-shell--status-blocks (session &optional viewport)
  "Notices for SESSION.  Its VIEWPORT shares the shell's timer, not its prompt."
  (let ((env (t3-shell-session-env session)) (blocks '()))
    (when-let* ((sending (t3-shell-sending-block session)))
      (push (cons "sending" sending) blocks))
    (let ((idx 0)
          (active-instance (t3-shell--provider-instance-id session)))
      (dolist (banner (t3-shell-provider-banners env))
        (let ((banner-instance (t3-shell-string (alist-get 'instanceId banner))))
          (when (or (null banner-instance)
                    (and active-instance (equal banner-instance active-instance)))
            (let* ((title (or (t3-shell-string (alist-get 'title banner)) "Provider notice"))
                   (detail (or (t3-shell-string (alist-get 'detail banner))
                               (t3-shell-string (alist-get 'message banner))))
                   (msg (if detail (format "⚠ %s — %s" title detail) (format "⚠ %s" title))))
              (push (cons (format "banner:%d" (cl-incf idx))
                          (concat (t3-shell-ui--indent
                                   (concat (propertize msg 'face 'warning)
                                           (and banner-instance
                                                (concat "  " (t3-shell-ui-button "Settings" (lambda () (t3-shell-settings env banner-instance))
                                                                                 "Sign in to this provider, enable or refresh it")))))
                                  "\n\n"))
                    blocks))))))
    (unless (eq (t3-shell-env-state env) 'connected)
      (push (cons "connection"
                  ;; Stock's banner: "ENV is reconnecting" with Retry now.
                  (propertize (t3-shell-ui--indent
                               (format "⚡ %s %s%s%s\n\n" (t3-shell-env-label env)
                                       (cond ((eq (t3-shell-env-state env) 'connecting) "is connecting")
                                             ((t3-shell-env-wanted env) "is reconnecting")
                                             (t "is disconnected"))
                                       (if-let* ((m (t3-shell-env-message env))) (concat ": " m) "")
                                       (if (memq (t3-shell-env-auth-failed env)
                                                 '(unpaired re-pair env-mismatch unsupported-server))
                                           (substitute-command-keys "  (\\[t3-shell-pair] pairs)")
                                         (substitute-command-keys "  (\\[t3-shell-reconnect-now] retries now)"))))
                              'face 't3-shell-failed))
            blocks))
    (when (and (or viewport (t3-shell-session-projection session)) (t3-shell-session-failure session))
      (push (cons "failure" (propertize (format "  ✗ %s\n\n" (t3-shell-session-failure session)) 'face 't3-shell-failed)) blocks))
    (when-let* ((move (t3-shell-requests-move-block session)))
      (push (cons "move" move) blocks))
    (when-let* ((limit (t3-shell-limit-block session)))
      (push (cons "limit" limit) blocks))
    (when-let* ((branch (t3-shell-workspace-branch-block session)))
      (push (cons "branch" branch) blocks))
    (when-let* ((setup (t3-shell-workspace-setup-block session)))
      (push (cons "setup" setup) blocks))
    (when-let* ((folder (t3-shell-workspace-folder-block session)))
      (push (cons "folder" folder) blocks))
    (when-let* ((stopped (t3-shell-agent-resume-block session)))
      (push (cons "stopped-turn" stopped) blocks))
    (when-let* ((goal (t3-shell-agent-goal-block session)))
      (push (cons "goal" goal) blocks))
    (when-let* ((guest (t3-shell-guest-block session)))
      (push (cons "guest" guest) blocks))
    (when-let* ((shelf (t3-shell--shelf-block session)))
      (push (cons "shelf" shelf) blocks))
    (when-let* ((compose (and (not viewport) (t3-shell-compose-block))))
      (push (cons "compose" compose) blocks))
    ;; Stock keeps counting while the run waits on a request.
    (let ((counting (or (eq (t3-shell-session-status session) 'working)
                        (and (eq (t3-shell-session-status session) 'blocked) (t3-shell--active-run-start session)))))
      (when-let* ((work (t3-shell--background-lines session))) (push (cons "background" work) blocks))
      (when counting (push (cons "working" (t3-shell--working-line session)) blocks))
      (unless viewport (t3-shell--working-timer counting)))
    (nreverse blocks)))

(defun t3-shell--shelf-block (session)
  "One line saying SESSION's thread is put away, with the button to bring it back."
  (let* ((row (t3-shell-session-row session)) (shelf (t3-shell-session-shelf session))
         (notice (cond ((t3-shell-lifecycle-archived-p session) '("Archived" "Unarchive" t3-shell-unarchive))
                       ((equal "settled" shelf) '("Settled" "Un-settle" t3-shell-settle))
                       ;; Only a snooze tied to an actionable limit has its own Wake.
                       ((and (equal "snoozed" shelf)
                             (not (let ((limit (t3-shell-limit--state session)))
                                    (and (plist-get limit :schedule) (plist-get limit :snoozed)))))
                        (list (if (memq (t3-shell-wake-time row) '(nil never)) "Snoozed"
                                (concat "Snoozed until " (t3-shell-limit--clock (alist-get 'snoozedUntil row))))
                              "Wake" #'t3-shell-snooze)))))
    (when notice
      (concat (propertize (concat "  " (car notice)) 'face 't3-shell-dim) "  "
              (t3-shell-ui-button (nth 1 notice) (nth 2 notice)) "\n\n"))))

(defun t3-shell--background-lines (session)
  "What SESSION's thread still waits for in the background, or nil.
Work that only you can end, such as a sign-in, comes first."
  (when (eq (t3-shell-session-status session) 'background)
    (let* ((tasks (append (alist-get 'pendingBackgroundTasks (t3-shell-session-row session)) nil))
           (yours-p (lambda (task) (t3-shell-truthy (alist-get 'needsUserAction task))))
           (names (lambda (tasks)
                    (mapconcat (lambda (task)
                                 (or (when-let* ((text (or (t3-shell-string (alist-get 'description task))
                                                           (t3-shell-string (alist-get 'command task)))))
                                       (t3-shell-ui--first-line (t3-shell-ui-command-text text) 80))
                                     (pcase (alist-get 'kind task)
                                       ("subagent" "a subagent") ("command" "a command") ("monitor" "a monitor") (_ "a task"))))
                               tasks " · ")))
           (yours (seq-filter yours-p tasks)) (others (seq-remove yours-p tasks)))
      (when tasks
        (concat (if yours (propertize (format "  ⚠ Waiting for you to finish: %s\n" (funcall names yours)) 'face 'warning) "")
                (if others (propertize (format "  ◑ In the background: %s\n" (funcall names others)) 'face 't3-shell-dim) "")
                "\n")))))

(defun t3-shell--active-run-start (session)
  (seq-some (lambda (run) (and (member (alist-get 'status run) '("running" "starting"))
                               (t3-shell-string (alist-get 'startedAt run))))
            (alist-get 'runs (t3-shell-session-projection session))))

(defun t3-shell--working-line (session)
  "Stock's running-turn label, such as \"Working for 12s\".
It counts from the active run's start."
  (propertize (if-let* ((start (t3-shell--active-run-start session)))
                  (format "  ◔ Working for %s\n" (t3-shell-ui-working-seconds start))
                "  ◔ Working…\n")
              'face 't3-shell-running))

(defvar-local t3-shell--tick-timer nil "Timer refreshing the working line once a second.")

(defun t3-shell--working-timer (on)
  "Start (ON non-nil) or stop the once-a-second refresh of the working line."
  (cond
   ((and on (not (timerp t3-shell--tick-timer)))
    (let ((buffer (current-buffer)))
      (setq t3-shell--tick-timer
            (run-at-time 1 1 (lambda () (when (buffer-live-p buffer)
                                          (with-current-buffer buffer (t3-shell--tick))))))))
   ((and (not on) (timerp t3-shell--tick-timer))
    (cancel-timer t3-shell--tick-timer)
    (setq t3-shell--tick-timer nil))))

(defun t3-shell--update-working-line (line)
  "Rewrite just the working LINE if this buffer is showing it."
  (when-let* ((entry (seq-find (lambda (block) (equal (car block) "working")) t3-shell-ui--blocks)))
    (unless (equal-including-properties (cadr entry) line)
      (t3-shell-ui-update (mapcar (lambda (block) (cons (car block) (if (eq block entry) line (cadr block))))
                                  t3-shell-ui--blocks)))))

(defun t3-shell--tick ()
  "Update the elapsed time in the shell and its reading page."
  (if (not (and t3-shell--session (memq (t3-shell-session-status t3-shell--session) '(working blocked))))
      (t3-shell--working-timer nil)
    (let ((line (t3-shell--working-line t3-shell--session)))
      (t3-shell--update-working-line line)
      (when-let* (((featurep 't3-shell-viewport)) (view (t3-shell-viewport-buffer (current-buffer) t)))
        (with-current-buffer view
          (when (derived-mode-p 't3-shell-viewport-view-mode)
            (t3-shell--update-working-line line)))))))

;;;; Header and mode line

(defun t3-shell--status-icon (status)
  "STATUS's `t3-shell-status-glyph' and label in the glyph's face."
  (let* ((label (pcase status
                  ('working "working") ('blocked "needs you") ('failed "failed")
                  ('limited "limited") ('stopped "stopped") ('background "background")
                  ('done "ready")))
         (glyph (if label (t3-shell-status-glyph status) (t3-shell-status-glyph 'new))))
    (propertize (concat glyph " " (or label "new")) 'face (get-text-property 0 'face glyph))))

(defconst t3-shell--runtime-mode-labels
  '(("approval-required" . "Supervised") ("auto-accept-edits" . "Auto-accept edits")
    ("auto" . "Auto") ("full-access" . "Full access"))
  "Stock's names for runtime (permission) modes (web runtimeModeConfig.ts).")

(defun t3-shell--runtime-mode-label (mode)
  (or (cdr (assoc mode t3-shell--runtime-mode-labels)) mode "Default permissions"))

(defun t3-shell--model-entry (selection)
  "The launch-options model entry for SELECTION.
Fetch options once when missing and the server can be asked."
  (unless (or t3-shell--launch-options t3-shell--options-requested (not t3-shell--session)
              (not (eq 'connected (t3-shell-env-state (t3-shell-session-env t3-shell--session)))))
    (setq t3-shell--options-requested t)
    (ignore-errors (t3-shell--options (lambda (_) (force-mode-line-update)) t)))
  (seq-find (lambda (m) (and (equal (alist-get 'model m) (alist-get 'model selection))
                             (equal (alist-get 'instanceId m) (alist-get 'instanceId selection))))
            (alist-get 'models t3-shell--launch-options)))

(defun t3-shell--option-value (selection id)
  (alist-get 'value (seq-find (lambda (o) (equal (alist-get 'id o) id)) (append (alist-get 'options selection) nil))))

(defun t3-shell--reasoning-descriptor-p (descriptor &optional select-only)
  "Non-nil when DESCRIPTOR controls model reasoning effort.
An explicit non-reasoning `role' (such as `mode') never matches by id."
  (and (or (not select-only) (equal (alist-get 'type descriptor) "select"))
       (let ((role (alist-get 'role descriptor)))
         (if role
             (and (equal role "reasoning")
                  (equal (alist-get 'type descriptor) "select"))
           (string-match-p "effort\\|reasoning\\|think"
                           (or (alist-get 'id descriptor) ""))))))

(defun t3-shell--model-label (selection)
  "Stock's composer label for SELECTION: model short name, reasoning level, Fast."
  (let* ((entry (t3-shell--model-entry selection))
         (name (or (t3-shell-string (alist-get 'shortName entry)) (t3-shell-string (alist-get 'name entry))
                   (alist-get 'model selection) "default"))
         (descriptors (append (alist-get 'optionDescriptors (alist-get 'capabilities entry)) nil))
         (reasoning (seq-find (lambda (d) (t3-shell--reasoning-descriptor-p d t)) descriptors))
         (value (and reasoning (or (t3-shell--option-value selection (alist-get 'id reasoning))
                                   (alist-get 'currentValue reasoning)
                                   (alist-get 'id (seq-find (lambda (o) (t3-shell-truthy (alist-get 'isDefault o)))
                                                            (append (alist-get 'options reasoning) nil))))))
         (level (or (and reasoning (alist-get 'label (seq-find (lambda (o) (equal (alist-get 'id o) value))
                                                               (append (alist-get 'options reasoning) nil))))
                    ;; No descriptor yet (options not fetched): show the raw value, as before.
                    (and (not entry) (seq-some (lambda (o) (and (string-match-p "effort\\|reasoning\\|think" (or (alist-get 'id o) ""))
                                                                (alist-get 'value o)))
                                               (append (alist-get 'options selection) nil)))))
         (fast (eq t (t3-shell--option-value selection "fastMode"))))
    (concat name (if level (concat " " level) "") (if fast " · Fast" ""))))

(defun t3-shell--provider-label (selection)
  (or (t3-shell-string (alist-get 'providerName (t3-shell--model-entry selection)))
      (alist-get 'instanceId selection) "T3"))

(defconst t3-shell--runtime-catalog-drivers '("opencode" "antigravity" "cursor" "pi" "acpRegistry")
  "Stock's RUNTIME_MODEL_CATALOG_DRIVERS.
Their composer keeps a model missing from the catalog.")

(defun t3-shell-effective-model-selection (selection models)
  "The model stock's composer shows, and sends, for a thread's stored SELECTION.
MODELS are launch-option model entries.  A model in its instance's catalog (by
slug or display name) stays; a missing one becomes the catalog's default model,
else its first (resolveAppModelSelectionForInstance), except for drivers that
discover models at runtime.  Without a catalog for the instance, SELECTION
stays."
  (let* ((instance (alist-get 'instanceId selection))
         (slug (t3-shell-string (alist-get 'model selection)))
         (own (seq-filter (lambda (m) (equal instance (alist-get 'instanceId m))) (append models nil)))
         (named (lambda (m)
                  (or (string-equal-ignore-case slug (or (alist-get 'name m) ""))
                      (seq-some (lambda (alias) (string-equal-ignore-case slug alias))
                                (append (alist-get 'aliases m) nil)))))
         (found (and slug own (or (seq-find (lambda (m) (equal slug (alist-get 'model m))) own)
                                  (seq-find named own)))))
    (cond
     ((or (null own) (null slug)) selection)
     (found (if (equal slug (alist-get 'model found)) selection
              `((instanceId . ,instance) (model . ,(alist-get 'model found))
                ,@(seq-remove (lambda (cell) (memq (car cell) '(instanceId model))) selection))))
     ((member (alist-get 'driver (car own)) t3-shell--runtime-catalog-drivers) selection)
     (t `((instanceId . ,instance)
          (model . ,(alist-get 'model (or (seq-find (lambda (m) (t3-shell-truthy (alist-get 'isDefault m))) own)
                                          (car own)))))))))

(defun t3-shell--catalog (session)
  "The launch-option models SESSION's buffer has fetched, or nil."
  (let ((buffer (t3-shell-session-buffer session)))
    (and (buffer-live-p buffer) (alist-get 'models (buffer-local-value 't3-shell--launch-options buffer)))))

(defun t3-shell--settings (session)
  "Current (MODEL-SELECTION RUNTIME-MODE INTERACTION-MODE) of SESSION.
A thread's model is the one stock's composer shows for it."
  (let ((thread (t3-shell-session-thread session))
        (draft (t3-shell-session-draft session)))
    (list (if-let* ((stored (alist-get 'modelSelection thread)))
              (t3-shell-effective-model-selection stored (t3-shell--catalog session))
            (plist-get draft :model-selection))
          (or (alist-get 'runtimeMode thread) (plist-get draft :runtime-mode))
          (or (alist-get 'interactionMode thread) (plist-get draft :interaction-mode) "default"))))

(defun t3-shell--header-segment (text command help)
  "TEXT as a header button running COMMAND.
HELP is its tooltip; key references in it, such as \\=\\[t3-shell-details],
are substituted when the tooltip shows."
  (propertize text 'mouse-face 'mode-line-highlight
              'help-echo (lambda (&rest _) (substitute-command-keys help))
              'local-map (let ((map (make-sparse-keymap)))
                           (define-key map [header-line mouse-1] command) map)))

(defun t3-shell--workspace-label (session)
  "Where SESSION runs: a side chat, a new worktree for a draft, or its branch."
  (let* ((thread (t3-shell-session-thread session))
         (draft (t3-shell-session-draft session)))
    (cond
     ((t3-shell-lifecycle-draft-workspace-label session))
     ((and (not thread) (plist-get draft :side-parent)) "side chat")
     ((alist-get 'sideChat (alist-get 'lineage thread)) "side chat")
     ((t3-shell-string (alist-get 'branch thread))
      (concat (if (alist-get 'worktreePath thread) "⑂ " "") (t3-shell--branch-label session))))))

(defvar-local t3-shell--branch nil
  "The branch the project checkout of this shell's thread is on now, if known.")
(defvar-local t3-shell--branch-checked 0 "When `t3-shell--branch' was last asked for.")

(defvar-local t3-shell--place nil
  "The (PROJECT . CHECKOUT) whose branch and models are remembered here.")

(defun t3-shell--follow-place (session)
  "Forget the branch and models of a checkout that SESSION's thread has left.
Another client can move the thread, or its project, as well."
  (when-let* ((thread (t3-shell-session-thread session))
              (place (cons (alist-get 'projectId thread) (t3-shell--context-workspace session)))
              ((not (equal place t3-shell--place))))
    (when t3-shell--place
      (setq t3-shell--branch nil t3-shell--branch-checked 0)
      (unless (equal (car place) (car t3-shell--place))
        (setq t3-shell--launch-options nil t3-shell--options-requested nil)))
    (setq t3-shell--place place)))

(defun t3-shell--checkout-branch (session)
  "SESSION's current checkout branch, or its recorded branch if not checked."
  (let ((thread (t3-shell-session-thread session)) (buffer (t3-shell-session-buffer session)))
    (or (and (buffer-live-p buffer) (not (t3-shell-string (alist-get 'worktreePath thread)))
             (buffer-local-value 't3-shell--branch buffer))
        (t3-shell-string (alist-get 'branch thread)))))

(defun t3-shell--branch-label (session)
  "SESSION's checkout branch, with the old branch when it has changed."
  (let ((last (t3-shell-string (alist-get 'branch (t3-shell-session-thread session))))
        (now (t3-shell--checkout-branch session)))
    (if (and last now (not (equal now last))) (format "%s (was %s)" now last) now)))

(defun t3-shell--check-branch ()
  "Ask which branch the project checkout of the thread shown here is on.
A thread in its own worktree does not share it.  At most every ten seconds."
  (when t3-shell--session (t3-shell--follow-place t3-shell--session))
  (when-let* ((session t3-shell--session)
              (asked (float-time))
              ((> (- asked t3-shell--branch-checked) 10))
              (thread (t3-shell-session-thread session))
              ((t3-shell-session-opened session))
              ((t3-shell-string (alist-get 'branch thread)))
              ((not (t3-shell-string (alist-get 'worktreePath thread))))
              ((eq (t3-shell--shell-read) (current-buffer)))
              ((frame-focus-state))
              (env (t3-shell-session-env session))
              ((t3-shell-env-ready-p env))
              (server (t3-shell-env-id env))
              ((equal server (t3-shell-session-env-id session)))
              (cwd (t3-shell--context-workspace session))
              (buffer (current-buffer)))
    (setq t3-shell--branch-checked asked)
    (t3-shell-session-call
     session "checkout-branch" `((checkout . ,cwd))
     (lambda (result failure)
       ;; A slow reply can arrive after a later check or a reconnect.
       (when (and (not failure) (buffer-live-p buffer) (equal server (t3-shell-env-id env)))
         (with-current-buffer buffer
           (let ((branch (t3-shell-string (alist-get 'refName result))))
             (when (and (eq session t3-shell--session) (= asked t3-shell--branch-checked)
                        (equal cwd (t3-shell--context-workspace session)) (not (equal branch t3-shell--branch)))
               (setq t3-shell--branch branch)
               (t3-shell--emit "branch-changed" session (list :branch branch))
               (force-mode-line-update t)))))))))

(defun t3-shell--check-branch-shown ()
  "Check the branch as you type, in the shell or on its compose page."
  (when-let* ((shell (t3-shell--shell-read))) (with-current-buffer shell (t3-shell--check-branch))))

(defun t3-shell--destination-place (session)
  "SESSION's server, project and checkout as (SERVER PROJECT CHECKOUT)."
  (let* ((env (t3-shell-session-env session))
         (id (t3-shell-session-project-id session))
         (project (t3-shell-project env id)))
    (mapcar #'t3-shell--one-line
            (list (t3-shell-env-display-label env)
                  (if project (t3-shell-project-name env id)
                    (or id (if (t3-shell-session-thread-id session) "project unknown" "scratch")))
                  (or (t3-shell--workspace-label session) (t3-shell--context-workspace session)
                      "checkout unknown")))))

(defun t3-shell--movable-draft-p (session)
  "Non-nil when SESSION is a draft that can change project or checkout."
  (and (null (t3-shell-session-thread-id session))
       (null (plist-get (t3-shell-session-draft session) :side-parent))))

(defun t3-shell--context-face (session)
  "The face that warns of SESSION's full context, or nil while there is room."
  (let ((percent (alist-get 'usedPercentage (alist-get 'contextWindow (t3-shell-session-projection session)))))
    (cond ((null percent) nil) ((> percent 95) 'error) ((> percent 80) 'warning))))

(defun t3-shell--progress-label (session part)
  "The count PART of SESSION's current projection for a header, or nil.
PART is `tasks' or `context'."
  (let* ((projection (t3-shell-session-projection session))
         (steps (alist-get 'tasks projection))
         (context (alist-get 'contextWindow projection))
         (percent (alist-get 'usedPercentage context))
         (used (alist-get 'usedTokens context))
         (text (cond ((eq part 'tasks)
                      (and steps (format "Tasks %d/%d"
                                         (seq-count (lambda (s) (equal "completed" (alist-get 'status s))) steps)
                                         (length steps))))
                     (percent (format "Context %d%%" (round percent)))
                     (used (format "%d tokens" used)))))
    (when text
      (t3-shell--header-segment
       (if-let* ((face (and (eq part 'context) (t3-shell--context-face session)))) (propertize text 'face face) text)
       #'t3-shell-details "Show thread details (\\<t3-shell-mode-map>\\[t3-shell-details])"))))

(defcustom t3-shell-header-segments '(provider model interaction access progress)
  "Optional parts of the shell and viewport header lines.
The send settings show in the order listed: `provider', `model' (with its
reasoning level), `interaction' (Default or Plan) and `access'.
`progress' is the task and context counts; it closes the line and is the
first part a narrow window drops, unless the context is nearly full.
The status always shows.  The viewport leaves out the provider and can
hide the project when space is short."
  :type '(repeat (choice (const provider) (const model) (const interaction) (const access) (const progress)))
  :group 't3-shell)

(defvar t3-shell--header-fit-width nil
  "Columns `t3-shell--header-line' fits its line to; nil means the whole line.")

(defvar t3-shell--header-drawing nil
  "Non-nil while a header line is drawn for a window that shows its buffer.
Only then may a viewport's header fetch the model names.")

(defun t3-shell--header-settings (session)
  "SESSION's send settings as an alist of header buttons, in display order.
The keys are the settings `t3-shell-header-segments' lists.  The labels
are read in SESSION's shell buffer, which holds the model names, so a
viewport shows the names its shell has loaded."
  (let* ((buffer (t3-shell-session-buffer session))
         (elsewhere (not (eq buffer (current-buffer))))
         (labels
          (lambda ()
            (pcase-let* ((`(,model ,runtime ,interaction) (t3-shell--settings session))
                         (all `((provider . ,(propertize (t3-shell--provider-label model) 'face 'bold))
                                (model . ,(t3-shell--header-segment (t3-shell--model-label model) #'t3-shell-set-model
                                                                    "Change model (\\<t3-shell-mode-map>\\[t3-shell-set-model])"))
                                (interaction . ,(t3-shell--header-segment
                                                 (if (equal interaction "plan") "Plan" "Default")
                                                 #'t3-shell-cycle-interaction-mode "Interaction mode (\\<t3-shell-mode-map>\\[t3-shell-set-interaction-mode])"))
                                (access . ,(t3-shell--header-segment (t3-shell--runtime-mode-label runtime)
                                                                     #'t3-shell-set-runtime-mode
                                                                     "Permissions (\\<t3-shell-mode-map>\\[t3-shell-set-runtime-mode])")))))
              (delq nil (mapcar (lambda (key) (assq key all)) t3-shell-header-segments))))))
    (with-current-buffer (if (buffer-live-p buffer) buffer (current-buffer))
      (if (and elsewhere (not t3-shell--header-drawing))
          ;; Reading in a viewport sends nothing: a direct call from one shows the
          ;; ids until its shell, or a window showing it, has loaded the names.
          (let ((t3-shell--options-requested t)) (funcall labels))
        (funcall labels)))))

(defun t3-shell--header-progress (session)
  "SESSION's task and context counts for a header, or nil.
Nil too when `t3-shell-header-segments' leaves `progress' out."
  (when (memq 'progress t3-shell-header-segments)
    (let ((parts (delq nil (list (t3-shell--progress-label session 'tasks)
                                 ;; Nearly full, it stands with the status instead.
                                 (unless (t3-shell--context-face session)
                                   (t3-shell--progress-label session 'context))))))
      (and parts (string-join parts "  ")))))

(defun t3-shell--header-parts (session)
  "What every header shows for SESSION, as a plist for `t3-shell--header-layout'.
A caller adds its own :head, :hints, :files and :position."
  (let ((pr (t3-shell--pull-request session)))
    (list :attention (concat (t3-shell--header-child-inputs session) (t3-shell--header-delegator session))
          :to "To: "
          :place (t3-shell--destination-place session)
          :moved (let ((last (t3-shell-string (alist-get 'branch (t3-shell-session-thread session)))))
                   (and last (not (equal last (t3-shell--checkout-branch session)))))
          :movable (t3-shell--movable-draft-p session)
          :pr (when pr (t3-shell--header-segment (t3-shell-pull-request-label pr) #'t3-shell-open-pull-request
                                                 (format "Open %s" (alist-get 'url pr))))
          :title (t3-shell--one-line (t3-shell-session-title session))
          :settings (t3-shell--header-settings session)
          :plan (equal "plan" (nth 2 (t3-shell--settings session)))
          :status (concat "  " (t3-shell--header-status session)
                          (if (and (memq 'progress t3-shell-header-segments) (t3-shell--context-face session))
                              (concat "  " (t3-shell--progress-label session 'context))
                            ""))
          :progress (t3-shell--header-progress session))))

(defconst t3-shell--header-steps
  '(progress title hints provider interaction no-title checkout no-checkout pr files
    short-place short-attention access model place attention)
  "What a header gives up, in turn, until it fits its window.
`progress', `hints' (one at a time, from the last), `provider', a Default
`interaction', `pr', `access' and `model' leave the line.  `title' is cut to
the room left, no less than 12 columns, and `no-title' removes it.
`checkout' is cut to 16 columns and `no-checkout' removes it; `no-place'
removes the whole destination.  `files' become a count.  `short-place'
cuts the destination to 28 columns and `short-attention' a waiting child's
notice to 40; last, `place' and then `attention' are cut to the room left.
The status always shows.  An unsent draft keeps its checkout longer than
`access': `short-project' first cuts what is before it to the room left, no
less than 16 columns, and `access' stays if there is room without the
checkout.")

(defun t3-shell--header-layout (width parts &optional steps)
  "Join header PARTS, fitted to WIDTH columns when non-nil.
PARTS is a plist: :head (the page name), :attention (a waiting child, a
delegator), :to (the destination's prefix), :place (SERVER PROJECT
CHECKOUT), :moved (the checkout changed branch, so its name outlasts the
settings), :movable (the destination is a button that changes it), :pr,
:title, :settings (an alist as `t3-shell--header-settings' returns), :plan
\(the interaction mode is not the default), :status, :progress, :files (a
list of names), :hints (a list) and :position, which ends the line.
STEPS, by default `t3-shell--header-steps', is the order of giving way."
  (pcase-let* ((sep (propertize " ➤ " 'face 't3-shell-dim))
               (dot (propertize " · " 'face 't3-shell-dim))
               (`(,server ,project ,checkout) (plist-get parts :place))
               (hints (plist-get parts :hints))
               (files (plist-get parts :files))
               (cut (lambda (text limit)
                      (cond ((null limit) text)
                            ((< limit 2) "")
                            (t (truncate-string-to-width text limit nil nil "…")))))
               ;; TITLE, PLACE and ATTENTION are column limits; nil shows the part whole.
               (build
                (lambda (drop title place attention &optional prefix)
                  (let* ((where (and (not (memq 'no-place drop))
                                     (funcall cut
                                              (if (and place (plist-get parts :moved)) checkout
                                                (concat (plist-get parts :to)
                                                        (string-join
                                                         (append (list (funcall cut (concat server " · " project) prefix))
                                                                 (unless (memq 'no-checkout drop)
                                                                   ;; Its base is the first part of a new worktree to go.
                                                                   (list (if (memq 'checkout drop)
                                                                             (funcall cut (car (split-string checkout " from ")) 16)
                                                                           checkout))))
                                                         " · ")))
                                              place)))
                         (where (and where (not (string-empty-p where))
                                     (propertize (if (plist-get parts :movable)
                                                     (t3-shell--header-segment
                                                      where #'t3-shell-set-destination
                                                      "Change the project this draft goes to")
                                                   where)
                                                 'face 'bold)))
                         (pr (and (not (memq 'pr drop)) (plist-get parts :pr)))
                         (name (and (not (eql title 0)) (funcall cut (plist-get parts :title) title)))
                         (name (and name (not (string-empty-p name)) name))
                         (destination (concat where
                                              (propertize (concat (cond (pr (concat (if where " ➤ " "") pr (if name " ➤ " "")))
                                                                        ((and where name) " · ")
                                                                        (t ""))
                                                                  (or name ""))
                                                          'face 'bold)))
                         (settings (seq-remove (lambda (cell)
                                                 (pcase (car cell)
                                                   ('interaction (and (not (plist-get parts :plan)) (memq 'interaction drop)))
                                                   (key (memq key drop))))
                                               (plist-get parts :settings)))
                         (shown (butlast hints (seq-count (lambda (step) (eq step 'hint)) drop))))
                    (concat (plist-get parts :head)
                            ;; Cutting it takes its separator too; keep a space.
                            (let* ((whole (or (plist-get parts :attention) ""))
                                   (short (funcall cut whole (and attention (1- attention)))))
                              (cond ((or (null attention) (<= (string-width whole) attention)) whole)
                                    ((string-empty-p short) "")
                                    (t (concat short " "))))
                            (string-join (seq-remove #'string-empty-p (cons destination (mapcar #'cdr settings))) sep)
                            (plist-get parts :status)
                            (if (and (plist-get parts :progress) (not (memq 'progress drop)))
                                (concat "  " (plist-get parts :progress))
                              "")
                            (cond ((null files) "")
                                  ((memq 'files drop) (format "%s◈ %d" sep (length files)))
                                  (t (concat sep "◈ " (string-join files " "))))
                            (if shown (concat sep (string-join shown dot)) "")
                            (if (plist-get parts :position) (concat sep (plist-get parts :position)) "")))))
               (room (lambda (line) (- width (string-width line))))
               (render
                (lambda (drop)
                  (let* ((title (cond ((memq 'no-title drop) 0)
                                      ((memq 'title drop)
                                       ;; Three columns join the title to what precedes it.
                                       (max 12 (- (funcall room (funcall build drop 0 nil nil)) 3)))))
                         (attention (and (memq 'short-attention drop) 40))
                         (place (cond ((memq 'attention drop) 8)
                                      ((memq 'place drop)
                                       ;; Even a branch warning must not hide a permission decision.
                                       (let ((space (funcall room (funcall build drop title 0 attention))))
                                         (if (and (plist-get parts :moved) (< space 8)) 0 (max 8 space))))
                                      ((memq 'short-place drop) 28)))
                         (attention (if (memq 'attention drop)
                                        (max 0 (funcall room (funcall build drop title place 0)))
                                      attention))
                         (prefix (and (memq 'short-project drop)
                                      (max 16 (funcall room (funcall build drop title place attention 0))))))
                    (funcall build drop title place attention prefix))))
               (steps (or steps
                          (if (plist-get parts :movable)
                              ;; A draft's checkout is still a choice.
                              (mapcan (lambda (step) (pcase step
                                                    ((or 'no-checkout 'short-place) nil)
                                                    ('access (list 'short-project step 'no-checkout 'short-place))
                                                    (_ (list step))))
                                      (copy-sequence t3-shell--header-steps))
                            t3-shell--header-steps)))
               (steps (if (plist-get parts :moved)
                          ;; Keep the warning instead of cutting the branch off
                          ;; the end.  A reader normally drops the whole place.
                          (let ((keep (seq-remove (lambda (step) (memq step '(checkout no-checkout no-place short-place))) steps)))
                            (if (memq 'place keep) keep (append (remq 'attention keep) '(place attention))))
                        steps))
               (steps (mapcan (lambda (step) (if (eq step 'hints) (make-list (length hints) 'hint) (list step)))
                              (copy-sequence steps)))
               (drop nil))
    (while (and width steps (> (string-width (funcall render drop)) width))
      (push (pop steps) drop)
      ;; A draft's checkout can leave room for the access that went before it.
      (when-let* (((eq 'no-checkout (car drop))) ((memq 'access drop)) (without (remq 'access drop))
                  ((<= (string-width (funcall render without)) width)))
        (setq drop without)))
    (funcall render drop)))

(defun t3-shell--header-line (&optional width)
  "This shell's header line, fitted to WIDTH columns when non-nil.
WIDTH defaults to `t3-shell--header-fit-width'; without either the whole
line is returned.  `t3-shell--header-steps' says what gives way."
  (when-let* ((session t3-shell--session))
    (t3-shell--header-layout (or width t3-shell--header-fit-width)
                             (append (list :head " ") (t3-shell--header-parts session)))))

(defun t3-shell--header-window-width ()
  "Columns of the window being drawn when it shows this buffer, else nil."
  (let ((window (selected-window)))
    (and (eq (window-buffer window) (current-buffer)) (window-width window))))

(defun t3-shell--header-line-format ()
  "The header line of the window being drawn, fitted to its width."
  (let* ((t3-shell--header-fit-width (t3-shell--header-window-width))
         (t3-shell--header-drawing (and t3-shell--header-fit-width t)))
    (t3-shell-mode-line-escape (t3-shell--header-line))))

(defun t3-shell--timestamp (string)
  (or (and (stringp string) (ignore-errors (float-time (date-to-time string)))) 0))

(defun t3-shell-current-pull-request (links)
  "The pull request link of LINKS stock's thread panel shows.
This is stock's resolveThreadCurrentPullRequestLink. The one open link; of
several open, the newest linked; else the latest updated. Stack chains are not
modelled: a stack's top is approximated by its newest link."
  (let* ((visible (seq-remove (lambda (link) (equal "stack-dismissed" (alist-get 'source link))) (append links nil)))
         (open (seq-filter (lambda (link) (let ((snapshot (alist-get 'snapshot link)))
                                            (or (null snapshot) (equal "open" (alist-get 'state snapshot)))))
                           visible))
         (newest (lambda (links key)
                   (car (sort (copy-sequence links)
                              (lambda (a b) (> (t3-shell--timestamp (funcall key a)) (t3-shell--timestamp (funcall key b)))))))))
    (cond ((null visible) nil)
          ((= 1 (length open)) (car open))
          (open (funcall newest open (lambda (link) (alist-get 'linkedAt link))))
          (t (funcall newest visible (lambda (link) (or (alist-get 'updatedAt (alist-get 'snapshot link))
                                                        (alist-get 'linkedAt link))))))))

(defun t3-shell--pull-request (session)
  "The pull request SESSION's thread shows.
That is its current link, else its branch's pull request, unless it was
unlinked: T3 keeps such a link and marks it as dismissed."
  (let* ((thread (t3-shell-session-thread session))
         (links (or (alist-get 'pullRequests thread) (alist-get 'pullRequests (t3-shell-session-row session))))
         (name (lambda (pr) (list (alist-get 'number pr) (downcase (or (alist-get 'repository pr) ""))))))
    (or (t3-shell-current-pull-request links)
        (let ((branch (alist-get 'branchPullRequest thread)))
          (and (alist-get 'number branch) (t3-shell-string (alist-get 'url branch))
               (not (member (funcall name branch) (mapcar name links)))
               branch)))))

(defun t3-shell-pull-request-label (pr)
  "Stock's thread-panel row for PR: \"#N: TITLE\" and its state.
The state is Open, Draft, Merged or Closed; one that is watched says so."
  (let* ((snapshot (alist-get 'snapshot pr))
         (title (t3-shell-string (string-trim (or (alist-get 'title snapshot) (alist-get 'title pr) ""))))
         (state (or (alist-get 'state snapshot) (alist-get 'state pr))))
    (concat (format "#%s" (alist-get 'number pr))
            (if title (concat ": " title) "")
            (if (stringp state)
                (concat " · " (if (and (equal state "open") (t3-shell-truthy (or (alist-get 'isDraft snapshot) (alist-get 'isDraft pr))))
                                  "Draft" (capitalize state)))
              "")
            (if (alist-get 'watch pr) " · Watched" ""))))

(defun t3-shell-issues-of (session)
  "The issues SESSION's thread is linked to, as T3 lists them."
  (or (alist-get 'issues (t3-shell-session-thread session)) (alist-get 'issues (t3-shell-session-row session))))

(defun t3-shell-issue-label (issue)
  "ISSUE of a thread as stock's thread panel names it."
  (concat (alist-get 'displayKey issue) ": " (t3-shell--one-line (alist-get 'title issue))))

(defun t3-shell-open-pull-request ()
  "Open the pull request this thread is linked to in the browser."
  (interactive nil t3-shell-mode)
  (let ((pr (t3-shell--pull-request (t3-shell--require-shell))))
    (unless pr (user-error "This thread has no linked pull request"))
    (browse-url (alist-get 'url pr))))

(defun t3-shell--header-delegator (session)
  "Stock's Delegated from row.
It names the thread on another server that delegated SESSION's."
  (pcase (t3-shell-row-delegator (t3-shell-session-env session) (t3-shell-session-thread session))
    (`(,env ,_ ,title)
     (concat (t3-shell--header-segment
              (concat "⇠ Delegated from " (or title "a thread")
                      (if env (concat " @ " (t3-shell-env-label env)) ""))
              #'t3-shell-parent (if env "Open the delegating thread (\\<t3-shell-mode-map>\\[t3-shell-parent])" "Its server is not connected here"))
             (propertize " ➤ " 'face 't3-shell-dim)))
    (_ "")))

(defun t3-shell--header-child-inputs (session)
  "Name the waiting children of SESSION, including their owning servers."
  (if-let* ((id (t3-shell-session-thread-id session))
            (children (t3-shell-child-inputs (t3-shell-session-env session) id)))
      (concat (propertize (concat "⚠ " (when (eq (t3-shell-session-status session) 'blocked)
                                         "This thread also needs input · ")
                                  (t3-shell-child-inputs-title (mapcar #'cdr children)) ": "
                                  (if (cdr children) (mapconcat #'t3-shell-child-attention-label children "; ")
                                    (t3-shell-request-owner-label (caar children) (cdar children))))
                          'face 'warning
                          'help-echo (lambda (&rest _)
                                       (substitute-command-keys
                                        "\\<t3-shell-mode-map>\\[t3-shell-actions] → Open waiting child. A question is answered in its own thread.")))
              (propertize " ➤ " 'face 't3-shell-dim))
    ""))

(defun t3-shell--refresh-headers ()
  "Redraw shell header lines: a child's or a delegated task's request shows there."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
        (force-mode-line-update)))))

(defun t3-shell--follow-directories ()
  "Take every shell to its thread's checkout; its project may have loaded now."
  (dolist (buf (t3-shell-buffers))
    (with-current-buffer buf (t3-shell--follow-directory))))

(add-hook 't3-shell-rows-changed-hook #'t3-shell--refresh-headers)
(add-hook 't3-shell-rows-changed-hook #'t3-shell--follow-directories)

(defun t3-shell--header-status (session)
  "SESSION's status icon.
A launched thread that never ran shows its shelf, as stock does."
  (let ((status (t3-shell-session-status session))
        (shelf (t3-shell-session-shelf session)))
    (cond
     ;; Stock's banner: "ENV is reconnecting" while the server is cut off.
     ((and (t3-shell-session-thread-id session)
           (not (eq (t3-shell-env-state (t3-shell-session-env session)) 'connected)))
      (propertize "⟳ reconnecting" 'face 'warning))
     ((and (eq status 'new) (t3-shell-session-thread-id session) (equal shelf "settled"))
      (propertize "✓ settled" 'face 't3-shell-dim))
     (t (t3-shell--status-icon status)))))

(defun t3-shell--mode-line-status ()
  (when t3-shell--session
    (pcase (t3-shell-session-status t3-shell--session)
      ('working ":working") ('blocked ":needs-you") ('failed ":failed") ('limited ":limited") (_ ""))))

;;;; Visiting (marks a thread read only when its buffer is really shown)

(defun t3-shell--shell-read ()
  "The live shell the selected window shows, itself or as its viewport."
  (with-current-buffer (window-buffer (selected-window))
    (let ((shell (if (derived-mode-p 't3-shell-mode) (current-buffer)
                   (bound-and-true-p t3-shell-viewport--shell))))
      (and (buffer-live-p shell) shell))))

(defvar t3-shell--kept-unread nil
  "The shown thread you marked unread, until you leave it: (SHELL MARKS).
MARKS counts those T3 has not refused.  Each visit has a list of its own.")

(defun t3-shell-keep-unread (env thread-id)
  "Leave THREAD-ID of ENV, being marked unread, unread while you still look at it.
Return what `t3-shell-release-unread' takes if T3 refuses this mark."
  (when-let* ((shell (t3-shell--shell-read))
              (session (t3-shell-buffer-session shell))
              ((and (eq env (t3-shell-session-env session)) (equal thread-id (t3-shell-session-thread-id session)))))
    (add-hook 'window-selection-change-functions #'t3-shell--leave-unread)
    (add-hook 'window-buffer-change-functions #'t3-shell--leave-unread)
    (unless (eq shell (car t3-shell--kept-unread)) (setq t3-shell--kept-unread (list shell 0)))
    (cl-incf (cadr t3-shell--kept-unread))
    t3-shell--kept-unread))

(defun t3-shell-release-unread (kept)
  "Take back one `t3-shell-keep-unread' that returned KEPT.
Other marks of the same visit, and later visits, still hold."
  (when (and kept (zerop (cl-decf (cadr kept))) (eq kept t3-shell--kept-unread))
    (setq t3-shell--kept-unread nil)))

(defun t3-shell--leave-unread (&rest _)
  "Forget the thread kept unread once the selected window shows something else."
  (unless (or (minibufferp (window-buffer (selected-window)))
              (and t3-shell--kept-unread (eq (t3-shell--shell-read) (car t3-shell--kept-unread))))
    (setq t3-shell--kept-unread nil)
    (remove-hook 'window-selection-change-functions #'t3-shell--leave-unread)
    (remove-hook 'window-buffer-change-functions #'t3-shell--leave-unread)))

(defun t3-shell--maybe-visit (&rest _)
  "Mark this shell's thread read when the selected window shows it."
  (t3-shell--check-branch)
  (when-let* ((session t3-shell--session)
              (row (t3-shell-session-row session)))
    (when (and (or (t3-shell-truthy (alist-get 'unread row))
                   ;; A woken thread is visited when shown, as stock clears Woke.
                   (and (fboundp 't3-shell-sidebar-woke-p) (t3-shell-sidebar-woke-p row)))
               (eq (t3-shell--shell-read) (current-buffer))
               (not (eq (car t3-shell--kept-unread) (current-buffer)))
               (not (minibufferp (window-buffer (selected-window))))
               ;; Nobody reads a thread that finishes while Emacs is in the background.
               (frame-focus-state)
               (eq (t3-shell-env-state (t3-shell-session-env session)) 'connected))
      (setf (alist-get 'unread row) :false)
      (t3-shell-session-call session "thread-organize" '((action . "visit")) #'ignore))))

(defun t3-shell--visit-shown (&rest _)
  "Mark the thread the selected window shows read, on any of its pages."
  (when-let* ((shell (t3-shell--shell-read)))
    (with-current-buffer shell (t3-shell--maybe-visit))))

(add-function :after after-focus-change-function #'t3-shell--visit-shown)

;;;; Input

(defun t3-shell--busy-key-actions ()
  "Return (PRIMARY . ALTERNATE) actions for a plain busy prompt, else nil.
Read this in the owning shell, including when submitting from its viewport.
Requests may arrive in a projection before the thread row shows it as blocked."
  (when (and t3-shell--session
             (eq (t3-shell-session-status t3-shell--session) 'working)
             (t3-shell-session-thread-id t3-shell--session)
             (eq (t3-shell-env-state (t3-shell-session-env t3-shell--session)) 'connected)
             (not (or t3-shell-compose--editing t3-shell-compose--fresh
                      t3-shell-lifecycle--rewind-pending))
             (not (seq-some (lambda (r) (equal (alist-get 'status r) "pending"))
                            (alist-get 'runtimeRequests (t3-shell-session-projection t3-shell--session)))))
    (if (eq t3-shell-busy-key-profile 'agent-shell) '(queue . steer) '(steer . queue))))

(defun t3-shell--key-queues-p (alternate)
  "Whether the submit key (primary, or ALTERNATE) requests explicit queuing."
  (if-let* ((actions (t3-shell--busy-key-actions)))
      (eq 'queue (if alternate (cdr actions) (car actions)))
    alternate))

(defun t3-shell--slash-input-p ()
  "Whether the draft begins with a slash command rather than a plain prompt.
Avoid copying the draft on redisplay."
  (save-excursion
    (goto-char t3-shell--input-start)
    (skip-chars-forward " \t\n\r")
    (eq (char-after) ?/)))

(defvar-local t3-shell--busy-hint nil "Display-only overlay below the prompt.")

(defun t3-shell--prompt-key-hint (actions)
  "What the submit keys do now, for ACTIONS as `t3-shell--update-busy-hint' has it."
  (substitute-command-keys
   (if (consp actions)
       (format "\\<t3-shell-mode-map>\\[t3-shell-return]: %s · \\[t3-shell-alternate-return]: %s" (car actions) (cdr actions))
     "\\<t3-shell-mode-map>\\[t3-shell-return]: resume the stopped turn")))

(defun t3-shell--update-busy-hint ()
  "Show what the submit keys do below a busy prompt, or an empty one that resumes.
It is never in the editable text."
  (if-let* ((actions (if (t3-shell-agent-empty-prompt-resumes-p t3-shell--session) 'resume
                       (t3-shell--busy-key-actions)))
            ((t3-shell--in-input-p))
            ((not (t3-shell--slash-input-p))))
      (progn
        (unless (overlayp t3-shell--busy-hint)
          ;; Advance both ends when text is inserted at the end of the draft.
          (setq t3-shell--busy-hint (make-overlay (point-max) (point-max) nil t t)))
        ;; Key substitution need not run on each character or streamed chunk.
        (unless (eq actions (overlay-get t3-shell--busy-hint 't3-shell-actions))
          (overlay-put t3-shell--busy-hint 't3-shell-actions actions)
          (overlay-put t3-shell--busy-hint 'after-string
                       ;; The space holds the cursor, which redisplay else draws after the hint.
                       (concat
                        (propertize " " 'cursor t)
                        (propertize (concat "\n  " (t3-shell--prompt-key-hint actions)) 'face 't3-shell-dim)))))
    (when (overlayp t3-shell--busy-hint)
      (delete-overlay t3-shell--busy-hint)
      (setq t3-shell--busy-hint nil))))

(defun t3-shell--submit-key (alternate)
  (cond ((and (not alternate) (t3-shell-agent-empty-prompt-resumes-p t3-shell--session)) (t3-shell-resume-turn))
        ((t3-shell--key-queues-p alternate) (t3-shell-queue-input))
        (t (t3-shell-send-input))))

(defun t3-shell-alternate-return ()
  "Use the alternate submit action; see `t3-shell-busy-key-profile'."
  (interactive nil t3-shell-mode)
  (t3-shell--require-shell)
  (if (t3-shell--in-input-p) (t3-shell--submit-key t) (t3-shell-queue-input)))

(defun t3-shell-return ()
  "Send the input, or act on the item at point in the transcript."
  (interactive nil t3-shell-mode)
  (t3-shell--require-shell)
  (cond
   ((t3-shell--in-input-p) (t3-shell--submit-key nil))
   ((get-text-property (point) 't3-shell-action) (t3-shell-ui-press))
   ((or (get-text-property (point) 't3-shell-fold) (get-text-property (point) 't3-shell-fold-body)) (t3-shell-ui-toggle))
   ((get-text-property (point) 't3-shell-link) (t3-shell-markdown-follow-link))
   (t (goto-char (point-max)))))

(defmacro t3-shell--or-settle (buffer composition &rest body)
  "Run BODY, which sends COMPOSITION from BUFFER.
When it cannot even start, give the prompt back and signal why."
  (declare (indent 2))
  `(condition-case err (progn ,@body)
     ((error quit)
      (t3-shell-compose-settle ,buffer ,composition (error-message-string err))
      (signal (car err) (cdr err)))))

(defun t3-shell-send-input (&optional mode)
  "Send the prompt.  While the agent works, steer it (or queue with MODE `queue').
A lone built-in command such as /model runs here instead; while editing a queued
prompt, this saves the edit."
  (interactive nil t3-shell-mode)
  (t3-shell--require-shell)
  (t3-shell-lifecycle-check-rewind)
  (let* ((session t3-shell--session)
         (buffer (current-buffer))
         (raw (string-trim-right (t3-shell--input)))
         (builtin (t3-shell-compose-builtin-at-submit raw session)))
    (unless (or builtin (t3-shell-env-ready-p (t3-shell-session-env session)))
      (user-error "Message not sent. %s" (t3-shell--not-connected (t3-shell-session-env session))))
    ;; Validate the destination before either a launch or a send takes ownership
    ;; of the composition, including its attachments and text properties.
    (let ((bound (t3-shell-session-env-id session))
          (now (t3-shell-env-id (t3-shell-session-env session))))
      (when (and (not builtin) bound now (not (equal bound now)))
        (user-error "This draft belongs to a different T3 server than the one now at %s; message not sent"
                    (t3-shell-env-url (t3-shell-session-env session)))))
    (when (and (not builtin) (t3-shell-workspace-changing-p session))
      (user-error "Still changing checkout; message not sent"))
    (when (and (not builtin) t3-shell--destination-loading (null (t3-shell-session-thread-id session)))
      (when (eq t3-shell--destination-loading 'failed)
        (setq t3-shell--destination-loading t)
        (t3-shell--load-draft-defaults session t))
      (pcase t3-shell--destination-loading
        ('failed (user-error "Could not load models for the new project; message not sent"))
        ('t (user-error "Still loading models for the new project; send again in a moment"))))
    (unless builtin (t3-shell-requests-check-moved session))
    ;; Saving the edit of a queued prompt starts no turn.
    (unless (or builtin t3-shell-compose--editing) (t3-shell-workspace-check-folder session))
    (when-let* ((item (and (not mode) (not builtin) (not t3-shell-compose--editing)
                           (or t3-shell-compose--files (not (string-blank-p raw))) (t3-shell-session-thread-id session)
                           (t3-shell--pending-question session)))
                ((t3-shell-ui-question-closed-p (car (alist-get 'questions item)))))
      (user-error "The question above takes only its options: press the number of one; your text was not sent"))
    ;; The draft has no thread id until launch replies.  Do not consume a
    ;; second composition (or its attachments) and launch a different thread.
    (when (and (null (t3-shell-session-thread-id session))
               (> t3-shell-compose--sending 0))
      (user-error "Thread is starting; your next prompt has not been sent"))
    ;; Do not send a local command as a prompt when its target is unavailable.
    (when (and (not builtin) (not t3-shell-compose--editing) (not t3-shell-compose--files) (t3-shell--slash-input-p))
      (pcase (downcase (string-trim-left raw))
        ("/fork" (user-error "Cannot fork now.  Wait for a completed response and answer pending requests"))
        ("/usage-limits" (user-error "No usage limits reported for this provider"))))
    (unless builtin (t3-shell-compose-check-keys))
    ;; T3 sets no limit to an answer.
    (unless (or builtin (and (not mode) (t3-shell-session-thread-id session) (t3-shell--pending-question session)))
      (t3-shell-compose-check-length))
    ;; Stock: /side where side chats are unavailable is refused, not sent as text.
    (unless t3-shell-compose--editing (t3-shell-lifecycle-check-side-command session raw))
    (cond
     (t3-shell-compose--editing (t3-shell-compose-save-edit))
     ((and (t3-shell-compose-side-question raw) (t3-shell-session-thread-id session))
      (let ((question (t3-shell-compose-side-question raw)))
        (if (string-empty-p question)
            (progn (t3-shell--set-input "") (t3-shell-side-chat))
          (let ((composition (t3-shell-compose-take)))
            (t3-shell--or-settle buffer composition
              (t3-shell-session-call
               session "side-chat-create"
               `((text . ,question) ,@(t3-shell-compose-params composition))
               (lambda (result failure)
                 (t3-shell-compose-settle buffer composition failure)
                 (funcall (t3-shell-lifecycle--open-result session) result failure))))))))
     (builtin (t3-shell--set-input "") (t3-shell-compose-run-builtin builtin))
     (t
      (when (and (string-blank-p raw) (null t3-shell-compose--files)) (user-error "Type a prompt first"))
      (let* ((composition (t3-shell-compose-take))
             (text (plist-get composition :text)))
        ;; Keep the composition's text properties: M-p brings back its references and mentions.
        (unless (string-blank-p text) (ring-insert t3-shell--input-ring (string-trim-right (plist-get composition :string))))
        (t3-shell--emit "input-submitted" session (list :text text))
        (t3-shell--or-settle buffer composition
          (cond
           ((and (t3-shell-session-thread-id session) (not mode) (t3-shell--pending-question session))
            ;; Stock's composer: typed text is your own answer to the pending question,
            ;; and the attachments go with it.
            (let* ((item (t3-shell--pending-question session))
                   (question (car (alist-get 'questions item))))
              (t3-shell--check-answering (alist-get 'requestId item))
              (t3-shell--answer-request session "answer-questions" (alist-get 'requestId item)
                                        `((answers . ((,(intern (alist-get 'id question)) . ,text)))
                                          ,@(t3-shell--answer-files question (plist-get composition :files))
                                          ,@(t3-shell-links--references-params composition))
                                        (lambda (_r failure)
                                          (if failure (message "T3: %s" failure)
                                            (t3-shell--emit "question-response" session))
                                          (t3-shell-compose-settle buffer composition failure)))))
           ((and (t3-shell-session-thread-id session) (not mode) (t3-shell--pending-approvals session))
            (t3-shell--answer-approvals-with session buffer composition))
           (t (t3-shell--dispatch-input session buffer composition mode)))))))))

(defun t3-shell--pending-question (session)
  "SESSION's pending single-question user-input item, or nil."
  (let ((projection (t3-shell-session-projection session)))
    (seq-some (lambda (row)
                (let ((item (alist-get 'item row)))
                  (and (equal (alist-get 'type item) "user_input_request")
                       (= 1 (length (alist-get 'questions item)))
                       (not (t3-shell-truthy (alist-get 'multiSelect (car (alist-get 'questions item)))))
                       (t3-shell-ui--pending-request projection (alist-get 'requestId item))
                       item)))
              (reverse (alist-get 'visibleTurnItems projection)))))

(defun t3-shell--pending-approvals (session)
  "SESSION's pending live approval requests, oldest first."
  (seq-filter (lambda (request) (and (equal (alist-get 'status request) "pending")
                                     (not (member (alist-get 'kind request) '("user_input" "auth_refresh" "dynamic_tool_call")))
                                     (equal (alist-get 'type (alist-get 'responseCapability request)) "live")))
              (alist-get 'runtimeRequests (t3-shell-session-projection session))))

(defun t3-shell--answer-approvals-with (session buffer composition)
  "Stock's composer while a permission is pending.
The text declines the first request as feedback when it takes feedback;
otherwise every pending request is declined and the text goes to the agent as a
redirect."
  (let* ((approvals (t3-shell--pending-approvals session))
         (first (car approvals))
         (text (plist-get composition :text)))
    (if (and (t3-shell-truthy (alist-get 'supportsFeedback (alist-get 'responseCapability first)))
             (not (string-blank-p text)) (null (plist-get composition :files)))
        (t3-shell-session-call session "respond" `((requestId . ,(alist-get 'id first)) (decision . "decline")
                                                   (feedback . ,text))
                               (lambda (_r failure)
                                 (when failure (message "T3: %s" failure))
                                 (t3-shell-compose-settle buffer composition failure)))
      (let ((pending (mapcar (lambda (a) (alist-get 'id a)) approvals)))
        ;; Each decline can finish after the shell closed or the server changed.
        ;; Its success does not mean the redirect itself has been delivered.
        (cl-labels ((fail (reason)
                      (message "T3: %s" reason)
                      (t3-shell-compose-settle buffer composition reason))
                    (next (_result failure)
                      (cond
                       (failure (fail failure))
                       ((not (buffer-live-p buffer)) (fail "The shell closed before the prompt was sent"))
                       (t
                        (condition-case err
                            (progn
                              (t3-shell-session-check-server session)
                              (t3-shell-requests-check-moved session)
                              (if pending
                                  (t3-shell-session-call session "respond" `((requestId . ,(pop pending)) (decision . "decline")) #'next)
                                (with-current-buffer buffer (t3-shell--dispatch-input session buffer composition nil))))
                          (user-error (fail (error-message-string err))))))))
          (next nil nil))))))

(defun t3-shell--confirm-send-model (session buffer composition stored send)
  "Refresh the catalog before replacing STORED for this send of COMPOSITION."
  (let ((fail (lambda (reason)
                (message "T3: %s" reason)
                (t3-shell-compose-settle buffer composition reason))))
    (t3-shell-request
     (t3-shell-session-env session) "launch-options"
     (when-let* ((project (t3-shell-session-project-id session))) `((projectId . ,project)))
     (lambda (options failure)
       (cond
        (failure (funcall fail failure))
        ((not (buffer-live-p buffer)) (funcall fail "The shell closed before the model check"))
        (t
         (with-current-buffer buffer
           (condition-case err
               (if (not (and (eq session t3-shell--session)
                             (equal stored (alist-get 'modelSelection (t3-shell-session-thread session)))))
                   (funcall fail "Thread model changed while checking the catalog; review and retry")
                 (setq t3-shell--launch-options options)
                 (let ((effective (t3-shell-effective-model-selection stored (alist-get 'models options))))
                   (if (equal effective stored) (funcall send)
                     (t3-shell-session-call
                      session "set-model-selection" `((modelSelection . ,(t3-shell--json-selection effective)))
                      (lambda (_result error)
                        (if error (funcall fail error)
                          (condition-case send-error (funcall send)
                            (error (funcall fail (error-message-string send-error))))))))))
             (error (funcall fail (error-message-string err)))))))))))

(defun t3-shell--dispatch-input (session buffer composition mode)
  "Send COMPOSITION to SESSION's thread, or launch it.
MODE is nil, \"steer\" or \"queue\"."
  (when (buffer-live-p buffer) (with-current-buffer buffer (t3-shell--follow-place session)))
  (let ((text (plist-get composition :text))
        (composition (t3-shell-sending-begin session composition)))
        (if (t3-shell-session-thread-id session)
            (let* ((delivery (or mode (and (memq (t3-shell-session-status session) '(working blocked)) "steer")))
                   (fresh (and t3-shell-compose--fresh (t3-shell-compose-fresh-available session)))
                   (stored (alist-get 'modelSelection (t3-shell-session-thread session)))
                   (shown (car (t3-shell--settings session)))
                   (send (lambda ()
                           (t3-shell-session-call
                            session "send" `((text . ,text) ,@(and delivery `((mode . ,delivery)))
                                             ,@(and fresh '((freshContext . t)))
                                             ;; It runs on the branch that is checked out now.
                                             ,@(when-let* ((change (t3-shell-workspace-branch-change session)))
                                                 `((branch . ,(cdr change))))
                                             ,@(t3-shell-compose-params composition))
                            (lambda (result failure)
                              (setq failure (t3-shell-sending-verdict composition failure))
                              (when failure (message "T3: %s" failure))
                              (when-let* ((tokens (alist-get 'compacted result)))
                                (message "T3 compacts the old context first (%s tokens); your prompt follows"
                                         (t3-shell-ui-format-tokens tokens)))
                              ;; Like stock, the arm ends only when the fresh message went through.
                              (when (and fresh (not failure) (buffer-live-p buffer))
                                (with-current-buffer buffer (setq t3-shell-compose--fresh nil) (t3-shell-rerender)))
                              (t3-shell-compose-settle buffer composition failure))))))
              ;; Stock sends the model its composer shows; a stored model the catalog lacks moves first.
              (if (and stored (not (equal stored shown)))
                  (t3-shell--confirm-send-model session buffer composition stored send)
                (funcall send)))
          (if (bound-and-true-p t3-shell-models-chosen) (t3-shell-models-launch session composition)
            (t3-shell--launch session composition)))))

(defun t3-shell-queue-input ()
  "Queue the input to run after the current turn."
  (interactive nil t3-shell-mode)
  (t3-shell--require-thread-id (t3-shell--require-shell))
  (t3-shell-send-input "queue"))

(defun t3-shell-previous-input (n)
  "Replace the input with the Nth previous prompt of this thread.
The unsent draft is kept: \\[t3-shell-next-input] past the newest prompt brings
it back."
  (interactive "p" t3-shell-mode)
  (t3-shell-compose-history-move n (t3-shell--require-shell)))

(defun t3-shell-next-input (n)
  "Replace the input with the Nth next prompt, ending at the unsent draft.
At an empty prompt, take the suggested next prompt shown there."
  (interactive "p" t3-shell-mode)
  (t3-shell--require-shell)
  (unless (and (= n 1) (t3-shell-suggest-accept))
    (t3-shell-previous-input (- n))))

;;;; Launching a draft

(defun t3-shell--launch-params (session composition)
  "Helper params that start SESSION's draft with COMPOSITION as first prompt."
  (let ((draft (t3-shell-session-draft session)))
    `((text . ,(plist-get composition :text))
      ,@(t3-shell-compose-params composition)
      ,@(when-let* ((p (plist-get draft :project-id))) `((projectId . ,p)))
      ,@(when-let* ((m (plist-get draft :model-selection))) `((modelSelection . ,(t3-shell--json-selection m))))
      ,@(when-let* ((r (plist-get draft :runtime-mode))) `((runtimeMode . ,r)))
      ,@(when-let* ((i (plist-get draft :interaction-mode))) `((interactionMode . ,i)))
      ,@(when-let* ((g (plist-get draft :group))) `((group . ,g)))
      ,@(when-let* ((w (t3-shell-lifecycle-draft-strategy session))) `((workspaceStrategy . ,w)))
      ,@(when-let* ((u (plist-get draft :pull-request-url))) `((pullRequestUrl . ,u)))
      ,@(when-let* ((i (plist-get draft :issue))) `((issue . ,i))))))

(defun t3-shell--launch (session composition)
  "Create SESSION's thread from its draft with COMPOSITION as the first prompt."
  (let* ((env (t3-shell-session-env session))
         (buffer (t3-shell-session-buffer session))
         (draft (t3-shell-session-draft session))
         (params (t3-shell--launch-params session composition)))
    (setf (t3-shell-session-failure session) nil)
    (funcall
     (if (plist-get draft :side-parent)
         (lambda (callback) (t3-shell-lifecycle-launch-side-chat session composition callback))
       (lambda (callback) (t3-shell-request env "launch" params callback)))
     (lambda (result failure)
       (when failure (message "T3: %s" failure))
       (t3-shell-compose-settle buffer composition failure)
       (unless failure
         ;; The remote launch stands even if the user closed its local draft
         ;; while waiting.  Keep the thread visible in the list without opening
         ;; a kept detail stream for a view that can no longer close it.
         (if (not (and (memq session t3-shell--sessions)
                       (eq session (t3-shell-buffer-session buffer))))
             (t3-shell-refresh-rows env)
           (setf (t3-shell-session-thread-id session) (alist-get 'threadId result))
           (t3-shell-open-session session (lambda (_s _f) (t3-shell-refresh-rows env)))
           (t3-shell--set-status session 'working nil)
           (when (t3-shell-session-live-p session)
             (with-current-buffer buffer (t3-shell-rerender)))
           (when-let* ((warning (t3-shell-string (alist-get 'warning result))))
             (message "%s  Link it from the thread's Actions" warning))))))))

(defun t3-shell--json-selection (selection)
  "SELECTION with list-valued options turned into a vector for `json-serialize'."
  (let ((copy (copy-alist selection)))
    (when (assq 'options copy) (setf (alist-get 'options copy) (vconcat (alist-get 'options copy))))
    copy))

;;;; Requests

(defconst t3-shell--offer-idle-seconds 2
  "How long Emacs must have been idle before a new request moves point.
A key typed for the prompt must never answer a request.")

(defun t3-shell--selected-viewport ()
  "This shell's viewport when it is selected, or nil."
  (let ((shown (window-buffer (selected-window))))
    (and (not (eq shown (current-buffer))) (eq (t3-shell--shell-read) (current-buffer)) shown)))

(defun t3-shell--offer-request ()
  "Move point to a new request when the user is idle at an empty prompt.
Otherwise leave point alone and name the key that goes there."
  (if (and (not (t3-shell--selected-viewport)) (t3-shell--in-input-p)
           (= t3-shell--input-start (point-max))
           (not (use-region-p)) (zerop (minibuffer-depth))
           (not t3-shell-compose--files) (not t3-shell-compose--fresh)
           (not t3-shell-compose--opening-edit) (not t3-shell-compose--editing)
           (zerop t3-shell-compose--sending)
           (when-let* ((idle (current-idle-time)))
             (>= (float-time idle) t3-shell--offer-idle-seconds)))
      (t3-shell-jump-to-request t)
    (t3-shell--hint-request "Your answer is needed")))

(defun t3-shell--hint-request (text)
  "Say TEXT and the active request key in the shell or its viewport."
  (when (zerop (minibuffer-depth))
    (when-let* ((shown (or (t3-shell--selected-viewport) (and (get-buffer-window nil t) (current-buffer)))))
      (with-current-buffer shown
        (message "%s: %s" text (substitute-command-keys "\\[t3-shell-jump-to-request]"))))))

(defun t3-shell-jump-to-request (&optional quiet)
  "Move point to the latest pending permission or question.
From a compose page, keep the draft and show the request's page.
QUIET skips the message."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (unless (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
    (t3-shell--need-shell))
  (when (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
    (t3-shell-viewport--show-request-page))
  (let ((pos nil) (p (point-min)))
    ;; Visit the start of every run of the property; keep the last pending one.
    (while (and t3-shell-ui--end (< p t3-shell-ui--end))
      (when (get-text-property p 't3-shell-request) (setq pos p))
      (setq p (next-single-property-change p 't3-shell-request nil t3-shell-ui--end)))
    (cond
     (pos (goto-char pos)
          (let ((card-end (next-single-property-change pos 't3-shell-request nil t3-shell-ui--end)))
            (save-restriction
              (narrow-to-region pos card-end)
              (when-let* ((button (text-property-search-forward 't3-shell-action nil (lambda (_ v) v) nil)))
                (goto-char (prop-match-beginning button)))))
          (dolist (window (get-buffer-window-list nil nil t)) (set-window-point window (point))))
     ((not quiet) (user-error "No pending request")))))

(defun t3-shell-respond (request-id decision)
  "Answer approval REQUEST-ID with DECISION."
  (t3-shell-requests-check-key)
  (let ((session t3-shell--session))
    (t3-shell-session-call session "respond" `((requestId . ,request-id) (decision . ,decision))
                           (lambda (_result failure)
                             (if failure (message "T3: %s" failure)
                               (t3-shell--emit "permission-response" session (list :decision decision))
                               (t3-shell--hint-next-request session request-id))))
    (goto-char (point-max))))

(defun t3-shell--hint-next-request (session answered)
  "Name the key to SESSION's next pending request, if ANSWERED was not the last.
Point stays at the prompt: a second quick key must not answer that request."
  (when (and (buffer-live-p (t3-shell-session-buffer session))
             (seq-some (lambda (row)
                         (when-let* ((id (alist-get 'requestId (alist-get 'item row))))
                           (and (not (equal id answered))
                                (t3-shell-ui--pending-request (t3-shell-session-projection session) id))))
                       (alist-get 'visibleTurnItems (t3-shell-session-projection session))))
    (with-current-buffer (t3-shell-session-buffer session)
      (t3-shell--hint-request "Another request needs your answer"))))

(defun t3-shell-view-request (request-id)
  "Show approval REQUEST-ID whole, with the change it asks about.
Return the window that shows it."
  (t3-shell-requests-view t3-shell--session request-id))

(defun t3-shell--question-item (request-id)
  (seq-find (lambda (i) (equal (alist-get 'requestId i) request-id))
            (mapcar (lambda (row) (alist-get 'item row))
                    (alist-get 'visibleTurnItems (t3-shell-session-projection t3-shell--session)))))

(defun t3-shell--answer-files (question files)
  "Params that send FILES with the answer to QUESTION."
  (when-let* ((sent (alist-get 'files (t3-shell-compose-params (list :files files)))))
    `((files . ((,(intern (alist-get 'id question)) . ,sent))))))

(defvar t3-shell-question-override nil
  "When non-nil, the id of the question the user points at, or `none'.
The viewport binds it while it runs a card's command in the shell buffer,
whose point is elsewhere.")

(defun t3-shell--answer-files-question (questions files)
  "The one of QUESTIONS that FILES go with: the one at point, or ask.
As in the web client, a question that takes only its options takes no files."
  (when-let* ((all questions) (questions (and files (seq-remove #'t3-shell-ui-question-closed-p questions))))
    (or (and (null (cdr questions)) (car questions))
        (let ((id (or t3-shell-question-override (get-text-property (point) 't3-shell-question))))
          (seq-find (lambda (question) (equal id (alist-get 'id question))) questions))
        (let ((choices (t3-shell-distinct-choices
                        (mapcar (lambda (question) (cons (alist-get 'question question) question)) questions)
                        (lambda (question) (format "question %d" (1+ (seq-position all question #'eq)))))))
          (or (cdr (assoc (t3-shell-read-choice (format "%s goes with the answer to: " (t3-shell-compose-file-names files)) choices)
                          choices))
              (user-error "Nothing chosen"))))))

;; The helper refuses a second answer too; this comes before you are asked for one.
(defun t3-shell--check-answering (request-id)
  "Signal an error while an answer to REQUEST-ID is on its way to T3."
  (when (member request-id (t3-shell-session-answering t3-shell--session))
    (user-error "Your last choice for this question is still on its way to T3")))

(defun t3-shell--answer-request (session method request-id params callback)
  "Call METHOD of SESSION for question REQUEST-ID with PARAMS, then CALLBACK.
Until T3 replies, `t3-shell--check-answering' refuses another answer to it."
  (let ((settle (lambda ()
                  (setf (t3-shell-session-answering session)
                        (remove request-id (t3-shell-session-answering session))))))
    (push request-id (t3-shell-session-answering session))
    (condition-case err
        (t3-shell-session-call session method `((requestId . ,request-id) ,@params)
                               (lambda (result failure) (funcall settle) (funcall callback result failure)))
      ((error quit) (funcall settle) (signal (car err) (cdr err))))))

(defun t3-shell--send-answers (request-id answers &optional files question)
  "Send ANSWERS to REQUEST-ID, and the staged FILES with the one to QUESTION.
Until T3 has them, the files are in no draft: another send cannot take them."
  (let* ((session t3-shell--session)
         (composition (and files question (t3-shell-compose-take-files session files)))
         (settle (lambda (failure) (when composition (t3-shell-compose-settle-files session composition failure)))))
    (condition-case err
        (t3-shell--answer-request session "answer-questions" request-id
                                  `((answers . ,answers) ,@(and composition (t3-shell--answer-files question files)))
                                  (lambda (_result failure)
                                    (funcall settle failure)
                                    (if failure (message "T3: %s" failure)
                                      (setf (t3-shell-session-picks session)
                                            (assoc-delete-all request-id (copy-sequence (t3-shell-session-picks session))))
                                      (t3-shell--emit "question-response" session)
                                      (t3-shell--hint-next-request session request-id))))
      ((error quit)
       (unless (plist-get composition :settled) (funcall settle (error-message-string err)))
       (signal (car err) (cdr err))))
    (goto-char (point-max))))

(defun t3-shell-answer-digit (request-id n)
  "Answer a single-choice question REQUEST-ID with option N."
  (t3-shell--check-answering request-id)
  (let* ((question (car (alist-get 'questions (t3-shell--question-item request-id))))
         (option (nth (1- n) (alist-get 'options question))))
    (unless option (user-error "No option %d" n))
    (t3-shell--send-answers request-id
                            `((,(intern (alist-get 'id question)) . ,(or (alist-get 'value option) (alist-get 'label option))))
                            (t3-shell-compose-draft-files t3-shell--session)
                            (unless (t3-shell-ui-question-closed-p question) question))))

(defun t3-shell-pick-answer (request-id question-id n)
  "Choose option N of QUESTION-ID on the card of REQUEST-ID, to send later.
Choosing again undoes it where several answers are allowed.  With one answer
given, point goes on to the next open question, or to the Answer button."
  (t3-shell--check-answering request-id)
  (let* ((session t3-shell--session)
         (questions (append (alist-get 'questions (t3-shell--question-item request-id)) nil))
         (question (seq-find (lambda (q) (equal question-id (alist-get 'id q))) questions))
         (label (alist-get 'label (nth (1- n) (append (alist-get 'options question) nil))))
         (picks (cdr (assoc request-id (t3-shell-session-picks session))))
         (old (cdr (assoc question-id picks)))
         (multiple (t3-shell-truthy (alist-get 'multiSelect question))))
    (unless label (user-error "No option %d" n))
    ;; A new list each time: renderers compare it with the one they drew.
    (setq picks (cons (cons question-id (cond ((not multiple) (list label))
                                              ((member label old) (remove label old))
                                              (t (append old (list label)))))
                      (assoc-delete-all question-id (copy-sequence picks))))
    (setf (t3-shell-session-picks session)
          (cons (cons request-id picks)
                (assoc-delete-all request-id (copy-sequence (t3-shell-session-picks session)))))
    (t3-shell--emit "answers-picked" session)
    (unless multiple
      (t3-shell--goto-question
       request-id (alist-get 'id (seq-find (lambda (q) (not (cdr (assoc (alist-get 'id q) picks)))) questions))))))

(defun t3-shell--goto-question (request-id question-id)
  "Move from the card of REQUEST-ID at point to its question QUESTION-ID.
Without QUESTION-ID or its options, go to the Answer button.  This acts on the
selected window: the card may be on a viewport page."
  (with-current-buffer (window-buffer)
    (when (equal request-id (get-text-property (point) 't3-shell-request))
      (let* ((from (previous-single-property-change (1+ (point)) 't3-shell-request nil (point-min)))
             (to (next-single-property-change (point) 't3-shell-request nil (point-max)))
             (find (lambda (property value)
                     (let ((pos from))
                       (while (and (< pos to)
                                   (not (and (get-text-property pos 't3-shell-action)
                                             (equal value (get-text-property pos property)))))
                         (setq pos (next-property-change pos nil to)))
                       (and (< pos to) pos)))))
        (when-let* ((pos (or (and question-id (funcall find 't3-shell-question question-id))
                             (funcall find 't3-shell-request-answer t))))
          (goto-char pos)
          (set-window-point (selected-window) pos))))))

(defun t3-shell--read-answers (question)
  "Read an answer to QUESTION: one of its options, or your own where it may be.
Return nil for nothing.  Where it takes several, read them one at a time, since
a label may hold a comma, and return the list of them, or `none'."
  (let* ((prompt (concat (alist-get 'question question) (if (eq :false (alist-get 'required question)) " (optional, RET skips)" "")))
         (labels (mapcar (lambda (o) (alist-get 'label o)) (alist-get 'options question)))
         (closed (t3-shell-ui-question-closed-p question))
         (draft (t3-shell-string (alist-get 'initialAnswer question)))
         (read (lambda (prompt labels &optional default)
                 (let ((answer (completing-read prompt labels nil closed nil nil default)))
                   (and (not (string-blank-p answer)) answer)))))
    (cond
     ((null labels) (let ((text (read-string (concat prompt ": ") draft))) (and (not (string-blank-p text)) text)))
     ((not (t3-shell-truthy (alist-get 'multiSelect question))) (funcall read (concat prompt ": ") labels))
     (t
      (let* ((none "[None of these]")
             (first (funcall read (concat prompt " (one at a time): ")
                             (if (t3-shell-truthy (alist-get 'required question)) labels (append labels (list none))))))
        (cond
         ((null first) nil)
         ((equal first none) 'none)
         (t
          (let ((done "[Done]") (answers (list first)) answer)
            (while (not (equal answer done))
              (when answer (push answer answers))
              (setq answer (or (funcall read (format "%s (%s; RET when done): " prompt (string-join (reverse answers) ", "))
                                        (cons done (seq-difference labels answers)) done)
                               done)))
            (delete-dups (nreverse answers))))))))))

(defun t3-shell--read-question (question picked)
  "The answer to send for QUESTION, or `skip' to send none.
PICKED are the labels chosen on its card; without any, read the answer.
As stock's resolvePendingUserInputAnswer has it, an optional question may stay
open and one that takes several may get none.  Unlike there, none of several is
an answer you choose: a stray RET must not give it."
  (let* ((options (alist-get 'options question))
         (optional (eq :false (alist-get 'required question)))
         (least (or (alist-get 'minSelections question) 1))
         (value (lambda (label)
                  (or (alist-get 'value (seq-find (lambda (o) (equal (alist-get 'label o) label)) options)) label)))
         (multiple (and options (t3-shell-truthy (alist-get 'multiSelect question))))
         (answer (or picked (t3-shell--read-answers question))))
    (cond
     ((eq answer 'none) [])
     ((and answer multiple)
      (when (< (length answer) least) (user-error "Choose at least %d for: %s" least (alist-get 'question question)))
      (vconcat (mapcar value answer)))
     (answer (funcall value (if (consp answer) (car answer) answer)))
     ((and (null options) (or optional (alist-get 'initialAnswer question))) "")
     (optional (if multiple [] 'skip))
     (t (user-error "Nothing chosen; the question is still open")))))

(defun t3-shell-answer (request-id)
  "Send the answers to REQUEST-ID's questions.
Read those not chosen on its card in the minibuffer.  Staged attachments go
with the answer to the question at point."
  (t3-shell--check-answering request-id)
  (let* ((questions (alist-get 'questions (t3-shell--question-item request-id)))
         (files (t3-shell-compose-draft-files t3-shell--session))
         (target (t3-shell--answer-files-question questions files))
         (picks (cdr (assoc request-id (t3-shell-session-picks t3-shell--session))))
         (answers
          (seq-remove (lambda (answer) (eq 'skip (cdr answer)))
                      (mapcar (lambda (question)
                                (cons (intern (alist-get 'id question))
                                      (t3-shell--read-question question (cdr (assoc (alist-get 'id question) picks)))))
                              questions))))
    (when (and target (not (assq (intern (alist-get 'id target)) answers)))
      (push (cons (intern (alist-get 'id target)) "") answers))
    (when (and target (seq-difference files (t3-shell-compose-draft-files t3-shell--session) #'eq))
      (user-error "The attachments changed meanwhile; nothing was sent"))
    (t3-shell--send-answers request-id answers files target)))

(defvar t3-shell--html-render-dirs nil
  "Temporary directories created for downloaded html_render pages.")

(defun t3-shell--cleanup-html-renders (&optional keep)
  "Delete old temporary HTML render directories beyond KEEP newest entries."
  (let ((limit (or keep 0)))
    (while (> (length t3-shell--html-render-dirs) limit)
      (let* ((last-cell (last t3-shell--html-render-dirs))
             (dir (car last-cell)))
        (setq t3-shell--html-render-dirs (butlast t3-shell--html-render-dirs))
        (when (and dir (file-directory-p dir))
          (ignore-errors (delete-directory dir t)))))))

(add-hook 'kill-emacs-hook #'t3-shell--cleanup-html-renders)

(defun t3-shell-open-html-render (source-item-id)
  "Download the html_render page of item SOURCE-ITEM-ID and open the local copy.
A local file keeps the agent's page off the T3 server's origin (stock frames it
in a sandbox)."
  (let ((session t3-shell--session)
        (directory (make-temp-file "t3-shell-page-" t)))
    (t3-shell-session-call session "download-html-render"
                           `((sourceItemId . ,source-item-id) (directory . ,directory))
                           (lambda (result failure)
                             (let ((path (alist-get 'path result)))
                               (if (or failure (not path))
                                   (progn
                                     (ignore-errors (delete-directory directory t))
                                     (when failure (message "T3: %s" failure)))
                                 (push directory t3-shell--html-render-dirs)
                                 (t3-shell--cleanup-html-renders 8)
                                 (run-at-time 0 nil #'browse-url-of-file path)))))))

(defun t3-shell-open-child-thread (thread-id)
  "Open subagent THREAD-ID of this shell's thread in its own shell."
  (t3-shell-open-thread (t3-shell-session-env t3-shell--session) thread-id t))

(defun t3-shell-dismiss-question (request-id)
  "Dismiss question REQUEST-ID."
  (t3-shell--check-answering request-id)
  (t3-shell--answer-request t3-shell--session "dismiss-question" request-id nil
                            (lambda (_result failure) (when failure (message "T3: %s" failure)))))

;;;; Interrupt, history, queue

(defun t3-shell--permission-at-point-p ()
  "Non-nil on a permission card, never in editable prompt text."
  (and (not (and t3-shell--input-start (t3-shell--in-input-p)))
       (memq (get-text-property (point) 't3-shell-request-kind) '(permission child-permission))))

(defun t3-shell-interrupt ()
  "Stop the running turn, or reject the permission at point."
  (interactive nil t3-shell-mode)
  (let ((session (t3-shell--require-shell)))
    (cond
     ((t3-shell--permission-at-point-p) (t3-shell-request-decline))
     ((not (memq (t3-shell-session-status session) '(working blocked background)))
      (user-error "Nothing is running"))
     ((or (not t3-shell-confirm-interrupt) (y-or-n-p "Stop the running turn? "))
      (t3-shell-session-call session "stop" nil
                             (lambda (_r failure) (message (if failure (concat "T3: " failure) "Stopping…"))))))))

(defun t3-shell-force-stop (run-id)
  "Kill the agent's processes for RUN-ID, which did not answer a stop."
  (let ((session (t3-shell--require-shell)))
    (when (yes-or-no-p "Kill the agent's processes? ")
      (t3-shell-session-call session "force-stop" `((runId . ,run-id))
                             (lambda (result failure)
                               (message "T3: %s"
                                        (or failure
                                            (pcase (alist-get 'outcome result)
                                              ("releasing" "stopping the agent; this may take a moment")
                                              ("shared" "ended this turn; the agent also works for other threads and still runs")
                                              (_ "the agent was stopped")))))))))

(defun t3-shell-load-earlier ()
  "Load the previous page of this thread's history."
  (interactive nil t3-shell-mode)
  (t3-shell-session-call (t3-shell--require-shell) "history" nil
                         (lambda (_r failure) (when failure (message "T3: %s" failure)))))

(defun t3-shell-queue-action (action run-id)
  "Apply ACTION (promote, cancel, start, resume) to queued RUN-ID."
  (t3-shell-lifecycle-check-rewind)
  (when (member action '("start" "resume")) (t3-shell-workspace-check-folder t3-shell--session))
  (let* ((session t3-shell--session)
         (method (pcase action ("promote" "promote-queued-prompt") ("cancel" "cancel-queued-prompt")
                        ("start" "start-queued-prompt") ("resume" "resume-queue"))))
    (if (equal action "promote")
        (t3-shell-session-call session "queued-prompts" '((forPromotion . t))
                               (lambda (result failure)
                                 (if failure (message "T3: %s" failure)
                                   (let ((entry (seq-find (lambda (e) (equal (alist-get 'runId e) run-id)) result)))
                                     (if (not entry) (message "T3: that prompt cannot steer now")
                                       (t3-shell-session-call session method `((runId . ,run-id) (targetRunId . ,(alist-get 'targetRunId entry)))))))))
      (t3-shell-session-call session method (and run-id `((runId . ,run-id)))))))

;;;; Pickers

(defun t3-shell--destination-p (session env project-id)
  "Non-nil while SESSION still goes to PROJECT-ID on ENV.
A reply requested for an earlier destination of a draft fails this."
  (and (eq env (t3-shell-session-env session))
       (equal project-id (t3-shell-session-project-id session))))

(defun t3-shell--options (callback &optional background)
  "Fetch launch options for this session's project; call CALLBACK with them.
CALLBACK asks the user something, unless BACKGROUND is non-nil: when the
answer comes after the user went elsewhere, only say that it is there."
  (let* ((session t3-shell--session) (buffer (current-buffer))
         (shown (t3-shell-shown))
         (command this-command)
         (env (t3-shell-session-env session))
         (project (t3-shell-session-project-id session))
         (changes t3-shell--options-changes))
    (if (and t3-shell--launch-options (or background (not t3-shell--options-stale)))
        (funcall callback t3-shell--launch-options)
      (t3-shell-request env "launch-options" (and project `((projectId . ,project)))
                        (lambda (result failure)
                          ;; A shell closed while the request was in flight has nothing to update.
                          (cond (failure (message "T3: %s" failure))
                                ((not (buffer-live-p buffer)))
                                ;; The draft moved meanwhile: these are another project's models.
                                ((not (t3-shell--destination-p session env project))
                                 ;; Not from this handler: CALLBACK may read from the minibuffer.
                                 (t3-shell--continue-later (lambda ()
                                                             (when (buffer-live-p buffer)
                                                               (with-current-buffer buffer (t3-shell--options callback background))))))
                                (t
                                 (with-current-buffer buffer
                                   (setq t3-shell--launch-options result
                                         ;; They can change while the answer is on its way.
                                         t3-shell--options-stale (/= changes t3-shell--options-changes))
                                   (t3-shell--continue-later #'t3-shell--options-ready buffer callback result
                                                             (unless background (list shown command)))))))))))

(defun t3-shell--options-ready (buffer callback result origin)
  "Call CALLBACK in BUFFER with the launch options RESULT.
When CALLBACK asks the user something, ORIGIN is (SHOWN COMMAND), with
SHOWN from `t3-shell-shown'."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (cond ((or (null origin) (equal (car origin) (t3-shell-shown)))
             (condition-case failure (funcall callback result)
               ;; A timer would print this as its own error.
               (user-error (message "%s" (error-message-string failure)))))
            (t (message "T3's model list is here: %s"
                        (if (and (cadr origin) (symbolp (cadr origin)))
                            (substitute-command-keys (format "\\[%s]" (cadr origin)))
                          "choose again")))))))

(defmacro t3-shell--in-session-shell (&rest body)
  "Run BODY in the shell buffer of the thread or draft here.
The model, mode and access pickers use it: a viewport shows a thread whose
session and launch options live in its shell."
  (declare (indent 0))
  `(let ((shell (t3-shell-session-buffer (t3-shell-current-session))))
     (unless (buffer-live-p shell) (user-error "This thread's shell is closed"))
     (with-current-buffer shell ,@body)))

(defun t3-shell--apply-setting (key value method params)
  "Store draft KEY as VALUE, or send METHOD with PARAMS for a live thread."
  (let ((session t3-shell--session))
    (if (t3-shell-session-thread-id session)
        (t3-shell-session-call session method params
                               (lambda (_r failure) (when failure (message "T3: %s" failure))))
      (setf (t3-shell-session-draft session) (plist-put (t3-shell-session-draft session) key value))
      (when (eq key :model-selection)
        ;; It is the user's own from now on.
        (setf (t3-shell-session-draft session) (plist-put (t3-shell-session-draft session) :suggested-model nil))
        (t3-shell-rerender))
      ;; The shell's header and its viewport's both show the setting.
      (t3-shell--refresh-headers))))

(defun t3-shell--read-choice (prompt choices default)
  "Read a label of CHOICES with PROMPT and return its value.
CHOICES is an alist (LABEL . VALUE).  DEFAULT, a value or nil, is offered
through its label."
  (let ((label (car (rassoc default choices))))
    (cdr (assoc (t3-shell-read-choice (format-prompt prompt label) choices nil label) choices))))

(defun t3-shell--models-changed (env)
  "Make the next model picker of each shell on ENV ask T3 again.
Until then the header keeps the names it knows."
  (dolist (session t3-shell--sessions)
    (when (and (eq env (t3-shell-session-env session)) (t3-shell-session-live-p session))
      (with-current-buffer (t3-shell-session-buffer session)
        (setq t3-shell--options-stale t)
        (cl-incf t3-shell--options-changes)))))

(add-hook 't3-shell-client-event-functions
          (defun t3-shell--on-settings-changed (env frame)
            "Follow the model settings of ENV when FRAME says that they changed."
            (when (equal (alist-get 'event frame) "settings-changed") (t3-shell--models-changed env))))

(defun t3-shell-model= (a b)
  "Non-nil when A and B name the same model of the same provider."
  (and (consp a) (consp b) (equal (alist-get 'model a) (alist-get 'model b)) (equal (alist-get 'instanceId a) (alist-get 'instanceId b))))

(defun t3-shell-read-model (prompt models current &optional extra)
  "Read one of MODELS with PROMPT and return it, as T3's own picker lists them.
MODELS have a `label'.  Favorites come first, marked with a star.  Hidden models
stay out until asked for, except CURRENT, the default.  EXTRA, an alist (LABEL .
VALUE), comes before the models; a VALUE equal to CURRENT is the default."
  (let* ((models (seq-sort-by (lambda (m) (or (alist-get 'rank m) 0)) #'< (append models nil)))
         (hidden (seq-filter (lambda (m) (and (t3-shell-truthy (alist-get 'hidden m)) (not (t3-shell-model= m current)))) models))
         (more "Show hidden models…")
         (read (lambda (models last)
                 (let* ((choices (append extra (mapcar (lambda (m) (cons (alist-get 'label m) m)) models) last))
                        (default (car (seq-find (lambda (choice)
                                                  (or (equal (cdr choice) current) (t3-shell-model= (cdr choice) current)))
                                                choices))))
                   (cdr (assoc (t3-shell-read-choice
                                (format-prompt prompt default)
                                (t3-shell--completion-table
                                 choices 't3-shell-model
                                 (lambda (label)
                                   (let ((model (cdr (assoc label choices))))
                                     (when (and (consp model) (t3-shell-truthy (alist-get 'favorite model))) "  ★"))))
                                nil default)
                               choices)))))
         (choice (funcall read (seq-difference models hidden #'eq) (and hidden (list (cons more 'hidden))))))
    (if (eq choice 'hidden) (funcall read models nil) choice)))

(defun t3-shell-toggle-favorite-model ()
  "Make a model a favorite of this server, or no longer one.
The current model is the default.  T3's model pickers list favorites first."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell--in-session-shell
    (t3-shell--options
     (lambda (options)
       (let* ((session t3-shell--session)
              (env (t3-shell-session-check-server session))
              (model (t3-shell-read-model "Add or remove favorite model" (alist-get 'models options)
                                          (car (t3-shell--settings session))))
              (favorite (not (t3-shell-truthy (alist-get 'favorite model)))))
         ;; During the question another server can take its place, or the draft move to one.
         (unless (eq env (t3-shell-session-check-server session))
           (user-error "This draft moved to another server; its favorites did not change"))
         (t3-shell-request
          env "model-favorite" `((instanceId . ,(alist-get 'instanceId model)) (model . ,(alist-get 'model model))
                                 (favorite . ,(if favorite t :false)))
          (lambda (_result failure)
            (if failure (message "T3: %s" failure)
              (t3-shell--models-changed env)
              (message "%s is %s a favorite" (alist-get 'label model) (if favorite "now" "no longer"))))))))))

(defun t3-shell-set-model ()
  "Choose this thread's model."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell--in-session-shell
    (t3-shell--options
     (lambda (options)
       (let* ((models (alist-get 'models options))
              (current (car (t3-shell--settings t3-shell--session)))
              (model (t3-shell-read-model "Model" models current))
              ;; As stock's picker: choosing the model shown keeps its effort and other options.
              (selection (if (t3-shell-model= model current) current
                           `((instanceId . ,(alist-get 'instanceId model)) (model . ,(alist-get 'model model))))))
         (t3-shell--apply-setting :model-selection selection "set-model-selection"
                                  `((modelSelection . ,(t3-shell--json-selection selection)))))))))

(defun t3-shell--descriptors (options)
  (pcase-let* ((`(,selection ,_ ,_) (t3-shell--settings t3-shell--session))
               (model (seq-find (lambda (m) (and (equal (alist-get 'model m) (alist-get 'model selection))
                                                 (equal (alist-get 'instanceId m) (alist-get 'instanceId selection))))
                                (alist-get 'models options))))
    (cons selection (alist-get 'optionDescriptors (alist-get 'capabilities model)))))

(defun t3-shell--option-choices (descriptor selection)
  "DESCRIPTOR's choices a picker offers for SELECTION, as stock's composer.
Prompt-injected values such as Ultrathink are typed in the prompt, and the
Plan agent stays hidden unless SELECTION already uses it."
  (let* ((id (alist-get 'id descriptor))
         (injected (append (alist-get 'promptInjectedValues descriptor) nil))
         (current (alist-get 'value (seq-find (lambda (o) (equal (alist-get 'id o) id))
                                              (append (alist-get 'options selection) nil)))))
    (seq-remove (lambda (choice)
                  (let ((value (alist-get 'id choice)))
                    (or (member value injected)
                        (and (equal id "agent") (equal value "plan") (not (equal current "plan"))))))
                (append (alist-get 'options descriptor) nil))))

(defun t3-shell--choose-option (descriptor selection)
  (let* ((id (alist-get 'id descriptor))
         (value (if (equal (alist-get 'type descriptor) "boolean")
                    (if (y-or-n-p (format "%s? " (alist-get 'label descriptor))) t :false)
                  (t3-shell--read-choice
                   (alist-get 'label descriptor)
                   (mapcar (lambda (o) (cons (alist-get 'label o) (alist-get 'id o)))
                           (t3-shell--option-choices descriptor selection))
                   (or (t3-shell--option-value selection id) (alist-get 'currentValue descriptor)
                       (alist-get 'id (seq-find (lambda (o) (t3-shell-truthy (alist-get 'isDefault o)))
                                                (append (alist-get 'options descriptor) nil)))))))
         (others (seq-remove (lambda (o) (equal (alist-get 'id o) id)) (append (alist-get 'options selection) nil)))
         (new (append (seq-remove (lambda (cell) (eq (car cell) 'options)) selection)
                      `((options . ,(vconcat others (list `((id . ,id) (value . ,value)))))))))
    (t3-shell--apply-setting :model-selection new "set-model-selection" `((modelSelection . ,(t3-shell--json-selection new))))))

(defun t3-shell-set-effort ()
  "Choose the model's reasoning effort."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell--in-session-shell
    (t3-shell--options
     (lambda (options)
       (pcase-let ((`(,selection . ,descriptors) (t3-shell--descriptors options)))
         (let ((descriptor (seq-find #'t3-shell--reasoning-descriptor-p descriptors)))
           (unless descriptor (user-error "This model has no reasoning setting"))
           (t3-shell--choose-option descriptor selection)))))))

(defun t3-shell-set-option ()
  "Set any other option the model offers."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell--in-session-shell
    (t3-shell--options
     (lambda (options)
       (pcase-let ((`(,selection . ,descriptors) (t3-shell--descriptors options)))
         (unless descriptors (user-error "This model has no options"))
         (let* ((choices (mapcar (lambda (d) (cons (alist-get 'label d) d)) descriptors))
                (descriptor (cdr (assoc (t3-shell-read-choice "Option: " choices) choices))))
           (t3-shell--choose-option descriptor selection)))))))

(defun t3-shell-set-interaction-mode (mode)
  "Set the interaction MODE (default or plan).
Interactively, the mode not in use is the default."
  (interactive
   (let ((other (if (equal (nth 2 (t3-shell--settings (t3-shell-current-session))) "plan") "default" "plan")))
     (list (completing-read (format-prompt "Interaction mode" other) '("default" "plan") nil t nil nil other)))
   t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell--in-session-shell
    (t3-shell--apply-setting :interaction-mode mode "set-interaction-mode" `((interactionMode . ,mode)))))

(defun t3-shell-cycle-interaction-mode ()
  "Switch between default and plan mode."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell-set-interaction-mode
   (if (equal (nth 2 (t3-shell--settings (t3-shell-current-session))) "plan") "default" "plan")))

(defun t3-shell-open-attachment (id)
  "Open sent attachment ID in a browser, through a download link T3 mints for it."
  (let ((session (or t3-shell--session (t3-shell--need-shell))))
    (t3-shell-request (t3-shell-session-check-server session) "attachment-url" `((attachmentId . ,id))
                      (lambda (result failure)
                        (if failure (message "T3: %s" failure)
                          (when-let* ((url (alist-get 'url result))) (browse-url url)))))))

(defun t3-shell-reveal-message (buffer id)
  "Make shell BUFFER show message or item ID.
It is shown whole, even when its tool visibility hides it. A quote or search
jump calls this before it looks for the row, as stock reveals a cited message."
  (with-current-buffer buffer
    (let* ((projection (and t3-shell--session (t3-shell-session-projection t3-shell--session)))
           (row (seq-find (lambda (row)
                            (let ((item (alist-get 'item row)))
                              (member id (list (alist-get 'id item) (alist-get 'messageId item)
                                               (alist-get 'sourceItemId row)))))
                          (alist-get 'visibleTurnItems projection))))
      (if (eq t3-shell-ui-tool-visibility 'show-all)
          (when-let* ((run (alist-get 'runId (alist-get 'item row)))
                      (key (concat "t:" run))
                      ((t3-shell-ui--fold-pos key))
                      ((t3-shell-ui--folded-p key t)))
            (puthash key 'open t3-shell-ui--folds)
            (t3-shell-rerender))
        (unless (equal t3-shell-ui-revealed-message id)
          (setq t3-shell-ui-revealed-message id)
          (t3-shell-rerender)))
      (when-let* ((item (alist-get 'id (alist-get 'item row))) ((t3-shell-ui-open-long item)))
        (t3-shell-rerender)))))

(defconst t3-shell--tool-visibility-choices
  '(("Show all" . show-all) ("Hide successful" . hide-successful) ("Hide all" . hide-all) ("Zen" . zen)))

(defun t3-shell-set-tool-visibility (mode)
  "Show tool calls in this shell per MODE.
MODE is all, failures only, none, or Zen (final answers)."
  (interactive (progn (t3-shell--require-shell)
                      (list (t3-shell--read-choice "Tool calls in chat" t3-shell--tool-visibility-choices
                                                   t3-shell-ui-tool-visibility)))
               t3-shell-mode)
  (setq t3-shell-ui-tool-visibility mode)
  (t3-shell-rerender)
  (message "Tool calls: %s" (car (rassq mode t3-shell--tool-visibility-choices))))

(defun t3-shell-set-runtime-mode (mode)
  "Set permissions for this thread or draft to MODE.
Interactively, the mode in use is the default."
  (interactive
   (list (car (rassoc (t3-shell--read-choice
                       "Permissions"
                       (mapcar (lambda (entry) (cons (cdr entry) (cdr entry))) t3-shell--runtime-mode-labels)
                       (cdr (assoc (nth 1 (t3-shell--settings (t3-shell-current-session)))
                                   t3-shell--runtime-mode-labels)))
                      t3-shell--runtime-mode-labels)))
   t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (t3-shell--in-session-shell
    (t3-shell--apply-setting :runtime-mode mode "set-runtime-mode" `((runtimeMode . ,mode)))))

;;;; Links

(defcustom t3-shell-remote-file-name-function nil
  "Optional function mapping a remote transcript file link to an Emacs file.
Called with ENV, the thread's WORKSPACE directory (possibly nil), and PATH
decoded once, relative to WORKSPACE and without any parent components.
Return an absolute Emacs file name (such as a TRAMP name or a file in an
explicitly shared checkout) or nil if no mapping exists.  The function
chooses the trusted checkout; do not URL-decode PATH again.
Without a mapping, remote file links offer Copy location instead of opening a
same-named local file."
  :type '(choice (const :tag "No remote file mapping" nil) function)
  :group 't3-shell)

(defvar t3-shell--file-link-source-thread nil
  "Source row under the viewport point while its shell dispatches a link.")

(defun t3-shell--link-context (env owner-id source &optional own-session)
  "(WORKSPACE LOCAL-DIR) for links in SOURCE's text on ENV.
OWNER-ID identifies the environment that supplied the text.  OWN-SESSION,
if given, is the source thread's shell, never merely the displaying shell.
LOCAL-DIR is set only when ENV runs on this host."
  (let* ((same-host (and (t3-shell-string owner-id) (not (t3-shell-env-handshake-in-flight env))
                         (equal owner-id (t3-shell-env-id env))))
         (session (or own-session (and same-host source (t3-shell-find-session env source))))
         (thread (and same-host (or (and session (equal owner-id (t3-shell-session-env-id session))
                                         (t3-shell-session-thread session))
                                    (t3-shell-row env source))))
         (project (and thread (t3-shell-project env (alist-get 'projectId thread))))
         (workspace (or (t3-shell-string (alist-get 'worktreePath thread))
                        (t3-shell-string (alist-get 'workspaceRoot project)))))
    ;; A shell owns its local default-directory even without a cached project.
    ;; Readers and inherited rows must not borrow the viewing buffer's directory.
    (list workspace (and same-host (t3-shell-env-local-p env)
                         (if own-session (t3-shell--directory own-session) workspace)))))

(defun t3-shell--follow-source-link (dest env owner-id source &optional own-session)
  "Open DEST for SOURCE on ENV, or offer to copy its location.
OWNER-ID identifies the environment that supplied the text.  OWN-SESSION,
if given, is the source thread's shell, never merely the displaying shell."
  (pcase-let ((`(,workspace ,local-dir) (t3-shell--link-context env owner-id source own-session)))
    (if local-dir
        (t3-shell-markdown-open-destination dest local-dir)
      (t3-shell-file-follow-remote dest env owner-id source workspace own-session current-prefix-arg))))

(defun t3-shell--follow-link (dest)
  (let* ((session t3-shell--session)
         (id (t3-shell-session-thread-id session))
         (source (or t3-shell--file-link-source-thread
                     (t3-shell-get (get-text-property (point) 't3-shell-row) 'sourceThreadId)
                     id)))
    (t3-shell--follow-source-link dest (t3-shell-session-env session) (t3-shell-session-env-id session)
                                source (and (equal id source) session))))

(defun t3-shell--figure-session ()
  "The session whose transcript the current shell or viewport shows, or nil."
  (or (and (derived-mode-p 't3-shell-viewport-view-mode) (bound-and-true-p t3-shell-viewport--session))
      t3-shell--session))

(defun t3-shell--figure-image-source (dest)
  "(KEY . FETCHER) for a Markdown image at DEST in this transcript.
See `t3-shell-figures-image-source-function'."
  (when-let* ((session (t3-shell--figure-session))
              (env (t3-shell-session-env session))
              (owner-id (t3-shell-session-env-id session))
              (source (or t3-shell-figures--source-thread (t3-shell-session-thread-id session))))
    (let* ((own (and (equal source (t3-shell-session-thread-id session)) session))
           (shell (t3-shell-session-buffer session))
           (directory (if (buffer-live-p shell) (buffer-local-value 'default-directory shell) default-directory)))
      (cons (list 'file owner-id source dest)
            (lambda (callback)
              ;; Deferred jobs can run in an unrelated buffer.
              (pcase-let* ((default-directory directory)
                           (`(,workspace ,local-dir) (t3-shell--link-context env owner-id source own)))
                (if local-dir
                    (let ((path (car (t3-shell-markdown-file-position dest))))
                      (funcall callback (and path (list :file (expand-file-name path local-dir)))))
                  (t3-shell-file-image-location dest env owner-id source workspace own callback))))))))

(defun t3-shell--figure-attachment-source (id)
  "(KEY . FETCHER) for sent attachment ID in this transcript.
See `t3-shell-figures-attachment-source-function'."
  (when-let* ((session (t3-shell--figure-session))
              (env (t3-shell-session-env session))
              (owner-id (t3-shell-session-env-id session))
              ((or (consp id) (t3-shell-string id))))
    (cons (list 'attachment owner-id id)
          (lambda (callback)
            (if (not (t3-shell-file--same-host-p env owner-id))
                (funcall callback nil)
              (t3-shell-request
               env (if (consp id) "tool-image-url" "attachment-url")
               (if (consp id) (cl-mapcar #'cons '(threadId itemId index) id) `((attachmentId . ,id)))
               (lambda (result failure)
                 (let ((url (and (not failure) (t3-shell-file--same-host-p env owner-id)
                                 (t3-shell-string (alist-get 'url result)))))
                   (funcall callback (and (t3-shell-file--valid-asset-url-p env url) (list :url url)))))))))))

(setq t3-shell-figures-image-source-function #'t3-shell--figure-image-source
      t3-shell-figures-attachment-source-function #'t3-shell--figure-attachment-source)

;;;; Entry points

(defun t3-shell--recent-rows (env project-id)
  (let (rows)
    (maphash (lambda (_id row)
               (when (and (or (null project-id) (equal (alist-get 'projectId row) project-id))
                          (not (equal (alist-get 'location row) "archive")))
                 (push row rows)))
             (t3-shell-rows env))
    (sort rows (lambda (a b) (string> (or (alist-get 'updatedAt a) "") (or (alist-get 'updatedAt b) ""))))))

(defun t3-shell-project-for-directory (directory &optional env)
  "(ENV . PROJECT) of the project whose workspace holds DIRECTORY, or nil.
Every connected server is searched, or only ENV when given.  The deepest
workspace root wins; between equal roots, the first server in connected order.
A remote DIRECTORY is in none, and its host is not asked."
  (let* ((local (not (file-remote-p directory)))
         (dir (and local (file-truename (file-name-as-directory directory))))
         best)
    (dolist (e (and local (if env (list env) (t3-shell-connected-environments))))
      (dolist (project (t3-shell-projects e))
        (when-let* ((root (alist-get 'workspaceRoot project))
                    (root (file-truename (file-name-as-directory root)))
                    ((string-prefix-p root dir))
                    ((or (null best) (> (length root) (car best)))))
          (setq best (list (length root) e project)))))
    (and best (cons (nth 1 best) (nth 2 best)))))

(defun t3-shell--environment-for-directory (directory &optional environments unavailable)
  "Choose the server for DIRECTORY among ENVIRONMENTS, by matching project.
UNAVAILABLE lists candidates whose projects could not be checked.  In
that case never silently fall back to a non-matching server."
  (let* ((envs (or environments (t3-shell-connected-environments)))
         (owners (seq-filter (lambda (env) (t3-shell-project-for-directory directory env)) envs))
         (hint (and unavailable (format "Projects unavailable on %s"
                                        (mapconcat #'t3-shell-env-label unavailable ", ")))))
    (cond ((and owners (null (cdr owners))) (car owners))
          ((and (null owners) hint (null (cdr envs)))
           (if (y-or-n-p (format "%s; use %s instead? " hint (t3-shell-env-label (car envs))))
               (car envs)
             (user-error "No server selected")))
          (t (t3-shell-read-environment
              (if (and hint (null owners)) (concat hint "; choose a T3 server: ") "Server: ")
              t (or owners envs))))))

(defun t3-shell--display-buffer (buffer &optional other-window)
  "Display shell BUFFER, invoking `t3-shell-before-display-function' first.
With OTHER-WINDOW, use `switch-to-buffer-other-window'."
  (when (functionp t3-shell-before-display-function)
    (funcall t3-shell-before-display-function buffer))
  (if other-window
      (switch-to-buffer-other-window buffer)
    (pop-to-buffer buffer t3-shell-display-action)))

(defun t3-shell--check-opening-host (env)
  "Refuse to open a shell before ENV's handshake identifies the server."
  (when (or (eq (t3-shell-env-state env) 'connecting) (t3-shell-env-handshake-in-flight env))
    (user-error "T3 server %s is connecting; try again when it is ready" (t3-shell-env-label env))))

(defun t3-shell-open-thread (env thread-id &optional display then)
  "Show THREAD-ID of ENV in a T3 Shell buffer, reusing a live one.
DISPLAY non-nil means pop to it.  THEN runs in the buffer once the thread is
open.  Returns the buffer."
  (t3-shell--check-opening-host env)
  (let* ((session (or (t3-shell-find-session env thread-id)
                      (t3-shell-make-session env thread-id)))
         (_ (t3-shell-session-check-owner session))
         (buffer (t3-shell--session-buffer session))
         (opened (t3-shell-session-opened session)))
    (unless (or opened (and (t3-shell-session-opening session) (not then)))
      (t3-shell-open-session session (lambda (s failure)
                                       (when (t3-shell-session-live-p s)
                                         (with-current-buffer (t3-shell-session-buffer s)
                                           (t3-shell-rerender)
                                           (when (and then (not failure)) (funcall then)))))
                             (not display)))
    (when display (t3-shell--display-buffer buffer))
    (when (and opened then) (with-current-buffer buffer (funcall then)))
    buffer))

(defun t3-shell-new (env &optional project-id draft display)
  "Open a new thread shell on ENV in PROJECT-ID with DRAFT settings.
The thread is created on the first prompt.  DISPLAY pops to it."
  (t3-shell--check-opening-host env)
  (let* ((session (t3-shell-make-session env nil (append (list :project-id project-id) draft)))
         (buffer (t3-shell--session-buffer session)))
    ;; Fill unset draft settings from T3's launch defaults, so the header shows the real model.
    (t3-shell--load-draft-defaults session)
    (when display (t3-shell--display-buffer buffer))
    buffer))

(defvar-local t3-shell--destination-loading nil
  "Non-nil until a moved draft knows its new project's models.
A send then would launch with the previous project's model.  The value
is `failed' once the request failed; the next send asks again.")

(defun t3-shell--load-draft-defaults (session &optional reconcile)
  "Fetch launch options for draft SESSION and fill its unset settings from them.
With RECONCILE, also give up a model its project does not offer.  A reply
that arrives after the draft moved elsewhere is dropped."
  (let ((env (t3-shell-session-env session))
        (project-id (t3-shell-session-project-id session))
        (buffer (t3-shell-session-buffer session)))
    (when (eq (t3-shell-env-state env) 'connected)
      (t3-shell-request
       env "launch-options" (and project-id `((projectId . ,project-id)))
       (lambda (options failure)
         (cond
          ((not (t3-shell--destination-p session env project-id)))
          (failure
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (when t3-shell--destination-loading (setq t3-shell--destination-loading 'failed))))
           (when reconcile (message "T3: could not load models for the new project: %s" failure)))
          (t
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (setq t3-shell--launch-options options t3-shell--destination-loading nil)))
           (let* ((defaults (alist-get 'defaults options))
                  (current (copy-sequence (t3-shell-session-draft session)))
                  (model (plist-get current :model-selection))
                  (models (append (alist-get 'models options) nil)))
             ;; As stock's composer: a model its instance lists (or discovers at
             ;; runtime) stays; without that instance the project's default applies.
             (when (and reconcile model)
               (setq current
                     (plist-put current :model-selection
                                (and (seq-find (lambda (m) (equal (alist-get 'instanceId m) (alist-get 'instanceId model)))
                                               models)
                                     (t3-shell-effective-model-selection model models)))))
             ;; What T3 suggested earlier gives way to what it suggests now.
             (when (and (alist-get 'modelSelection defaults)
                        (or (null (plist-get current :model-selection))
                            (equal (plist-get current :model-selection) (plist-get current :suggested-model))))
               (setq current (plist-put current :model-selection nil)
                     current (plist-put current :suggested-model (alist-get 'modelSelection defaults))))
             (dolist (pair `((:model-selection . ,(alist-get 'modelSelection defaults))
                             (:runtime-mode . ,(alist-get 'runtimeMode defaults))
                             (:interaction-mode . ,(alist-get 'interactionMode defaults))))
               (when (and (cdr pair) (not (plist-get current (car pair))))
                 (setq current (plist-put current (car pair) (cdr pair)))))
             (setf (t3-shell-session-draft session) current)
             ;; The model decides which provider's notices the shell shows.
             (when (buffer-live-p buffer) (with-current-buffer buffer (t3-shell-rerender)))
             (t3-shell--refresh-headers)))))))))

(defun t3-shell-retarget-draft (session env project-id &optional strategy)
  "Send unsent draft SESSION to PROJECT-ID on ENV, in workspace STRATEGY.
The shell buffer stays, with its typed prompt, text properties and staged
files.  A change of server or project drops what named the old one (pull
request, group), reloads the models and keeps the chosen model only when
the new project offers it.  Nothing is sent or checked out."
  (unless (t3-shell--movable-draft-p session)
    (user-error (if (t3-shell-session-thread-id session)
                    "This thread has started; its project and checkout are fixed"
                  "A side chat runs in its parent's checkout")))
  (t3-shell--check-opening-host env)
  (let* ((draft (copy-sequence (t3-shell-session-draft session)))
         (moved (not (t3-shell--destination-p session env project-id)))
         (elsewhere (or moved (not (equal strategy (plist-get draft :workspace-strategy)))))
         (buffer (t3-shell-session-buffer session)))
    (dolist (pair `((:project-id . ,project-id) (:workspace-strategy . ,strategy) (:directory-unmatched . nil)
                    ;; A pull request belongs to one checkout, a group to one project.
                    ,@(and elsewhere '((:pull-request-url . nil)))
                    ,@(unless (eq env (t3-shell-session-env session)) '((:issue . nil)))
                    ,@(and moved '((:group . nil)))))
      (setq draft (plist-put draft (car pair) (cdr pair))))
    ;; Server and bound id move together: a send checks one against the other.
    (setf (t3-shell-session-env session) env
          (t3-shell-session-env-id session) (t3-shell-env-id env)
          (t3-shell-session-draft session) draft)
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        ;; Completion caches are keyed by a scope that does not name the server.
        (setq t3-shell-compose--file-cache nil t3-shell-compose--commands nil
              t3-shell-compose--item-cache nil t3-shell-compose--cache-checkout nil)
        (t3-shell--follow-directory)
        (when moved
          (setq t3-shell--launch-options nil t3-shell--options-requested nil
                ;; Until the new models arrive, a send would carry the old one.
                t3-shell--destination-loading (if (eq (t3-shell-env-state env) 'connected) t 'failed)))
        ;; First, because the viewport is named after its shell.
        (t3-shell--rename)))
    ;; The shell redraws itself and its viewport takes its new name.
    (t3-shell--emit "title-changed" session (list :title (t3-shell-session-title session)))
    (if moved (t3-shell--load-draft-defaults session t) (t3-shell--refresh-headers))
    session))

(defun t3-shell--pick (env project-id &optional draft)
  "Pick a thread of ENV's PROJECT-ID, or an action, and act on it.
DRAFT holds the settings of a new thread; the prompt names the project
and says when DRAFT's directory is in no project."
  (let ((choice (t3-shell-resume-read
                 env project-id
                 (list (cons "New thread" :new)
                       (cons "Switch to a shell buffer…" :switch))
                 (format "T3 Shell — %s · %s%s: " (t3-shell-env-label env)
                         (if project-id (t3-shell-project-name env project-id) "no project")
                         (if-let* ((dir (plist-get draft :directory-unmatched)))
                             (format " (no project holds %s)" (abbreviate-file-name (directory-file-name dir)))
                           "")))))
    (pcase choice
      ;; PROJECT-ID is a guess when no project holds the directory.
      (:new (if-let* ((dir (plist-get draft :directory-unmatched)))
                (t3-shell--new-chosen dir (cons env project-id))
              (t3-shell-new env project-id draft t)))
      (:switch (t3-shell-other-buffer))
      (row (t3-shell-open-thread env (alist-get 'id row) t)))))

;;;; Choosing a project, on any server

(defun t3-shell--checkout (env project-id)
  "(ENV . PROJECT-ID), with nil for T3's scratch project."
  (cons env (unless (t3-shell-truthy (alist-get 'scratch (t3-shell-project env project-id))) project-id)))

(defun t3-shell--project-session (&optional preset)
  "Return the session whose project can be reused here, or nil elsewhere.
With PRESET, omit a stale default instead of refusing a new choice."
  (when-let* ((session (ignore-errors (t3-shell-current-session))))
    (if (and (t3-shell-session-env-id session)
             (not (equal (t3-shell-session-env-id session)
                         (t3-shell-env-id (t3-shell-session-env session)))))
        (unless preset (user-error "This thread's server changed. Choose a project again"))
      session)))

(defun t3-shell--session-checkout (&optional preset)
  "(ENV . PROJECT-ID) of this shell or viewport, or nil elsewhere.
PRESET is as in `t3-shell--project-session'."
  (when-let* ((session (t3-shell--project-session preset)))
    (t3-shell--checkout (t3-shell-session-env session) (t3-shell-session-project-id session))))

(defun t3-shell-checkouts (&optional scratch)
  "Every connected server's projects as (ENV . PROJECT-ID), last used first.
With SCRATCH, end with (ENV . nil), no project, for each server."
  (let ((envs (seq-filter #'t3-shell-env-ready-p (t3-shell-connected-environments))) found)
    (dolist (env envs)
      (let ((used (make-hash-table :test #'equal)))
        (maphash (lambda (_id row)
                   (let ((project (alist-get 'projectId row)) (at (or (alist-get 'updatedAt row) "")))
                     (when (string> at (gethash project used "")) (puthash project at used))))
                 (t3-shell-rows env))
        (dolist (project (t3-shell-projects env))
          (unless (or (t3-shell-truthy (alist-get 'archived project)) (t3-shell-truthy (alist-get 'scratch project)))
            (let ((id (alist-get 'id project)))
              (push (cons (gethash id used "") (cons env id)) found))))))
    (append (mapcar #'cdr (sort (nreverse found) (lambda (a b) (string> (car a) (car b)))))
            (and scratch (mapcar #'list envs)))))

(defun t3-shell-read-checkout (prompt checkouts &optional default)
  "Read one of CHECKOUTS with PROMPT; a single one is returned directly.
Each is (ENV . PROJECT-ID), where a nil PROJECT-ID means no project.
DEFAULT is the one offered first.  Servers are named when there are several."
  (let* ((envs (seq-uniq (mapcar #'car checkouts) #'eq))
         (ids (mapcar (lambda (env) (cons env (t3-shell-env-id env))) envs))
         (several (cdr envs))
         (labels (mapcar (pcase-lambda (`(,env . ,id))
                           (concat (if id (t3-shell-project-name env id) "No project (scratch)")
                                   (and several (concat " · " (t3-shell-env-label env)))
                                   (when-let* ((root (alist-get 'workspaceRoot (t3-shell-project env id))))
                                     (propertize (concat "  " (abbreviate-file-name root)) 'face 't3-shell-dim))))
                         checkouts))
         ;; Neither nicknames nor titles are unique, so the choice keeps its own server and project.
         (choices (cl-mapcar (lambda (label checkout)
                               (cons (if (> (cl-count label labels :test #'equal) 1)
                                         (format "%s [%s, %s]" label (t3-shell-env-url (car checkout)) (cdr checkout))
                                       label)
                                     checkout))
                             labels checkouts))
         (preset (car (rassoc default choices))))
    (cond ((null checkouts) (user-error "No project on a connected T3 server"))
          ((null (cdr checkouts)) (car checkouts))
          (t (let* ((choice (t3-shell-read-choice prompt (t3-shell-table-in-order choices) nil preset))
                    (target (cdr (assoc choice choices)))
                    (env (car target)))
               (unless (and (t3-shell-env-ready-p env) (equal (alist-get env ids) (t3-shell-env-id env)))
                 (user-error "The selected server changed. Choose the project again"))
               target)))))

(defun t3-shell--new-chosen (&optional outside default unavailable)
  "Read a project of any connected server, or none, and open a new draft there.
DEFAULT, an (ENV . PROJECT-ID), is offered first.  The prompt says when no
project holds the directory OUTSIDE, and names the servers UNAVAILABLE."
  (let* ((notes (delq nil (list (and outside (format "no project holds %s"
                                                     (abbreviate-file-name (directory-file-name outside))))
                                (and unavailable (format "projects unavailable on %s"
                                                         (mapconcat #'t3-shell-env-label unavailable ", "))))))
         (target (t3-shell-read-checkout
                  (format "New thread in%s: " (if notes (format " (%s)" (string-join notes "; ")) ""))
                  (t3-shell-checkouts t) default)))
    (t3-shell-new (car target) (cdr target) nil t)))

(defun t3-shell--new-here (&optional choose)
  "Open a draft in the project of this thread or directory.
With CHOOSE, or without such a project, ask for one."
  (let ((here (t3-shell--session-checkout choose)))
    (cond (choose (t3-shell 'choose t))
          (here (t3-shell-new (car here) (cdr here) nil t))
          (t (t3-shell '(4) t)))))

;;;###autoload
(defun t3-shell-new-thread (&optional choose)
  "Open a draft for a new thread in the project you are in.
That is the project of this thread, of the sidebar or project row at point,
or the one that holds the current directory.  Without any, or with a prefix
argument (CHOOSE), pick one from every connected server's projects.  Until
you send it, \\[t3-shell-set-destination] moves the draft to another project
and \\[t3-shell-set-checkout] to another branch or a new worktree."
  (interactive "P")
  (cond (choose (t3-shell--new-here t))
        ((derived-mode-p 't3-shell-sidebar-mode) (t3-shell-sidebar-new))
        ((derived-mode-p 't3-shell-projects-mode) (t3-shell-projects-new-thread))
        (t (t3-shell--new-here))))

(defun t3-shell-project-choices (env)
  "ENV's projects by name and folder, for completion."
  (mapcar (lambda (p) (cons (format "%s  %s" (t3-shell-project-name env (alist-get 'id p))
                                    (propertize (or (alist-get 'workspaceRoot p) "") 'face 't3-shell-dim))
                            p))
          (seq-remove (lambda (p) (t3-shell-truthy (alist-get 'archived p))) (t3-shell-projects env))))

(defun t3-shell-read-project (env &optional default)
  "Read one of ENV's projects; DEFAULT is the id of the one offered first."
  (let* ((choices (t3-shell-project-choices env))
         (preset (car (seq-find (lambda (choice) (equal default (alist-get 'id (cdr choice)))) choices))))
    (unless choices (user-error "%s has no project" (t3-shell-env-label env)))
    (cdr (assoc (t3-shell-read-choice (if preset (format "Project (default %s): " (t3-shell-project-name env default))
                                        "Project: ")
                                      choices nil preset)
                choices))))

(defun t3-shell--ensure-connected (callback &optional directory)
  "Call CALLBACK with environments whose project lists are ready, or nil.
If DIRECTORY is supplied, return a known match immediately; do not fall
back to an unrelated server while another candidate is still loading.
Never initiate connections."
  (let (timer finished result)
    (cl-labels
        ((check ()
           (let* ((envs (t3-shell-environments))
                  (connected (seq-filter #'t3-shell-env-ready-p envs))
                  (ready (seq-filter #'t3-shell-projects-loaded-p connected))
                  (pending (seq-some
                            (lambda (env)
                              (or (eq (t3-shell-env-state env) 'connecting)
                                  (and (eq (t3-shell-env-state env) 'connected)
                                       (or (t3-shell-env-handshake-in-flight env)
                                           (gethash (t3-shell-env-url env) t3-shell--row-refresh)))))
                            envs)))
             (when (or (not pending)
                       (and ready
                            (or (null directory)
                                (seq-some (lambda (env) (t3-shell-project-for-directory directory env))
                                          ready))))
               (setq finished t)
               (remove-hook 't3-shell-client-state-functions #'changed)
               (remove-hook 't3-shell--row-refresh-finished-hook #'changed)
               (setq result (funcall callback (if directory ready (or ready connected))))
               t)))
         (changed (&optional _env)
           ;; Run outside the process filter, rechecking membership at delivery.
           (unless (or finished timer)
             (setq timer (t3-shell--continue-later (lambda () (setq timer nil) (check)))))))
      (unless (check)
        (add-hook 't3-shell-client-state-functions #'changed t)
        (add-hook 't3-shell--row-refresh-finished-hook #'changed)
        (when directory
          (message "Waiting for T3 project lists to locate %s…" (abbreviate-file-name directory))))
      result)))

(defvar t3-shell-default-project-function nil
  "Function of ENV returning the project to use outside every project.
It is used when the directory is in none; it may return nil.
`t3-shell-projects' sets it to the first project of your saved order.")

(defun t3-shell--first-run (continue)
  "Offer the ways to reach a T3 server, and call CONTINUE once one is connected."
  (let* ((configured "Connect the configured servers")
         (choices (append (and t3-shell-servers (list configured)) '("Pair with a server" "Connect with a token")))
         (choice (t3-shell-read-choice (format-prompt "No T3 server is connected" (car choices)) choices nil (car choices)))
         (settled (lambda (env failure)
                    ;; Not from this handler: CONTINUE may read from the minibuffer.
                    (if env (t3-shell--continue-later continue)
                      (message "T3 Shell: %s" (or failure "could not connect; M-x t3-shell-connections says why")))))
         (done (lambda (env failure) (funcall settled (and (null failure) env) failure))))
    (pcase choice
      ((pred (equal configured))
       (t3-shell-connect-configured (lambda (envs) (funcall settled (car envs) nil))))
      ("Pair with a server"
       (pcase-let ((`(,input ,code ,name ,_ ,label) (t3-shell--read-pair-interactive)))
         (t3-shell-pair input code name done label)))
      (_ (let ((default "http://127.0.0.1:3773"))
           (t3-shell-connect (read-string (format-prompt "T3 server URL" default) nil nil default)
                             (read-passwd "T3 token: ") nil done))))))

(defun t3-shell--shell-window ()
  "This window or another of this frame that shows a shell or its viewport."
  (seq-find (lambda (window)
              (with-current-buffer (window-buffer window)
                (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)))
            (window-list nil 'no-minibuffer (selected-window))))

;;;###autoload
(defun t3-shell-toggle ()
  "Hide the T3 shell on this frame, or show this project's most recent one.
Outside every project, show the most recent shell.  Without any, start one
as `t3-shell' does."
  (interactive)
  (if-let* ((window (t3-shell--shell-window)))
      (quit-window nil window)
    (let* ((home (t3-shell-project-for-directory default-directory))
           (shell (seq-find (lambda (buffer)
                              (when-let* ((session (t3-shell-buffer-session buffer)))
                                (or (null home)
                                    (and (eq (car home) (t3-shell-session-env session))
                                         (equal (alist-get 'id (cdr home)) (t3-shell-session-project-id session))))))
                            (t3-shell-buffers))))
      (if shell (t3-shell--display-buffer shell) (call-interactively #'t3-shell)))))

;;;###autoload
(defun t3-shell (&optional arg interactive)
  "Open a T3 Code shell for the current project.
Without ARG follow `t3-shell-session-strategy'; with \\[universal-argument]
start a new thread, asking for the project when none holds the directory;
with \\[universal-argument] \\[universal-argument] pick.
From Lisp, `choose' always asks for the project.
When no server is connected, offer the ways to reach one, but only when
INTERACTIVE."
  (interactive "P\np")
  (let ((directory default-directory)
        (here (t3-shell--session-checkout t))
        (candidates (seq-filter (lambda (env) (memq (t3-shell-env-state env) '(connected connecting)))
                                (t3-shell-environments)))
        (strategy (pcase arg ('(4) 'new) ('(16) 'prompt) (_ t3-shell-session-strategy))))
    (t3-shell--ensure-connected
     (lambda (envs)
       (if (null envs)
           (cond
            ((seq-some #'t3-shell-env-ready-p candidates)
             (message "T3 Shell: could not load the project list; refresh the sidebar and retry"))
            ((and interactive (null candidates))
             (t3-shell--first-run (lambda () (let ((default-directory directory)) (t3-shell arg)))))
            (t (message "T3 Shell: no connected server; run M-x t3-shell-connect-configured or M-x t3-shell-connect")))
         (if (or (eq arg 'choose) (and (equal arg '(4)) (not (t3-shell-project-for-directory directory))))
             (t3-shell--new-chosen (unless (eq arg 'choose) directory) here (seq-difference candidates envs #'eq))
           (let* ((env (t3-shell--environment-for-directory
			directory envs (seq-difference candidates envs #'eq)))
                  (matched (cdr (t3-shell-project-for-directory directory env)))
                  (project (or matched
                               (and t3-shell-default-project-function
                                    (funcall t3-shell-default-project-function env))))
                  (project-id (alist-get 'id project))
                  ;; The directory autofills the destination; a draft remembers when it matched nothing.
                  (draft (unless matched (list :directory-unmatched directory)))
                  (report (lambda ()
                            (unless matched
                              (message "T3 Shell: no project holds %s; showing %s on %s"
                                       (abbreviate-file-name (directory-file-name directory))
                                       (if project-id (t3-shell-project-name env project-id) "threads without a project")
                                       (t3-shell-env-label env)))))
                  (live (seq-find (lambda (b) (let ((s (buffer-local-value 't3-shell--session b)))
						(and s (eq (t3-shell-session-env s) env)
                                                     (equal (t3-shell-session-project-id s) project-id))))
                                  (t3-shell-buffers))))
             (pcase strategy
               ('new (t3-shell-new env project-id draft t))
               ('latest (if live (progn (t3-shell--display-buffer live) (funcall report))
                          (if-let* ((row (car (t3-shell--recent-rows env project-id))))
                              (progn (t3-shell-open-thread env (alist-get 'id row) t) (funcall report))
                            (t3-shell-new env project-id draft t))))
               (_ (t3-shell--pick env project-id draft)))))))
     directory)))

;;;###autoload
(defun t3-shell-other-buffer ()
  "Switch to another T3 Shell buffer."
  (interactive)
  (let* ((buffers (seq-remove (lambda (b) (eq b (current-buffer))) (t3-shell-buffers))))
    (unless buffers (user-error "No other T3 Shell buffers"))
    (t3-shell--display-buffer
     (if (cdr buffers) (read-buffer "T3 Shell: " (buffer-name (car buffers)) t
                                    (lambda (b) (memq (get-buffer (if (consp b) (car b) b)) buffers)))
       (car buffers)))))

(defun t3-shell-goto-prompt ()
  "Move point to the shell input prompt."
  (interactive nil t3-shell-mode)
  (t3-shell--require-shell)
  (goto-char (point-max)))

(defun t3-shell--sync-evil-buffer ()
  (when (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode)
    (t3-shell-ui-sync-evil-overlay)))

(defun t3-shell-evil-setup ()
  "Configure Evil modal safety and g-prefixed keys for T3 Shell buffers."
  (interactive)
  (when (fboundp 'evil-define-key*)
    (dolist (hook '(evil-normal-state-entry-hook evil-visual-state-entry-hook
                    evil-motion-state-entry-hook evil-operator-state-entry-hook
                    evil-insert-state-entry-hook evil-emacs-state-entry-hook))
      (add-hook hook #'t3-shell--sync-evil-buffer))
    (add-hook 't3-shell-mode-hook #'t3-shell--sync-evil-buffer)
    (add-hook 't3-shell-viewport-view-mode-hook #'t3-shell--sync-evil-buffer)
    (evil-define-key* 'normal t3-shell-mode-map
      (kbd "g y") #'t3-shell-request-accept
      (kbd "g !") #'t3-shell-request-accept-always
      (kbd "g n") #'t3-shell-request-decline
      (kbd "g v") #'t3-shell-request-view
      (kbd "g a") #'t3-shell-jump-to-request
      (kbd "g i") #'t3-shell-goto-prompt
      (kbd "] ]") #'t3-shell-ui-next-item
      (kbd "[ [") #'t3-shell-ui-previous-item)
    (with-eval-after-load 't3-shell-viewport
      (evil-define-key* '(normal motion) t3-shell-viewport-view-mode-map
        (kbd "q") #'quit-window
        (kbd "g f") #'t3-shell-viewport-next-page
        (kbd "g b") #'t3-shell-viewport-previous-page
        (kbd "g r") #'t3-shell-viewport-reply
        (kbd "g R") #'t3-shell-viewport-quote-reply
        (kbd "g m") #'t3-shell-viewport-follow-up
        (kbd "g a") #'t3-shell-jump-to-request
        (kbd "] ]") #'t3-shell-ui-next-item
        (kbd "[ [") #'t3-shell-ui-previous-item
        (kbd "g y") #'t3-shell-request-accept
        (kbd "g !") #'t3-shell-request-accept-always
        (kbd "g n") #'t3-shell-request-decline
        (kbd "g v") #'t3-shell-request-view))
    (with-eval-after-load 't3-shell-sidebar
      (evil-define-key* '(normal motion) t3-shell-sidebar-mode-map
        (kbd "g j") #'t3-shell-sidebar-next-attention
        (kbd "g p") #'t3-shell-sidebar-peek
        (kbd "g o") #'t3-shell-sidebar-jump-by-key
        (kbd "g d") #'t3-shell-sidebar-dispatch
        (kbd "g c") #'t3-shell-sidebar-new
        (kbd "g s") #'t3-shell-sidebar-search
        (kbd "g f") #'t3-shell-sidebar-filter
        (kbd "g G") #'t3-shell-sidebar-group-threads
        (kbd "g V") #'t3-shell-sidebar-toggle-layout
        (kbd "g w") #'t3-shell-sidebar-copy-path
        (kbd "g U") #'t3-shell-sidebar-undo))))

(with-eval-after-load 'evil
  (t3-shell-evil-setup))

;;;###autoload
(defun t3-shell-setup ()
  "Load T3 Shell's integrated modules and wire optional Consult/Evil support."
  (interactive)
  (require 't3-shell-links)
  (require 't3-shell-projects)
  (require 't3-shell-switch)
  (require 't3-shell-sidebar)
  (require 't3-shell-recall)
  (require 't3-shell-queue)
  (require 't3-shell-desktop)
  (require 't3-shell-menu)
  (require 't3-shell-notify)
  (when (fboundp 'evil-define-key*)
    (t3-shell-evil-setup))
  (with-eval-after-load 'consult
    (require 't3-shell-consult)
    (t3-shell-consult-setup)))

(defun t3-shell--first-line (string)
  "Clean single-line summary of STRING for imenu headings."
  (let ((line (car (split-string (string-trim (substring-no-properties string)) "\n" t))))
    (truncate-string-to-width (replace-regexp-in-string "[ \t]+" " " (or line "")) 70 nil nil "…")))

(defun t3-shell-imenu-create-index ()
  "Build an `imenu' index over prompts, responses, and activity blocks."
  (let (entries)
    (when t3-shell-ui--blocks
      (dotimes (i (length t3-shell-ui--blocks))
        (let* ((block (aref t3-shell-ui--blocks i))
               (text (nth 1 block))
               (pos (marker-position (nth 2 block)))
               (row (and (> (length text) 0) (get-text-property 0 't3-shell-row text)))
               (type (alist-get 'type (alist-get 'item row)))
               (frag (and (> (length text) 0) (get-text-property 0 't3-shell-fold text))))
          (when pos
            (cond
             ((equal type "user_message")
              (push (cons (concat "Prompt: " (t3-shell--first-line text)) pos) entries))
             ((equal type "assistant_message")
              (push (cons (concat "Response: " (t3-shell--first-line text)) pos) entries))
             (frag
              (push (cons (concat "Activity: " (t3-shell--first-line text)) pos) entries)))))))
    (nreverse entries)))

(defun t3-shell--context-workspace (session)
  "Return SESSION's known checkout, not its buffer's inherited directory."
  (let* ((draft (t3-shell-session-draft session))
         (env (t3-shell-session-env session))
         (parent (plist-get draft :side-parent))
         (thread (or (t3-shell-session-thread session)
                     (and parent (t3-shell-row env parent))))
         (strategy (and (not thread) (t3-shell-lifecycle-draft-strategy session)))
         (project (or (alist-get 'projectId thread) (t3-shell-session-project-id session))))
    (cond ((t3-shell-string (alist-get 'worktreePath thread)))
          ((equal (alist-get 'type strategy) "existing_worktree")
           (t3-shell-string (alist-get 'worktreePath strategy)))
          ;; A planned worktree has no pathname yet; an unresolved side chat
          ;; is not necessarily in the project's root checkout either.
          ((or (and parent (not thread)) (and (t3-shell-session-thread-id session) (not thread))
               (not (member (alist-get 'type strategy) '(nil "root")))) nil)
          (project (t3-shell-string (alist-get 'workspaceRoot (t3-shell-project env project)))))))

(defun t3-shell--context-choices (buffers)
  "Completion entries (LABEL . BUFFER) for the shells BUFFERS.
A label names the thread, its project and its branch, the server when there
are several, and the buffer when nothing else tells two apart."
  (let* ((sessions (mapcar #'t3-shell-buffer-session buffers))
         (several (cdr (seq-uniq (mapcar (lambda (session) (t3-shell-env-url (t3-shell-session-env session))) sessions))))
         (labels (mapcar (lambda (session)
                           (let ((env (t3-shell-session-env session)))
                             (string-join
                              (delq nil (list (t3-shell--one-line (t3-shell-session-title session))
                                              (t3-shell-project-name env (t3-shell-session-project-id session))
                                              (t3-shell--workspace-label session)
                                              (and several (t3-shell-env-label env))))
                              " · ")))
                         sessions)))
    (cl-mapcar (lambda (label buffer)
                 (cons (if (> (cl-count label labels :test #'equal) 1)
                           (format "%s  [%s]" label (buffer-name buffer))
                         label)
                       buffer))
               labels buffers)))

(defun t3-shell--target-shell (&optional target create)
  "Use TARGET, this shell, or the only exact local editor checkout match.
Otherwise ask, offering this checkout's most recent shell first; never infer
a destination from a shell's `default-directory'.  Remote server paths do not
establish machine identity.  With CREATE, a new draft in the T3 project that
holds this directory is a choice too, and the one used when no shell is open."
  (cond
   (target (if (t3-shell-buffer-session target) target (user-error "Not a live T3 Shell target")))
   ((t3-shell-buffer-session (current-buffer)) (current-buffer))
   (t
    (let* ((shells (seq-filter #'t3-shell-buffer-session (t3-shell-buffers)))
           (dir (or (and buffer-file-name (file-name-directory buffer-file-name)) default-directory))
           (root (unless (file-remote-p dir)
                   ;; `project-root' may be abbreviated.
                   (directory-file-name
                    (expand-file-name (or (when-let* ((project (project-current nil dir))) (project-root project))
                                          dir)))))
           (matches (and root
                         (seq-filter (lambda (buf)
                                       (when-let* ((session (t3-shell-buffer-session buf))
                                                   (path (t3-shell--context-workspace session)))
                                         (or (equal root (directory-file-name path))
                                             (and (t3-shell-env-local-p (t3-shell-session-env session))
                                                  (file-equal-p root path)))))
                                     shells)))
           (home (and create root (t3-shell-project-for-directory dir)))
           (new (lambda () (t3-shell-new (car home) (alist-get 'id (cdr home))))))
      (cond ((and (null shells) home) (funcall new))
            ((null shells)
             (user-error (if create "No open T3 Shell buffer, and no T3 project holds this directory"
                           "No open T3 Shell buffer")))
            ((and (= (length matches) 1)
                  (t3-shell-env-local-p (t3-shell-session-env (t3-shell-buffer-session (car matches)))))
             (car matches))
            (t (let* ((choices (append (t3-shell--context-choices (append matches (seq-difference shells matches)))
                                       (and home
                                            (list (cons (format "New thread · %s · %s" (t3-shell-env-label (car home))
                                                                (alist-get 'title (cdr home)))
                                                        new)))))
                      (choice (completing-read "Target T3 Shell: " choices nil t nil nil (and matches (caar choices))))
                      (picked (or (cdr (assoc choice choices)) (user-error "Select a T3 Shell target"))))
                 (if (functionp picked) (funcall picked) picked))))))))

(declare-function t3-shell-viewport-buffer "t3-shell-viewport" (shell &optional existing-only))
(declare-function t3-shell-viewport--give-draft "t3-shell-viewport" (shell))

(defun t3-shell--context-viewport-draft-p (shell)
  "Whether SHELL's existing viewport has an active or parked draft."
  (when-let* (((featurep 't3-shell-viewport)) (view (t3-shell-viewport-buffer shell t)))
    (with-current-buffer view
      (or (bound-and-true-p t3-shell-viewport--compose-snapshot)
          t3-shell-compose--history t3-shell-compose--files
          (and (derived-mode-p 't3-shell-viewport-compose-mode) (> (buffer-size) 0))))))

(defvar t3-shell-context-mapped-root)

(defun t3-shell--mapped-root (session)
  "Where `t3-shell-remote-file-name-function' puts SESSION's checkout, or nil."
  (let ((env (t3-shell-session-env session)) (workspace (t3-shell--context-workspace session)))
    (and workspace t3-shell-remote-file-name-function (not (t3-shell-env-local-p env))
         (when-let* ((path (funcall t3-shell-remote-file-name-function env workspace ".")))
           (expand-file-name path)))))

(defun t3-shell--put-editor-context (context target &optional send prompt)
  "Stage in TARGET, or SEND with PROMPT, what CONTEXT returns.
CONTEXT is called here with the target's checkout, or nil if unknown."
  (let* ((shell (t3-shell--target-shell target (not send)))
         (text (or (let ((t3-shell-context-mapped-root (t3-shell--mapped-root (t3-shell-buffer-session shell))))
                     (funcall context (t3-shell--context-workspace (t3-shell-buffer-session shell))))
                   (user-error "Nothing here to put in a prompt"))))
    (t3-shell--stage-text shell text send prompt t)
    shell))

(defun t3-shell--stage-composer (shell show)
  "Return the composer for SHELL's draft, moving it to SHELL for SHOW.
Leave an open compose page in place for background additions."
  (if-let* (((featurep 't3-shell-viewport)) (view (t3-shell-viewport-buffer shell t)))
      (with-current-buffer view
        (if (and (not show) (derived-mode-p 't3-shell-viewport-compose-mode))
            view
          (t3-shell-viewport--give-draft shell)
          shell))
    shell))

(defun t3-shell--stage-text (shell text &optional send prompt show)
  "Append TEXT to SHELL's draft, or SEND it after PROMPT.
With SHOW, display SHELL at the end of the prompt afterwards."
  (with-current-buffer shell
    (let* ((env (t3-shell-session-env t3-shell--session))
           (owner (t3-shell-session-env-id t3-shell--session))
           (now (t3-shell-env-id env)))
      (when (and send (not (t3-shell-env-ready-p env)))
        (user-error "Message not sent. %s" (t3-shell--not-connected env)))
      (when (and owner now (not (equal owner now)))
        (user-error "Target shell belongs to the previous server at this URL")))
    (when (or t3-shell-compose--editing t3-shell-compose--opening-edit)
      (user-error "Finish editing the queued prompt first; nothing changed"))
    (when (and send (or (not (string-empty-p (t3-shell--input))) t3-shell-compose--files
                        t3-shell-compose--fresh (t3-shell--context-viewport-draft-p shell)))
      (user-error "Target already has a draft; use t3-shell-stage-region to append without sending"))
    (when (and send (or (t3-shell--pending-question t3-shell--session)
                        (t3-shell--pending-approvals t3-shell--session)))
      (user-error "Resolve the pending request first; nothing sent")))
  (with-current-buffer (if send shell (t3-shell--stage-composer shell show))
    (save-restriction
      (widen)
      (goto-char (point-max))
      (unless (or (= (point) t3-shell--input-start) (bolp)) (insert "\n"))
      (when (and send prompt (not (string-blank-p prompt))) (insert (string-trim prompt) "\n"))
      (insert text)
      ;; The next words must not end up on a closing fence.
      (unless (or send (string-suffix-p "\n" text))
        (insert (if (string-search "\n" text) "\n" " "))))
    (when send (t3-shell-send-input)))
  (when show
    (t3-shell--display-buffer shell)
    ;; The window has its own point: go on typing after the context.
    (dolist (window (get-buffer-window-list shell nil t))
      (set-window-point window (with-current-buffer shell (point-max))))))

;;;###autoload
(defun t3-shell-insert-context (&optional target)
  "Put what you are looking at in TARGET's draft, without sending it.
That is the marked files in Dired, the active region, the errors at point or
the current line; see `t3-shell-context-sources'.  Without TARGET, use the
only open shell of this checkout, or ask.  When none is open, start a draft
in the T3 project that holds this directory."
  (interactive)
  (t3-shell--put-editor-context #'t3-shell-context target))

;;;###autoload
(defun t3-shell-stage-region (beg end &optional target)
  "Append the region BEG..END to TARGET's draft, without submitting it.
When TARGET is omitted, use this shell or a unique exact local workspace
match; otherwise choose the host, checkout, and thread explicitly."
  (interactive "r")
  (t3-shell--put-editor-context (lambda (root) (t3-shell-context-region beg end root)) target))

;;;###autoload
(defun t3-shell-send-region (beg end &optional prompt target)
  "Explicitly send region BEG..END and optional PROMPT to TARGET.
Refuse to submit an existing draft or answer a pending request.  For a
reviewable draft, use `t3-shell-stage-region' instead."
  (interactive "r\nsPrompt (optional): ")
  (t3-shell--put-editor-context (lambda (root) (t3-shell-context-region beg end root)) target t prompt))

(transient-define-prefix t3-shell-help-menu ()
    "T3 Shell keybindings."
    ;; At most 80 columns wide: Transient cuts wider rows.
    [["Compose"
      ("RET" "Submit" t3-shell-return)
      ("M-RET" "Submit the other way" t3-shell-alternate-return)
      ("C-c C-f" "Attach file" t3-shell-attach-file)
      ("C-c C-y" "Paste image" t3-shell-paste-image)
      ("C-c M-p" "Screenshot" t3-shell-attach-screenshot)
      ("C-c C-d" "Detach" t3-shell-detach)
      ("C-c C-k" "Cancel edit" t3-shell-cancel-edit)
      ("M-p" "Previous prompt" t3-shell-previous-input)
      ("M-n" "Next prompt" t3-shell-next-input)
      ("M-r" "Search prompts…" t3-shell-recall-input)
      ("C-c M-s" "Stash…" t3-shell-stash)]
     ["Move"
      ("C-c C-n" "Next item" t3-shell-ui-next-item)
      ("C-c C-p" "Previous item" t3-shell-ui-previous-item)
      ("C-c C-a" "Pending request" t3-shell-jump-to-request)
      ("C-c /" "Search this thread" t3-shell-find)
      ("C-c C-e" "Load earlier" t3-shell-load-earlier)
      ("C-c C-o" "Viewport" t3-shell-viewport-toggle)
      ("C-c C-i" "Thread details" t3-shell-details)]
     ["Agent"
      ("C-c C-c" "Stop / reject" t3-shell-interrupt)
      ("C-c C-q" "Queue" t3-shell-queue)
      ("C-c C-v" "Model" t3-shell-set-model)
      ("C-c C-t" "Effort" t3-shell-set-effort)
      ("C-c C-s" "Model option" t3-shell-set-option)
      ("C-c C-m" "Mode" t3-shell-set-interaction-mode)
      ("C-<tab>" "Next mode" t3-shell-cycle-interaction-mode)
      ("C-c C-r" "Permissions" t3-shell-set-runtime-mode)]]
    [["Copy"
      ("C-c M-w" "Copy message" t3-shell-links-copy-message)
      ("C-c M-c" "Copy block" t3-shell-copy-block)
      ("C-c C-u" "Command output" t3-shell-command-output)]
     ["Show"
      ("C-c M-v" "Tool visibility" t3-shell-set-tool-visibility)
      ("C-c M-f" "Figures" t3-shell-figures-toggle)
      ("C-c C-l" "Redraw" t3-shell-rerender)]
     ["More"
      ("C-c ." "All actions" t3-shell-actions)
      ("C-c C-x" "Thread…" t3-shell-thread-commands)
      ("C-c C-w" "Links…" t3-shell-links-menu)]])

(defun t3-shell-help (&optional raw)
  "Show T3 Shell's key menu.
With a prefix argument, describe the whole shell keymap instead."
  (interactive "P" t3-shell-mode)
  (t3-shell--require-shell)
  (if raw (describe-keymap 't3-shell-mode-map)
    (call-interactively #'t3-shell-help-menu)))

(provide 't3-shell)
;;; t3-shell.el ends here
