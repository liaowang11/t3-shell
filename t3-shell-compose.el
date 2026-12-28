;;; t3-shell-compose.el --- Prompt composition for T3 Shell -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is not part of GNU Emacs.

;;; Commentary:

;; What goes into a prompt besides its text, in the style of the stock T3 composer:
;; - `@' completes workspace files from T3's server-side search; a chosen file is a mention,
;;   sent as a context reference in place of its `@path' token.  It also completes threads,
;;   machines, models and projects, and `#' completes pull requests, as the stock menus do.
;; - `/' completes built-in commands (/model, /clear), the provider's slash commands and, like
;;   the stock menu, its skills; `$' completes skills.
;; - Attachments: local files, clipboard images (`yank-media') and dropped files are staged
;;   near the prompt and uploaded on send.
;; - Editing a queued prompt borrows the prompt: RET saves the edit, C-c C-k cancels.
;;
;; The completion tables talk to the helper synchronously with short timeouts and a cache,
;; and give up quietly when the environment is not connected or input arrives.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'mailcap)
(require 't3-shell-util)
(require 't3-shell-client)
(require 't3-shell-session)

(declare-function dnd-get-local-file-name "dnd" (uri &optional must-exist))
(declare-function t3-shell--input "t3-shell")
(declare-function t3-shell--set-input "t3-shell")
(declare-function t3-shell--in-input-p "t3-shell")
(declare-function t3-shell--context-viewport-draft-p "t3-shell")
(declare-function t3-shell-rerender "t3-shell")
(declare-function t3-shell--require-shell "t3-shell")
(autoload 't3-shell--need-shell "t3-shell")
(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell--shell-read "t3-shell")
(declare-function t3-shell--selected-viewport "t3-shell")
(declare-function t3-shell-viewport--give-draft "t3-shell-viewport")
(declare-function t3-shell--emit "t3-shell-session" (event session &optional data))
(declare-function t3-shell-viewport-buffer "t3-shell-viewport" (shell &optional existing-only))
(declare-function t3-shell-set-model "t3-shell")
(declare-function t3-shell-sending-end "t3-shell-sending" (composition failure))
(declare-function t3-shell-new "t3-shell")
(declare-function t3-shell-fork "t3-shell-lifecycle")
(declare-function t3-shell-lifecycle--completed-response-p "t3-shell-lifecycle")
(autoload 't3-shell-usage "t3-shell-usage" nil t)
(defvar t3-shell--launch-options)
(autoload 't3-shell-add-secret "t3-shell-secret" nil t)
(autoload 't3-shell-secret-notice-yank "t3-shell-secret")
(autoload 't3-shell-secret-check-prompt "t3-shell-secret")
(autoload 't3-shell-secret-redact "t3-shell-secret")
(autoload 't3-shell-links--insert-reference "t3-shell-links")
(declare-function t3-shell-stash-save-composition "t3-shell-stash")
(declare-function t3-shell-stash-entries "t3-shell-stash")
(autoload 't3-shell-stash-entry-for-thread "t3-shell-stash")
(declare-function t3-shell-ui-strip-bootstrap "t3-shell-ui")
(defvar t3-shell--session)
(defvar t3-shell--input-start)
(defvar t3-shell--input-ring)
(defvar t3-shell-viewport--compose-snapshot)

(defgroup t3-shell-compose nil
  "Prompt composition in T3 Shell."
  :group 't3-shell)

(defcustom t3-shell-voice-command nil
  "Local dictation program and its arguments as a list of strings.
The program records audio and prints only the transcript on standard
output. It may finish by itself or wait for EOF to end recording.
When nil, Emacs records with `t3-shell-voice-recorder' and the T3 server
transcribes the recording, if it can."
  :type '(choice (const :tag "Let the server transcribe" nil) (repeat string))
  :risky t)

(defcustom t3-shell-voice-recorder nil
  "Program and arguments that record sound for the server to transcribe.
A list of strings; the name of the file to write is added.  The program
writes raw 16-bit little-endian mono samples at 16 kHz until it is
interrupted.  When nil, `rec', `arecord' or `ffmpeg' is used."
  :type '(choice (const :tag "Find one" nil) (repeat string))
  :risky t)

(autoload 't3-shell-dictate "t3-shell-voice" nil t)

(defcustom t3-shell-skills-in-slash-menu t
  "Non-nil means `/' also offers the provider's skills.
This is like the stock composer's default."
  :type 'boolean)

(defcustom t3-shell-completion-timeout 3
  "Seconds a completion table waits for T3 before giving up."
  :type 'number)

(defcustom t3-shell-screenshot-command
  (cond ((eq system-type 'darwin) '("screencapture" "-i"))
        ((getenv "WAYLAND_DISPLAY") '("sh" "-c" "grim -g \"$(slurp)\" \"$0\""))
        (t '("import")))
  "Program and arguments that save a picture of a part of the screen you select.
The name of the PNG file to write is added as the last argument."
  :type '(repeat string))

(defface t3-shell-command-token '((t :inherit font-lock-keyword-face))
  "Face for a slash command or skill token in the prompt.")

(defvar-local t3-shell-compose--files nil
  "Staged attachments: a list of plists (:path :mime :temp).")
(defvar-local t3-shell-compose--temp-dir nil "Directory holding this buffer's clipboard files.")
(defvar-local t3-shell-compose--clipboard-owner nil
  "Buffer whose send lifecycle owns paste storage, or nil for this buffer.")
(defvar-local t3-shell-compose--sending 0 "Sends in flight that may still read staged files.")
(defvar-local t3-shell-compose--file-cache nil "Current checkout's file search results keyed by query.")
(defvar-local t3-shell-compose--item-cache nil
  "What `@' and `#' offer besides files: (KIND . QUERY) -> (TIME . ITEMS).")
(defvar-local t3-shell-compose--cache-checkout nil
  "Identity of the checkout owning this buffer's file and command caches.")
(defvar-local t3-shell-compose--commands nil "(INSTANCE . RESULT) of the last command listing.")
(defvar-local t3-shell-compose--fresh nil
  "Non-nil when /clear armed a fresh session for the next message.")
(defvar-local t3-shell-compose--opening-edit nil
  "Identity of the pending queued-edit request for this buffer.")
(defvar-local t3-shell-compose--editing nil
  "Plist describing the queued prompt being edited, or nil.
While editing a queued prompt: plist (:run-id :updated-at :text :stored
:stash :stash-files :saving), where :text is the prompt as it was stored.")
(defvar t3-shell-compose--unsaved nil
  "Failed sends whose stash write failed: (source-buffer . composition) pairs.")

(defvar-local t3-shell-compose--stashed nil
  "Id of the stash entry that holds this thread's unsent prompt, or nil.")

(defvar t3-shell-compose-keep-drafts (not noninteractive)
  "Non-nil to save unsent drafts to the stash when their buffer dies.
Batch sessions, such as tests, start with it off.")

(defvar t3-shell-compose--pending-temp-dirs (make-hash-table :test #'equal)
  "Dead-buffer temp directories retained while sends are in flight.")

;;;; Triggers

(defun t3-shell-compose--token-start ()
  "Start of the whitespace-delimited token before point, within the input."
  (save-excursion
    (skip-chars-backward "^ \t\n" t3-shell--input-start)
    (point)))

(defun t3-shell-compose-trigger ()
  "Return (KIND START QUERY) for the token before point, or nil.
KIND is `path' for @, `slash' for /, `skill' for $ and `pull-request' for #,
as in the stock composer."
  (when (and t3-shell--input-start (t3-shell--in-input-p))
    (let* ((start (t3-shell-compose--token-start))
           (token (buffer-substring-no-properties start (point))))
      (cond
       ((string-prefix-p "/" token)
        ;; A path such as /usr/bin is not a command.
        (unless (string-match-p "/" (substring token 1)) (list 'slash start (substring token 1))))
       ((string-prefix-p "$" token)
        (unless (string-match-p "\\`[0-9]" (substring token 1)) (list 'skill start (substring token 1))))
       ((string-prefix-p "@" token) (list 'path start (substring token 1)))
       ;; A # may follow an opening bracket or full-width punctuation.
       ((string-match "\\(?:\\`\\|[([{（［【「『，。、；：！？]\\)\\(#\\([[:alnum:]][[:alnum:]_-]*\\)?\\)\\'" token)
        (list 'pull-request (+ start (match-beginning 1)) (or (match-string 2 token) "")))))))

;;;; Talking to T3 from a completion table

(defun t3-shell-compose--scope (session)
  "Params naming SESSION's workspace.
That is its thread, a side chat draft's parent, or its draft project."
  (let ((draft (t3-shell-session-draft session)))
    (cond ((t3-shell-session-thread-id session) `((threadId . ,(t3-shell-session-thread-id session))))
          ;; A side chat runs in its parent's workspace.
          ((plist-get draft :side-parent) `((threadId . ,(plist-get draft :side-parent))))
          ((plist-get draft :project-id)
           `((projectId . ,(plist-get draft :project-id))
             ,@(when-let* ((strategy (plist-get draft :workspace-strategy)))
                 `((workspaceStrategy . ,strategy))))))))

(defun t3-shell-compose-place (session)
  "What a draft of SESSION is written for.
That is its server, its thread or draft project, the project's folder and
the checkout."
  (let ((env (t3-shell-session-env session)) (thread (t3-shell-session-thread session)))
    (list (t3-shell-env-url env) (t3-shell-env-id env) (t3-shell-session-env-id session)
          (t3-shell-compose--scope session) (t3-shell-session-project-id session)
          (alist-get 'workspaceRoot (t3-shell-project env (t3-shell-session-project-id session)))
          (alist-get 'worktreePath thread) (alist-get 'branch thread))))

(defun t3-shell-compose--same-text-p (a b)
  "Whether the prompts A and B are equal, with what their text stands for."
  (and (string= a b)
       (seq-every-p (lambda (property)
                      (let ((pos 0) (same t))
                        (while (and same pos (< pos (length a)))
                          (setq same (equal (get-text-property pos property a) (get-text-property pos property b))
                                pos (when same
                                      (min (next-single-property-change pos property a (length a))
                                           (next-single-property-change pos property b (length b))))))
                        same))
                    '(t3-shell-mention t3-shell-mention-cwd t3-shell-links-records t3-shell-pasted-key))))

(defun t3-shell-compose-same-draft (session)
  "A function telling whether this composer still holds this draft of SESSION.
Get it before a question or a request, and call it after the answer: the
draft may have been edited, sent or moved to another place meanwhile."
  (let ((buffer (current-buffer)) (place (t3-shell-compose-place session))
        (text (t3-shell-prompt-text)) (files (copy-sequence t3-shell-compose--files)))
    (lambda ()
      (and (buffer-live-p buffer)
           (with-current-buffer buffer
             (and (derived-mode-p 't3-shell-mode 't3-shell-viewport-compose-mode)
                  (equal place (t3-shell-compose-place session))
                  (equal files t3-shell-compose--files)
                  (t3-shell-compose--same-text-p text (t3-shell-prompt-text))))))))

(defun t3-shell-compose--sync-cache-checkout (session)
  "Discard cached paths and commands when SESSION changes checkout."
  (let ((scope (t3-shell-compose-place session)))
    (when (and t3-shell-compose--cache-checkout
               (not (equal scope t3-shell-compose--cache-checkout)))
      (setq t3-shell-compose--file-cache nil t3-shell-compose--commands nil
            t3-shell-compose--item-cache nil))
    (setq t3-shell-compose--cache-checkout scope)))

(defvar t3-shell-compose--deadline nil
  "When the completion in progress stops waiting for T3, or nil.
It is 0 once a key ended that completion.")

(defun t3-shell-compose--wait-left ()
  "Seconds the completion in progress may still wait for T3."
  (if t3-shell-compose--deadline (max 0 (- t3-shell-compose--deadline (float-time))) t3-shell-completion-timeout))

(defun t3-shell-compose--ask (env method params)
  "Call METHOD with PARAMS on ENV and wait briefly.
Return nil when that is not possible now."
  (when-let* (((eq (t3-shell-env-state env) 'connected))
              (left (t3-shell-compose--wait-left))
              ((> left 0)))
    (let ((call (lambda ()
                  (condition-case nil
                      (t3-shell-request-sync env method params left)
                    (error nil)))))
      (if non-essential
          (let ((value (while-no-input (list (funcall call)))))
            (if (consp value) (car value)
              (when t3-shell-compose--deadline (setq t3-shell-compose--deadline 0))
              nil))
        (funcall call)))))

(defun t3-shell-compose--call (session method params)
  "Call METHOD for SESSION and wait briefly; nil when that is not possible now."
  (when-let* ((scope (t3-shell-compose--scope session)))
    (t3-shell-compose--ask (t3-shell-session-env session) method (append scope params))))

(defconst t3-shell-compose--file-cache-seconds 15
  "How long a file search answer holds; the agent creates files meanwhile.")

(defun t3-shell-compose--search-files (session query)
  "T3's file matches for QUERY as (CWD PATHS TRUNCATED TIME).
They are kept for `t3-shell-compose--file-cache-seconds'."
  (t3-shell-compose--sync-cache-checkout session)
  (unless t3-shell-compose--file-cache
    (setq t3-shell-compose--file-cache (make-hash-table :test #'equal)))
  (or (when-let* ((entry (gethash query t3-shell-compose--file-cache))
                  ((< (- (float-time) (or (nth 3 entry) (float-time))) t3-shell-compose--file-cache-seconds)))
        entry)
      ;; The thread may move while this waits; the answer belongs to the old place.
      (when-let* ((cache t3-shell-compose--file-cache)
                  (result (t3-shell-compose--call session "draft-search-files" `((query . ,query)))))
        (puthash query (list (alist-get 'cwd result) (append (alist-get 'paths result) nil)
                             (t3-shell-truthy (alist-get 'truncated result)) (float-time))
                 cache))))

;;;; Threads, machines, models, projects and pull requests

(defun t3-shell-compose--items (kind query read)
  "What the menu KIND offers for QUERY, from READ or an answer of a moment ago.
READ returns (KEEP . ITEMS).  With nil KEEP the answer is not final."
  (unless t3-shell-compose--item-cache
    (setq t3-shell-compose--item-cache (make-hash-table :test #'equal)))
  (let* ((key (cons kind query)) (cache t3-shell-compose--item-cache)
         (entry (gethash key cache)))
    (if (and entry (< (- (float-time) (car entry)) t3-shell-compose--file-cache-seconds))
        (cdr entry)
      (pcase-let ((`(,keep . ,items) (funcall read)))
        (when keep (puthash key (cons (float-time) items) cache))
        items))))

(defun t3-shell-compose--mention-items (session query)
  "Threads, machines, models and projects T3 matches to QUERY for SESSION."
  (t3-shell-compose--sync-cache-checkout session)
  (unless (string-empty-p query)
    (t3-shell-compose--items
     'mention query
     (lambda ()
       (let* ((env (t3-shell-session-env session))
              (machines (cl-loop for other in (t3-shell-environments)
                                 when (t3-shell-env-id other)
                                 collect `((environmentId . ,(t3-shell-env-id other))
                                           (label . ,(t3-shell-env-label other)))))
              (result (t3-shell-compose--ask
                       env "composer-mentions"
                       `(,@(when-let* ((id (or (t3-shell-session-thread-id session)
                                               (plist-get (t3-shell-session-draft session) :side-parent))))
                             `((threadId . ,id)))
                         (query . ,query) (machines . ,(vconcat machines)))))
              ;; The threads of a linked machine come from its own server, when it is connected.
              (linked (cl-loop for link in (alist-get 'linked result)
                               for other = (t3-shell-env-by-id (alist-get 'environmentId link))
                               when other append
                               (alist-get 'items (t3-shell-compose--ask
                                                  other "composer-linked-threads"
                                                  `((query . ,query) (home . ,(t3-shell-env-id env))
                                                    (machine . ,(alist-get 'label link))))))))
         ;; Without time left, a machine may be missing.
         (cons (and result (> (t3-shell-compose--wait-left) 0))
               (append (alist-get 'items result) linked)))))))

(defun t3-shell-compose--pull-request-items (session query)
  "Pull requests of SESSION's project that T3 matches to QUERY."
  (t3-shell-compose--sync-cache-checkout session)
  (t3-shell-compose--items
   'pull-request query
   (lambda ()
     (let ((result (t3-shell-compose--call session "composer-pull-requests" `((query . ,query)))))
       (cons (and result (not (t3-shell-truthy (alist-get 'superseded result)))) (alist-get 'items result))))))

(defun t3-shell-compose--label-items (items taken)
  "ITEMS as (LABEL . ITEM) with labels that differ from each other and from TAKEN."
  (let ((labels (copy-sequence taken)))
    (mapcar (lambda (item)
              (let* ((label (alist-get 'label item)) (unique label) (n 1))
                (while (member unique labels) (setq unique (format "%s (%d)" label (cl-incf n))))
                (push unique labels)
                (cons unique item)))
            items)))

(defun t3-shell-compose--item-annotation (item)
  "What ITEM is, for a completion list."
  (when item
    (concat (propertize (concat "  " (string-replace "-" " " (alist-get 'kind item))) 'face 'completions-annotations)
            (when-let* ((detail (t3-shell-string (alist-get 'detail item)))) (concat "  " detail)))))

(defun t3-shell-compose--insert-item (start end item)
  "Put the reference to ITEM in place of the text from START to END."
  (delete-region start end)
  (goto-char start)
  (t3-shell-links--insert-reference (current-buffer) (point) (alist-get 'text item) (alist-get 'records item))
  (if (memq (char-after) '(?\s ?\n)) (forward-char 1) (insert " ")))

(defun t3-shell-compose--instance (session)
  (or (alist-get 'instanceId (alist-get 'modelSelection (t3-shell-session-thread session)))
      (alist-get 'instanceId (plist-get (t3-shell-session-draft session) :model-selection))))

(defun t3-shell-compose--provider-commands (session)
  "The provider's slash commands and skills for SESSION's workspace.
They are cached per provider and checkout."
  (t3-shell-compose--sync-cache-checkout session)
  (let ((instance (t3-shell-compose--instance session)))
    (when instance
      (if (equal instance (car t3-shell-compose--commands))
          (cdr t3-shell-compose--commands)
        (when-let* ((place t3-shell-compose--cache-checkout)
                    (result (t3-shell-compose--call session "composer-commands" `((instanceId . ,instance)))))
          ;; Keep asking while the provider is still discovering its commands.
          (unless (or (t3-shell-truthy (alist-get 'pending result))
                      (not (equal place (t3-shell-compose-place session))))
            (setq t3-shell-compose--commands (cons instance result)))
          result)))))

(defun t3-shell-compose-forget-commands (session)
  "Read SESSION's slash commands and skills again at the next completion."
  (when-let* ((shell (t3-shell-session-buffer session)) ((buffer-live-p shell)))
    (dolist (buffer (list shell (and (fboundp 't3-shell-viewport-buffer) (t3-shell-viewport-buffer shell t))))
      (when buffer (with-current-buffer buffer (setq t3-shell-compose--commands nil))))))

;;;; Completion style: T3 already filtered, so show its matches as they are

(defun t3-shell-compose--passthrough-try (string table pred point)
  "Complete STRING to T3's only match, or to the longest prefix its matches share."
  (let ((all (all-completions string table pred)))
    (cond ((null all) nil)
          ((null (cdr all)) (if (equal (car all) string) t (cons (car all) (length (car all)))))
          (t (let ((common (try-completion "" all)))
               (if (and (stringp common) (string-prefix-p string common) (> (length common) (length string)))
                   (cons common (length common))
                 (cons string point)))))))

(defun t3-shell-compose--passthrough-all (string table pred _point)
  (let ((all (all-completions string table pred)))
    (when all (nconc (copy-sequence all) 0))))

(add-to-list 'completion-styles-alist
             '(t3-shell-passthrough t3-shell-compose--passthrough-try t3-shell-compose--passthrough-all
                                    "Show T3's server-side matches unfiltered."))

(defun t3-shell-compose-file-metadata ()
  "The completion metadata of a table whose matches T3 chose and ordered."
  ;; Orderless setups clear these defaults when they load, which may be after this file.
  (unless (assq 't3-shell-file completion-category-defaults)
    (push '(t3-shell-file (styles t3-shell-passthrough)) completion-category-defaults))
  '(metadata (category . t3-shell-file) (display-sort-function . identity) (cycle-sort-function . identity)))

;;;; Completion at point

(defconst t3-shell-compose-builtin-commands
  '(("model" . "Choose the model") ("clear" . "Start a fresh session with the next message")
    ("fork" . "Fork from the latest response") ("usage-limits" . "Show usage and account limits")
    ("secret" . "Add a key or password without showing it to the chat")
    ("side" . "Ask a side question in a new side chat") ("btw" . "Ask a side question in a new side chat"))
  "Slash commands T3 Shell handles itself, as the stock composer does.")

(defun t3-shell-compose-completion-at-point ()
  "Complete the @, #, / or $ word before point in the T3 prompt.
@ names files, threads, machines, models and projects, # pull requests,
/ commands and $ skills."
  (when-let* ((session t3-shell--session)
              (trigger (t3-shell-compose-trigger)))
    (pcase-let ((`(,kind ,pos ,_query) trigger))
      ;; Asking T3 for commands or files waits, and the transcript above may re-render
      ;; meanwhile: hold the token's start as a marker.
      (let ((start (copy-marker pos)))
        (pcase kind
          ('path (t3-shell-compose--file-capf session start))
          ('pull-request (t3-shell-compose--pull-request-capf session start))
          ('slash (t3-shell-compose--slash-capf session start))
          ('skill (t3-shell-compose--skill-capf session start)))))))

(defun t3-shell-compose--completed-p (session start)
  "A function telling whether a completion for SESSION still ends where it began.
Call it with the text that completion put at START.  The prompt may have been
replaced or have moved to another place since."
  (let ((buffer (current-buffer)) (place (t3-shell-compose-place session)))
    (lambda (text)
      (and (eq buffer (current-buffer))
           (equal place (t3-shell-compose-place session))
           (<= t3-shell--input-start start (+ start (length text)) (point-max))
           (equal text (buffer-substring-no-properties start (+ start (length text))))))))

(defun t3-shell-compose--server-table (matches)
  "A completion table of what MATCHES returns for a string, unfiltered.
T3 already matched the string, fuzzily, so every match is listed as is.
MATCHES waits no longer than `t3-shell-completion-timeout' in all."
  (let (offered asked late)
    (lambda (string pred action)
      (cond
       ((eq action 'metadata) (t3-shell-compose-file-metadata))
       ;; Emacs looks up the name it just inserted.  T3 was asked for the word, not
       ;; for that name, and might not find it.
       ((and (eq action 'lambda) (member string offered)) t)
       ((and (null action) (equal (list string) offered)) t)
       (t (let ((all (if (and late (equal string asked) (< (- (float-time) late) t3-shell-completion-timeout))
                         ;; One key looks here several times: wait once.
                         offered
                       (let ((t3-shell-compose--deadline (+ (float-time) t3-shell-completion-timeout)))
                         (prog1 (funcall matches string)
                           (setq asked string
                                 late (and (> t3-shell-compose--deadline 0) (<= t3-shell-compose--deadline (float-time))
                                           (float-time))))))))
            (setq offered all)
            (pcase action
              ('t (if pred (seq-filter pred all) (copy-sequence all)))
              ;; A match need not start with the word; nil would say there is none.
              ('nil (or (try-completion string all pred) (and all string)))
              (_ (complete-with-action action all string pred)))))))))

(defun t3-shell-compose--file-capf (session start)
  "Complete the @ word at START for SESSION: files, and what else T3 can name.
Files come first in a word that looks like a path, the others otherwise."
  (let* ((buffer (current-buffer))
         (completed (t3-shell-compose--completed-p session start))
         (labelled nil)
         (matches (lambda (string)
                    (with-current-buffer buffer
                      (let ((paths (and (t3-shell-compose--scope session)
                                        (nth 1 (t3-shell-compose--search-files session string))))
                            (items (t3-shell-compose--mention-items session string)))
                        (setq labelled (t3-shell-compose--label-items items paths))
                        (if (string-match-p "[/.]" string)
                            (append paths (mapcar #'car labelled))
                          (append (mapcar #'car labelled) paths)))))))
    (list (1+ start) (point) (t3-shell-compose--server-table matches)
          :exclusive 'no
          :annotation-function (lambda (name) (t3-shell-compose--item-annotation (cdr (assoc name labelled))))
          :company-kind (lambda (name)
                          (pcase (alist-get 'kind (cdr (assoc name labelled)))
                            ('nil 'file) ("project" 'folder) (_ 'reference)))
          :exit-function
          (lambda (name status)
            (when (and (memq status '(finished exact sole)) (funcall completed (concat "@" name)))
              (let ((item (cdr (assoc name labelled))) (end (+ start 1 (length name))))
                (cond ((not item) (t3-shell-compose--mark-mention session start name (eq status 'exact)))
                      ((not (eq status 'exact)) (t3-shell-compose--insert-item start end item)))))))))

(defun t3-shell-compose--pull-request-capf (session start)
  "Complete the # word at START with the pull requests of SESSION's project."
  (when (t3-shell-compose--scope session)
    (let* ((buffer (current-buffer))
           (completed (t3-shell-compose--completed-p session start))
           (labelled nil)
           (matches (lambda (string)
                      (with-current-buffer buffer
                        (setq labelled (t3-shell-compose--label-items
                                        (t3-shell-compose--pull-request-items session (string-remove-prefix "#" string)) nil))
                        (mapcar #'car labelled)))))
      (list (copy-marker start) (point) (t3-shell-compose--server-table matches)
            :exclusive 'no
            :annotation-function (lambda (name) (t3-shell-compose--item-annotation (cdr (assoc name labelled))))
            :company-kind (lambda (_) 'reference)
            :exit-function
            (lambda (name status)
              (let ((item (cdr (assoc name labelled))) (end (+ start (length name))))
                (when (and item (memq status '(finished sole)) (funcall completed name))
                  (t3-shell-compose--insert-item start end item))))))))

(defun t3-shell-compose--mark-mention (session start path &optional open)
  "Turn the `@PATH' token at START into a mention of PATH.
When OPEN is non-nil, more may be typed to name a longer path."
  (t3-shell-compose--sync-cache-checkout session)
  (let* ((end (+ start 1 (length path)))
         (cwd (car (seq-some (lambda (entry) (and (member path (nth 1 entry)) entry))
                             (and t3-shell-compose--file-cache
                                  (hash-table-values t3-shell-compose--file-cache))))))
    (when (and cwd (equal (buffer-substring-no-properties start (min end (point-max))) (concat "@" path)))
      ;; Not rear-sticky: text typed after the mention is no part of it.
      (add-text-properties start end `(t3-shell-mention ,path t3-shell-mention-cwd ,cwd rear-nonsticky t
                                       face t3-shell-mention font-lock-face t3-shell-mention
                                       help-echo ,(format "Mention of %s" path)))
      (unless open
        (when (or (= end (point-max)) (not (memq (char-after end) '(?\s ?\n))))
          (save-excursion (goto-char end) (insert " ")))
        (when (= (point) end) (forward-char 1))))))

(defun t3-shell-compose-fresh-available (session)
  "Whether /clear can arm a fresh session for SESSION, as in stock ChatView.
The thread needs messages, the server the `freshContext' capability, and nothing
may wait for an answer."
  (and (t3-shell-session-thread-id session)
       (t3-shell-truthy (alist-get 'freshContext (t3-shell-env-capabilities (t3-shell-session-env session))))
       (> (length (alist-get 'messages (t3-shell-session-projection session))) 0)
       (not (memq (t3-shell-session-status session) '(blocked)))))

(defun t3-shell-compose--local-command-p (session name)
  "Whether SESSION can run NAME, either fork or usage-limits, locally."
  (let ((shell (t3-shell-session-buffer session)) (env (t3-shell-session-env session)))
    (and (buffer-live-p shell) (not (buffer-local-value 't3-shell-compose--editing shell))
         (not t3-shell-compose--files) (t3-shell-env-ready-p env)
         (or (not (t3-shell-session-env-id session)) (equal (t3-shell-session-env-id session) (t3-shell-env-id env)))
         (pcase name
           ("fork" (and (t3-shell-session-thread-id session)
                        (not (eq 'blocked (t3-shell-session-status session)))
                        (not (seq-some (lambda (r) (equal "pending" (alist-get 'status r)))
                                       (alist-get 'runtimeRequests (t3-shell-session-projection session))))
                        (seq-some #'t3-shell-lifecycle--completed-response-p
                                  (alist-get 'visibleTurnItems (t3-shell-session-projection session)))))
           ("usage-limits" (seq-contains-p (alist-get 'usageLimitInstances (buffer-local-value 't3-shell--launch-options shell))
                                           (t3-shell-compose--instance session) #'equal))))))

(defun t3-shell-compose-available-builtins (session)
  "Built-in commands SESSION offers now, without making a server request."
  (seq-remove (lambda (c)
                (pcase (car c)
                  ((or "side" "btw") (not (t3-shell-session-thread-id session)))
                  ((or "fork" "usage-limits") (not (t3-shell-compose--local-command-p session (car c))))
                  ("secret" (not (t3-shell-env-has-p (t3-shell-session-env session) "secrets.storePasted")))
                  ("clear" (not (t3-shell-compose-fresh-available session)))))
              t3-shell-compose-builtin-commands))

(defun t3-shell-compose--slash-entries (session start)
  "Slash menu entries (NAME DESCRIPTION KIND) for a `/' token at START.
Provider commands, /side, /btw and /clear work only at the prompt start;
T3's /clear replaces the provider's.  /fork, /usage-limits and the provider's
/compact need an otherwise empty prompt."
  (let* ((provider (t3-shell-compose--provider-commands session))
         (at-start (string-blank-p (buffer-substring-no-properties t3-shell--input-start start)))
         (alone (and at-start (null t3-shell-compose--files)
                     (string-blank-p (buffer-substring-no-properties
                                      (save-excursion (goto-char start) (skip-chars-forward "^ \t\n") (point))
                                      (point-max)))))
         (builtins (seq-filter (lambda (c) (pcase (car c)
                                            ((or "side" "btw" "clear") at-start)
                                            ((or "fork" "usage-limits") alone)
                                            (_ t)))
                               (t3-shell-compose-available-builtins session)))
         (entries (append
                   (mapcar (lambda (c) (list (car c) (cdr c) 'builtin)) builtins)
                   (when at-start
                     (delq nil
                           (mapcar (lambda (c)
                                     (let ((name (alist-get 'name c)))
                                       (unless (or (member name '("fork" "usage-limits"))
                                                   (and (equal name "clear") (assoc "clear" builtins))
                                                   (and (equal name "compact") (not alone)))
                                         (list name (t3-shell-string (or (alist-get 'description c) (alist-get 'hint c)))
                                               'provider))))
                                   (alist-get 'slashCommands provider))))
                   (when t3-shell-skills-in-slash-menu
                     (mapcar (lambda (s) (list (alist-get 'name s) (t3-shell-string (alist-get 'description s)) 'skill))
                             (alist-get 'skills provider))))))
    ;; One entry per name (case-insensitive, trimmed): built-in > provider > skill.
    (cl-remove-duplicates entries :key (lambda (e) (downcase (string-trim (car e))))
                          :test #'equal :from-end t)))

(defun t3-shell-compose--slash-capf (session start)
  (let* ((completed (t3-shell-compose--completed-p session start))
         (entries (t3-shell-compose--slash-entries session start)))
    (list (1+ start) (point) (mapcar #'car entries)
          :exclusive 'no
          :annotation-function
          (lambda (name)
            (when-let* ((entry (assoc name entries)))
              (concat (propertize (pcase (nth 2 entry) ('skill "  skill") ('builtin "  T3") (_ "  command"))
                                  'face 'completions-annotations)
                      (if (string-empty-p (or (nth 1 entry) "")) "" (concat "  " (nth 1 entry))))))
          :exit-function
          (lambda (name status)
            ;; `exact' says that a longer name begins with this one.
            (when (and (memq status '(finished sole)) (funcall completed (concat "/" name)))
              (let ((entry (assoc name entries)) (end (+ start 1 (length name))))
                (pcase (nth 2 entry)
                  ('skill (t3-shell-compose--replace-token start end (concat "$" name " ")))
                  ('builtin
                   (if (member name '("side" "btw"))
                       ;; Like stock: keep the command and type the question after it.
                       (t3-shell-compose--replace-token start end (concat "/" name " "))
                     (t3-shell-compose--replace-token start end "")
                     (let ((buffer (current-buffer)))
                              (t3-shell--continue-later (lambda ()
                                                          (when (buffer-live-p buffer)
                                                            (with-current-buffer buffer
                                                              (t3-shell-compose-run-builtin name))))))))
                  (_ (t3-shell-compose--replace-token start end (concat "/" name " "))))))))))

(defun t3-shell-compose--skill-capf (session start)
  (let ((completed (t3-shell-compose--completed-p session start))
        (skills (alist-get 'skills (t3-shell-compose--provider-commands session))))
    (list (1+ start) (point) (mapcar (lambda (s) (alist-get 'name s)) skills)
          :exclusive 'no
          :annotation-function
          (lambda (name)
            (when-let* ((skill (seq-find (lambda (s) (equal (alist-get 'name s) name)) skills))
                        (description (t3-shell-string (alist-get 'description skill))))
              (concat "  " (propertize description 'face 'completions-annotations))))
          :exit-function
          (lambda (name status)
            (when (and (memq status '(finished sole)) (funcall completed (concat "$" name)))
              (t3-shell-compose--replace-token start (+ start 1 (length name)) (concat "$" name " ")))))))

(defun t3-shell-compose--replace-token (start end replacement)
  "Put REPLACEMENT in place of the completed text from START to END."
  (delete-region start end)
  (goto-char start)
  (insert (if (string-empty-p replacement) replacement
            (propertize replacement 'face 't3-shell-command-token 'font-lock-face 't3-shell-command-token)))
  ;; Avoid a double space when the replacement ends in one.
  (when (and (string-suffix-p " " replacement) (eq (char-after) ?\s)) (delete-char 1)))

(defun t3-shell-compose-run-builtin (name)
  "Run built-in slash command NAME on the current thread or draft."
  (pcase name
    ("model" (call-interactively #'t3-shell-set-model))
    ("secret" (t3-shell-add-secret))
    ((or "fork" "usage-limits")
     (let ((session (t3-shell-current-session)))
       (unless (t3-shell-compose--local-command-p session name) (user-error "/%s is no longer available" name))
       (if (equal name "fork") (t3-shell-fork) (t3-shell-usage (t3-shell-session-env session)))))
    ;; A compose page completes these too; the session is the shell's.
    ("clear" (with-current-buffer (t3-shell-session-buffer (t3-shell-current-session))
               (setq t3-shell-compose--fresh t)
               (t3-shell-rerender))
     (force-mode-line-update))))

(defun t3-shell-compose-side-question (text)
  "The question in TEXT when it is `/side QUESTION' or `/btw QUESTION', else nil."
  (when (string-match "\\`/\\(?:side\\|btw\\)\\(?:[ \t\n]+\\(\\(?:.\\|\n\\)*\\)\\)?\\'" text)
    (string-trim (or (match-string 1 text) ""))))

(defun t3-shell-compose-builtin-at-submit (text &optional session)
  "The built-in command name when TEXT is exactly one SESSION offers, else nil."
  (let ((text (string-trim text)))
    (when (string-match "\\`/\\([a-z-]+\\)\\'" text)
      (let ((name (match-string 1 text)))
        (when (member (downcase name) '("fork" "usage-limits")) (setq name (downcase name)))
        (car (assoc name (if session (t3-shell-compose-available-builtins session) t3-shell-compose-builtin-commands)))))))

;;;; Mentions in the prompt

(defun t3-shell-compose-mentions ()
  "Return (CWD . PATHS) for the intact mentions in the input, or nil."
  (save-restriction
    (widen)
    (let ((pos t3-shell--input-start) (end (point-max)) cwd paths)
      (while (< pos end)
        (let ((next (next-single-property-change pos 't3-shell-mention nil end))
              (path (get-text-property pos 't3-shell-mention)))
          (when (and path (equal (buffer-substring-no-properties pos next) (concat "@" path))
                     ;; What follows may make it another path.
                     (not (save-excursion (goto-char next) (looking-at-p "[A-Za-z0-9_/-]\\|\\.[A-Za-z0-9]"))))
            (let ((here (get-text-property pos 't3-shell-mention-cwd)))
              (when (and cwd (not (equal cwd here)))
                (user-error "Mentions come from two workspaces; remove the older ones"))
              (setq cwd here)
              (cl-pushnew path paths :test #'equal)))
          (setq pos next)))
      (and paths (cons cwd (nreverse paths))))))

;;;; Attachments

(defun t3-shell-compose-bind-attachment-keys (map)
  "Add the common attachment commands to composer keymap MAP.
Dictation is a thread command: \\<t3-shell-mode-map>\\[t3-shell-dictate]."
  (define-key map (kbd "C-c C-f") #'t3-shell-attach-file)
  (define-key map (kbd "C-c C-y") #'t3-shell-paste-image)
  (define-key map (kbd "C-c M-p") #'t3-shell-attach-screenshot)
  (define-key map (kbd "C-c C-d") #'t3-shell-detach)
  (define-key map [remap yank] #'t3-shell-yank))

;;;; Lists in the prompt

(defun t3-shell-compose--continue-list ()
  "Start the next item when a newline is typed in a Markdown list.
After an empty item, end the list instead.  Pasted text is left alone."
  (when (and (eq last-command-event ?\n) (> (point) t3-shell--input-start))
    (save-restriction
      (narrow-to-region t3-shell--input-start (point-max))
      (when (save-excursion
              (forward-line -1)
              (looking-at "\\([ \t]*\\)\\(?:\\([-*+]\\)\\|\\([0-9]+\\)\\([.)]\\)\\)\\(?: \\(.*\\)\\)?$"))
        ;; `newline' may have trimmed the space after an empty item's marker.
        (if (and (eolp) (string-blank-p (or (match-string 5) ""))) (delete-region (match-beginning 0) (match-end 0))
          (let ((marker (concat (match-string-no-properties 1)
                                (or (match-string-no-properties 2)
                                    (format "%d%s" (1+ (string-to-number (match-string 3))) (match-string-no-properties 4)))
                                " ")))
            ;; `electric-indent-mode' may have indented the line already.
            (delete-region (pos-bol) (point))
            (insert marker)))))))

(defun t3-shell-compose-continue-lists ()
  "Continue lists in this composer buffer when a newline is typed."
  (add-hook 'post-self-insert-hook #'t3-shell-compose--continue-list 90 t))

;;;; Staging files

(defun t3-shell-compose-setup-attachments ()
  "Stage dropped files and pasted images in this composer buffer only."
  (add-to-list (make-local-variable 'dnd-protocol-alist) '("^file:" . t3-shell-compose-drop))
  (yank-media-handler "image/.*" #'t3-shell-compose--yank-image))

(defun t3-shell-compose--stage (path &optional temp)
  (let ((path (expand-file-name path)))
    (unless (and (not (file-remote-p path)) (file-regular-p path) (file-readable-p path))
      (user-error "Select a readable local file"))
    (unless (seq-find (lambda (f) (equal (plist-get f :path) path)) t3-shell-compose--files)
      (setq t3-shell-compose--files
            (append t3-shell-compose--files
                    (list (list :path path :temp temp
                                :mime (or (mailcap-file-name-to-mime-type path) "application/octet-stream"))))))
    (t3-shell-compose--show-files)
    (message "Attached %s" (file-name-nondirectory path))))

(defun t3-shell-compose--require-composer ()
  "Signal a `user-error' unless this buffer is a T3 shell or viewport composer."
  (unless (derived-mode-p 't3-shell-mode 't3-shell-viewport-compose-mode)
    (t3-shell--need-shell)))

(defun t3-shell-attach-file (file)
  "Attach local FILE to the next prompt."
  (interactive (progn (t3-shell-compose--require-composer)
                      (list (read-file-name "Attach file: " nil nil t)))
               t3-shell-mode t3-shell-viewport-compose-mode)
  (t3-shell-compose--stage file))

(defun t3-shell-compose--temp-file (suffix &optional prefix)
  ;; Stage in the buffer that will actually send: a viewport may be closed
  ;; before the helper reads the file or before an upload failure is retried.
  (with-current-buffer (or t3-shell-compose--clipboard-owner (current-buffer))
    (unless (and t3-shell-compose--temp-dir (file-directory-p t3-shell-compose--temp-dir))
      (setq t3-shell-compose--temp-dir (make-temp-file "t3-shell-attach-" t)))
    (make-temp-file (expand-file-name (or prefix "clipboard-") t3-shell-compose--temp-dir) nil suffix)))

(defun t3-shell-compose--temp-dir-for (prefix)
  "A new directory under this buffer's clipboard directory, named from PREFIX."
  (unless (and t3-shell-compose--temp-dir (file-directory-p t3-shell-compose--temp-dir))
    (setq t3-shell-compose--temp-dir (make-temp-file "t3-shell-attach-" t)))
  (make-temp-file (expand-file-name prefix t3-shell-compose--temp-dir) t))

(defun t3-shell-compose--yank-image (mime data)
  "`yank-media' handler: stage image DATA of type MIME."
  (let ((file (t3-shell-compose--temp-file
               (concat "." (pcase (symbol-name mime) ("image/jpeg" "jpg") ("image/gif" "gif") ("image/webp" "webp") (_ "png"))))))
    (let ((coding-system-for-write 'binary)) (write-region data nil file nil 'silent))
    (t3-shell-compose--stage file t)))

;; PROVIDER_SEND_TURN_MAX_INPUT_CHARS.  T3 counts quoted replies in full, which
;; only it can do; it then refuses the prompt itself.
(defconst t3-shell-compose--max-length 120000
  "How many characters T3 takes in one prompt.")

(defun t3-shell-compose-check-length ()
  "Refuse to send this composer's prompt when it is longer than T3 takes.
Offer to attach it as a text file, which leaves room to say what it is."
  (let* ((text (string-trim (substring-no-properties (t3-shell-prompt-text))))
         ;; T3 counts UTF-16 units.
         (excess (and (> (* 2 (length text)) t3-shell-compose--max-length)
                      (- (+ (length text) (cl-count-if (lambda (char) (> char #xffff)) text)) t3-shell-compose--max-length))))
    (when (and excess (> excess 0))
      (let ((problem (format "The prompt is %s characters over T3's limit of 120,000"
                             (replace-regexp-in-string "\\([0-9]\\)\\(\\(?:[0-9]\\{3\\}\\)+\\)\\'" "\\1,\\2" (number-to-string excess)))))
        (unless (and (not t3-shell-compose--editing)
                     (let ((same (t3-shell-compose-same-draft (t3-shell-current-session))))
                       (prog1 (y-or-n-p (concat problem ".  Attach its text as a file? "))
                         (unless (funcall same) (user-error "The draft changed meanwhile; nothing was attached or sent")))))
          (user-error "%s; not sent" problem))
        (let ((file (t3-shell-compose--temp-file ".txt" "prompt-")) (coding-system-for-write 'utf-8-unix))
          (write-region (substring-no-properties (t3-shell-prompt-text)) nil file nil 'silent)
          (t3-shell-compose--stage file t)
          (save-restriction (widen) (delete-region t3-shell--input-start (point-max)))
          (user-error "Attached the prompt as %s.  Say what to do with it, then send" (file-name-nondirectory file)))))))

(defun t3-shell-paste-image ()
  "Attach the image on the clipboard."
  (interactive nil t3-shell-mode t3-shell-viewport-compose-mode)
  (t3-shell-compose--require-composer)
  (if-let* ((pngpaste (and (eq system-type 'darwin) (executable-find "pngpaste"))))
      (let ((file (t3-shell-compose--temp-file ".png")))
        (unless (eq 0 (call-process pngpaste nil nil nil file))
          (delete-file file)
          (user-error "No image on the clipboard"))
        (t3-shell-compose--stage file t))
    (yank-media)))

(defun t3-shell-attach-screenshot ()
  "Select a part of the screen and attach a picture of it to the next prompt.
`t3-shell-screenshot-command' takes it.  Emacs stays usable meanwhile."
  (interactive nil t3-shell-mode t3-shell-viewport-compose-mode)
  (t3-shell-compose--require-composer)
  (unless (executable-find (car t3-shell-screenshot-command))
    (user-error "No program %s; see `t3-shell-screenshot-command'" (car t3-shell-screenshot-command)))
  (let ((composer (current-buffer))
        (file (t3-shell-compose--temp-file ".png" "screenshot-"))
        (output (generate-new-buffer " *t3-shell-screenshot*" t)))
    (make-process
     :name "t3-shell-screenshot" :command (append t3-shell-screenshot-command (list file))
     :buffer output :connection-type 'pipe :noquery t
     :sentinel
     (lambda (process _event)
       (unless (process-live-p process)
         (let ((said (with-current-buffer output (string-trim (buffer-string)))))
           (kill-buffer output)
           (if (and (buffer-live-p composer) (eq 0 (process-exit-status process))
                    (> (or (file-attribute-size (file-attributes file)) 0) 0))
               (with-current-buffer composer
                 (t3-shell-compose--stage file t)
                 ;; The compose page may have given way to a page to read.
                 (when (derived-mode-p 't3-shell-viewport-view-mode) (t3-shell-viewport-park-files)))
             (ignore-errors (delete-file file))
             ;; Leaving the selection with Escape is no failure.
             (message "No screenshot attached%s" (if (string-empty-p said) "" (concat ": " said))))))))))

(defun t3-shell-compose--clipboard-text-p ()
  "Whether the clipboard holds text."
  (seq-some (lambda (type)
              (when-let* ((text (ignore-errors (gui-get-selection 'CLIPBOARD type))))
                (and (stringp text) (not (string-empty-p text)))))
            (if (eq window-system 'mac) '(NSStringPboardType) '(UTF8_STRING STRING))))

(defun t3-shell-yank (&optional arg)
  "Attach the image on the clipboard, or `yank' when it holds text or no image.
A yanked T3 thread link or reference becomes a reference the send carries.
ARG is as in `yank'.  From the transcript it goes to the end of the prompt."
  (interactive "P" t3-shell-mode t3-shell-viewport-compose-mode)
  (unless (and (null arg) (display-graphic-p) (not (t3-shell-compose--clipboard-text-p))
               (condition-case nil (progn (t3-shell-paste-image) t) (user-error nil)))
    (when (and t3-shell--input-start (< (point) t3-shell--input-start)) (goto-char (point-max)))
    (yank arg)
    (unless arg
      (t3-shell-links-adopt-yank (mark t) (point))
      (t3-shell-secret-notice-yank (mark t) (point)))))
(put 't3-shell-yank 'delete-selection 'yank)

(defun t3-shell-compose-check-keys (&optional verb)
  "Refuse to use this prompt while it holds a pasted key.
VERB is as in `t3-shell-secret-check-prompt'."
  (when (save-restriction (widen) (text-property-not-all t3-shell--input-start (point-max) 't3-shell-pasted-key nil))
    (t3-shell-secret-check-prompt verb)))

(defun t3-shell-compose-drop (uri _action)
  "`dnd-protocol-alist' handler: attach the dropped local file at URI."
  (when-let* ((file (dnd-get-local-file-name uri t)))
    (t3-shell-compose--stage file)
    'private))

(defun t3-shell-compose--retained-files ()
  "Files still needed by failed sends that have not reached the stash."
  (cl-loop for (_buffer . composition) in t3-shell-compose--unsaved
           append (plist-get composition :files)))

(defun t3-shell-compose--retained-dir-p (dir)
  "Whether a recovery entry owns files in the buffer temp directory DIR."
  (seq-some (lambda (entry) (equal dir (plist-get (cdr entry) :buffer-temp-dir)))
            t3-shell-compose--unsaved))

(defun t3-shell-compose--cleanup-temp-file (file &optional remaining)
  "Delete temp FILE and remove its owned :temp-dir when no REMAINING file uses it."
  (setq remaining (append remaining (t3-shell-compose--retained-files)))
  (when (and (plist-get file :temp)
             (not (seq-some (lambda (other) (equal (plist-get file :path) (plist-get other :path))) remaining)))
    (ignore-errors (delete-file (plist-get file :path)))
    (when-let* ((dir (plist-get file :temp-dir)))
      ;; Restored stash copies live in numbered slots.  Other slots can
      ;; belong to a parked draft or a send that has not settled yet.
      (let ((slot (directory-file-name (file-name-directory (plist-get file :path)))))
        (when (equal (file-name-directory slot) (file-name-as-directory dir))
          (ignore-errors (delete-directory slot))))
      (unless (seq-some (lambda (other) (equal (plist-get other :temp-dir) dir)) remaining)
        (ignore-errors (delete-directory dir))))))

(defun t3-shell-compose-file-names (files)
  "The names of staged FILES, for a sentence."
  (mapconcat (lambda (file) (file-name-nondirectory (plist-get file :path))) files ", "))

(defun t3-shell-compose--show-files ()
  "Show this draft's attachments, also on the card of a question they answer."
  (t3-shell-rerender)
  ;; A page has no card of its own: its shell draws it.
  (when-let* ((session (bound-and-true-p t3-shell-viewport--session))) (t3-shell--emit "answers-picked" session))
  (force-mode-line-update))

(defun t3-shell-compose--viewport (shell)
  "The viewport of SHELL if it has one."
  (and (buffer-live-p shell) (fboundp 't3-shell-viewport-buffer) (t3-shell-viewport-buffer shell t)))

(defun t3-shell-compose-draft-files (session)
  "The files staged in SESSION's draft: at its prompt or on its compose page.
Those of a queued prompt that is edited at the prompt are no part of it."
  (when-let* ((shell (t3-shell-session-buffer session)) ((buffer-live-p shell)))
    (let ((viewport (t3-shell-compose--viewport shell)))
      (append (unless (buffer-local-value 't3-shell-compose--editing shell) (buffer-local-value 't3-shell-compose--files shell))
              (when viewport
                (append (buffer-local-value 't3-shell-compose--files viewport)
                        (plist-get (buffer-local-value 't3-shell-viewport--compose-snapshot viewport) :files)))))))

(defun t3-shell-compose-take-files (session files)
  "Take FILES out of SESSION's draft and return them as a composition.
They belong to one request then: `t3-shell-compose-settle-files' ends it."
  (let* ((shell (t3-shell-session-buffer session)) (viewport (t3-shell-compose--viewport shell)))
    (dolist (buffer (delq nil (list shell viewport)))
      (with-current-buffer buffer
        (setq t3-shell-compose--files (seq-difference t3-shell-compose--files files #'eq))))
    (when viewport
      (with-current-buffer viewport
        (when-let* ((parked t3-shell-viewport--compose-snapshot))
          (let ((left (seq-difference (plist-get parked :files) files #'eq)))
            (setq t3-shell-viewport--compose-snapshot
                  (and (or left (not (string-blank-p (or (plist-get parked :string) ""))))
                       (plist-put (copy-sequence parked) :files left)))))))
    (with-current-buffer shell
      (cl-incf t3-shell-compose--sending)
      (prog1 (list :string "" :text "" :files files :thread (t3-shell-session-thread-id session)
                   :buffer-temp-dir t3-shell-compose--temp-dir)
        (t3-shell--emit "answers-picked" session)))))

(defun t3-shell-compose--give-back (files draft)
  "FILES before those of DRAFT, each file once.
The user may have attached one again meanwhile."
  (append files (seq-remove (lambda (file) (seq-some (lambda (back) (equal (plist-get back :path) (plist-get file :path))) files))
                            draft)))

(defun t3-shell-compose-settle-files (session composition failure)
  "End the request that took COMPOSITION's files from SESSION's draft.
With FAILURE they go back to it, wherever it is by now."
  (let ((shell (t3-shell-session-buffer session)) (files (plist-get composition :files)))
    (if (not (and failure (buffer-live-p shell))) (t3-shell-compose-settle shell composition failure)
      (let ((viewport (t3-shell-compose--viewport shell)))
        (plist-put composition :settled t)
        (with-current-buffer shell
          (setq t3-shell-compose--sending (max 0 (1- t3-shell-compose--sending))))
        (cond
         ((and viewport (with-current-buffer viewport (derived-mode-p 't3-shell-viewport-compose-mode)))
          (with-current-buffer viewport (setq t3-shell-compose--files (t3-shell-compose--give-back files t3-shell-compose--files))))
         ((and viewport (buffer-local-value 't3-shell-viewport--compose-snapshot viewport))
          (with-current-buffer viewport
            (setq t3-shell-viewport--compose-snapshot
                  (plist-put (copy-sequence t3-shell-viewport--compose-snapshot) :files
                             (t3-shell-compose--give-back files (plist-get t3-shell-viewport--compose-snapshot :files))))))
         (t (with-current-buffer shell
              (if-let* ((editing t3-shell-compose--editing))
                  (plist-put editing :stash-files (t3-shell-compose--give-back files (plist-get editing :stash-files)))
                (setq t3-shell-compose--files (t3-shell-compose--give-back files t3-shell-compose--files)))))))
      (t3-shell--emit "answers-picked" session))))

(defun t3-shell-compose--staged-choices (files)
  "Build unique (LABEL . FILE) choices for staged FILES."
  (let ((counts (make-hash-table :test #'equal)))
    (dolist (f files)
      (let ((base (file-name-nondirectory (plist-get f :path))))
        (puthash base (1+ (gethash base counts 0)) counts)))
    (cl-loop for f in files
             collect
             (let* ((path (plist-get f :path))
                    (base (file-name-nondirectory path)))
               (cons (if (= 1 (gethash base counts))
                         base
                       (format "%s (%s)" base (abbreviate-file-name (file-name-directory path))))
                     f)))))

(defun t3-shell-detach ()
  "Remove a staged attachment, or a stored one while editing a queued prompt.
A lone attachment goes without asking; with several, one choice removes all."
  (interactive nil t3-shell-mode t3-shell-viewport-compose-mode)
  (t3-shell-compose--require-composer)
  (let* ((staged (t3-shell-compose--staged-choices t3-shell-compose--files))
         (stored (mapcar (lambda (a) (cons (format "%s (stored)" (alist-get 'name a)) a))
                         (plist-get t3-shell-compose--editing :stored)))
         (all (append staged stored))
         ;; The selected string must identify one item even when names match.
         (choices (cl-loop for (label . item) in all for n from 1
                           collect (cons (format "%d. %s" n label) item))))
    (unless choices (user-error "No attachments"))
    (let ((chosen (cond ((null (cdr all)) (list (cdar all)))
                        (t (let ((choice (t3-shell-read-choice
                                          "Remove attachment: "
                                          (append choices (list (cons (format "All attachments (%d)" (length all)) 'all))))))
                             (if (assoc choice choices) (list (cdr (assoc choice choices))) (mapcar #'cdr all)))))))
      (dolist (item chosen)
        (if (memq item (mapcar #'cdr staged))
            (progn (setq t3-shell-compose--files (remq item t3-shell-compose--files))
                   (t3-shell-compose--cleanup-temp-file item t3-shell-compose--files))
          (plist-put t3-shell-compose--editing :stored (remq item (plist-get t3-shell-compose--editing :stored)))))
      (t3-shell-compose--show-files)
      (message (if (cdr chosen) "Removed %d attachments" "Removed %s")
               (if (cdr chosen) (length chosen) (car (rassq (car chosen) all)))))))

(defun t3-shell-compose-block ()
  "A transcript block listing staged attachments and an edit in progress, or nil."
  (let ((stored (plist-get t3-shell-compose--editing :stored)))
    (when (or t3-shell-compose--files t3-shell-compose--editing t3-shell-compose--fresh t3-shell-compose--stashed)
      (concat
       (when t3-shell-compose--stashed
         (concat (propertize "  ◈ An unsent prompt of this thread is in the stash" 'face 't3-shell-fragment-label)
                 (propertize (substitute-command-keys
                              "  \\<t3-shell-mode-map>\\[t3-shell-stash] at the empty prompt restores it")
                             'face 't3-shell-dim)
                 "\n"))
       (when t3-shell-compose--fresh
         (concat (propertize "  ↺ Your next message starts a fresh session" 'face 't3-shell-fragment-label)
                 (propertize (substitute-command-keys
                              "  \\<t3-shell-mode-map>\\[t3-shell-cancel-edit] keeps the current session")
                             'face 't3-shell-dim)
                 "\n"))
       (when t3-shell-compose--editing
         (concat (propertize "  ✎ Editing a queued prompt" 'face 't3-shell-fragment-label)
                 (propertize (substitute-command-keys
                              "  \\<t3-shell-mode-map>\\[t3-shell-return] saves · \\[t3-shell-cancel-edit] cancels")
                             'face 't3-shell-dim)
                 "\n"))
       (when (or stored t3-shell-compose--files)
         (concat (propertize "  ◈ " 'face 't3-shell-dim)
                 (mapconcat (lambda (name) (propertize name 'face 't3-shell-fragment-label))
                            (append (mapcar (lambda (a) (alist-get 'name a)) stored)
                                    (mapcar (lambda (f) (file-name-nondirectory (plist-get f :path)))
                                            t3-shell-compose--files))
                            "  ")
                 (propertize (substitute-command-keys "  \\<t3-shell-mode-map>\\[t3-shell-detach] removes")
                             'face 't3-shell-dim)
                 "\n"))
       "\n"))))

;;;; Prompt history

(defvar-local t3-shell-compose--history nil
  "Prompt history being cycled in this composer, or nil.
A plist (:items ITEMS :index INDEX :draft DRAFT :shown SHOWN): ITEMS are
the prompts, newest first; INDEX the one shown; DRAFT the unsent text the
cycle started from, with its properties; SHOWN the text history put in
the composer.")
;; The viewport switches between its view and compose modes.
(put 't3-shell-compose--history 'permanent-local t)

(defun t3-shell-compose-prompt-history (session)
  "SESSION's prompts, newest first, without repeats.
Prompts sent from its shell come first, then those the thread has loaded."
  (let ((seen (make-hash-table :test #'equal)) (prompts '())
        (shell (t3-shell-session-buffer session)))
    (dolist (text (append (when-let* (((buffer-live-p shell)) (ring (buffer-local-value 't3-shell--input-ring shell)))
                            (ring-elements ring))
                          (let (texts)
                            (dolist (row (alist-get 'visibleTurnItems (t3-shell-session-projection session)))
                              (let ((item (alist-get 'item row)))
                                (when (equal (alist-get 'type item) "user_message")
                                  (when-let* ((text (t3-shell-string (alist-get 'text item))))
                                    (push (t3-shell-ui-strip-bootstrap text) texts)))))
                            texts)))
      (let ((key (string-trim text)))
        (unless (or (string-empty-p key) (gethash key seen))
          (puthash key t seen)
          (push text prompts))))
    (nreverse prompts)))

(defun t3-shell-compose--history-end ()
  "End this composer's history cycle; its unsent draft goes to the kill ring."
  (when-let* ((draft (plist-get t3-shell-compose--history :draft)) ((not (string-blank-p draft))))
    (kill-new (substring-no-properties (t3-shell-secret-redact draft)))
    (message "Your earlier draft is in the kill ring"))
  (setq t3-shell-compose--history nil))

(defun t3-shell-compose--history-start (session)
  "The history cycle in progress, or a new one of SESSION's prompts.
Text edited since history put it there becomes the new draft; the draft
it replaces goes to the kill ring."
  (let ((text (t3-shell-prompt-text)))
    (if (and t3-shell-compose--history (equal (plist-get t3-shell-compose--history :shown) text))
        t3-shell-compose--history
      (t3-shell-compose--history-end)
      ;; Only `t3-shell-compose--history-show' commits a new cycle.
      (list :items (t3-shell-compose-prompt-history session) :index -1 :draft text))))

(defun t3-shell-compose--history-show (history index)
  "Show prompt INDEX of HISTORY, or its draft when INDEX is -1."
  (let ((text (if (< index 0) (plist-get history :draft) (nth index (plist-get history :items)))))
    (save-restriction
      (widen)
      (delete-region t3-shell--input-start (point-max))
      (goto-char (point-max))
      (insert text))
    (setq t3-shell-compose--history
          (and (>= index 0)
               (plist-put (plist-put history :index index)
                          :shown (t3-shell-prompt-text))))))

(defun t3-shell-compose-history-move (n session)
  "Show SESSION's Nth earlier prompt in place of the draft, which is kept.
A negative N moves to later prompts and, past the newest, back to the draft."
  (let* ((history (t3-shell-compose--history-start session))
         (index (+ (plist-get history :index) n)))
    (cond ((>= index (length (plist-get history :items))) (user-error "No earlier prompt"))
          ((< index -1) (user-error "No later prompt"))
          (t (t3-shell-compose--history-show history index)))))

;;;; Taking and restoring a composition

(defvar t3-shell-compose-origin nil
  "The viewport whose compose page the shell is sending from, or nil.
It is `refused' once T3 Shell could not even start that send.")

(defvar t3-shell-compose--dispatch nil
  "Unique (SHELL) token while a viewport borrows the shell prompt for a send.
An older callback arriving inside that send must not refuse it instead.")

(declare-function t3-shell-viewport-take-back "t3-shell-viewport" (viewport composition))
(declare-function t3-shell-viewport-park-files "t3-shell-viewport" ())

(defun t3-shell-compose-take ()
  "Empty the prompt and return what it held.
The plist keeps the text, files, mentions and origin for delivery and recovery."
  (let* ((string (t3-shell-prompt-text))
         (composition (list :text (string-trim-right (substring-no-properties string))
                            :string string
                            :mentions (t3-shell-compose-mentions)
                            :files t3-shell-compose--files
                            :origin t3-shell-compose-origin :dispatch t3-shell-compose--dispatch
                            :thread (and t3-shell--session (t3-shell-session-thread-id t3-shell--session))
                            :buffer-temp-dir t3-shell-compose--temp-dir)))
    (setq t3-shell-compose--files nil t3-shell-compose--stashed nil)
    (cl-incf t3-shell-compose--sending)
    (t3-shell-compose--history-end)
    (t3-shell--set-input "")
    (set-buffer-modified-p nil)
    (t3-shell-rerender)
    composition))

(defvar t3-shell-compose-params-functions nil
  "Abnormal hook adding helper params to a send.
Each function gets a COMPOSITION and returns extra helper params (an alist).
`t3-shell-links' adds the thread references pasted into the prompt.")

(defun t3-shell-compose-params (composition)
  "Helper params for COMPOSITION's mentions, files and hook additions.
The additions come from `t3-shell-compose-params-functions'."
  (let ((mentions (plist-get composition :mentions))
        (files (plist-get composition :files)))
    (append
     (when-let* ((id (plist-get composition :message-id))) `((messageId . ,id)))
     (when mentions `((mentions . ,(vconcat (cdr mentions))) (mentionWorkspace . ,(car mentions))))
     (when files `((files . ,(vconcat (mapcar (lambda (f) `((path . ,(plist-get f :path)) (mimeType . ,(plist-get f :mime))))
                                              files)))))
     (mapcan (lambda (f) (copy-sequence (funcall f composition))) t3-shell-compose-params-functions))))

(defun t3-shell-compose--release-dead-temp-dir (dir)
  "Decrement dead-buffer hold on DIR and delete it once zero."
  (when dir
    (let ((count (1- (gethash dir t3-shell-compose--pending-temp-dirs 0))))
      (if (> count 0)
          (puthash dir count t3-shell-compose--pending-temp-dirs)
        (remhash dir t3-shell-compose--pending-temp-dirs)
        (unless (t3-shell-compose--retained-dir-p dir)
          (ignore-errors (delete-directory dir t)))))))

(defun t3-shell-compose--stash-or-retain (buffer composition saved &optional offer)
  "Stash BUFFER's COMPOSITION and say SAVED.  Return the recovery notice.
With OFFER, make this entry the default when restoring from BUFFER.
If writing fails, retain the prompt and its files for an explicit retry."
  (condition-case err
      (progn (require 't3-shell-stash)
             (t3-shell-stash-save-composition composition))
    (error
     (push (cons buffer composition) t3-shell-compose--unsaved)
     (setq offer nil
           saved (format "stash failed (%s); draft retained in Emacs, use M-x t3-shell-retry-unsent-stash"
                         (error-message-string err)))))
  (when (and offer (buffer-live-p buffer))
    (with-current-buffer buffer
      (setq t3-shell-compose--stashed (plist-get (car (t3-shell-stash-entries)) :id))
      (t3-shell-rerender)))
  (message "T3: %s" saved)
  saved)

;;;###autoload
(defun t3-shell-retry-unsent-stash ()
  "Save the most recently retained unsent prompt and attachments to the stash.
After a write error, the recovery entries live in this Emacs session."
  (interactive)
  (unless t3-shell-compose--unsaved (user-error "No unsaved send to recover"))
  (pcase-let* ((`(,source . ,composition) (car t3-shell-compose--unsaved))
               (dir (plist-get composition :buffer-temp-dir))
               (gone (seq-remove (lambda (file) (file-readable-p (plist-get file :path))) (plist-get composition :files))))
    ;; Do not release anything until the retry has actually succeeded.
    (require 't3-shell-stash)
    (unless (and gone (string-blank-p (or (plist-get composition :string) ""))
                 (= (length gone) (length (plist-get composition :files))))
      (t3-shell-stash-save-composition
       (plist-put (copy-sequence composition) :files (seq-difference (plist-get composition :files) gone))))
    (pop t3-shell-compose--unsaved)
    (dolist (file (plist-get composition :files))
      (t3-shell-compose--cleanup-temp-file
       file (and (buffer-live-p source) (buffer-local-value 't3-shell-compose--files source))))
    (when (and dir (not (buffer-live-p source))
               (not (gethash dir t3-shell-compose--pending-temp-dirs))
               (not (t3-shell-compose--retained-dir-p dir)))
      (ignore-errors (delete-directory dir t)))
    (message "Saved unsent prompt to stash (%d still retained)%s" (length t3-shell-compose--unsaved)
             (if gone (concat "; no longer on disk: "
                              (mapconcat (lambda (file) (file-name-nondirectory (plist-get file :path))) gone ", "))
               ""))))

(defun t3-shell-compose--restore (composition saving)
  "Restore COMPOSITION only if both editors are free.  Return non-nil if so.
SAVING is the queued edit whose own save failed, not a new edit."
  (cond
   ;; A synchronous refusal leaves the original compose text in place.  A
   ;; minibuffer follow-up is recovered after the borrowed prompt is back.
   ((and (eq (current-buffer) (car t3-shell-compose--dispatch))
         (eq t3-shell-compose--dispatch (plist-get composition :dispatch))
         (buffer-live-p (plist-get composition :origin)))
    (setq t3-shell-compose-origin 'refused))
   ((or (eq (current-buffer) (car t3-shell-compose--dispatch))
        t3-shell-compose--opening-edit (and t3-shell-compose--editing (not (eq t3-shell-compose--editing saving)))
        t3-shell-compose--history t3-shell-compose--files (not (string-empty-p (t3-shell--input)))
        (t3-shell--context-viewport-draft-p (current-buffer))) nil)
   ;; Follow an editor switch.  Otherwise restore where the draft came from.
   ((and (not saving) (not (eq (window-buffer (selected-window)) (current-buffer)))
         (when-let* ((viewport (or (t3-shell--selected-viewport) (plist-get composition :origin))))
           (t3-shell-viewport-take-back viewport composition))))
   (t
    (let ((inhibit-read-only t) (reading (< (point) t3-shell--input-start)))
      (save-excursion
        (save-restriction
          (widen)
          (goto-char (point-max))
          (insert (plist-get composition :string))))
      (unless reading (goto-char (point-max))))
    (setq t3-shell-compose--files (plist-get composition :files))
    (t3-shell-rerender)
    t)))

(defun t3-shell-compose-recover (buffer composition &optional saving)
  "Restore BUFFER's failed COMPOSITION, or return a separate recovery notice.
SAVING is the queued edit being saved, if any.  Never retry the send."
  (unless (and (buffer-live-p buffer)
               (with-current-buffer buffer (t3-shell-compose--restore composition saving)))
    (t3-shell-compose--stash-or-retain
     buffer composition
     (substitute-command-keys "unsent prompt saved separately; \\<t3-shell-mode-map>\\[t3-shell-stash] in an empty draft restores it")
     t)))

(defun t3-shell-compose-settle (buffer composition failure &optional saving)
  "Finish a send or queued edit SAVING from BUFFER.  Recover on FAILURE.
Only release COMPOSITION's files after delivery or a separate recovery.
A composition is settled once; what T3 already shows has not failed."
  (unless (plist-get composition :settled)
    (plist-put composition :settled t)
    (let ((failure (t3-shell-sending-verdict composition failure)))
      (t3-shell-sending-end composition failure)
      (t3-shell-compose--settle buffer composition failure saving))))

(defun t3-shell-compose--settle (buffer composition failure saving)
  "Do the work of `t3-shell-compose-settle' with its arguments.
These are BUFFER, COMPOSITION, FAILURE and SAVING."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq t3-shell-compose--sending (max 0 (1- t3-shell-compose--sending)))))
  (when (or (not failure) (t3-shell-compose-recover buffer composition saving))
    (let* ((viewport (t3-shell-compose--viewport buffer))
           ;; The user may have attached the same file again, on either page.
           (kept (append (and (buffer-live-p buffer) (buffer-local-value 't3-shell-compose--files buffer))
                         (and viewport (buffer-local-value 't3-shell-compose--files viewport))
                         (and viewport (plist-get (buffer-local-value 't3-shell-viewport--compose-snapshot viewport) :files)))))
      (dolist (file (plist-get composition :files))
        (t3-shell-compose--cleanup-temp-file file kept))))
  (unless (buffer-live-p buffer)
    (t3-shell-compose--release-dead-temp-dir (plist-get composition :buffer-temp-dir))))

;;;; Drafts whose composer dies

(defun t3-shell-compose--drafts (&optional parked)
  "The unsent drafts this composer holds, as compositions (:string :files).
Include the PARKED composition, if any.  An unchanged recalled prompt
gives way to the draft it hides, keeping its attachments."
  (let* ((text (if t3-shell--input-start (t3-shell-prompt-text) ""))
         (history t3-shell-compose--history)
         (hidden (plist-get history :draft))
         (editing t3-shell-compose--editing))
    (cond ((and history parked (equal (plist-get parked :string) (plist-get history :shown)))
           (setq parked (list :string (or hidden "") :files (plist-get parked :files)) hidden nil))
          ((and history (equal text (plist-get history :shown)))
           (setq text (or hidden "") hidden nil))
          ((and editing (null t3-shell-compose--files) (equal text (plist-get editing :text)))
           (setq text "")))
    (seq-filter (lambda (draft) (or (plist-get draft :files) (not (string-blank-p (or (plist-get draft :string) "")))))
                (list parked
                      (list :string text :files t3-shell-compose--files)
                      (list :string hidden)
                      (list :string (plist-get editing :stash) :files (plist-get editing :stash-files))))))

(defun t3-shell-compose-keep-drafts (session &optional parked)
  "Save to the stash the unsent drafts this composer of SESSION still holds.
PARKED is one more, a composition or nil.  Its buffer is about to die."
  (when t3-shell-compose-keep-drafts
    (dolist (draft (t3-shell-compose--drafts parked))
      (t3-shell-compose--stash-or-retain
       (current-buffer)
       (append draft (list :thread (and session (t3-shell-session-thread-id session))
                           :buffer-temp-dir t3-shell-compose--temp-dir))
       "saved the unsent prompt to the stash"))))

(defun t3-shell-compose-offer-stashed (session)
  "Note that the stash holds an unsent prompt of SESSION's thread, if it does."
  (when-let* ((t3-shell-compose-keep-drafts)
              (id (t3-shell-session-thread-id session))
              (entry (t3-shell-stash-entry-for-thread id)))
    (setq t3-shell-compose--stashed (plist-get entry :id))))

(defun t3-shell-compose-cleanup ()
  "Release this composer's temporary files, respecting outstanding sends."
  ;; Restoring consumes the stash entry.  Its unindexed copies live outside
  ;; the clipboard directory and are owned by the active or parked draft.
  ;; Files taken by a send are absent here: its settlement owns those.
  (dolist (file (append t3-shell-compose--files
                        (plist-get t3-shell-compose--editing :stash-files)))
    (when (plist-get file :temp-dir)
      (t3-shell-compose--cleanup-temp-file file)))
  (when t3-shell-compose--temp-dir
    (if (zerop t3-shell-compose--sending)
        (unless (t3-shell-compose--retained-dir-p t3-shell-compose--temp-dir)
          (ignore-errors (delete-directory t3-shell-compose--temp-dir t)))
      (puthash t3-shell-compose--temp-dir t3-shell-compose--sending t3-shell-compose--pending-temp-dirs))))

;;;; Editing a queued prompt

(defun t3-shell-compose--show-prompt ()
  "Show this shell where its viewport is selected, and take the draft from it."
  (let ((shell (current-buffer))
        (shown (window-buffer (selected-window))))
    (when (and (not (eq shell shown)) (eq shell (t3-shell--shell-read)))
      (with-current-buffer shown (t3-shell-viewport--give-draft shell))
      (switch-to-buffer shell)
      (set-buffer shell))))

(defun t3-shell-queue-edit (run-id)
  "Edit queued prompt RUN-ID in the prompt; RET saves it, \\[t3-shell-cancel-edit] cancels."
  (let ((session t3-shell--session) (buffer (current-buffer)))
    (when (or t3-shell-compose--editing t3-shell-compose--opening-edit)
      (user-error "Finish the current edit first"))
    (let ((token (list run-id)))
      (setq t3-shell-compose--opening-edit token)
      (condition-case err
          (t3-shell-session-call
           session "queued-prompt-edit" `((runId . ,run-id))
           (lambda (result failure)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (when (eq token t3-shell-compose--opening-edit)
                   (setq t3-shell-compose--opening-edit nil)
                   (cond (failure (message "T3: %s" failure))
                         ((eq session t3-shell--session)
                          (t3-shell-compose--show-prompt)
                          (setq t3-shell-compose--editing
                                (list :run-id run-id :saving nil :updated-at (alist-get 'updatedAt result)
                                      :text (or (alist-get 'text result) "")
                                      :stored (append (alist-get 'attachments result) nil)
                                      :attachments (length (alist-get 'attachments result))
                                      :stash (t3-shell-prompt-text)
                                      :stash-files t3-shell-compose--files))
                          (setq t3-shell-compose--files nil)
                          (t3-shell--set-input (or (alist-get 'text result) ""))
                          (t3-shell-rerender)
                          (force-mode-line-update)
                          (unless (eq buffer (window-buffer))
                            (message "The queued prompt is ready to edit in %s" (buffer-name)))
                          (t3-shell-compose-check-edit))))))))
        (error (setq t3-shell-compose--opening-edit nil)
               (signal (car err) (cdr err)))))))

(defun t3-shell-compose--end-edit (restore)
  "Leave edit mode; with RESTORE put back the prompt that was there before."
  (let ((editing t3-shell-compose--editing))
    (setq t3-shell-compose--editing nil)
    (when restore
      (let ((inhibit-read-only t) (reading (< (point) t3-shell--input-start)))
        (save-excursion
          (save-restriction
            (widen)
            (delete-region t3-shell--input-start (point-max))
            (goto-char (point-max))
            (insert (plist-get editing :stash))))
        (unless reading (goto-char (point-max))))
      (setq t3-shell-compose--files (plist-get editing :stash-files)))
    (t3-shell-rerender)
    (force-mode-line-update)))

(defun t3-shell-compose--stash-parked-draft (editing in-use)
  "Stash the pre-EDITING draft and leave edit mode without replacing the input.
Do not remove temporary files still IN-USE.  Return nil and keep the parked
draft in EDITING for cancel to restore if writing the stash failed."
  (let ((original (plist-get editing :stash))
        (files (plist-get editing :stash-files)))
    (condition-case err
        (progn
          (when (or files (not (string-blank-p original)))
            (require 't3-shell-stash)
            (t3-shell-stash-save-composition (list :string original :files files))
            (dolist (file files)
              (unless (seq-some (lambda (other) (equal (plist-get file :path) (plist-get other :path))) in-use)
                (t3-shell-compose--cleanup-temp-file file in-use))))
          (t3-shell-compose--end-edit nil)
          t)
      (error
       (message "T3: previous draft could not be stashed (%s); cancel edit to restore it"
                (error-message-string err))
       nil))))

(defun t3-shell-compose-check-edit ()
  "Leave an edit whose prompt has left the queue: saving it could only fail.
An unchanged edit gives way to the draft from before it.  A changed one stays
as the draft, and the draft from before it goes to the stash."
  (when-let* ((editing t3-shell-compose--editing)
              ((not (or (plist-get editing :saving) (plist-get editing :left))))
              (projection (and t3-shell--session (t3-shell-session-projection t3-shell--session)))
              ((not (seq-some (lambda (run) (and (equal (alist-get 'id run) (plist-get editing :run-id))
                                                 (equal (alist-get 'status run) "queued")))
                              (alist-get 'runs projection)))))
    ;; Say so once, even if the stash cannot be written and the edit stays open.
    (setq t3-shell-compose--editing (setq editing (plist-put editing :left t)))
    (cond
     ((and (equal (t3-shell--input) (plist-get editing :text)) (null t3-shell-compose--files)
           (= (length (plist-get editing :stored)) (plist-get editing :attachments)))
      (t3-shell-compose--end-edit t)
      (message "T3 started the queued prompt; editing ended"))
     ((t3-shell-compose--stash-parked-draft editing t3-shell-compose--files)
      (message "T3 started the queued prompt as it was; your edit is now a draft%s"
               (if (or (plist-get editing :stash-files) (not (string-blank-p (plist-get editing :stash))))
                   ", and the draft before it is in the stash" ""))))))

(defun t3-shell-cancel-edit ()
  "Stop editing the queued prompt and restore the prompt that was there before.
Otherwise drop a fresh session armed by /clear and keep the current one."
  (interactive nil t3-shell-mode)
  (t3-shell--require-shell)
  (cond (t3-shell-compose--opening-edit
         (setq t3-shell-compose--opening-edit nil)
         (message "Canceled opening the queued edit"))
        ((plist-get t3-shell-compose--editing :saving) (user-error "The queue edit is still saving"))
        (t3-shell-compose--editing (t3-shell-compose--end-edit t))
        (t3-shell-compose--fresh (setq t3-shell-compose--fresh nil) (t3-shell-rerender))
        (t (user-error "Not editing a queued prompt"))))

(defun t3-shell-compose--finish-save (buffer editing composition failure)
  "Finish saving EDITING’s COMPOSITION in BUFFER; handle a reported FAILURE."
  (if (not (buffer-live-p buffer))
      (t3-shell-compose-settle buffer composition failure)
    (with-current-buffer buffer
      (setf (plist-get editing :saving) nil)
      (cond
       (failure
        (message "T3: %s" failure)
        ;; Preserve the original draft *before* replacing the edit with
        ;; an ordinary draft.  A stale edit is never resent automatically.
        (when (and (eq t3-shell-compose--editing editing)
                   (t3-shell-compose--stash-parked-draft
                    editing (append t3-shell-compose--files (plist-get composition :files)))
                   (or (plist-get editing :stash-files) (not (string-blank-p (plist-get editing :stash)))))
          (message "T3: %s; previous draft saved to stash" failure))
        (t3-shell-compose-settle buffer composition failure editing))
       (t
        (t3-shell-compose-settle buffer composition nil)
        (message "Saved the queued prompt")
        (when (eq t3-shell-compose--editing editing)
          (if (or t3-shell-compose--files (not (string-empty-p (t3-shell--input))))
              ;; Don't overwrite a new draft typed while the reply was pending.
              (t3-shell-compose--stash-parked-draft editing t3-shell-compose--files)
            (t3-shell-compose--end-edit t))))))))

(defun t3-shell-compose-save-edit ()
  "Save the edited queued prompt.
On conflict, keep the edit as an unsent prompt and stash the pre-edit draft."
  (when (plist-get t3-shell-compose--editing :saving) (user-error "The queue edit is still saving"))
  (let* ((session t3-shell--session)
         (buffer (current-buffer))
         (editing t3-shell-compose--editing)
         (composition (t3-shell-compose-take)))
    (setf (plist-get editing :saving) t)
    (condition-case err
        (t3-shell-session-call
         session "save-queued-prompt"
         `((runId . ,(plist-get editing :run-id)) (updatedAt . ,(plist-get editing :updated-at))
           (text . ,(plist-get composition :text))
           (keptAttachments . ,(vconcat (mapcar (lambda (a) (alist-get 'id a)) (plist-get editing :stored))))
           ,@(t3-shell-compose-params composition))
         (lambda (_result failure)
           (t3-shell-compose--finish-save buffer editing composition failure)))
      ;; Preflight errors (e.g. the connected environment changed) do not
      ;; deliver a callback.  Keep the edit cancellable in that case too.
      (user-error
       (when (plist-get editing :saving)
         (t3-shell-compose--finish-save buffer editing composition (error-message-string err)))
       (signal (car err) (cdr err))))))

(provide 't3-shell-compose)
;;; t3-shell-compose.el ends here
