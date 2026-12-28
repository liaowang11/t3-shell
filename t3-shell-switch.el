;;; t3-shell-switch.el --- Thread switcher and jump history for T3 Shell -*- lexical-binding: t; -*-

;;; Commentary:

;; A native port of agent-shell-vertico's session switcher and jump history, built on the
;; T3 Shell session layer only.
;;
;; * `t3-shell-switch', `t3-shell-switch-other-window', `t3-shell-switch-project' read a
;;   thread with `completing-read'.  The candidates are the open T3 Shell buffers (most
;;   recently used first, the current one last) followed by every other thread T3 lists, in
;;   T3's order; choosing a thread with no buffer opens it with `t3-shell-open-thread'.
;;   Candidates are titles; the annotation shows status, model, project, server (only with more than one connected) and age.  The table
;;   declares category `t3-shell-thread', so Marginalia and Embark see it.
;; * Narrowing keys work under Consult, as in agent-shell-vertico: when Consult is loaded
;;   the reader goes through `consult--read' with a `:narrow' predicate.  Without Consult
;;   there are no narrowing keys; the predicate machinery is the same, and grouping
;;   (`t3-shell-switch-group-by') is plain completion metadata that works everywhere.
;; * `t3-shell-jump-back', `t3-shell-jump-forward', `t3-shell-jump-history' walk the shells
;;   the reader has left, with vim's jump-list semantics: leaving a shell records it, a
;;   shell is held once at the point it was last left, back pins the shell it starts from
;;   so forward can return, and killed shells drop out.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell)
(require 't3-shell-sidebar)

(declare-function consult--read "consult")
(declare-function consult--buffer-preview "consult")
(declare-function t3-shell-consult--shown-buffer "t3-shell-consult")
(defvar consult--narrow)
(defvar consult--buffer-display)
(defvar embark-keymap-alist)

(defgroup t3-shell-switch nil
  "Thread switcher and jump history for T3 Shell."
  :group 't3-shell)

(defcustom t3-shell-switch-group-by nil
  "How switcher candidates are grouped, or nil to keep them ungrouped.
Grouping gathers each group's candidates together, which overrides the
order the switcher lists them in (open shells first, then T3's order)."
  :type '(choice (const :tag "Ungrouped" nil) (const status) (const project)))

(defcustom t3-shell-jump-history-size 30
  "How many shells `t3-shell-jump-back' can reach back through.
A shell is held at most once, so the history is bounded by how many
shells are live; this caps it for a reader who keeps more than that."
  :type 'integer)

(defvar t3-shell-switch-history nil
  "Minibuffer history for the T3 Shell switcher.")

;;;; Targets
;;
;; A target is what a candidate stands for: (URL . THREAD-ID) for a thread, whether or not a
;; buffer shows it, or the buffer itself for an unsent draft, which has no thread id yet.
;; Buffer names are never used: a shell's buffer is renamed whenever its title changes.

(defun t3-shell-switch--buffer-session (buffer)
  "BUFFER's T3 Shell session, or nil."
  (t3-shell-buffer-session buffer))

(defun t3-shell-switch--buffer-target (buffer)
  "The target for shell BUFFER."
  (let ((session (t3-shell-switch--buffer-session buffer)))
    (if (and session (t3-shell-session-thread-id session))
        (cons (t3-shell-env-url (t3-shell-session-env session)) (t3-shell-session-thread-id session))
      buffer)))

(defun t3-shell-switch--target-buffer (target)
  "The live shell buffer showing TARGET, or nil."
  (if (bufferp target)
      (and (buffer-live-p target) target)
    (when-let* ((env (t3-shell-env-by-url (car target)))
                (session (t3-shell-find-session env (cdr target)))
                ((t3-shell-session-live-p session)))
      (t3-shell-session-buffer session))))

(defun t3-shell-switch--info (target)
  "What is known about TARGET, as a plist with :env :row :session :buffer."
  (let* ((buffer (t3-shell-switch--target-buffer target))
         (session (t3-shell-switch--buffer-session buffer))
         (env (if (bufferp target) (and session (t3-shell-session-env session)) (t3-shell-env-by-url (car target))))
         (row (and env (not (bufferp target)) (t3-shell-row env (cdr target)))))
    (list :env env :row row :session session :buffer buffer)))

(defun t3-shell-switch--status (info)
  "(STATUS . KIND) of INFO: the row's when T3 lists it, else the open session's."
  (let ((row (plist-get info :row))
        (session (plist-get info :session)))
    (cond (row (t3-shell-row-status row))
          ;; A thread T3 lists no row for (archived, or an older settled one) is not new.
          ((and session (t3-shell-session-thread-id session) (eq (t3-shell-session-status session) 'new))
           (cons 'unlisted nil))
          (session (cons (t3-shell-session-status session) (t3-shell-session-blocked-kind session)))
          (t (cons 'new nil)))))

(defun t3-shell-switch--title (info)
  (let* ((row (plist-get info :row))
         (session (plist-get info :session))
         (title (or (and row (t3-shell-string (alist-get 'title row)))
                    (and session (t3-shell-session-title session)))))
    (if (or (null title) (string-blank-p title)) "Untitled thread" title)))

(defun t3-shell-switch--project-id (info)
  (let ((row (plist-get info :row))
        (session (plist-get info :session)))
    (or (and row (alist-get 'projectId row))
        (and session (t3-shell-session-project-id session)))))

(defun t3-shell-switch--model (info)
  "The model of INFO: its open shell's selection, else its T3 row's, or nil."
  (let* ((session (plist-get info :session))
         (selection (or (and session (alist-get 'modelSelection (t3-shell-session-thread session)))
                        (and session (plist-get (t3-shell-session-draft session) :model-selection))
                        (alist-get 'modelSelection (plist-get info :row)))))
    (t3-shell-string (alist-get 'model selection))))

(defun t3-shell-switch--age (info &optional now)
  "Compact age of INFO's latest activity, such as 5m or 3d, or nil."
  (when-let* ((row (plist-get info :row)))
    (t3-shell-age (or (alist-get 'latestUserMessageAt row) (alist-get 'updatedAt row)) now)))

(defun t3-shell-switch--project-label (info)
  (let ((env (plist-get info :env)))
    (and env (t3-shell-project-name env (t3-shell-switch--project-id info)))))

;;;; Candidate keys
;;
;; Titles need not be unique, and `completing-read' and Embark's injection both drop text
;; properties, so each target owns a number written after the title as invisible
;; private-use characters, as agent-shell-vertico (and Consult) do.

(defconst t3-shell-switch--key-char #x100000)
(defconst t3-shell-switch--key-range #xfffe)
(defconst t3-shell-switch--title-max-width 50
  "Widest a title is drawn as a candidate, in columns.")

(defvar t3-shell-switch--indices (make-hash-table :test #'equal) "Draft or (SERVER-ID . TARGET) -> number.")
(defvar t3-shell-switch--index-targets (make-hash-table :test #'eql) "Number -> draft or (SERVER-ID . TARGET).")
(defvar t3-shell-switch--counter 0)

(defun t3-shell-switch--key (index)
  (let ((key nil) (remaining index))
    (while (progn
             (setq key (concat (char-to-string (+ t3-shell-switch--key-char (% remaining t3-shell-switch--key-range))) key))
             (and (>= remaining t3-shell-switch--key-range)
                  (setq remaining (/ remaining t3-shell-switch--key-range)))))
    (propertize key 'invisible t)))

(defun t3-shell-switch--index (candidate)
  "The number CANDIDATE's trailing key encodes, or nil."
  (let* ((end (length candidate)) (start end)
         (limit (+ t3-shell-switch--key-char t3-shell-switch--key-range)))
    (while (and (> start 0) (<= t3-shell-switch--key-char (aref candidate (1- start)) (1- limit)))
      (setq start (1- start)))
    (when (< start end)
      (let ((index 0))
        (dotimes (offset (- end start))
          (setq index (+ (* index t3-shell-switch--key-range)
                         (- (aref candidate (+ start offset)) t3-shell-switch--key-char))))
        index))))

(defun t3-shell-switch--prune-keys ()
  "Forget the keys of draft buffers that were killed."
  (maphash (lambda (target index)
             (when (and (bufferp target) (not (buffer-live-p target)))
               (remhash target t3-shell-switch--indices)
               (remhash index t3-shell-switch--index-targets)))
           t3-shell-switch--indices))

(defun t3-shell-switch--candidate (target)
  "The completion candidate for TARGET: its title and its invisible key.
A long title is only drawn cut, so its last words can still be matched."
  (let* ((info (t3-shell-switch--info target))
         (session (plist-get info :session))
         (env (plist-get info :env))
         ;; A completion can outlive its connection, including in Embark.
         (owner (or (and session (t3-shell-session-env-id session)) (and env (t3-shell-env-id env))))
         (key (if (bufferp target) target (cons owner target)))
         (index (or (gethash key t3-shell-switch--indices)
                    (let ((new (cl-incf t3-shell-switch--counter)))
                      (puthash new key t3-shell-switch--index-targets)
                      (puthash key new t3-shell-switch--indices))))
         (text (string-trim (replace-regexp-in-string "[[:space:]\n]+" " " (t3-shell-switch--title info)))))
    (concat (if (<= (string-width text) t3-shell-switch--title-max-width) text
              (let ((shown (truncate-string-to-width text (1- t3-shell-switch--title-max-width))))
                (propertize (concat shown (propertize (substring text (length shown)) 'display "…"))
                            'help-echo text)))
            (t3-shell-switch--key index))))

(defun t3-shell-switch--candidate-target (candidate)
  "The target CANDIDATE names, or nil."
  (when-let* (((stringp candidate))
              (index (t3-shell-switch--index candidate))
              (key (gethash index t3-shell-switch--index-targets)))
    (if (bufferp key) key
      (when-let* (((consp (cdr key)))
                  (env (t3-shell-env-by-url (cadr key)))
                  ((equal (car key) (t3-shell-env-id env))))
        (cdr key)))))

;;;; Candidate set

(defun t3-shell-switch--shell-of (buffer)
  "The shell buffer BUFFER is, or is a viewport of; else nil."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (if (derived-mode-p 't3-shell-mode) buffer
        (and (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
             (when-let* ((session (ignore-errors (t3-shell-current-session)))
                         (shell (t3-shell-session-buffer session)))
               (and (buffer-live-p shell) shell)))))))

(defun t3-shell-switch--origin ()
  "The buffer the reader is in, a viewport counting as its shell.
That is the selected window's, or the one a minibuffer was entered from."
  (let ((buffer (window-buffer (or (minibuffer-selected-window) (selected-window)))))
    (or (t3-shell-switch--shell-of buffer) buffer)))

(defun t3-shell-switch--targets (&optional scope current)
  "Targets to offer: open shells, then threads T3 lists without a buffer.
Open shells come most recent first, CURRENT last; the others in T3's order.
Archived threads are left out.  SCOPE, when non-nil, is (ENV . PROJECT-ID) and
keeps only that project's threads.  CURRENT defaults to
`t3-shell-switch--origin'."
  (t3-shell-switch--prune-keys)
  (let* ((current (or current (t3-shell-switch--origin)))
         (buffers (t3-shell-buffers))
         (buffers (append (remq current buffers) (and (memq current buffers) (list current))))
         (open (mapcar #'t3-shell-switch--buffer-target buffers))
         (rows (delq nil (mapcar (lambda (entry)
                                   (unless (equal (alist-get 'shelf (cdr entry)) "archive")
                                     (let ((target (cons (t3-shell-env-url (car entry)) (alist-get 'id (cdr entry)))))
                                       (unless (member target open) target))))
                                 (t3-shell-all-rows))))
         (all (append open rows)))
    (if (null scope) all
      (seq-filter (lambda (target)
                    (let ((info (t3-shell-switch--info target)))
                      (and (eq (plist-get info :env) (car scope))
                           (equal (t3-shell-switch--project-id info) (cdr scope)))))
                  all))))

;;;; Annotation and grouping

(defun t3-shell-switch--status-label (info)
  "The status of INFO in the sidebar's words, or a word where it has none."
  (or (when-let* ((row (plist-get info :row))) (t3-shell-sidebar-status-label row))
      (pcase-let ((`(,status . ,kind) (t3-shell-switch--status info)))
        (pcase status
          ('working "Working")
          ('blocked (if (eq kind 'question) "Input" "Approval"))
          ('failed "Failed") ('limited "Limited") ('stopped "Stopped")
          ('background "Waiting") ('new "New") ('unlisted "Not listed")
          (_ "Ready")))))

(defun t3-shell-switch--annotate (candidate)
  "Annotation for CANDIDATE: status · model · project · server · age."
  (when-let* ((target (t3-shell-switch--candidate-target candidate)))
    (pcase-let* ((info (t3-shell-switch--info target))
                 (`(,status . ,kind) (t3-shell-switch--status info))
                 (unread (t3-shell-truthy (alist-get 'unread (plist-get info :row))))
                 (env (plist-get info :env))
                 (sep (propertize " · " 'face 't3-shell-dim))
                 (fields (delq nil
                               (list (concat (t3-shell-status-glyph status kind unread) " "
                                             (propertize (t3-shell-switch--status-label info)
                                                         'face (if (or (eq status 'blocked) (t3-shell-row-guest-p (plist-get info :row))
                                                                       (t3-shell-row-long-step (plist-get info :row)))
                                                                   'warning 't3-shell-dim)))
                                     (when-let* ((model (t3-shell-switch--model info))) (propertize model 'face 't3-shell-dim))
                                     (when-let* ((project (t3-shell-switch--project-label info))) (propertize project 'face 't3-shell-dim))
                                     (and env (cdr (t3-shell-connected-environments))
                                          (propertize (t3-shell-env-label env) 'face 't3-shell-dim))
                                     (when-let* ((age (t3-shell-switch--age info))) (propertize age 'face 't3-shell-dim))))))
      (concat (propertize " " 'display `(space :align-to ,(+ 2 t3-shell-switch--title-max-width)))
              (string-join fields sep)))))

(defun t3-shell-switch--group (candidate transform)
  "Group title of CANDIDATE under `t3-shell-switch-group-by'.
With TRANSFORM, return CANDIDATE."
  (if transform candidate
    (when-let* ((t3-shell-switch-group-by)
                (target (t3-shell-switch--candidate-target candidate)))
      (let ((info (t3-shell-switch--info target)))
        (pcase t3-shell-switch-group-by
          ;; Without the time of a long step, which would split the group.
          ('status (replace-regexp-in-string "\\`Working .*" "Working" (t3-shell-switch--status-label info)))
          ('project (let ((project (or (t3-shell-switch--project-label info) "T3"))
                          (env (plist-get info :env)))
                      (if (and env (cdr (t3-shell-connected-environments)))
                          (format "%s @ %s" project (t3-shell-env-label env))
                        project))))))))

;;;; Narrowing (Consult only, as in agent-shell-vertico)

(defconst t3-shell-switch-narrow-keys
  '((?! . "Needs you") (?w . "Working") (?r . "Ready") (?f . "Failed")
    (?n . "New") (?u . "Unread") (?o . "Open shell") (?b . "No buffer") (?p . "This project"))
  "Narrowing keys the switcher offers under Consult.")

(defun t3-shell-switch--context ()
  "What narrowing needs from the calling buffer: its (ENV . PROJECT-ID), or nil.
Read before the minibuffer opens, which belongs to no project."
  (t3-shell-switch--current-project))

(defun t3-shell-switch--narrow-p (key candidate context)
  "Non-nil when CANDIDATE belongs to narrowing KEY; CONTEXT is `--context''s value.
A nil KEY is no narrowing; a key standing for nothing selects nothing."
  (if (null key) t
    (when-let* ((target (t3-shell-switch--candidate-target candidate)))
      (let* ((info (t3-shell-switch--info target))
             (status (car (t3-shell-switch--status info))))
        (pcase key
          (?! (or (eq status 'blocked) (t3-shell-row-guest-p (plist-get info :row))))
          (?w (memq status '(working background)))
          (?r (eq status 'done))
          (?f (memq status '(failed limited)))
          (?n (eq status 'new))
          (?u (t3-shell-truthy (alist-get 'unread (plist-get info :row))))
          (?o (and (plist-get info :buffer) t))
          (?b (not (plist-get info :buffer)))
          (?p (and context (eq (plist-get info :env) (car context))
                   (equal (t3-shell-switch--project-id info) (cdr context)))))))))

;;;; Reading

(defun t3-shell-switch--table (targets-function &optional ungrouped)
  "A completion table over the targets TARGETS-FUNCTION returns, in that order.
It is called on every request, so a shell killed while the prompt is open
leaves the list.  UNGROUPED leaves out the group function."
  (lambda (string pred action)
    (if (eq action 'metadata)
        `(metadata
          (category . t3-shell-thread)
          (annotation-function . ,#'t3-shell-switch--annotate)
          ,@(and t3-shell-switch-group-by (not ungrouped) `((group-function . ,#'t3-shell-switch--group)))
          (display-sort-function . ,#'identity)
          (cycle-sort-function . ,#'identity))
      (complete-with-action action (mapcar #'t3-shell-switch--candidate (funcall targets-function)) string pred))))

(defun t3-shell-switch--preview-buffer (candidate)
  "The buffer a preview of CANDIDATE shows, or nil.
Only a live shell previews, which is what choosing it opens; a thread with no
buffer previews nothing, since opening it would subscribe to the thread and
make a buffer."
  (when-let* ((target (and candidate (t3-shell-switch--candidate-target candidate))))
    (t3-shell-switch--target-buffer target)))

(defun t3-shell-switch--preview-state ()
  "A Consult state previewing live shells with `consult--buffer-preview'.
Consult's preview restores the windows and buffer lists on exit and return;
the switch itself is left to the command, so the state never displays the
choice."
  (let ((preview (consult--buffer-preview)))
    (lambda (action candidate)
      (funcall preview action (if (eq action 'preview) (t3-shell-switch--preview-buffer candidate) candidate)))))

(defun t3-shell-switch--read-candidate (prompt table &optional default)
  "Read a candidate from TABLE with PROMPT, offering DEFAULT.
Under Consult, offer narrowing keys and previews."
  (if (and (featurep 'consult) (fboundp 'consult--read))
      (let ((context (t3-shell-switch--context)))
        (consult--read table
                       :prompt prompt
                       :require-match t
                       :sort nil
                       :state (t3-shell-switch--preview-state)
                       :category 't3-shell-thread
                       :narrow (list :predicate (lambda (candidate)
                                                  (t3-shell-switch--narrow-p consult--narrow candidate context))
                                     :keys t3-shell-switch-narrow-keys)
                       :default default
                       :history 't3-shell-switch-history))
    (completing-read prompt table nil t nil 't3-shell-switch-history default)))

(defun t3-shell-switch--origin-candidate ()
  "The candidate for the current shell's or viewport's thread, or nil."
  (when-let* ((session (ignore-errors (t3-shell-current-session)))
              (id (t3-shell-session-thread-id session)))
    (t3-shell-switch--candidate (cons (t3-shell-env-url (t3-shell-session-env session)) id))))

(defun t3-shell-switch--read (prompt &optional scope default)
  "Read a thread with PROMPT; SCOPE is as for `t3-shell-switch--targets'.
DEFAULT, a candidate, is offered and shown in the prompt.
Returns the chosen candidate string."
  (unless (or (t3-shell-buffers) (t3-shell-connected-environments))
    (user-error "No T3 Shell buffers and no connected T3 server"))
  (let ((origin (t3-shell-switch--origin)))
    (unless (t3-shell-switch--targets scope origin)
      (user-error (if scope "No T3 threads in this project" "No T3 threads")))
    (t3-shell-switch--read-candidate
     (if default
         (format-prompt (string-trim-right prompt "[: ]+")
                        (substring-no-properties
                         (t3-shell-switch--title (t3-shell-switch--info (t3-shell-switch--resolve default)))))
       prompt)
     (t3-shell-switch--table (lambda () (t3-shell-switch--targets scope origin)))
     default)))

(defun t3-shell-switch--read-thread (prompt)
  "Read a thread with PROMPT, offering the current shell's thread as the default."
  (t3-shell-switch--read prompt nil (t3-shell-switch--origin-candidate)))

(defun t3-shell-switch--resolve (candidate)
  "The target CANDIDATE names; signal a `user-error' when it names none."
  (or (t3-shell-switch--candidate-target candidate)
      (cond ((equal candidate "") (user-error "Nothing chosen"))
            ((and (stringp candidate) (t3-shell-switch--index candidate)) (user-error "The thread or server changed.  Choose again"))
            (t (user-error "No T3 thread named %s" candidate)))))

(defun t3-shell-switch--open (target)
  "The shell buffer for TARGET, opening the thread when no buffer shows it."
  (or (t3-shell-switch--target-buffer target)
      (and (bufferp target) (user-error "That shell was closed"))
      (let ((env (t3-shell-env-by-url (car target))))
        (unless (and env (eq (t3-shell-env-state env) 'connected))
          (user-error "T3 server %s is not connected" (car target)))
        (t3-shell-open-thread env (cdr target)))))

;;;; Projects

(defun t3-shell-switch--current-project ()
  "(ENV . PROJECT-ID) of the current buffer.
That is its shell's, or `t3-shell-project-for-directory' of its directory."
  (if-let* ((shell (t3-shell-switch--shell-of (current-buffer)))
            (session (t3-shell-switch--buffer-session shell)))
      (cons (t3-shell-session-env session) (t3-shell-session-project-id session))
    (when-let* ((found (t3-shell-project-for-directory default-directory)))
      (cons (car found) (alist-get 'id (cdr found))))))

;;;; Display

(defun t3-shell-switch--display (buffer &optional other-window)
  "Display BUFFER, in another window with OTHER-WINDOW, and record the move."
  (t3-shell-switch--jump-track)
  (t3-shell--display-buffer buffer other-window)
  ;; The window hooks record the move too, but not in batch Emacs or before the next redisplay.
  (t3-shell-switch--jump-track)
  buffer)

(defun t3-shell-switch--interactive (command prompt &optional project-only other-window)
  "Read a thread with PROMPT and call COMMAND with it, connecting first if needed.
With PROJECT-ONLY, offer the current project's threads.  OTHER-WINDOW
makes Consult previews use another window."
  (let* ((origin (current-buffer))
         (read-and-switch
          (lambda (_envs)
            (when (buffer-live-p origin)
              (funcall command
                       (with-current-buffer origin
                         (let ((scope (when project-only
                                        (or (t3-shell-switch--current-project)
                                            (user-error "Not in a T3 project")))))
                           (if other-window
                               (let ((consult--buffer-display #'switch-to-buffer-other-window))
                                 (t3-shell-switch--read prompt scope))
                             (t3-shell-switch--read prompt scope)))))))))
    (if (and (t3-shell-buffers) (or (not project-only) (t3-shell-switch--current-project)))
        (funcall read-and-switch nil)
      (t3-shell--ensure-connected read-and-switch))))

;;;###autoload
(defun t3-shell-switch (&optional candidate other-window)
  "Switch to a T3 thread CANDIDATE, opening it when no shell shows it.
With a prefix argument (OTHER-WINDOW), display it in another window."
  (interactive (list nil (and current-prefix-arg t)))
  (cond (candidate
         (t3-shell-switch--display (t3-shell-switch--open (t3-shell-switch--resolve candidate)) other-window))
        (other-window (t3-shell-switch-other-window))
        (t (t3-shell-switch--interactive #'t3-shell-switch "T3 thread: "))))

;;;###autoload
(defun t3-shell-switch-other-window (&optional candidate)
  "Switch to a T3 thread CANDIDATE in another window."
  (interactive)
  (if candidate
      (t3-shell-switch--display (t3-shell-switch--open (t3-shell-switch--resolve candidate)) t)
    (t3-shell-switch--interactive #'t3-shell-switch-other-window "T3 thread (other window): " nil t)))

;;;###autoload
(defun t3-shell-switch-project (&optional candidate other-window)
  "Switch to a T3 thread CANDIDATE of the current buffer's project.
With a prefix argument (OTHER-WINDOW), display it in another window."
  (interactive (list nil (and current-prefix-arg t)))
  (if candidate
      (t3-shell-switch--display (t3-shell-switch--open (t3-shell-switch--resolve candidate)) other-window)
    (t3-shell-switch--interactive (lambda (candidate) (t3-shell-switch-project candidate other-window))
                                  (if other-window "T3 project thread (other window): " "T3 project thread: ")
                                  t other-window)))

;;;; Jump history
;;
;; As in agent-shell-vertico (and vim/evil's jump list): leaving a shell records it, however
;; the reader left, and back and forward retrace that one list.

(defvar t3-shell-switch--jump-history nil
  "Shells the reader has left, most recently left first, each at most once.")

(defvar t3-shell-switch--jump-position nil
  "The entry of the history the reader stands on, or nil when not retracing.
A buffer rather than an index, since entries drop out as shells are killed.")

(defvar t3-shell-switch--jump-current nil
  "The shell the reader was last seen in, or nil.")

(defun t3-shell-switch--current-shell ()
  "The T3 Shell buffer in the selected window, by itself or as a viewport, or nil."
  (t3-shell-switch--shell-of (window-buffer (selected-window))))

(defun t3-shell-switch--jump-track (&optional _frame)
  "Record the shell the reader has left, if the selected window shows so.
Runs from the window change hooks; the minibuffer is not a departure."
  (unless (window-minibuffer-p)
    (let ((shell (t3-shell-switch--current-shell)))
      (unless (eq shell t3-shell-switch--jump-current)
        (when (buffer-live-p t3-shell-switch--jump-current)
          (t3-shell-switch--jump-push t3-shell-switch--jump-current))
        (setq t3-shell-switch--jump-current shell)))))

(defun t3-shell-switch--jump-entries ()
  "The jump history without killed shells."
  (setq t3-shell-switch--jump-history (seq-filter #'buffer-live-p t3-shell-switch--jump-history))
  (unless (buffer-live-p t3-shell-switch--jump-position) (setq t3-shell-switch--jump-position nil))
  t3-shell-switch--jump-history)

(defun t3-shell-switch--jump-push (buffer)
  "Put BUFFER at the head of the history.
A move of the reader's own ends any retrace."
  (setq t3-shell-switch--jump-history
        (seq-take (cons buffer (delq buffer (t3-shell-switch--jump-entries))) (max 1 t3-shell-jump-history-size))
        t3-shell-switch--jump-position nil))

(defun t3-shell-switch--jump-pin-current ()
  "Stand the position on the shell the reader is in, recording it first; return it.
A position already on that shell is left alone, so a second back steps further."
  (let ((current (t3-shell-switch--current-shell)))
    (when (and current (not (eq current t3-shell-switch--jump-position)))
      (t3-shell-switch--jump-push current)
      (setq t3-shell-switch--jump-position current))
    current))

(defun t3-shell-switch--jump-neighbour (offset)
  "The entry OFFSET steps from the position (positive is older), or nil."
  (let* ((entries (t3-shell-switch--jump-entries))
         (index (seq-position entries t3-shell-switch--jump-position #'eq)))
    (when index
      (let ((step (+ index offset)))
        (and (>= step 0) (nth step entries))))))

(defun t3-shell-switch--jump-display (buffer other-window)
  "Display BUFFER as a retrace.
The history is not rewritten; the position moves to it."
  (if other-window (switch-to-buffer-other-window buffer) (pop-to-buffer buffer t3-shell-display-action))
  (setq t3-shell-switch--jump-current buffer
        t3-shell-switch--jump-position buffer))

;;;###autoload
(defun t3-shell-jump-back (&optional other-window)
  "Display the shell before this one in the jump history, as vim's C-o.
The shell being left is recorded first, so `t3-shell-jump-forward' can
return.  From a buffer that is no shell, go to the shell last left.
With a prefix argument (OTHER-WINDOW), display it in another window."
  (interactive "P")
  (t3-shell-switch--jump-track)
  (let ((target (if (t3-shell-switch--jump-pin-current)
                    (t3-shell-switch--jump-neighbour 1)
                  (car (t3-shell-switch--jump-entries)))))
    (unless target (user-error "No earlier shell in the jump history"))
    (t3-shell-switch--jump-display target other-window)))

;;;###autoload
(defun t3-shell-jump-forward (&optional other-window)
  "Display the shell after this one in the jump history, as vim's C-i.
Only meaningful while retracing; otherwise signal a `user-error'.
With a prefix argument (OTHER-WINDOW), display it in another window."
  (interactive "P")
  (let ((target (t3-shell-switch--jump-neighbour -1)))
    (unless target (user-error "No later shell in the jump history"))
    (t3-shell-switch--jump-display target other-window)))

;;;###autoload
(defun t3-shell-jump-history (&optional other-window)
  "Read a shell from the jump history, most recently left first, and display it.
Selecting one steps the history to it, as vim's :jumps.  The shell being
read from is left out.  With a prefix argument (OTHER-WINDOW), display it
in another window."
  (interactive "P")
  (t3-shell-switch--jump-track)
  (t3-shell-switch--jump-pin-current)
  (let ((entries (remq t3-shell-switch--jump-position (t3-shell-switch--jump-entries))))
    (unless entries (user-error "No other shell in the jump history"))
    (let* ((candidate (t3-shell-switch--read-candidate
                       "Jump to T3 shell: "
                       (t3-shell-switch--table
                        (lambda () (mapcar #'t3-shell-switch--buffer-target
                                           (seq-filter #'buffer-live-p entries)))
                        t)))
           (buffer (t3-shell-switch--target-buffer (t3-shell-switch--resolve candidate))))
      (unless buffer (user-error "That shell was closed"))
      (t3-shell-switch--jump-display buffer other-window))))

(add-hook 'window-selection-change-functions #'t3-shell-switch--jump-track)
(add-hook 'window-buffer-change-functions #'t3-shell-switch--jump-track)

(defun t3-shell-switch-unload-function ()
  "Remove the jump tracker from the window hooks."
  (remove-hook 'window-selection-change-functions #'t3-shell-switch--jump-track)
  (remove-hook 'window-buffer-change-functions #'t3-shell-switch--jump-track)
  nil)

;;;; Thread actions (Embark)

(defun t3-shell-switch--thread (candidate)
  "(ENV . THREAD-ID) of CANDIDATE; a draft has no thread yet."
  (let ((target (t3-shell-switch--resolve candidate)))
    (when (bufferp target) (user-error "This shell has no thread yet"))
    (cons (or (t3-shell-env-by-url (car target)) (user-error "Unknown T3 server %s" (car target)))
          (cdr target))))

(defun t3-shell-switch--organize (candidate command &rest args)
  "Call sidebar COMMAND with ARGS on the thread CANDIDATE names."
  (pcase-let ((`(,env . ,id) (t3-shell-switch--thread candidate)))
    (apply #'t3-shell-organize-thread env id command args)))

(defun t3-shell-switch-archive-thread (candidate)
  "Archive the thread CANDIDATE names.
Interactively, offer the current shell's thread as the default."
  (interactive (list (t3-shell-switch--read-thread "Archive T3 thread: ")))
  (t3-shell-switch--organize candidate #'t3-shell-sidebar-archive))

(defun t3-shell-switch-settle-thread (candidate)
  "Settle the thread CANDIDATE names, or un-settle it when it is settled.
Interactively, offer the current shell's thread as the default."
  (interactive (list (t3-shell-switch--read-thread "Settle T3 thread: ")))
  (t3-shell-switch--organize candidate #'t3-shell-sidebar-settle))

(defun t3-shell-switch-rename-thread (candidate title)
  "Rename the thread CANDIDATE names to TITLE.
Interactively, offer the current shell's thread as the default."
  (interactive
   (let ((candidate (t3-shell-switch--read-thread "Rename T3 thread: ")))
     (list candidate (read-string "Title: " (t3-shell-switch--title
                                             (t3-shell-switch--info (t3-shell-switch--resolve candidate)))))))
  (when (string-blank-p title) (user-error "A title cannot be empty"))
  (t3-shell-switch--organize candidate #'t3-shell-sidebar-rename title))

(defvar-keymap t3-shell-switch-embark-map
  :doc "Embark actions for `t3-shell-thread' candidates."
  "RET" #'t3-shell-switch
  "o" #'t3-shell-switch-other-window
  "a" #'t3-shell-switch-archive-thread
  "e" #'t3-shell-switch-settle-thread
  "r" #'t3-shell-switch-rename-thread)

(with-eval-after-load 'embark
  (add-to-list 'embark-keymap-alist '(t3-shell-thread . t3-shell-switch-embark-map)))

(provide 't3-shell-switch)
;;; t3-shell-switch.el ends here
