;;; t3-shell-recall.el --- Recall T3 threads and prompts through T3's search -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Two ways back into earlier work, with no local transcript files:
;;
;; * `t3-shell-recall' searches thread titles and messages on every
;;   connected T3 server at once (T3's own `searchThreads', through the
;;   helper's `search' request).  Each message hit is a candidate showing its
;;   snippet, annotated with who wrote it, the thread, project, server and
;;   age; title hits follow as plain thread candidates.  Choosing a hit opens
;;   the thread (reusing a live shell), pages in history until the message
;;   is loaded, moves point to it and highlights the query.  With a prefix
;;   argument the search stays in the current shell's project.
;;
;; * `t3-shell-recall-read' searches the same way but opens the hit in the
;;   reader view: a read-only buffer over T3's whole transcript of the thread
;;   (no shell), clean by default (prompts and answers only), with n/p N/P ] [
;;   to move by prompt, answer and message, c for the full view, m for a
;;   Markdown export on demand and RET to open the thread in a shell there.
;;   `t3-shell-recall-reader' opens it from a shell.
;;
;; * `t3-shell-recall-input' recalls an earlier prompt into the composer:
;;   this shell's sent prompts and the user messages it has loaded first,
;;   then those of the other open shells.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'json)
(require 't3-shell)
(require 't3-shell-markdown)

(declare-function t3-shell-viewport--live-shell "t3-shell-viewport")
(declare-function t3-shell-viewport-show-shell-point "t3-shell-viewport" (viewport))

(defgroup t3-shell-recall nil
  "Recall T3 threads and prompts."
  :group 't3-shell)

(defcustom t3-shell-recall-timeout 15
  "Seconds to wait for every server's search results."
  :type 'number
  :group 't3-shell-recall)

(defcustom t3-shell-recall-snippet-width 70
  "Widest a hit's snippet is drawn, in columns."
  :type 'natnum
  :group 't3-shell-recall)

(defface t3-shell-recall-match '((t :inherit isearch))
  "Face for the recalled query in the transcript."
  :group 't3-shell-recall)

(defconst t3-shell-recall--key-char #x100000
  "First private-use character of the invisible candidate keys.")

(defvar t3-shell-recall--hits nil
  "Vector of the last read's hits; a candidate's invisible key indexes it.")

(defvar-local t3-shell-recall--overlay nil "Highlight of the last recalled match in this shell.")

;;;; Search

(defun t3-shell-recall--search (targets query)
  "Search QUERY on every (ENV . PROJECT-ID) of TARGETS at once.
Returns a list of (ENV RESULT FAILURE) in TARGETS' order."
  (let* ((results (make-vector (length targets) nil))
         (pending (length targets))
         (deadline (+ (float-time) t3-shell-recall-timeout)))
    (cl-loop for target in targets
             for i from 0
             do (let ((i i) (env (car target)))
                  (t3-shell-request env "search"
                                    `((query . ,query) ,@(and (cdr target) `((projectId . ,(cdr target)))))
                                    (lambda (result failure)
                                      (aset results i (list env result failure))
                                      (cl-decf pending)))))
    (while (and (> pending 0) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (cl-loop for target in targets
             for i from 0
             collect (or (aref results i) (list (car target) nil "no answer")))))

(defun t3-shell-recall--hits-of (env result)
  "ENV's RESULT as hits: plists with :env :thread :title :project :match.
Title matches first, then message matches in T3's rank, then any other thread."
  (let* ((threads (append (alist-get 'threads result) nil))
         (by-id (lambda (id) (seq-find (lambda (thread) (equal (alist-get 'id thread) id)) threads)))
         (hit (lambda (id &optional match)
                (let ((thread (funcall by-id id)))
                  (list :env env :thread id
                        :title (or (t3-shell-string (alist-get 'title thread))
                                   (t3-shell-string (alist-get 'title (t3-shell-row env id))) "Untitled")
                        :project (or (alist-get 'projectId thread) (alist-get 'projectId match))
                        :match match))))
         (titles (append (alist-get 'titleIds result) nil))
         (matches (append (alist-get 'matches result) nil))
         (shown (append titles (mapcar (lambda (m) (alist-get 'threadId m)) matches))))
    (append (mapcar hit titles)
            (mapcar (lambda (match) (funcall hit (alist-get 'threadId match) match)) matches)
            (delq nil (mapcar (lambda (thread)
                                (unless (member (alist-get 'id thread) shown) (funcall hit (alist-get 'id thread))))
                              threads)))))

(defun t3-shell-recall--query (query scope)
  "Search QUERY on ready servers.  Return (HITS . PARTIAL-COVERAGE-SUMMARY).
SCOPE lists (URL . PROJECT-ID) pairs; nil searches across known servers.
Never treat an unsearched or failed target as an empty result."
  (let ((keys (or scope
                  (mapcar (lambda (e) (list (t3-shell-env-url e)))
                          (sort (t3-shell-environments)
                                (lambda (a b) (string< (t3-shell-env-label a) (t3-shell-env-label b)))))))
        targets labels omitted searched hits)
    (dolist (key keys)
      (let* ((env (t3-shell-env-by-url (car key)))
             (label (or (and env (t3-shell-env-label env)) (car key)))
             ;; Two scoped projects can be on one host and fail independently.
             (name (if (and (cdr scope) (cdr key)) (format "%s/%s" label (cdr key)) label)))
        (if (and env (t3-shell-env-ready-p env))
            (progn (push (cons env (cdr key)) targets) (push name labels))
          (push (format "%s (%s)" name
                        (if (and env (memq (t3-shell-env-state env) '(connected connecting)))
                            "connecting" "offline"))
                omitted))))
    (cl-loop for (env result failure) in (t3-shell-recall--search (nreverse targets) query)
             for label in (nreverse labels)
             do (if failure (push (format "%s (%s)" label failure) omitted)
                  (push label searched)
                  (push (t3-shell-recall--hits-of env result) hits)))
    (unless searched
      (if omitted
          (user-error "Search unavailable; no T3 target could be searched: %s" (string-join (nreverse omitted) ", "))
        (t3-shell-not-connected)))
    (let ((coverage (and omitted (format "partial search: searched %s; unavailable: %s"
                                         (string-join (nreverse searched) ", ")
                                         (string-join (nreverse omitted) ", "))))
          (matches (apply #'append (nreverse hits))))
      (unless matches
        (user-error "No T3 thread matches %S%s" query
                    (if coverage (format " (%s)" coverage) "")))
      (cons matches coverage))))

(defun t3-shell-recall--current-project ()
  "(ENV . PROJECT-ID) of the shell or viewport in the current buffer, or nil."
  (when-let* ((session (or (t3-shell-buffer-session (current-buffer))
                           (and (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
                                (bound-and-true-p t3-shell-viewport--session))))
              (project (t3-shell-session-project-id session)))
    (cons (t3-shell-session-env session) project)))

;;;; Candidates

(defun t3-shell-recall--candidate (hit index)
  "HIT's candidate: the snippet (or the title) and an invisible key for INDEX."
  (let* ((match (plist-get hit :match))
         (text (if match
                   (truncate-string-to-width (t3-shell--one-line (alist-get 'snippet match))
                                             t3-shell-recall-snippet-width nil nil "…")
                 (propertize (plist-get hit :title) 'face 'bold))))
    (concat text (propertize (char-to-string (+ t3-shell-recall--key-char index)) 'invisible t))))

(defun t3-shell-recall--hit (candidate)
  "The hit CANDIDATE stands for, or nil."
  (let ((key (and (> (length candidate) 0) (- (aref candidate (1- (length candidate))) t3-shell-recall--key-char))))
    (and key (>= key 0) (< key (length t3-shell-recall--hits)) (aref t3-shell-recall--hits key))))

(defun t3-shell-recall--age (timestamp)
  "TIMESTAMP's `t3-shell-age', or an empty string."
  (or (t3-shell-age timestamp) ""))

(defun t3-shell-recall--annotate (candidate)
  "The annotation of CANDIDATE: source · thread · project · server · age."
  (when-let* ((hit (t3-shell-recall--hit candidate)))
    (let* ((env (plist-get hit :env))
           (match (plist-get hit :match))
           (fields (delq nil (list (cond ((null match) "title")
                                         ((equal (alist-get 'source match) "user") "you")
                                         (t "agent"))
                                   (and match (truncate-string-to-width (plist-get hit :title) 40 nil nil "…"))
                                   (t3-shell-project-name env (plist-get hit :project))
                                   (and (cdr (t3-shell-connected-environments)) (t3-shell-env-label env))
                                   (and match (t3-shell-string (t3-shell-recall--age (alist-get 'messageCreatedAt match))))))))
      (concat (propertize " " 'display `(space :align-to ,(+ 2 t3-shell-recall-snippet-width)))
              (propertize (string-join fields " · ") 'face 't3-shell-dim)))))

(defun t3-shell-recall--table (candidates)
  (t3-shell--completion-table candidates 't3-shell-recall #'t3-shell-recall--annotate))

;;;; Opening at a hit

(defun t3-shell-recall--item-id (projection message-id)
  "The id of PROJECTION's visible item for MESSAGE-ID, or nil."
  (seq-some (lambda (row)
              (let ((item (alist-get 'item row)))
                (when (or (equal (alist-get 'messageId item) message-id)
                          (equal (alist-get 'id item) message-id)
                          (equal (alist-get 'sourceItemId row) message-id))
                  (alist-get 'id item))))
            (alist-get 'visibleTurnItems projection)))

(defun t3-shell-recall--block-start (item-id)
  "Start of the transcript block showing ITEM-ID in this buffer, or nil."
  (let ((pos (point-min)) found)
    (while (and pos (not found))
      (let ((row (get-text-property pos 't3-shell-row)))
        (if (and row (equal (alist-get 'id (alist-get 'item row)) item-id))
            (setq found pos)
          (setq pos (next-single-property-change pos 't3-shell-row)))))
    found))

(defun t3-shell-recall--unhighlight ()
  "Remove the highlight of the last recalled match."
  (remove-hook 'pre-command-hook #'t3-shell-recall--unhighlight t)
  (when t3-shell-recall--overlay (delete-overlay t3-shell-recall--overlay))
  (setq t3-shell-recall--overlay nil))

(defun t3-shell-recall--highlight (start property query)
  "Go to START and highlight QUERY within the block marked by PROPERTY.
The mark is left where point was; the highlight goes with the next command here."
  (let* ((end (or (next-single-property-change start property) (point-max)))
         (words (and query (split-string query nil t)))
         (case-fold-search t)
         ;; The whole query when the block has it, else its first word.
         (hit (save-excursion
                (seq-some (lambda (needle)
                            (goto-char start)
                            (and (search-forward needle end t) (cons (match-beginning 0) (match-end 0))))
                          (and words (list (string-trim query) (car words)))))))
    (t3-shell-recall--unhighlight)
    (when hit
      (setq t3-shell-recall--overlay (make-overlay (car hit) (cdr hit)))
      (overlay-put t3-shell-recall--overlay 'face 't3-shell-recall-match)
      (add-hook 'pre-command-hook #'t3-shell-recall--unhighlight nil t))
    (push-mark nil t)
    (goto-char (if hit (car hit) start))
    (dolist (window (get-buffer-window-list nil nil t))
      (set-window-point window (point))
      (with-selected-window window (recenter)))
    (point)))

(defun t3-shell-recall-goto (message-id &optional query)
  "Move to MESSAGE-ID in this shell and highlight QUERY (or its first word) in it.
Returns point, or nil when the message is not shown."
  (when-let* ((session (t3-shell-buffer-session (current-buffer)))
              (item (t3-shell-recall--item-id (t3-shell-session-projection session) message-id))
              (start (progn (t3-shell-reveal-message (current-buffer) item)
                            (t3-shell-recall--block-start item))))
    (t3-shell-recall--highlight start 't3-shell-row query)))

(defun t3-shell-recall--page-to (buffer message-id query &optional then)
  "Load BUFFER's history through MESSAGE-ID, then go to it.
THEN, when non-nil, is called with no arguments once BUFFER shows it."
  (let ((session (t3-shell-buffer-session buffer)))
    (if (with-current-buffer buffer (t3-shell-recall-goto message-id query))
        (progn (when then (funcall then))
               (message "Recalled %s" (t3-shell-session-title session)))
      (t3-shell-session-call
       session "history" `((throughEntryId . ,message-id))
       (lambda (result failure)
         (cond
          (failure (message "T3: %s" failure))
          ((not (buffer-live-p buffer)))
          ((with-current-buffer buffer (t3-shell-rerender) (t3-shell-recall-goto message-id query))
           (when then (funcall then))
           (message "Recalled %s" (t3-shell-session-title session)))
          ((t3-shell-truthy (alist-get 'found result))
           (message "T3 found the message, but this shell shows no row for it"))
          (t (message "T3 no longer has that message"))))))))

(defun t3-shell-recall-open (env thread-id &optional message-id query)
  "Show THREAD-ID of ENV.
With MESSAGE-ID, move to that message highlighting QUERY."
  (let* ((buffer (t3-shell-open-thread env thread-id t))
         (session (t3-shell-buffer-session buffer)))
    (when message-id
      (if (t3-shell-session-opened session)
          (t3-shell-recall--page-to buffer message-id query)
        (let (token)
          (setq token (t3-shell-subscribe-to
                       :event nil :session session
                       :on-event (lambda (ev)
                                   (pcase (plist-get ev :event)
                                     ("session-restored"
                                      (t3-shell-unsubscribe token)
                                      ;; Let the open callback render the transcript first.
                                      (run-at-time 0 nil (lambda ()
                                                           (when (buffer-live-p buffer)
                                                             (t3-shell-recall--page-to buffer message-id query)))))
                                     ((or "error" "thread-deleted" "clean-up")
                                      (t3-shell-unsubscribe token)))))))))
    buffer))

;;;###autoload
(defun t3-shell-recall (query &optional this-project)
  "Search every connected T3 server for QUERY and open the chosen hit in its shell.
With THIS-PROJECT (prefix argument in a shell), search only the shell's project."
  (interactive (t3-shell-recall--read-query))
  (t3-shell-recall--run query this-project #'t3-shell-recall-open))

;;;###autoload
(defun t3-shell-recall-read (query &optional this-project)
  "Search every connected T3 server for QUERY and read the chosen hit's thread.
The thread opens in the reader view (`t3-shell-recall-read-thread') at the
hit, not in a shell.  THIS-PROJECT as for `t3-shell-recall'."
  (interactive (t3-shell-recall--read-query))
  (t3-shell-recall--run query this-project #'t3-shell-recall-read-thread))

(defun t3-shell-recall--run (query scope open)
  (let ((hit (t3-shell-recall--choose query scope)))
    (funcall open (plist-get hit :env) (plist-get hit :thread)
             (alist-get 'messageId (plist-get hit :match)) query)))

(defvar t3-shell-recall-history nil
  "Minibuffer history of recall queries.")

(defun t3-shell-recall--read-query ()
  "Interactive arguments of the recall commands: (QUERY SCOPE)."
  (let ((scope (and current-prefix-arg (or (t3-shell-recall--current-project)
                                           (user-error "Open a project thread with M-x t3-shell")))))
    (list (read-string (if scope "Search this project: " "Search all threads: ") nil 't3-shell-recall-history) scope)))

(defun t3-shell-recall--choose (query scope)
  "Search for QUERY (in SCOPE, a (ENV . PROJECT-ID), or everywhere) and read a hit."
  (when (< (length (string-trim query)) 2) (user-error "Type at least two characters"))
  (pcase-let* ((`(,hits . ,coverage)
                (t3-shell-recall--query query (and scope (list (cons (t3-shell-env-url (car scope)) (cdr scope))))))
               (candidates (cl-loop for hit in hits for i from 0 collect (t3-shell-recall--candidate hit i)))
               (prompt (if coverage (format "Matches for %s (%s): " query coverage) (format "Matches for %s: " query))))
    (setq t3-shell-recall--hits (vconcat hits))
    (or (t3-shell-recall--hit (completing-read prompt (t3-shell-recall--table candidates) nil t))
        (user-error "No hit chosen"))))

;;;; Reader view
;;
;; A read-only buffer over T3's whole transcript of a thread (the helper's
;; `thread-transcript', older pages included), with no shell and no
;; subscription.  The clean view shows prompts and answers only; tools,
;; thoughts and other activity stay in the buffer under an invisibility spec,
;; so `c' toggles them without a re-render.

(defcustom t3-shell-recall-reader-clean t
  "Whether a new reader starts in the clean view (prompts and answers only)."
  :type 'boolean
  :group 't3-shell-recall)

(defface t3-shell-recall-reader-heading '((t :inherit bold))
  "Face for the You/Agent heading of a message in the reader."
  :group 't3-shell-recall)

(defvar-local t3-shell-recall-reader--source nil
  "(ENV THREAD-ID TITLE ROWS) of this reader.")

(defvar-local t3-shell-recall-reader--owner-id nil
  "Identity of the server that supplied the displayed transcript.")

(defun t3-shell-recall-reader--follow-link (dest)
  "Follow DEST from the source of the reader block at point."
  (pcase-let ((`(,env ,thread-id . ,_) (or t3-shell-recall-reader--source (user-error "Nothing read yet"))))
    (if (string-match-p "\\`\\(?:t3code\\|t3-thread\\|t3-citation\\)://" dest)
        (browse-url dest) ; preserve the reader's existing deep-link behavior
      (t3-shell--follow-source-link dest env t3-shell-recall-reader--owner-id
                                   (or (plist-get (get-text-property (point) 't3-shell-recall-block) :source-thread)
                                       thread-id)))))

(defvar-keymap t3-shell-recall-reader-mode-map
  :doc "Keys of `t3-shell-recall-reader-mode'."
  :parent special-mode-map
  "n" #'t3-shell-recall-reader-next-user
  "p" #'t3-shell-recall-reader-previous-user
  "TAB" #'t3-shell-recall-reader-next-message
  "<backtab>" #'t3-shell-recall-reader-previous-message
  "N" #'t3-shell-recall-reader-next-agent
  "P" #'t3-shell-recall-reader-previous-agent
  "]" #'t3-shell-recall-reader-next-message
  "[" #'t3-shell-recall-reader-previous-message
  "c" #'t3-shell-recall-reader-toggle-clean
  "m" #'t3-shell-recall-reader-export
  "RET" #'t3-shell-recall-reader-open-shell
  "o" #'t3-shell-recall-reader-open-shell
  "?" #'describe-mode)

(t3-shell--evil-panel-keys t3-shell-recall-reader-mode-map "RET" "o" "TAB" "<backtab>" "]" "[" "c" "m")

(define-derived-mode t3-shell-recall-reader-mode special-mode "T3-Reader"
  "Read a T3 thread's whole transcript.
\\<t3-shell-recall-reader-mode-map>
\\[t3-shell-recall-reader-next-user] / \\[t3-shell-recall-reader-previous-user]  next / previous prompt
\\[t3-shell-recall-reader-next-agent] / \\[t3-shell-recall-reader-previous-agent]  next / previous answer
\\[t3-shell-recall-reader-next-message] / \\[t3-shell-recall-reader-previous-message]  next / previous message
\\[t3-shell-recall-reader-toggle-clean]  clean view (prompts and answers only) or full view
\\[t3-shell-recall-reader-export]  Markdown of what the view shows, in a new buffer
\\[t3-shell-recall-reader-open-shell]  open the thread in a shell at this message
\\[revert-buffer]  read the transcript again"
  (t3-shell-wrap-lines)
  (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-recall-reader-refresh)))
  (setq-local t3-shell-context-environment-function (lambda () (car t3-shell-recall-reader--source)))
  (setq-local t3-shell-markdown-link-function #'t3-shell-recall-reader--follow-link)
  (visual-line-mode 1))

(defun t3-shell-recall-reader--kind (item)
  (pcase (alist-get 'type item)
    ("user_message" 'user)
    ("assistant_message" 'agent)
    (_ 'activity)))

(defun t3-shell-recall-reader--activity-text (item)
  "One line for activity ITEM.
Its title and input (a command), else its text or type."
  (let ((title (t3-shell-string (alist-get 'title item)))
        (input (and (stringp (alist-get 'input item)) (t3-shell-string (t3-shell-ui-command-text (alist-get 'input item))))))
    (t3-shell--one-line
     (cond ((and title input (not (equal title input))) (concat title " · " input))
           ((or title input))
           ((t3-shell-string (alist-get 'text item)))
           (t (alist-get 'type item))))))

(defun t3-shell-recall-reader--render-item (item &optional source-thread)
  "The reader's block for transcript ITEM, originating in SOURCE-THREAD."
  (let* ((kind (t3-shell-recall-reader--kind item))
         (body (pcase kind
                 ('user (concat (propertize "You" 'face 't3-shell-recall-reader-heading) "\n"
                                (string-trim-right (or (alist-get 'text item) "")) "\n\n"))
                 ('agent (concat (propertize "Agent" 'face 't3-shell-recall-reader-heading) "\n"
                                 (string-trim-right (t3-shell-markdown-align-tables
                                                     (t3-shell-markdown-render (or (alist-get 'text item) "")))) "\n\n"))
                 (_ (propertize (concat "  ▸ " (t3-shell-recall-reader--activity-text item) "\n\n")
                                'face 't3-shell-dim 'invisible 't3-shell-recall-activity)))))
    (setq body (concat body))
    (add-text-properties 0 (length body)
                         (list 't3-shell-recall-block (list :id (alist-get 'id item) :kind kind :source-thread source-thread
                                                            :message (alist-get 'messageId item) :item item))
                         body)
    (put-text-property 0 1 't3-shell-recall-start kind body)
    body))

(defun t3-shell-recall-reader--fill (buffer env thread-id title rows owner-id)
  "Render ROWS of THREAD-ID (ENV, TITLE) into BUFFER, pinned to OWNER-ID."
  (with-current-buffer buffer
    (let ((inhibit-read-only t)
          (clean (if t3-shell-recall-reader--source
                     (memq 't3-shell-recall-activity (if (listp buffer-invisibility-spec) buffer-invisibility-spec))
                   t3-shell-recall-reader-clean)))
      (t3-shell-redraw (lambda () (plist-get (get-text-property (point) 't3-shell-recall-block) :id))
        (erase-buffer)
        (insert (propertize title 'face 'bold) "\n"
                (propertize (format "%s · %s · %d items\n\n" (t3-shell-env-label env)
                                    (if clean "clean view" "full view") (length rows))
                            'face 't3-shell-dim))
        (dolist (row rows)
          (insert (t3-shell-recall-reader--render-item
                   (alist-get 'item row) (or (alist-get 'sourceThreadId row) (t3-shell-get row 'item 'threadId))))))
      (setq t3-shell-recall-reader--source (list env thread-id title rows)
            t3-shell-recall-reader--owner-id owner-id)
      (if clean (add-to-invisibility-spec 't3-shell-recall-activity)
        (remove-from-invisibility-spec 't3-shell-recall-activity)))))

(defun t3-shell-recall-reader--parse (text)
  "TITLE and rows of `thread-transcript' TEXT: (TITLE . ROWS)."
  (let* ((lines (split-string (or text "") "\n" t))
         (parse (lambda (line) (ignore-errors (json-parse-string line :object-type 'alist :null-object nil
                                                                 :false-object nil :array-type 'list))))
         (header (funcall parse (car lines))))
    (cons (t3-shell-string (alist-get 'title header))
          (sort (delq nil (mapcar parse (cdr lines)))
                (lambda (a b) (< (or (alist-get 'position a) 0) (or (alist-get 'position b) 0)))))))

(defvar-local t3-shell-recall-reader--target nil
  "The (ENV . THREAD-ID) shown by this reader buffer.")

(defun t3-shell-recall-reader--find (env thread-id)
  "Return an existing live reader buffer for (ENV . THREAD-ID), or nil."
  (let ((target (cons env thread-id)))
    (seq-find (lambda (buf)
                (and (buffer-live-p buf)
                     (with-current-buffer buf
                       (and (derived-mode-p 't3-shell-recall-reader-mode)
                            (equal t3-shell-recall-reader--target target)))))
              (buffer-list))))

;;;###autoload
(defun t3-shell-recall-read-thread (env thread-id &optional message-id query)
  "Show THREAD-ID of ENV in a reader buffer and return it.
T3's whole transcript is fetched; with MESSAGE-ID, point goes to that message
and QUERY (or its first word) is highlighted in it."
  (let* ((target (cons env thread-id)) ; identity also distinguishes successive reads
         (owner-id (t3-shell-env-id env))
         (title (or (t3-shell-string (alist-get 'title (t3-shell-row env thread-id))) "T3 thread"))
         (buffer (or (t3-shell-recall-reader--find env thread-id)
                     (generate-new-buffer (format "*T3 Reader: %s*" title)))))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-recall-reader-mode) (t3-shell-recall-reader-mode))
      (setq t3-shell-recall-reader--target target)
      (let ((inhibit-read-only t))
        (when (zerop (buffer-size)) (insert (propertize "Reading the transcript…" 'face 't3-shell-dim)))))
    (t3-shell-thread-call
     env thread-id "thread-transcript" nil
     (lambda (result failure)
       (cond
        ((not (and (buffer-live-p buffer) (eq target (buffer-local-value 't3-shell-recall-reader--target buffer)))))
        ((not (equal owner-id (t3-shell-env-id env))) (message "The server changed; reopen the reader"))
        (failure (message "T3: %s" failure))
        (t
         (pcase-let ((`(,heading . ,rows) (t3-shell-recall-reader--parse result)))
           (t3-shell-recall-reader--fill buffer env thread-id (or heading title) rows owner-id)
           (with-current-buffer buffer
             (when (and heading (not (string-search heading (buffer-name))))
               (rename-buffer (format "*T3 Reader: %s*" heading) t))
             (when message-id (t3-shell-recall-reader-goto message-id query))))))))
    (pop-to-buffer buffer t3-shell-display-action)
    buffer))

(defun t3-shell-recall-reader--block-start (predicate)
  "Start of the first block whose plist satisfies PREDICATE, or nil."
  (let ((pos (point-min)) found)
    (while (and pos (not found))
      (let ((block (get-text-property pos 't3-shell-recall-block)))
        (if (and (get-text-property pos 't3-shell-recall-start) (funcall predicate block))
            (setq found pos)
          (setq pos (next-single-property-change pos 't3-shell-recall-start)))))
    found))

(defun t3-shell-recall-reader-goto (message-id &optional query)
  "Move to MESSAGE-ID in this reader and highlight QUERY (or its first word) in it."
  (when-let* ((start (t3-shell-recall-reader--block-start
                      (lambda (block) (or (equal (plist-get block :message) message-id)
                                          (equal (plist-get block :id) message-id))))))
    (when (eq 'activity (plist-get (get-text-property start 't3-shell-recall-block) :kind))
      (remove-from-invisibility-spec 't3-shell-recall-activity))
    (t3-shell-recall--highlight start 't3-shell-recall-block query)))

(defun t3-shell-recall-reader--ensure ()
  "Signal a user error unless this is a reader buffer; return nil."
  (unless (derived-mode-p 't3-shell-recall-reader-mode) (user-error "Not in a T3 reader buffer")))

(defun t3-shell-recall-reader--move (direction kinds)
  "Move to the next (DIRECTION 1) or previous (-1) visible block start of KINDS."
  (let ((pos (point)) found)
    ;; From inside a block, a backward move first leaves that block's start behind.
    (while (and (not found)
                (setq pos (if (> direction 0)
                              (next-single-property-change pos 't3-shell-recall-start)
                            (previous-single-property-change pos 't3-shell-recall-start))))
      (let ((kind (get-text-property pos 't3-shell-recall-start)))
        (when (and kind (memq kind kinds) (not (invisible-p pos)) (/= pos (point)))
          (setq found pos))))
    (unless found
      (user-error "No %s %s" (if (> direction 0) "next" "previous")
                  (pcase kinds ('(user) "prompt") ('(agent) "answer") (_ "message"))))
    (goto-char found)))

(defun t3-shell-recall-reader-next-user ()
  "Go to the next prompt."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (t3-shell-recall-reader--move 1 '(user)))
(defun t3-shell-recall-reader-previous-user ()
  "Go to the previous prompt."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (t3-shell-recall-reader--move -1 '(user)))
(defun t3-shell-recall-reader-next-agent ()
  "Go to the next answer."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (t3-shell-recall-reader--move 1 '(agent)))
(defun t3-shell-recall-reader-previous-agent ()
  "Go to the previous answer."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (t3-shell-recall-reader--move -1 '(agent)))
(defun t3-shell-recall-reader-next-message ()
  "Go to the next prompt or answer."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (t3-shell-recall-reader--move 1 '(user agent)))
(defun t3-shell-recall-reader-previous-message ()
  "Go to the previous prompt or answer."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (t3-shell-recall-reader--move -1 '(user agent)))

(defun t3-shell-recall-reader--clean-p ()
  (and (listp buffer-invisibility-spec) (memq 't3-shell-recall-activity buffer-invisibility-spec) t))

(defun t3-shell-recall-reader-toggle-clean ()
  "Switch between the clean view (prompts and answers) and the full view."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (if (t3-shell-recall-reader--clean-p)
      (remove-from-invisibility-spec 't3-shell-recall-activity)
    (add-to-invisibility-spec 't3-shell-recall-activity))
  (save-excursion
    ;; The status line is the second line; the first is the thread title.
    (goto-char (point-min))
    (forward-line 1)
    (when (re-search-forward "\\(clean\\|full\\) view" (line-end-position) t)
      (let ((inhibit-read-only t))
        (replace-match (if (t3-shell-recall-reader--clean-p) "clean view" "full view") t t))))
  (message "%s view" (if (t3-shell-recall-reader--clean-p) "Clean" "Full")))

(defun t3-shell-recall-reader-export ()
  "Show the reader's thread as Markdown in a new buffer and return that buffer.
The clean view exports prompts and answers; the full view adds each tool,
thought and other activity as a quoted line."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (pcase-let* ((`(,_env ,_thread ,title ,rows) (or t3-shell-recall-reader--source (user-error "Nothing read yet")))
               (clean (t3-shell-recall-reader--clean-p))
               (buffer (generate-new-buffer (format "*T3 Markdown: %s*" title))))
    (with-current-buffer buffer
      (insert "# " title "\n")
      (dolist (row rows)
        (let* ((item (alist-get 'item row))
               (kind (t3-shell-recall-reader--kind item)))
          (pcase kind
            ('user (insert "\n## You\n\n" (string-trim (or (alist-get 'text item) "")) "\n"))
            ('agent (insert "\n## Agent\n\n" (string-trim (or (alist-get 'text item) "")) "\n"))
            (_ (unless clean (insert "\n> " (t3-shell-recall-reader--activity-text item) "\n"))))))
      (if (fboundp 'markdown-mode) (markdown-mode) (text-mode))
      (goto-char (point-min)))
    (when (called-interactively-p 'interactive) (pop-to-buffer buffer))
    buffer))

(defun t3-shell-recall-reader-open-shell ()
  "Open this reader's thread in a T3 Shell at the message at point."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (pcase-let ((`(,env ,thread ,_title ,_rows) (or t3-shell-recall-reader--source (user-error "Nothing read yet")))
              (block (get-text-property (point) 't3-shell-recall-block)))
    (t3-shell-recall-open env thread (plist-get block :message))))

(defun t3-shell-recall-reader-refresh ()
  "Read this reader's transcript from T3 again."
  (interactive (t3-shell-recall-reader--ensure) t3-shell-recall-reader-mode)
  (pcase-let ((`(,env ,thread ,_title ,_rows) (or t3-shell-recall-reader--source (user-error "Nothing read yet"))))
    (t3-shell-recall-read-thread env thread)))

;;;###autoload
(defun t3-shell-recall-reader ()
  "Read the current shell's or viewport's thread in the reader view.
Point goes to the message at point."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session))
         (thread (t3-shell--require-thread-id session))
         (item (alist-get 'item (get-text-property (point) 't3-shell-row))))
    (t3-shell-recall-read-thread (t3-shell-session-env session) thread
                                 (and item (or (alist-get 'messageId item) (alist-get 'id item))))))

;;;; Prompt history

(defun t3-shell-recall--user-messages (session)
  "Texts of the user messages SESSION has loaded, newest first."
  (let (texts)
    (dolist (row (alist-get 'visibleTurnItems (t3-shell-session-projection session)))
      (let ((item (alist-get 'item row)))
        (when (equal (alist-get 'type item) "user_message")
          (when-let* ((text (t3-shell-string (alist-get 'text item))))
            (push text texts)))))
    texts))

(defun t3-shell-recall--prompts (buffer)
  "Prompts to recall in BUFFER: ((TEXT . TITLE-OR-NIL) ...).
This shell's come first, with no repeats."
  (let ((seen (make-hash-table :test #'equal)) prompts)
    (cl-flet ((add (text title)
                (let ((key (string-trim (t3-shell-ui-strip-bootstrap text))))
                  (unless (or (string-empty-p key) (gethash key seen))
                    (puthash key t seen)
                    (push (cons text title) prompts)))))
      (with-current-buffer buffer
        (dolist (text (and t3-shell--input-ring (ring-elements t3-shell--input-ring))) (add text nil)))
      (when-let* ((session (t3-shell-buffer-session buffer)))
        (dolist (text (t3-shell-recall--user-messages session)) (add text nil)))
      (dolist (other (t3-shell-buffers))
        (unless (eq other buffer)
          (let ((session (t3-shell-buffer-session other)))
            (dolist (text (t3-shell-recall--user-messages session)) (add text (t3-shell-session-title session)))))))
    (nreverse prompts)))

;;;###autoload
(defun t3-shell-recall-input ()
  "Insert an earlier prompt from this or another open shell at point.
A draft in the prompt stays; with point above the prompt, insert at its end."
  (interactive nil t3-shell-mode t3-shell-viewport-compose-mode)
  (let* ((shell (if (derived-mode-p 't3-shell-viewport-compose-mode) (t3-shell-viewport--live-shell) (current-buffer)))
         (_ (unless (t3-shell-buffer-session shell) (t3-shell--need-shell)))
         (prompts (t3-shell-recall--prompts shell))
         (_ (unless prompts (user-error "No earlier prompts")))
         (candidates (cl-loop for (text . title) in prompts
                              for i from 0
                              collect (concat (propertize (t3-shell--one-line text) 'face nil)
                                              (propertize (char-to-string (+ t3-shell-recall--key-char i)) 'invisible t))))
         (table (lambda (string predicate action)
                  (if (eq action 'metadata)
                      `(metadata (category . t3-shell-prompt)
                                 (display-sort-function . identity) (cycle-sort-function . identity)
                                 (annotation-function
                                  . ,(lambda (c)
                                       (when-let* ((title (cdr (nth (- (aref c (1- (length c))) t3-shell-recall--key-char)
                                                                    prompts))))
                                         (propertize (concat "  " title) 'face 't3-shell-dim)))))
                    (complete-with-action action candidates string predicate))))
         (choice (completing-read "Search prompts: " table nil t))
         (index (and (> (length choice) 0) (- (aref choice (1- (length choice))) t3-shell-recall--key-char))))
    (unless (and index (<= 0 index) (< index (length prompts))) (user-error "No prompt chosen"))
    (unless (t3-shell--in-input-p) (goto-char (point-max)))
    (insert (car (nth index prompts)))))

;;;; In-thread find

(defvar-local t3-shell--find-state nil
  "Plist (:query QUERY :index INDEX :total TOTAL) from `t3-shell-find'.")

(defvar t3-shell-find-history nil
  "Minibuffer history of `t3-shell-find' queries.")

(defun t3-shell-find--ensure ()
  "Check for a launched thread before asking, returning no interactive args."
  (t3-shell-ui--ensure-transcript)
  (t3-shell--require-thread-id (t3-shell-current-session))
  nil)

;;;###autoload
(defun t3-shell-find (query &optional index)
  "Search this thread's full history for QUERY via the helper and jump to INDEX.
From a viewport's view page, search its shell's thread and show the match's
page.  The last query is the default."
  (interactive (progn (t3-shell-find--ensure)
                      (let ((last (plist-get t3-shell--find-state :query)))
                        (list (read-string (format-prompt "Search" last) nil 't3-shell-find-history last))))
               t3-shell-mode t3-shell-viewport-view-mode)
  (when (string-blank-p query) (user-error "Enter text to search"))
  (let* ((buffer (current-buffer))
         (shell (if (and (not (t3-shell-buffer-session buffer))
                         (derived-mode-p 't3-shell-viewport-view-mode))
                    (t3-shell-viewport--live-shell)
                  buffer))
         (session (or (t3-shell-buffer-session shell) (t3-shell--need-shell))))
    (t3-shell-session-call
     session "find" `((query . ,query) ,@(and index `((index . ,index))))
     (lambda (result failure)
       (if failure
           (message "T3: %s" failure)
         (let* ((total (or (alist-get 'total result) 0))
                (idx (or (alist-get 'index result) 0))
                (match (alist-get 'match result))
                (target (or (t3-shell-string (alist-get 'messageId match))
                            (t3-shell-string (alist-get 'entryId match)))))
           (if (or (null match) (zerop total))
               (message "No matches for %S" query)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq t3-shell--find-state (list :query query :index idx :total total)))
               (cond ((not target))
                     ((eq shell buffer) (t3-shell-recall--page-to shell target query))
                     (t (t3-shell-recall--page-to
                         shell target query
                         (lambda () (t3-shell-viewport-show-shell-point buffer))))))
             (message "Match %d/%d for %S" (1+ idx) total query))))))))

;;;###autoload
(defun t3-shell-find-next ()
  "Jump to the next match from the last `t3-shell-find'."
  (interactive (t3-shell-find--ensure) t3-shell-mode t3-shell-viewport-view-mode)
  (let* ((query (or (plist-get t3-shell--find-state :query) (user-error "Run `t3-shell-find' first")))
         (total (or (plist-get t3-shell--find-state :total) 0))
         (index (or (plist-get t3-shell--find-state :index) 0)))
    (t3-shell-find query (if (> total 0) (mod (1+ index) total) 0))))

;;;###autoload
(defun t3-shell-find-previous ()
  "Jump to the previous match from the last `t3-shell-find'."
  (interactive (t3-shell-find--ensure) t3-shell-mode t3-shell-viewport-view-mode)
  (let* ((query (or (plist-get t3-shell--find-state :query) (user-error "Run `t3-shell-find' first")))
         (total (or (plist-get t3-shell--find-state :total) 0))
         (index (or (plist-get t3-shell--find-state :index) 0)))
    (t3-shell-find query (if (> total 0) (mod (1- index) total) 0))))

(provide 't3-shell-recall)
;;; t3-shell-recall.el ends here
