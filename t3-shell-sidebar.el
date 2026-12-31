;;; t3-shell-sidebar.el --- Agent-view sidebar for T3 Shell -*- lexical-binding: t; -*-

;;; Commentary:

;; A side window listing threads across connected T3 servers.  The Inbox combines
;; Needs input and Completed.  The split layout and project view stay available.
;; TAB expands a family, named group or section.  T3 owns
;; pin, snooze, settle, unread and their order, and the helper computes each row's shelf,
;; attention and wake time as the stock sidebar does.  Actions go to T3 through
;; `t3-shell-thread-call' and apply to the marked rows, or the row at point.

;;; Code:

(require 'cl-lib)
(require 'iso8601)
(require 'map)
(require 'seq)
(require 'subr-x)
(require 'text-property-search)
(require 'hl-line)
(require 't3-shell)
(require 't3-shell-connections)
(require 't3-shell-recall)
(autoload 't3-shell-workflows "t3-shell-workflows" nil t)
(autoload 't3-shell-links-copy-values "t3-shell-links")
(autoload 't3-shell-links-copy-value "t3-shell-links")
(autoload 't3-shell-links-copy-thread-link-of "t3-shell-links")
(declare-function t3-shell-viewport-buffer "t3-shell-viewport")

(defgroup t3-shell-sidebar nil
  "Agent-view sidebar for T3 Shell."
  :group 't3-shell)

(defcustom t3-shell-sidebar-layout 'inbox
  "Initial sidebar layout.  Use V to switch without changing this setting."
  :type '(choice (const inbox) (const sections)))

(defcustom t3-shell-sidebar-folded-sections '(snoozed settled)
  "Sections that are folded when a sidebar opens.  TAB on the heading unfolds one.
The pinned threads and the Inbox have no heading, so they never fold."
  :type '(set (const :tag "Needs input" attention) (const :tag "Completed" idle)
              (const working) (const snoozed) (const settled)))

(defcustom t3-shell-sidebar-width 42
  "Width of the sidebar window."
  :type 'integer)

(defcustom t3-shell-sidebar-lock-width t
  "Non-nil keeps the sidebar at its width while other windows come and go.
You cannot drag its edge then; set `t3-shell-sidebar-width' instead.  With
nil you can, but Emacs may resize the sidebar too, for example when a window
closes after a workspace package restored the layout.  A change takes effect
when the sidebar is next shown."
  :type 'boolean)

(defcustom t3-shell-sidebar-side 'left
  "Frame side of the sidebar window."
  :type '(choice (const left) (const right)))

(defface t3-shell-sidebar-section '((t :inherit (bold font-lock-function-name-face)))
  "Face for a section or project header.")
(defface t3-shell-sidebar-unread '((t :inherit bold))
  "Face for the title of a thread with unseen output.")
(defface t3-shell-sidebar-quiet '((t :inherit shadow))
  "Face for the title of a snoozed or settled thread.")
(defface t3-shell-sidebar-marked '((t :inherit (bold warning)))
  "Face for a marked row.")
(defface t3-shell-sidebar-detail '((t :inherit shadow))
  "Face for a row's detail and project lines.")

(defconst t3-shell-sidebar--sections
  '((pinned . "Pinned") (attention . "Needs input") (idle . "Completed")
    (inbox . "Inbox") (working . "Working") (snoozed . "Snoozed") (settled . "Settled"))
  "Sections in display order.
As in stock, the pinned threads and the Inbox have no heading
\(`t3-shell-sidebar--headless-p').  The names are agent-shell-vertico's;
the order is stock's, where the Working shelf sits below the active
threads (here Needs input and Completed) and above Snoozed and Settled.")

(defconst t3-shell-sidebar--buffer-name "*T3 Sidebar*")

(defvar-local t3-shell-sidebar--view 'sections "Sections or projects view.")
(defvar-local t3-shell-sidebar--layout nil "Local override of `t3-shell-sidebar-layout'.")
(defvar-local t3-shell-sidebar--group-toggles nil "Named groups whose default expansion is inverted.")

(defun t3-shell-sidebar--inbox-p ()
  (eq (or t3-shell-sidebar--layout t3-shell-sidebar-layout) 'inbox))
(defvar-local t3-shell-sidebar--folded nil "Folded section symbols or project keys.")

(defun t3-shell-sidebar--headless-p (key)
  "Whether section KEY is drawn without a heading, and so never folds."
  (memq key '(pinned inbox)))

(defun t3-shell-sidebar--folded-p (key)
  "Whether section or project KEY hides its threads; a filter shows all it matches."
  (and (not t3-shell-sidebar--filter) (not (t3-shell-sidebar--headless-p key))
       (member key t3-shell-sidebar--folded)))

(defvar-local t3-shell-sidebar--page-generation 0 "Latest older-page request in this buffer.")
(defvar-local t3-shell-sidebar--marks nil "Marked rows as (URL . THREAD-ID).")
(defvar-local t3-shell-sidebar--mark-servers nil
  "Server IDs by URL for the marks, which can outlive a connection.")
(defvar-local t3-shell-sidebar--filter nil "The filter string rows must match (`t3-shell-sidebar-filter-parse'), or nil.")
(defvar-local t3-shell-sidebar--project-filter nil
  "Label of the project group this sidebar is filtered to from a row, or nil.")
(defvar-local t3-shell-sidebar--scope nil
  "The checkouts this buffer lists, as ((URL . PROJECT-ID) ...).
Nil means every thread.")
(defvar-local t3-shell-sidebar--older nil "Older settled (ENV . ROW) entries paged in for the scope.")
(defvar-local t3-shell-sidebar--older-pages 0 "Number of older pages requested from each server.")
(defvar-local t3-shell-sidebar--settled-limit 10 "Number of top-level Settled threads to show.")
(defvar-local t3-shell-sidebar--page-snapshot nil "Server identities and older row counts of the last page.")
(defvar-local t3-shell-sidebar--frontiers nil "Settle time and ID below which each scope may have unloaded rows.")
(defvar-local t3-shell-sidebar--loading nil "Non-nil while fetching older threads.")
(defvar-local t3-shell-sidebar--page-error nil "Error from the last older page request.")
(defvar-local t3-shell-sidebar--expanded nil "Keys of parents showing their immediate children.")
(defvar-local t3-shell-sidebar--more nil "Non-nil when T3 has older settled threads beyond those shown.")
(defvar t3-shell-sidebar--wake-timer nil)

;;;; Row model

(defun t3-shell-sidebar--key (env row) (cons (t3-shell-env-url env) (alist-get 'id row)))

(defun t3-shell-sidebar-section (row)
  "ROW's section symbol, from T3's shelf first.
As in Claude Code, the first match wins."
  (let ((shelf (alist-get 'shelf row))
        (status (car (t3-shell-row-status row))))
    (cond ((equal shelf "pinned") 'pinned)
          ((equal shelf "snoozed") 'snoozed)
          ((equal shelf "settled") 'settled)
          ((t3-shell-sidebar-needs-you-p row) 'attention)
          ((and t3-shell-working-shelf (not (alist-get 'group row))
                (or (equal shelf "working") (eq status 'working))) 'working)
          (t 'idle))))

(defun t3-shell-sidebar-needs-you-p (row)
  "Whether ROW waits for the user, whichever section it is listed in.
A pinned thread can."
  (or (alist-get 'attention row) (eq 'blocked (car (t3-shell-row-status row))) (t3-shell-row-guest-p row)))

(defun t3-shell-sidebar--guest-first-p (row)
  "Whether a guest's message is what ROW needs you for.
What its agent asks comes first, as in stock (resolveThreadRequest)."
  (and (t3-shell-row-guest-p row) (not (alist-get 'attention row)) (not (eq 'blocked (car (t3-shell-row-status row))))))

(defun t3-shell-sidebar--quiet-p (row)
  "Whether ROW is parked on the Snoozed or Settled shelf, drawn as one quiet line."
  (member (alist-get 'shelf row) '("snoozed" "settled")))

(defun t3-shell-sidebar-woke-p (row)
  "Whether ROW woke from a snooze after its last visit, which stock labels Woke."
  (when-let* ((woke (t3-shell-sidebar--time (alist-get 'wokeAt row))))
    (and (not (equal (alist-get 'settledOverride row) "settled"))
         (let ((visited (t3-shell-sidebar--time (alist-get 'lastVisitedAt row))))
           (or (null visited) (time-less-p visited woke))))))

(defun t3-shell-sidebar--unseen-failure-p (row)
  "Whether ROW's failed run ended after its last visit (stock hasUnseenRunFailure)."
  (let ((failed (t3-shell-sidebar--time
                 (or (alist-get 'latestRunCompletedAt row) (alist-get 'latestRunStartedAt row)
                     (alist-get 'latestRunRequestedAt row))))
        (visited (t3-shell-sidebar--time (alist-get 'lastVisitedAt row))))
    (or (null failed) (null visited) (time-less-p visited failed))))

(defun t3-shell-sidebar-status-label (row)
  "Stock's status label for ROW (SidebarThreadRow), or nil.
The label is Request (a guest's message waits), Working (with the time of a
long step), Waiting, Approval, Input, Limited, Failed, Woke or Done; nil when
it has nothing to report."
  (pcase-let ((`(,status . ,kind) (t3-shell-row-status row))
              (attention (alist-get 'attention row)))
    (cond ((t3-shell-sidebar--guest-first-p row) "Request")
          ((eq status 'working)
           (string-join (delq nil (list "Working" (t3-shell-row-long-step row))) " "))
          ((eq status 'blocked) (if (eq kind 'question) "Input" "Approval"))
          ((equal attention "approval") "Approval")
          (attention "Input")
          ((eq status 'limited) "Limited")
          ((and (eq status 'failed) (t3-shell-sidebar--unseen-failure-p row)) "Failed")
          ((t3-shell-sidebar-woke-p row) "Woke")
          ((eq status 'background) "Waiting")
          ((t3-shell-truthy (alist-get 'unread row)) "Done"))))

(defun t3-shell-sidebar--label-face (label)
  (pcase label
    ((or "Working" "Waiting") 't3-shell-running)
    ((or "Approval" "Input" "Request" "Limited" "Woke" (pred (string-prefix-p "Working "))) 'warning)
    ("Failed" 't3-shell-failed)
    (_ 't3-shell-ok)))

(defun t3-shell-sidebar--title (row)
  (let ((title (t3-shell-string (alist-get 'title row))))
    (if (or (null title) (string-blank-p title)) "Untitled thread" title)))

(defun t3-shell-sidebar--glyph (row)
  "ROW's `t3-shell-status-glyph'.
A failure seen since it happened shows a check, and so does an unread thread
on a quiet shelf."
  (pcase-let ((`(,status . ,kind) (t3-shell-row-status row)))
    (if (and (eq status 'failed) (not (t3-shell-sidebar--unseen-failure-p row)))
        (t3-shell-status-glyph 'done)
      (t3-shell-status-glyph status kind (and (not (t3-shell-sidebar--quiet-p row))
                                              (t3-shell-truthy (alist-get 'unread row)))))))

(defalias 't3-shell-sidebar--time #'t3-shell-time)

(defun t3-shell-sidebar--age (row &optional now)
  "Compact age of ROW's latest activity, such as 5m or 3d."
  (t3-shell-age (or (alist-get 'latestUserMessageAt row) (alist-get 'updatedAt row)) now))

(defun t3-shell-sidebar--until (row &optional now)
  "Compact time until snoozed ROW wakes, such as 1h, or ∞.
It is rounded as stock's shelf shows it."
  (when-let* ((time (t3-shell-wake-time row)))
    (if (eq time 'never) "∞"
      (let ((seconds (max 0 (float-time (time-subtract time (or now (current-time)))))))
        (cond ((< seconds 60) "now")
              ((< seconds 3570) (format "%dm" (ceiling seconds 60)))
              ((< seconds (* 23.5 3600)) (format "%dh" (round seconds 3600)))
              (t (format "%dd" (round seconds 86400))))))))

(defun t3-shell-sidebar-detail (row &optional env)
  "The detail line for ROW on ENV.
What it waits for, why it stopped, or its last message. A thread flagged by its
subagents, side chats or delegated tasks names them as stock's
childThreadInputsTitle does (\"Subagent needs approval\")."
  (pcase-let ((`(,status . ,_kind) (t3-shell-row-status row))
              (children (and env (alist-get 'attention row)
                             (t3-shell-child-inputs env (alist-get 'id row)))))
    (cond
     ((and (not (eq status 'blocked)) (alist-get 'attention row)
           (or children (null (t3-shell--request-kind row))))
      (cond (children
             (let ((hosts (delete-dups
                           (cl-loop for (owner . _) in children unless (eq env owner)
                                    collect (t3-shell-env-display-label owner)))))
               (concat (t3-shell-child-inputs-title (mapcar #'cdr children))
                       (when hosts (concat " @ " (string-join hosts ", "))))))
            ((equal (alist-get 'attention row) "approval") "Subagent needs approval")
            (t "Subagent needs input")))
     ((t3-shell-sidebar--guest-first-p row) "A guest's message waits for you")
     ((eq status 'limited)
      (let ((reset (alist-get 'usageLimitResetAt row)))
        (if (t3-shell-sidebar--time reset) (concat "Usage limit; resets " (t3-shell-limit--clock reset)) "Usage limit reached")))
     ((eq status 'failed) (t3-shell--one-line (or (t3-shell-string (alist-get 'lastError row)) "Failed")))
     ((equal (alist-get 'shelf row) "snoozed")
      (let ((until (t3-shell-wake-time row)))
        (if (and until (not (eq until 'never)))
            (concat "Wakes " (t3-shell-limit--clock (alist-get 'snoozedUntil row)))
          "Snoozed")))
     (t (let ((message (alist-get 'latestVisibleMessage row)))
          (and message (t3-shell--one-line (t3-shell-string (alist-get 'text message)))))))))

(defun t3-shell-sidebar--parent (entry)
  "The key (URL . THREAD-ID) of the thread ENTRY is listed under, or nil.
ENTRY is (ENV . ROW).  The parent is a side chat's or subagent's parent, or the
delegator of a task delegated from a server connected here
\(`t3-shell-row-parent')."
  (when-let* ((parent (t3-shell-row-parent (car entry) (cdr entry))))
    (cons (t3-shell-env-url (car parent)) (cdr parent))))

(defun t3-shell-sidebar--listed-parent-p (entry)
  "Whether ENTRY's parent is a thread T3 lists (present and not archived)."
  (when-let* ((key (t3-shell-sidebar--parent entry))
              (env (t3-shell-env-by-url (car key)))
              (row (t3-shell-row env (cdr key))))
    (not (equal (alist-get 'shelf row) "archive"))))

(defun t3-shell-sidebar--counts-p (entry)
  "Whether (ENV . ROW) ENTRY counts as one thread that needs you.
Stock lists only the top thread of a family, whose row carries what its
children ask, so a child under a listed parent never counts."
  (and (t3-shell-sidebar-needs-you-p (cdr entry))
       (not (t3-shell-sidebar--listed-parent-p entry))))

(defun t3-shell-sidebar-group-label (env project-id)
  "The name stock gives PROJECT-ID's project group on ENV.
This is stock's deriveProjectGroupLabel. Checkouts sharing one title keep it,
unless it is only the repository's name; otherwise the group takes the
repository's display name, then its name, then the first title."
  (let* ((project (t3-shell-project env project-id))
         (key (t3-shell-string (alist-get 'groupKey project)))
         (members (or (and key (seq-filter (lambda (p) (equal key (alist-get 'groupKey p))) (t3-shell-projects env)))
                      (list project)))
         (fallback (t3-shell-project-name env project-id)))
    (if (or (null project) (t3-shell-truthy (alist-get 'scratch project))) fallback
      (or (t3-shell--group-title members) fallback))))

(defvar t3-shell-sidebar--labels nil
  "Project labels by (URL . PROJECT-ID) while a list is drawn; else nil.")

(defun t3-shell-sidebar--project-label (env row)
  (let* ((id (alist-get 'projectId row)) (key (cons (t3-shell-env-url env) id)))
    (or (and t3-shell-sidebar--labels (gethash key t3-shell-sidebar--labels))
        (let* ((name (t3-shell-sidebar-group-label env id))
               (label (if (cdr (t3-shell-connected-environments)) (format "%s @ %s" name (t3-shell-env-label env))
                        name)))
          (when t3-shell-sidebar--labels (puthash key label t3-shell-sidebar--labels))
          label))))

(defun t3-shell-sidebar--pull-request (row)
  "The pull request ROW is linked to, as stock's row badge shows it; or nil.
The newest comes first."
  (car (sort (seq-remove (lambda (link) (equal "stack-dismissed" (alist-get 'source link)))
                         (append (alist-get 'pullRequests row) nil))
             (lambda (a b) (string> (or (alist-get 'updatedAt (alist-get 'snapshot a)) (alist-get 'linkedAt a) "")
                                    (or (alist-get 'updatedAt (alist-get 'snapshot b)) (alist-get 'linkedAt b) ""))))))

(defun t3-shell-sidebar--project-line (env row)
  "ROW's project, branch and linked pull request, as stock's row shows them."
  (let ((branch (t3-shell-string (alist-get 'branch row)))
        (pr (t3-shell-sidebar--pull-request row)))
    (string-join (delq nil (list (t3-shell-sidebar--project-label env row)
                                 branch (and pr (format "#%s" (alist-get 'number pr)))
                                 (t3-shell-row-provider row))) " · ")))

(defun t3-shell-sidebar--in-scope-p (entry)
  (or (null t3-shell-sidebar--scope)
      (member (cons (t3-shell-env-url (car entry)) (alist-get 'projectId (cdr entry))) t3-shell-sidebar--scope)))

(defun t3-shell-sidebar--older-count (env)
  "Number of Settled threads on ENV in scope outside its live snapshot."
  (cl-loop for item in (alist-get 'counts (gethash env t3-shell--older-settled))
           when (or (null t3-shell-sidebar--scope)
                    (member (cons (t3-shell-env-url env) (alist-get 'projectId item)) t3-shell-sidebar--scope))
           sum (alist-get 'count item)))

(defun t3-shell-sidebar--paged-p (entry)
  "Whether ENTRY still belongs to this sidebar and is absent from live rows."
  (and (eq (t3-shell-env-state (car entry)) 'connected)
       (t3-shell-sidebar--in-scope-p entry)
       (not (t3-shell-row (car entry) (alist-get 'id (cdr entry))))))

(defun t3-shell-sidebar--unloaded ()
  "Number of Settled threads still missing from this view."
  (if t3-shell-sidebar--filter 0
    (max 0 (- (cl-loop for env in (t3-shell-connected-environments) sum (t3-shell-sidebar--older-count env))
              (seq-count #'t3-shell-sidebar--paged-p t3-shell-sidebar--older)))))

(defun t3-shell-sidebar--listed-families (entries)
  "Remove superseded copies and unlisted families from scoped ENTRIES.
A side chat or subagent waits for its parent to load.  A delegated task
stays reachable when its parent server or thread is missing."
  (let ((rows (make-hash-table :test #'equal)) (hidden (make-hash-table :test #'eq)))
    (dolist (entry entries)
      (puthash (t3-shell-sidebar--key (car entry) (cdr entry)) entry rows))
    (dolist (entry entries)
      (when-let* ((move (alist-get 'handoff (cdr entry)))
                  ((equal "departed" (alist-get 'state move)))
                  (target (t3-shell-env-by-id (alist-get 'environmentId move)))
                  ((gethash (cons (t3-shell-env-url target) (alist-get 'threadId move)) rows)))
        (puthash entry t hidden)))
    (cl-labels ((listed (entry)
                  (let ((lineage (alist-get 'lineage (cdr entry))))
                    (cond ((gethash entry hidden) nil)
                          ((t3-shell-truthy (alist-get 'workflowStep lineage)) nil)
                          ((or (t3-shell-truthy (alist-get 'sideChat lineage))
                               (equal (alist-get 'relationshipToParent lineage) "subagent"))
                           ;; Mark before descending to stop a broken lineage cycle.
                           (puthash entry t hidden)
                           (when-let* ((parent (gethash (t3-shell-sidebar--parent entry) rows))
                                       ((listed parent)))
                             (remhash entry hidden) t))
                          (t t)))))
      (seq-filter #'listed entries))))

(defun t3-shell-sidebar--entries ()
  "Scoped live and paged rows, including children for TAB expansion.
Explicit filters can find a child even when its parent is unavailable."
  (let* ((live (seq-filter #'t3-shell-sidebar--in-scope-p (t3-shell-all-rows)))
         (older (seq-filter #'t3-shell-sidebar--paged-p t3-shell-sidebar--older))
         (out (seq-remove (lambda (entry) (equal (alist-get 'shelf (cdr entry)) "archive")) (append live older))))
    (if-let* ((filter (t3-shell-sidebar-filter-parse t3-shell-sidebar--filter)))
        (seq-filter (lambda (entry) (t3-shell-sidebar--filter-match-p filter entry)) out)
      (t3-shell-sidebar--listed-families out))))

;;;; Filter

(defconst t3-shell-sidebar--filter-prefixes
  '(("status" . :state) ("name" . :name) ("output" . :output) ("agent" . :agent) ("project" . :project)
    ("s" . :state) ("n" . :name) ("o" . :output) ("a" . :agent) ("p" . :project))
  "Filter prefixes and the field each fills.
They are spelled as agent-shell-vertico's sidebar (and Claude Code) spell them.")

(defun t3-shell-sidebar-filter-parse (string)
  "The filter STRING asks for as a plist, or nil for none.
A word PREFIX:VALUE fills that field of `t3-shell-sidebar--filter-prefixes'
\(the last one wins; an empty value is ignored); every other word joins
`:text'.  Values are downcased."
  (let (filter text)
    (dolist (word (split-string (or string "") "[[:space:]]+" t))
      (let ((word (downcase word)))
        (if-let* (((string-match "\\`\\([a-z]+\\):\\(.*\\)\\'" word))
                  (field (alist-get (match-string 1 word) t3-shell-sidebar--filter-prefixes nil nil #'equal)))
            (unless (string-empty-p (match-string 2 word))
              (setq filter (plist-put filter field (match-string 2 word))))
          (push word text))))
    (when text (setq filter (plist-put filter :text (nreverse text))))
    filter))

(defun t3-shell-sidebar--has-p (value &rest texts)
  (seq-some (lambda (text) (and (stringp text) (string-search value (downcase text)))) texts))

(defun t3-shell-sidebar--filter-match-p (filter entry)
  "Whether (ENV . ROW) ENTRY satisfies every part of FILTER, case aside.
`:state' starts the row's status label, section, shelf or Inbox; `:name' is in
the title; `:output' in the last message or error; `:agent' starts the provider
instance; `:project' is in the project group's or the checkout's name; each
`:text' word is in the title, detail or project."
  (pcase-let* ((`(,env . ,row) entry)
               ((map :state :name :output :agent :project :text) filter)
               (title (t3-shell-sidebar--title row))
               (section (t3-shell-sidebar-section row))
               (project-label (t3-shell-sidebar--project-label env row))
               (checkout (t3-shell-project-name env (alist-get 'projectId row)))
               (message (t3-shell-string (alist-get 'text (alist-get 'latestVisibleMessage row)))))
    (and (or (null state)
             (seq-some (lambda (label) (and label (string-prefix-p state (downcase label))))
                       (list (t3-shell-sidebar-status-label row)
                             (alist-get section t3-shell-sidebar--sections)
                             (and (memq section '(attention idle)) "Inbox")
                             (t3-shell-string (alist-get 'shelf row)))))
         (or (null name) (t3-shell-sidebar--has-p name title))
         (or (null output) (t3-shell-sidebar--has-p output message (t3-shell-string (alist-get 'lastError row))))
         (or (null agent)
             (let ((instance (t3-shell-string (alist-get 'providerInstanceId row))))
               (and instance (string-prefix-p agent (downcase instance)))))
         (or (null project) (t3-shell-sidebar--has-p project project-label checkout))
         (seq-every-p (lambda (word) (t3-shell-sidebar--has-p word title (t3-shell-sidebar-detail row env) project-label checkout))
                      text))))

;;;; Rendering

(defun t3-shell-sidebar--fit (text width)
  (if (<= (string-width text) width) text (truncate-string-to-width text width nil nil "…")))

(defun t3-shell-sidebar--row-lines (env row width depth project-line &optional children)
  "Lines for ROW at WIDTH, indented by DEPTH; PROJECT-LINE adds its project."
  (let* ((key (t3-shell-sidebar--key env row))
         (indent (make-string (* 2 depth) ?\s))
         (marked (member key t3-shell-sidebar--marks))
         ;; A mark takes the glyph's place, so every row starts in the same column.
         (prefix (concat indent
                         (propertize (if marked (propertize "*" 'face 't3-shell-sidebar-marked)
                                       (t3-shell-sidebar--glyph row))
                                     't3-shell-sidebar-glyph t)
                         " "))
         (fold (cond ((not children) "") ((t3-shell-sidebar--expanded-p key) " ▾") (t " ▸")))
         (quiet (t3-shell-sidebar--quiet-p row))
         (label (and (not quiet) (t3-shell-sidebar-status-label row)))
         (age (cond (label (propertize label 'face (t3-shell-sidebar--label-face label)))
                    ((equal (alist-get 'shelf row) "snoozed")
                     (propertize (or (t3-shell-sidebar--until row) "") 'face 't3-shell-dim))
                    (t (propertize (or (t3-shell-sidebar--age row) "") 'face 't3-shell-dim))))
         (age (if (equal (alist-get 'shelf row) "pinned")
                  (concat (propertize "⚲" 'face 't3-shell-dim 'help-echo "Pinned") (if (string-empty-p age) "" " ") age)
                age))
         (room (max 4 (- width (string-width prefix) (string-width fold) (string-width age) 1)))
         (title (t3-shell-sidebar--fit (t3-shell-sidebar--title row) room))
         (shelf (alist-get 'shelf row))
         (face (cond (marked 't3-shell-sidebar-marked)
                     (quiet 't3-shell-sidebar-quiet)
                     ((t3-shell-truthy (alist-get 'unread row)) 't3-shell-sidebar-unread))))
    (when face (setq title (propertize title 'face face)))
    (let* ((head (concat prefix title fold
                         (make-string (max 1 (- width (string-width prefix) (string-width title)
                                                (string-width fold) (string-width age)))
                                      ?\s)
                         age))
           (pad (concat indent "  "))
           (detail (and (or (not quiet) (equal shelf "snoozed")) (t3-shell-sidebar-detail row env)))
           (lines (list head)))
      (when (and detail (not (string-empty-p detail)))
        (push (propertize (concat pad (t3-shell-sidebar--fit detail (- width (length pad)))) 'face 't3-shell-sidebar-detail) lines))
      (let ((metadata (and project-line (t3-shell-sidebar--project-line env row))))
        (when metadata
          (put-text-property 0 (length head) 'help-echo metadata head)
          (unless quiet
            (push (propertize (concat pad (t3-shell-sidebar--fit metadata (- width (length pad))))
                              'face 't3-shell-sidebar-detail 'help-echo metadata)
                  lines))))
      ;; One entry object per row: `--row-start-p' tells rows apart by `eq'.
      (let ((entry (t3-shell-sidebar--stamp (cons env row))))
        ;; The newline too, so a row's lines form one run of the property.
        (mapcar (lambda (line) (propertize (concat line "\n") 't3-shell-sidebar-row entry
                                           't3-shell-sidebar-children children))
                (nreverse lines))))))

(defun t3-shell-sidebar--nest (entries)
  "ENTRIES as a list of (ENTRY . DEPTH), children after their parents.
Children (side chats, subagents, delegated tasks) come after their parents when
both are listed."
  (let* ((by-key (make-hash-table :test #'equal))
         (children (make-hash-table :test #'equal))
         (seen (make-hash-table :test #'equal))
         out)
    (dolist (entry entries) (puthash (t3-shell-sidebar--key (car entry) (cdr entry)) entry by-key))
    (dolist (entry (reverse entries))
      (when-let* ((key (t3-shell-sidebar--parent entry))
                  ((gethash key by-key)))
        (push entry (gethash key children))))
    (cl-labels ((walk (entry depth)
                  (let ((key (t3-shell-sidebar--key (car entry) (cdr entry))))
                    (unless (gethash key seen)
                      (puthash key t seen)
                      (push (cons entry depth) out)
                      (dolist (child (gethash key children)) (walk child (1+ depth)))))))
      (dolist (entry entries)
        (let ((parent (t3-shell-sidebar--parent entry)))
          (unless (and parent (gethash parent by-key))
            (walk entry 0))))
      ;; A lineage cycle has no root; list its rows rather than lose them.
      (dolist (entry entries) (walk entry 0)))
    (nreverse out)))

(defun t3-shell-sidebar--expanded-p (key)
  "Whether the parent at KEY shows its children; a filter shows all it matches."
  (or t3-shell-sidebar--filter (member key t3-shell-sidebar--expanded)))

(defun t3-shell-sidebar--visible-items (nested limit)
  "Return (ENTRY DEPTH HAS-CHILDREN) in outline order for NESTED.
LIMIT counts parents only.  Expanding a family never pushes a parent off a page."
  (let (out hidden-depth)
    (while nested
      (pcase-let* ((`(,entry . ,depth) (pop nested))
                   (children (and nested (> (cdar nested) depth))))
        (when (and hidden-depth (<= depth hidden-depth)) (setq hidden-depth nil))
        (unless hidden-depth
          (when (and limit (zerop depth)) (cl-decf limit))
          (if (and limit (< limit 0)) (setq nested nil)
            (push (list entry depth children) out)
            (when (and children (not (t3-shell-sidebar--expanded-p
                                      (t3-shell-sidebar--key (car entry) (cdr entry)))))
              (setq hidden-depth depth))))))
    (nreverse out)))

(defun t3-shell-sidebar--root-section (entry section-of by-key)
  "The section of ENTRY's top listed ancestor, so a family stays together.
SECTION-OF maps row keys of the listed entries to their own sections, BY-KEY
to the entries themselves (paged-in rows are not in the live table)."
  (let ((key (t3-shell-sidebar--key (car entry) (cdr entry)))
        (seen nil))
    (while (when-let* ((parent (and (not (member key seen))
                                    (when-let* ((listed (gethash key by-key)))
                                      (t3-shell-sidebar--parent listed)))))
             (push key seen)
             (when (gethash parent section-of) (setq key parent))))
    (gethash key section-of)))

(defun t3-shell-sidebar--settled-key (entry)
  "Sort ENTRY by settlement time across servers, then by thread ID.
For older records without a settlement time use the last message or run."
  (let* ((row (cdr entry))
         (time (or (t3-shell-time (alist-get 'settledAt row))
                   (cl-loop for field in '(latestUserMessageAt latestRunRequestedAt
                                           latestRunStartedAt latestRunCompletedAt)
                            for date = (t3-shell-time (alist-get field row))
                            when date maximize (float-time date))
                   (t3-shell-time (alist-get 'updatedAt row)) 0)))
    (list (- (float-time time)) (alist-get 'id row) (t3-shell-env-url (car entry)))))

(defun t3-shell-sidebar--ordered (key rows)
  "Merge each server's ROWS in shelf KEY order."
  (pcase key
    ('settled (sort rows :key #'t3-shell-sidebar--settled-key :in-place t))
    ('snoozed (sort rows :key (lambda (e) (or (alist-get 'snoozedUntil (cdr e)) "")) :in-place t))
    ('working (sort rows :key (lambda (e)
                               (let ((row (cdr e)))
                                 (or (alist-get 'latestUserAuthoredMessageAt row)
                                     (alist-get 'latestRunRequestedAt row) (alist-get 'createdAt row) "")))
                    :reverse t :in-place t))
    ((or 'inbox 'pinned 'attention 'idle)
     (let ((field (if (eq key 'pinned) 'pinOrderKey 'inboxOrderKey)))
       (if (cdr (t3-shell-connected-environments))
           (sort rows :key (lambda (e) (or (alist-get field (cdr e)) "~")) :in-place t)
         rows)))
    (_ rows)))

(defun t3-shell-sidebar--groups (entries)
  "ENTRIES grouped for the current view: a list of (KEY LABEL ENTRIES)."
  (if (eq t3-shell-sidebar--view 'projects)
      (let (groups)
        (dolist (entry entries)
          ;; Checkouts of one project group (stock's logical project) share a heading.
          (let* ((project-id (alist-get 'projectId (cdr entry)))
                 (key (cons (t3-shell-env-url (car entry))
                            (or (t3-shell-string (alist-get 'groupKey (t3-shell-project (car entry) project-id)))
                                project-id)))
                 (group (assoc key groups)))
            (if group (setcar (cddr group) (append (nth 2 group) (list entry)))
              (push (list key (t3-shell-sidebar--project-label (car entry) (cdr entry)) (list entry)) groups))))
        (sort (nreverse groups) (lambda (a b) (string< (downcase (nth 1 a)) (downcase (nth 1 b))))))
    ;; A child goes with its top ancestor's section, so families stay together.
    (let ((section-of (make-hash-table :test #'equal))
          (by-key (make-hash-table :test #'equal))
          (pinned (make-hash-table :test #'equal)))
      (dolist (entry entries)
        (when-let* ((id (t3-shell-get (cdr entry) 'group 'id))
                    ((equal (alist-get 'shelf (cdr entry)) "pinned")))
          (puthash id t pinned)))
      (dolist (entry entries)
        (let* ((row (cdr entry)) (section (t3-shell-sidebar-section row))
               (key (cond ((not (memq section '(idle attention))) section)
                          ((gethash (t3-shell-get row 'group 'id) pinned) 'pinned)
                          ((t3-shell-sidebar--inbox-p) 'inbox)
                          (t section))))
          (puthash (t3-shell-sidebar--key (car entry) row) key section-of)
          (puthash (t3-shell-sidebar--key (car entry) row) entry by-key)))
      (let ((members (make-hash-table :test #'eq)))
        (dolist (entry (reverse entries))
          (push entry (gethash (or (t3-shell-sidebar--root-section entry section-of by-key)
                                   (t3-shell-sidebar-section (cdr entry))) members)))
        (cl-loop for (key . label) in t3-shell-sidebar--sections
                 for rows = (gethash key members)
                 when (or rows (and (eq key 'settled) (> (t3-shell-sidebar--unloaded) 0)))
                 collect (list key label (t3-shell-sidebar--ordered key rows)))))))

(defface t3-shell-sidebar-current '((t :inherit hl-line :extend t))
  "Face over the row of the thread shown in the window you are, or were last, in.")
(defface t3-shell-sidebar-header-count '((t :inherit shadow :weight normal))
  "Face for the counts that follow a section's or project's label.")
(defface t3-shell-sidebar-header-rule '((t :inherit shadow))
  "Face whose foreground colours the rule under a section or project header.")
(defface t3-shell-sidebar-header-unread '((t :inherit link :underline nil :weight normal))
  "Face for the unread count in a header.")
(defface t3-shell-sidebar-section-attention '((t :inherit (bold warning)))
  "Face for the Needs input header.")
(defface t3-shell-sidebar-section-working '((t :inherit (bold link) :underline nil))
  "Face for the Working header.")
(defface t3-shell-sidebar-section-idle '((t :inherit (bold success)))
  "Face for the Completed header.")
(defface t3-shell-sidebar-section-snoozed '((t :inherit (bold link-visited) :underline nil))
  "Face for the Snoozed header.")
(defface t3-shell-sidebar-section-settled '((t :inherit (bold shadow)))
  "Face for the Settled header.")

(defun t3-shell-sidebar--section-face (key)
  "The face of header KEY: the colour of the state its section holds."
  (pcase key
    ('attention 't3-shell-sidebar-section-attention)
    ('working 't3-shell-sidebar-section-working)
    ('idle 't3-shell-sidebar-section-idle)
    ('snoozed 't3-shell-sidebar-section-snoozed)
    ('settled 't3-shell-sidebar-section-settled)
    (_ 't3-shell-sidebar-section)))

(defun t3-shell-sidebar--header (key label entries count)
  "The header line for KEY, as agent-shell-vertico's sidebar draws one.
There is no fold triangle: the label is in its state's colour, the rule under it
sets it off, and a folded header ends in \" ⋯\"."
  (let* ((unread (seq-count (lambda (e) (and (not (t3-shell-sidebar--quiet-p (cdr e)))
                                             (t3-shell-truthy (alist-get 'unread (cdr e)))))
                            entries))
         (folded (t3-shell-sidebar--folded-p key))
         (count-face 't3-shell-sidebar-header-count)
         (text (concat (propertize label 'face (t3-shell-sidebar--section-face key))
                       (propertize (format " · %d" count) 'face count-face)
                       (when (> unread 0)
                         (concat (propertize " · " 'face count-face)
                                 (propertize (format "• %d" unread) 'face 't3-shell-sidebar-header-unread)))
                       (when folded (propertize " ⋯" 'face count-face))
                       "\n")))
    ;; The rule is an underline, which a font draws without the gaps of `─', and the
    ;; newline carries it too, `:extend'ed to the window's edge.
    (add-face-text-property 0 (length text)
                            `(:underline (:color ,(or (face-foreground 't3-shell-sidebar-header-rule nil t)
                                                      'foreground-color)
                                          :position t)
                              :extend t)
                            nil text)
    (propertize text 't3-shell-sidebar-group key)))

(defun t3-shell-sidebar--offline-urls ()
  "Hosts in view that are not Ready while another server is connected."
  (when (t3-shell-connected-environments)
    (let ((scope (mapcar #'car t3-shell-sidebar--scope)))
      (seq-filter (lambda (url) (and (or (null scope) (member url scope))
                                     (not (equal (t3-shell-connections--state url) "Ready"))))
                  (t3-shell-connections--urls)))))

(defun t3-shell-sidebar--offline-count (urls)
  "How many of the hosts URLS are in use.
One left disconnected on purpose, or never connected, is no news."
  (seq-count (lambda (url)
               (when-let* ((env (t3-shell-env-by-url url)))
                 (or (t3-shell--env-in-use-p env)
                     ;; Its handshake goes on.
                     (not (eq (t3-shell-env-state env) 'disconnected)))))
             urls))

(defun t3-shell-sidebar--header-line (entries &optional offline)
  "Header line counting ENTRIES that need you or work, and OFFLINE hosts.
OFFLINE is a list of addresses; only those in use count.
Marks and filters come first, since they change what the next command does.
The Actions hint shows only when there is room for it."
  (let* ((need (seq-count #'t3-shell-sidebar--counts-p entries))
         (working (seq-count (lambda (e) (and (eq 'working (t3-shell-sidebar-section (cdr e)))
                                              (not (t3-shell-sidebar--listed-parent-p e))))
                             entries))
         (away (seq-count #'t3-shell-sidebar--mark-offline-p t3-shell-sidebar--marks))
         (offline (t3-shell-sidebar--offline-count offline))
         (line
          (concat
           " T3"
           (if t3-shell-sidebar--marks
               (propertize (concat (format "  %d marked" (- (length t3-shell-sidebar--marks) away))
                                   (if (> away 0) (format ", %d more offline" away) ""))
                           'face 't3-shell-sidebar-marked)
             "")
           (if t3-shell-sidebar--filter (propertize (format "  /%s" t3-shell-sidebar--filter) 'face 't3-shell-dim) "")
           (if t3-shell-sidebar--project-filter
               (propertize (format "  in %s" t3-shell-sidebar--project-filter) 'face 't3-shell-dim) "")
           (if (> need 0) (propertize (format "  %d need you" need) 'face 'warning) "")
           (if (> working 0) (propertize (format "  %d working" working) 'face 't3-shell-running) "")
           (if (> offline 0) (propertize (format "  %d offline" offline) 'face 'warning) "")
           (if t3-shell-sidebar--more
               (propertize (substitute-command-keys "  \\<t3-shell-sidebar-mode-map>\\[t3-shell-sidebar-load-older] older")
                           'face 't3-shell-dim)
             "")))
         (hint "  C-c . Actions"))
    (if (<= (+ (string-width line) (string-width hint)) (t3-shell-sidebar--width)) (concat line hint) line)))

(defun t3-shell-sidebar--width ()
  (let ((window (get-buffer-window (current-buffer) t)))
    (max 20 (1- (if window (window-max-chars-per-line window) t3-shell-sidebar-width)))))

(defun t3-shell-sidebar--frontier ()
  "Highest older cursor across the current view, or nil when exhausted."
  (unless t3-shell-sidebar--filter
    (let ((cursors (if (> t3-shell-sidebar--older-pages 0) t3-shell-sidebar--frontiers
                     (cl-loop for env in (t3-shell-connected-environments)
                              for before = (alist-get 'before (gethash env t3-shell--older-settled))
                              when (and before (> (t3-shell-sidebar--older-count env) 0))
                              collect (list before nil)))))
      (car (sort cursors :key (lambda (cursor) (list (- (float-time (t3-shell-time (car cursor))))
                                                    (or (cadr cursor) (string #x10ffff)))))))))

(defun t3-shell-sidebar--listed-count (nested frontier)
  "Count parents in NESTED guaranteed to precede every row below FRONTIER."
  (let ((before (and frontier (t3-shell-time (car frontier))))
        (id (cadr frontier)))
    (cl-loop for ((_env . row) . depth) in nested
             when (and (zerop depth)
                       (or (not before)
                           (let ((date (t3-shell-time (alist-get 'settledAt row))))
                             (or (not date) (time-less-p before date)
                                 (and (time-equal-p before date)
                                      (or (not id) (not (string< id (alist-get 'id row)))))))))
             count t)))

(defun t3-shell-sidebar--blocks (items key)
  "Collect visible ITEMS into named groups, keeping each family together."
  (let ((groups (make-hash-table :test #'equal)) blocks current)
    (dolist (item items)
      (when (zerop (cadr item))
        (let* ((group (alist-get 'group (cdar item))) (id (alist-get 'id group)))
          (setq current (and id (gethash id groups)))
          (unless current
            (setq current (list group))
            (push current blocks)
            (when id (puthash id current groups)))))
      (push item (cdr current)))
    (dolist (block blocks) (setcdr block (nreverse (cdr block))))
    (setq blocks (nreverse blocks))
    (if (and (> (hash-table-count groups) 0) (memq key '(inbox idle attention snoozed)))
        (sort blocks :key (lambda (block) (if (car block) 0 1)) :in-place t)
      blocks)))

(defun t3-shell-sidebar--group-closed-p (token)
  "Whether the named group TOKEN, (SECTION . GROUP-ID), hides its threads."
  (and (cdr token) (not t3-shell-sidebar--filter)
       (if (memq (car token) '(snoozed settled))
           (not (member token t3-shell-sidebar--group-toggles))
         (member token t3-shell-sidebar--group-toggles))))

(defun t3-shell-sidebar--toggle-token (token)
  "Fold the named group TOKEN, or unfold it."
  (setq t3-shell-sidebar--group-toggles
        (if (member token t3-shell-sidebar--group-toggles) (delete token t3-shell-sidebar--group-toggles)
          (cons token t3-shell-sidebar--group-toggles))))

(defun t3-shell-sidebar--insert-block (block key width members)
  "Insert a named group or one ungrouped family from BLOCK."
  (let* ((group (car block)) (items (cdr block))
         (id (alist-get 'id group))
         (token (cons key id))
         (closed (t3-shell-sidebar--group-closed-p token)))
    (when id
      (let* ((count (seq-count (lambda (item) (zerop (cadr item))) items))
             (partial (and (eq key 'settled)
                           (> (seq-count (lambda (e) (equal id (t3-shell-get (cdr e) 'group 'id))) members) count)))
             (waiting (seq-some (lambda (item) (t3-shell-sidebar-needs-you-p (cdar item))) items)))
        (insert (propertize (format "%s %s · %d%s%s\n" (if closed "▸" "▾") (alist-get 'name group)
                                    count (if partial "+" "") (if waiting " · Needs input" ""))
                            'face (if waiting 't3-shell-sidebar-section-attention 'bold)
                            't3-shell-sidebar-thread-group token 't3-shell-sidebar-members (mapcar #'car items)
                            'mouse-face 'highlight 'help-echo "TAB folds the group.  . opens group actions."))))
    (unless closed
      (dolist (item items)
        (pcase-let ((`((,env . ,row) ,depth ,children) item))
          (dolist (line (t3-shell-sidebar--row-lines env row width (+ depth (if id 1 0))
                                                   (eq t3-shell-sidebar--view 'sections) children))
            (insert line)))))))

(defun t3-shell-sidebar--insert-group (group width &optional joined)
  "Insert GROUP at WIDTH and return whether another Settled page is needed.
JOINED means the next group follows without a blank line."
  (pcase-let* ((`(,key ,label ,members) group)
               (settled (eq key 'settled))
               (nested (t3-shell-sidebar--nest members))
               (roots (seq-count (lambda (item) (zerop (cdr item))) nested))
               (total (+ roots (if settled (t3-shell-sidebar--unloaded) 0)))
               (frontier (and settled (t3-shell-sidebar--frontier)))
               (listed (if frontier (t3-shell-sidebar--listed-count nested frontier) roots))
               (limit (and settled (min listed t3-shell-sidebar--settled-limit)))
               (hidden (- total (or limit roots)))
               (open (not (t3-shell-sidebar--folded-p key))))
    (unless (t3-shell-sidebar--headless-p key)
      (insert (t3-shell-sidebar--header key label members total)))
    (when settled (setq t3-shell-sidebar--more (> hidden 0)))
    (when open
      (dolist (block (t3-shell-sidebar--blocks (t3-shell-sidebar--visible-items nested limit) key))
        (t3-shell-sidebar--insert-block block key width members))
      (when (and settled (> hidden 0))
        (insert (propertize (cond (t3-shell-sidebar--page-error "  Retry loading older threads\n")
                                  (t3-shell-sidebar--loading "  Loading older threads…\n")
                                  (t (format "  Show %d more\n" (min 25 hidden))))
                            't3-shell-sidebar-more t 'face 'link 'mouse-face 'highlight
                            'help-echo (or t3-shell-sidebar--page-error "Load older settled threads")))))
    (unless joined (insert "\n"))
    (and open frontier (< listed t3-shell-sidebar--settled-limit) (> hidden 0))))

(defun t3-shell-sidebar--line-key ()
  "The row, heading or notice the line at point belongs to, for `t3-shell-redraw'."
  (if-let* ((entry (get-text-property (point) 't3-shell-sidebar-row)))
      (t3-shell-sidebar--key (car entry) (cdr entry))
    (seq-some (lambda (property)
                (when-let* ((value (get-text-property (point) property))) (cons property value)))
              '(t3-shell-sidebar-thread-group t3-shell-sidebar-group t3-shell-connection-row t3-shell-sidebar-more))))

(defun t3-shell-sidebar-render ()
  "Redraw the sidebar buffer, keeping point and each window on the same row.
While `t3-shell-sidebar-jump-by-key' shows its labels, wait until they go."
  (if (eq t3-shell-sidebar--held (current-buffer))
      (setq t3-shell-sidebar--stale t)
    (setq t3-shell-sidebar--stale nil
          t3-shell-sidebar--drawn-at (float-time))
    (when (let ((t3-shell-sidebar--labels (make-hash-table :test #'equal)))
            (t3-shell-redraw #'t3-shell-sidebar--line-key (t3-shell-sidebar--draw)))
      (cl-incf t3-shell-sidebar--older-pages)
      (t3-shell-sidebar--fetch-older))
    (t3-shell-sidebar--mark-current)
    (t3-shell-sidebar--keep-ages)))

;;;; The thread you are in

(defvar t3-shell-sidebar--current nil "Key of the thread last shown in a selected window, or nil.")
(defvar-local t3-shell-sidebar--current-overlay nil "Overlay over the row of that thread.")

(defun t3-shell-sidebar--mark-current ()
  "Move this sidebar's overlay to the row of the thread you are in."
  (unless (overlayp t3-shell-sidebar--current-overlay)
    (setq t3-shell-sidebar--current-overlay (make-overlay (point-min) (point-min)))
    (overlay-put t3-shell-sidebar--current-overlay 'face 't3-shell-sidebar-current)
    ;; Below a region or an Isearch match.
    (overlay-put t3-shell-sidebar--current-overlay 'priority -50))
  (if-let* ((start (and t3-shell-sidebar--current
                        (save-excursion (t3-shell-sidebar--goto-key t3-shell-sidebar--current)))))
      (move-overlay t3-shell-sidebar--current-overlay start
                    (next-single-property-change start 't3-shell-sidebar-row nil (point-max)))
    (delete-overlay t3-shell-sidebar--current-overlay)))

(defun t3-shell-sidebar--follow (frame)
  "Mark the thread shown in FRAME's selected window in every sidebar.
Other buffers, such as a file or the sidebar itself, change nothing."
  (when-let* ((session (with-current-buffer (window-buffer (frame-selected-window frame))
                         (when (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
                           (t3-shell-current-session))))
              (id (t3-shell-session-thread-id session))
              (key (t3-shell-sidebar--key (t3-shell-session-env session) `((id . ,id))))
              ((not (equal key t3-shell-sidebar--current))))
    (setq t3-shell-sidebar--current key)
    (dolist (buffer (t3-shell-sidebar--buffers))
      (with-current-buffer buffer (t3-shell-sidebar--mark-current)))))

;;;; When lists are drawn
;;
;; Rows change all the time while agents run.  A change marks every list stale; the
;; ones in a window are drawn at most every `t3-shell-sidebar--redraw-interval', and
;; the others when they are next shown.  The project index takes part too.

(defvar t3-shell-sidebar--redraw-interval 0.2
  "Least number of seconds between redraws that changes on a server cause.")
(defvar t3-shell-sidebar--redrawn-at 0 "When such a redraw last ended, as `float-time'.")
(defvar t3-shell-sidebar--redraw-timer nil "Timer of the next such redraw.")
(defvar t3-shell-sidebar--age-timer nil "Timer that moves the row ages on, while a sidebar is shown.")
(defvar t3-shell-sidebar--held nil "Sidebar buffer that must not be redrawn now, or nil.")
(defvar-local t3-shell-sidebar--stale nil "Non-nil when this list no longer shows the current rows.")
(defvar-local t3-shell-sidebar--drawn-at 0 "When this sidebar was last drawn, as `float-time'.")
(defvar-local t3-shell-sidebar--draw-function nil "Function that brings this list up to date.")

(defun t3-shell-sidebar--track (function)
  "Let FUNCTION bring this list up to date when rows change or it is shown."
  (setq t3-shell-sidebar--draw-function function)
  (add-hook 'window-buffer-change-functions #'t3-shell-sidebar--shown nil t))

(defun t3-shell-sidebar--shown (_window)
  "Bring this list up to date as a window starts to show it."
  (cond ((or t3-shell-sidebar--stale
             (and (derived-mode-p 't3-shell-sidebar-mode)
                  (> (- (float-time) t3-shell-sidebar--drawn-at) 60)))
         (setq t3-shell-sidebar--stale nil)
         (funcall t3-shell-sidebar--draw-function))
        (t (t3-shell-sidebar--keep-ages))))

(defun t3-shell-sidebar--changed (&optional buffers)
  "Mark BUFFERS, or every sidebar, as stale and draw the shown ones soon."
  (dolist (buffer (or buffers (t3-shell-sidebar--buffers)))
    (with-current-buffer buffer (setq t3-shell-sidebar--stale t)))
  (unless (timerp t3-shell-sidebar--redraw-timer)
    (let ((wait (- t3-shell-sidebar--redraw-interval (- (float-time) t3-shell-sidebar--redrawn-at))))
      (if (> wait 0)
          (setq t3-shell-sidebar--redraw-timer (run-at-time wait nil #'t3-shell-sidebar--redraw-stale))
        (t3-shell-sidebar--redraw-stale)))))

(defun t3-shell-sidebar--redraw-stale ()
  "Draw the stale lists that a window shows."
  (when (timerp t3-shell-sidebar--redraw-timer) (cancel-timer t3-shell-sidebar--redraw-timer))
  (setq t3-shell-sidebar--redraw-timer nil)
  (dolist (buffer (buffer-list))
    (when (and (buffer-local-value 't3-shell-sidebar--stale buffer) (get-buffer-window buffer t)
               (not (eq buffer t3-shell-sidebar--held)))
      (with-current-buffer buffer
        (setq t3-shell-sidebar--stale nil)
        (funcall t3-shell-sidebar--draw-function))))
  (setq t3-shell-sidebar--redrawn-at (float-time)))

(defun t3-shell-sidebar--keep-ages ()
  "Redraw the shown sidebars in a minute, so that their ages move on."
  (when (and (not (timerp t3-shell-sidebar--age-timer)) (get-buffer-window (current-buffer) t))
    (setq t3-shell-sidebar--age-timer
          (run-at-time 60 nil (lambda ()
                                (setq t3-shell-sidebar--age-timer nil)
                                (dolist (buffer (t3-shell-sidebar--buffers))
                                  (when (get-buffer-window buffer t)
                                    (with-current-buffer buffer (t3-shell-sidebar-render)))))))))

(defun t3-shell-sidebar--buffers ()
  "Every sidebar buffer, scoped ones included."
  (seq-filter (lambda (buffer) (eq (buffer-local-value 'major-mode buffer) 't3-shell-sidebar-mode))
              (buffer-list)))

(defun t3-shell-sidebar--draw ()
  "Draw the sidebar buffer; return non-nil when it needs another Settled page."
  (let* ((inhibit-read-only t)
         (width (t3-shell-sidebar--width))
         (entries (t3-shell-sidebar--entries))
         (offline (t3-shell-sidebar--offline-urls))
         (fetch nil)
         (live (mapcar (lambda (e) (t3-shell-sidebar--key (car e) (cdr e))) entries)))
    ;; Marks on rows that went away (deleted, archived, filtered out) no longer apply.
    ;; The rows of a server that is reconnecting come back.
    ;; A different server at the same address must not inherit the marks.
    (setq t3-shell-sidebar--marks
          (seq-filter (lambda (key)
                        (let ((server (cdr (assoc (car key) t3-shell-sidebar--mark-servers)))
                              (env (t3-shell-env-by-url (car key))))
                          (and env (or (null server) (equal server (t3-shell-env-id env)))
                               (or (member key live) (t3-shell-sidebar--mark-offline-p key)))))
                      t3-shell-sidebar--marks)
          t3-shell-sidebar--mark-servers
          (mapcar (lambda (url) (cons url (t3-shell-env-id (t3-shell-env-by-url url))))
                  (delete-dups (mapcar #'car t3-shell-sidebar--marks))))
    (erase-buffer)
    (if (null (t3-shell-connected-environments))
        (progn
          (insert (propertize "  No connected server. RET: connect or pair\n"
                              'face 't3-shell-dim 't3-shell-connection-row '(nil)))
          (t3-shell-connections--insert (and t3-shell-sidebar--scope
                                             (delete-dups (mapcar #'car t3-shell-sidebar--scope)))))
      (when offline
        (t3-shell-connections--insert offline t)
        (insert "\n"))
      (when (and (null entries) (zerop (t3-shell-sidebar--unloaded)))
        (insert (propertize (if t3-shell-sidebar--filter "  No thread matches the filter.\n" "  No threads yet.\n")
                            'face 't3-shell-dim)))
      (setq t3-shell-sidebar--more (> (t3-shell-sidebar--unloaded) 0))
      (cl-loop for (group next) on (t3-shell-sidebar--groups entries)
               ;; The pinned threads head the Inbox.
               when (t3-shell-sidebar--insert-group group width (eq 'inbox (car next)))
               do (setq fetch t)))
    (setq header-line-format (t3-shell-mode-line-escape (t3-shell-sidebar--header-line entries offline)))
    (and fetch (not t3-shell-sidebar--loading) (not t3-shell-sidebar--page-error))))


(defun t3-shell-sidebar--schedule-wake ()
  "Refresh rows when the earliest snooze ends, so a woken thread moves on time."
  (when (timerp t3-shell-sidebar--wake-timer) (cancel-timer t3-shell-sidebar--wake-timer))
  (setq t3-shell-sidebar--wake-timer nil)
  (let ((next nil))
    (dolist (entry (t3-shell-all-rows))
      (when-let* (((equal (alist-get 'shelf (cdr entry)) "snoozed"))
                  (until (t3-shell-wake-time (cdr entry)))
                  ((not (eq until 'never)))
                  ;; T3 decides when a past wake takes effect; refreshing again would only loop.
                  ((time-less-p nil until)))
        (when (or (null next) (time-less-p until next)) (setq next until))))
    (when next
      (setq t3-shell-sidebar--wake-timer
            (run-at-time (max 1 (1+ (float-time (time-subtract next nil)))) nil
                         (lambda () (mapc #'t3-shell-refresh-rows (t3-shell-connected-environments))))))))

;;;; Mode

(defvar-keymap t3-shell-sidebar-mode-map
  :doc "Keymap for `t3-shell-sidebar-mode'."
  "@" #'t3-shell-connections
  "C-c ." #'t3-shell-actions
  "RET" #'t3-shell-sidebar-activate
  "<mouse-1>" #'t3-shell-sidebar-activate
  "O" #'t3-shell-sidebar-open-other-window
  "C-o" #'t3-shell-sidebar-peek
  "o" #'t3-shell-sidebar-jump-by-key
  "d" #'t3-shell-sidebar-dispatch
  "/" #'t3-shell-sidebar-filter
  "f" #'t3-shell-sidebar-filter
  "C-c /" #'t3-shell-sidebar-find
  "F" #'t3-shell-sidebar-filter-by-project
  "E" #'t3-shell-sidebar-auto-settle
  "^" #'t3-shell-sidebar-open-parent
  "." #'t3-shell-actions
  "<mouse-3>" #'t3-shell-sidebar-menu
  "n" #'t3-shell-sidebar-next-row
  "p" #'t3-shell-sidebar-previous-row
  "C-j" #'t3-shell-sidebar-next-row
  "C-k" #'t3-shell-sidebar-previous-row
  "j" #'t3-shell-sidebar-next-attention
  "TAB" #'t3-shell-sidebar-toggle-group
  "<tab>" #'t3-shell-sidebar-toggle-group
  "<backtab>" #'t3-shell-sidebar-cycle-all
  "S-TAB" #'t3-shell-sidebar-cycle-all
  "=" #'t3-shell-sidebar-toggle-view
  "V" #'t3-shell-sidebar-toggle-layout
  "W" #'t3-shell-sidebar-toggle-working
  "G" #'t3-shell-sidebar-group-threads
  "g" #'t3-shell-sidebar-refresh
  "c" #'t3-shell-sidebar-new
  "s" #'t3-shell-sidebar-search
  "]" #'t3-shell-sidebar-load-older
  "m" #'t3-shell-sidebar-mark
  "u" #'t3-shell-sidebar-unmark
  "U" #'t3-shell-sidebar-unmark-all
  "t" #'t3-shell-sidebar-toggle-marks
  "P" #'t3-shell-sidebar-pin
  "e" #'t3-shell-sidebar-settle
  "z" #'t3-shell-sidebar-snooze
  "*" #'t3-shell-sidebar-mark-unread
  "!" #'t3-shell-sidebar-dismiss-wake
  "r" #'t3-shell-sidebar-rename
  "w" #'t3-shell-sidebar-copy-path
  "R" #'t3-shell-sidebar-regenerate-title
  "A" #'t3-shell-sidebar-archive
  "D" #'t3-shell-sidebar-delete
  "M-<up>" #'t3-shell-sidebar-move-up
  "M-<down>" #'t3-shell-sidebar-move-down
  "<remap> <undo>" #'t3-shell-sidebar-undo
  "q" #'quit-window)

;; Evil keeps its keys for moving, searching and selecting.  `t3-shell-evil-setup' puts the
;; commands whose key it shadows under g.
(t3-shell--evil-panel-keys t3-shell-sidebar-mode-map
                           "RET" "TAB" "<tab>" "<backtab>" "S-TAB" "." "@" "o" "O" "c" "d" "s" "f" "F" "E" "r" "R"
                           "m" "u" "U" "t" "P" "e" "z" "*" "!" "A" "D" "^" "=" "W" "]")

(define-derived-mode t3-shell-sidebar-mode special-mode "T3 Sidebar"
  "Every T3 thread in agent-view sections.
\\{t3-shell-sidebar-mode-map}"
  (setq truncate-lines t
        buffer-read-only t
        cursor-type 'bar
        t3-shell-sidebar--folded (copy-sequence t3-shell-sidebar-folded-sections))
  (t3-shell-sidebar--track #'t3-shell-sidebar-render)
  (setq-local t3-shell-context-environment-function #'t3-shell-sidebar--context-environment)
  (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-sidebar-refresh))))

(defun t3-shell-sidebar--context-environment ()
  "The server of the row at point, or nil off a row."
  (if-let* ((entry (t3-shell-sidebar--entry-at-point)))
      (car entry)
    (when-let* ((url (car (get-text-property (line-beginning-position) 't3-shell-connection-row)))
                ((stringp url)))
      (t3-shell-env-by-url url))))

(defvar t3-shell-sidebar--menu-entry nil
  "The thread a command is about, as (ENV . ROW), whatever point or marks say.
The sidebar's thread menu binds it, and so do commands of an open thread.")

(defun t3-shell-sidebar--check ()
  "Signal a `user-error' unless this is a T3 sidebar buffer.
A command that already has its thread needs no sidebar."
  (unless (or t3-shell-sidebar--menu-entry (derived-mode-p 't3-shell-sidebar-mode))
    (user-error "Not in a T3 sidebar buffer")))

(defun t3-shell-sidebar--on-rows-changed ()
  (dolist (buffer (t3-shell-sidebar--buffers))
    (with-current-buffer buffer
      (when (and (> t3-shell-sidebar--older-pages 0)
                 (not (equal t3-shell-sidebar--page-snapshot (t3-shell-sidebar--snapshot))))
        (let ((limit t3-shell-sidebar--settled-limit))
          (t3-shell-sidebar--reset-pages)
          (setq t3-shell-sidebar--settled-limit limit)))))
  (t3-shell-sidebar--schedule-wake)
  (t3-shell-sidebar--changed))

(defun t3-shell-sidebar--on-state (_env)
  "Redraw so a host's state shows even when its rows did not change."
  (t3-shell-sidebar--changed))

(defun t3-shell-sidebar--watch ()
  "Keep every sidebar up to date from now on."
  (add-hook 't3-shell-rows-changed-hook #'t3-shell-sidebar--on-rows-changed)
  (add-hook 't3-shell-client-state-functions #'t3-shell-sidebar--on-state t)
  (add-hook 'window-selection-change-functions #'t3-shell-sidebar--follow)
  (add-hook 'window-buffer-change-functions #'t3-shell-sidebar--follow)
  (t3-shell-sidebar--schedule-wake))

(defun t3-shell-sidebar--show (&optional temporary)
  "Show the T3 sidebar in its side window and return that window, not selected.
Point goes to the thread you are in, if the sidebar lists it.
For a TEMPORARY jump, leave a reused window's size and deletion policy alone."
  (let ((buffer (get-buffer-create t3-shell-sidebar--buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-sidebar-mode) (t3-shell-sidebar-mode))
      ;; `preserve-size' below lives in a window parameter, which layouts saved
      ;; with `window-state-get' leave out.  This belongs to the buffer.
      (setq-local window-size-fixed (and t3-shell-sidebar-lock-width 'width)))
    (t3-shell-sidebar--watch)
    (t3-shell-sidebar--follow (selected-frame))
    (let ((window (or (display-buffer-in-side-window
                       buffer `((side . ,t3-shell-sidebar-side) (slot . 0) (window-width . ,t3-shell-sidebar-width)
                                ,@(unless temporary
                                    '((preserve-size . (t . nil))
                                      (window-parameters . ((no-delete-other-windows . t)))))))
                      (user-error "No room for the T3 sidebar"))))
      (with-selected-window window
        (t3-shell-sidebar-render)
        (when t3-shell-sidebar--current (t3-shell-sidebar--goto-key t3-shell-sidebar--current)))
      window)))

;;;###autoload
(defun t3-shell-sidebar ()
  "Show the T3 sidebar in a side window and select it; hide it when it is selected.
Point goes to the thread you came from, if the sidebar lists it."
  (interactive)
  (if (eq (window-buffer) (get-buffer t3-shell-sidebar--buffer-name))
      ;; As the only window it cannot go, so it shows what was there before.
      (if (eq t (window-deletable-p)) (delete-window) (quit-window))
    (select-window (t3-shell-sidebar--show)))
  (get-buffer t3-shell-sidebar--buffer-name))

;;;; Navigation

(defun t3-shell-sidebar--entry-at-point ()
  (get-text-property (if (eobp) (max (point-min) (1- (point))) (point)) 't3-shell-sidebar-row))

;; Another server can answer at the same address while a question is open.
(defun t3-shell-sidebar--stamp (entry &optional server)
  "ENTRY noting the id of the SERVER that listed it, by default its current one."
  (if (assq 'serverId (cdr entry)) entry
    `(,(car entry) (serverId . ,(or server (t3-shell-env-id (car entry)))) ,@(cdr entry))))

(defun t3-shell-sidebar--server-changed (entry)
  "What is wrong when ENTRY is from a server that no longer answers there, or nil."
  (let ((server (alist-get 'serverId (cdr entry))))
    (and server (not (equal server (t3-shell-env-id (car entry))))
         (format-message "A different T3 server now answers at %s.  Choose the thread again"
                         (t3-shell-env-url (car entry))))))

(defun t3-shell-sidebar--check-server (entry)
  "Signal a `user-error' unless ENTRY's own server can take a command."
  (unless (t3-shell-env-ready-p (car entry)) (t3-shell-not-connected (car entry)))
  (when-let* ((changed (t3-shell-sidebar--server-changed entry))) (user-error "%s" changed)))

(defun t3-shell-sidebar--entry ()
  (let ((entry (or t3-shell-sidebar--menu-entry (t3-shell-sidebar--entry-at-point)
                   (user-error "No thread on this line"))))
    (when-let* ((changed (t3-shell-sidebar--server-changed entry))) (user-error "%s" changed))
    (t3-shell-sidebar--stamp entry)))

(defun t3-shell-sidebar--marked-row (env id)
  "Resolve a marked ID on ENV, including this sidebar's paged-in rows."
  (or (t3-shell-row env id)
      (cdr (seq-find (lambda (entry)
                       (and (eq env (car entry))
                            (equal id (alist-get 'id (cdr entry)))))
                     t3-shell-sidebar--older))))

(defun t3-shell-sidebar--mark-offline-p (key)
  "Whether the marked thread KEY is on a server that is not connected now."
  (when-let* ((env (t3-shell-env-by-url (car key))))
    (not (eq (t3-shell-env-state env) 'connected))))

(defun t3-shell-sidebar--targets ()
  "The marked entries on connected servers, or the entry at point."
  (cond
   (t3-shell-sidebar--menu-entry (list (t3-shell-sidebar--entry)))
   (t3-shell-sidebar--marks
    (when (seq-every-p #'t3-shell-sidebar--mark-offline-p t3-shell-sidebar--marks)
      (user-error "No server of the marked threads is connected"))
    (delq nil (mapcar (lambda (key)
                        (when-let* ((env (t3-shell-env-by-url (car key)))
                                    ((not (t3-shell-sidebar--mark-offline-p key)))
                                    (row (t3-shell-sidebar--marked-row env (cdr key))))
                          (t3-shell-sidebar--stamp (cons env row) (cdr (assoc (car key) t3-shell-sidebar--mark-servers)))))
                      t3-shell-sidebar--marks)))
   (t (list (t3-shell-sidebar--entry)))))

(defun t3-shell-sidebar--row-start-p (pos)
  (and (get-text-property pos 't3-shell-sidebar-row)
       (or (= pos (point-min))
           (not (eq (get-text-property pos 't3-shell-sidebar-row)
                    (get-text-property (1- pos) 't3-shell-sidebar-row))))))

(defun t3-shell-sidebar--item-start-p (pos)
  "Whether POS starts a section or project header, or a thread row."
  (or (get-text-property pos 't3-shell-connection-row)
      (get-text-property pos 't3-shell-sidebar-more)
      (get-text-property pos 't3-shell-sidebar-thread-group)
      (t3-shell-sidebar--row-start-p pos)
      (and (get-text-property pos 't3-shell-sidebar-group)
           (or (= pos (point-min))
               (not (equal (get-text-property pos 't3-shell-sidebar-group)
                           (get-text-property (1- pos) 't3-shell-sidebar-group)))))))

(defun t3-shell-sidebar--step (n)
  "Move N items down (up when negative) to a header or thread row."
  (let ((dir (if (> n 0) 1 -1)))
    (dotimes (_ (abs n))
      (let (found)
        (save-excursion
          (while (and (not found) (zerop (forward-line dir)))
            (when (t3-shell-sidebar--item-start-p (point)) (setq found (point)))))
        (when found (goto-char found))))))

(defun t3-shell-sidebar-next-row (&optional n)
  "Move to the next section header or thread row.
With a prefix argument N, move that many.  Headers are stops too, so a
folded section can be reached and unfolded."
  (interactive "p" t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--step (or n 1)))

(defun t3-shell-sidebar-previous-row (&optional n)
  "Move to the previous section header or thread row.
With a prefix argument N, move that many."
  (interactive "p" t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar-next-row (- (or n 1))))

(defun t3-shell-sidebar--goto-key (key)
  "Move to the row of thread KEY; return nil if it is not drawn."
  (when-let* ((pos (seq-find (lambda (pos)
                               (let ((entry (get-text-property pos 't3-shell-sidebar-row)))
                                 (equal key (t3-shell-sidebar--key (car entry) (cdr entry)))))
                             (t3-shell-sidebar--row-starts))))
    (goto-char pos)))

(defun t3-shell-sidebar-next-attention ()
  "Move to the next thread that needs you, wrapping around.
Unfold the section and named group it is in."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let* ((key (lambda (entry) (t3-shell-sidebar--key (car entry) (cdr entry))))
         (places (t3-shell-sidebar--display-places))
         ;; Start after the row at or above point.  The rest of a folded heading comes after it.
         (above (car (last (seq-take-while (lambda (pos) (<= pos (point))) (t3-shell-sidebar--row-starts)))))
         (here (and above (funcall key (get-text-property above 't3-shell-sidebar-row))))
         (index (or (and here (seq-position places here (lambda (place k) (equal k (funcall key (car place)))))) -1))
         (place (seq-find (lambda (place) (t3-shell-sidebar-needs-you-p (cdr (car place))))
                          (append (nthcdr (1+ index) places) (seq-take places (max 0 index))))))
    (if (not place)
        (let ((hidden (if (or t3-shell-sidebar--filter t3-shell-sidebar--scope) (t3-shell-sidebar-need-you-count) 0)))
          (cond ((and (>= index 0) (t3-shell-sidebar-needs-you-p (cdr (car (nth index places)))))
                 (message "No other thread needs you"))
                ((> hidden 0) (message "No thread here needs you; %d %s hidden" hidden (if (= hidden 1) "is" "are")))
                (t (message "No thread needs you"))))
      (pcase-let ((`(,entry . ,(and token `(,section . ,_))) place))
        (when (or (t3-shell-sidebar--folded-p section) (t3-shell-sidebar--group-closed-p token))
          (setq t3-shell-sidebar--folded (remove section t3-shell-sidebar--folded))
          (when (t3-shell-sidebar--group-closed-p token) (t3-shell-sidebar--toggle-token token))
          (t3-shell-sidebar-render))
        (t3-shell-sidebar--goto-key (funcall key entry))))))

(defun t3-shell-sidebar--goto-header ()
  "Move to the current group's header and return its key.
Return nil, without moving, for a thread listed under no header."
  (when-let* ((pos (save-excursion
                     (beginning-of-line)
                     (while (and (not (bobp)) (not (get-text-property (point) 't3-shell-sidebar-group)))
                       (forward-line -1))
                     (and (get-text-property (point) 't3-shell-sidebar-group) (point)))))
    (goto-char pos)
    (get-text-property pos 't3-shell-sidebar-group)))

(defun t3-shell-sidebar-toggle-group ()
  "Toggle the children of a parent, or the section or project at point."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (cond
   (t3-shell-sidebar--filter (user-error "The filter shows every match; clear it to fold"))
   ((get-text-property (line-beginning-position) 't3-shell-sidebar-thread-group)
    (t3-shell-sidebar--toggle-token (get-text-property (line-beginning-position) 't3-shell-sidebar-thread-group)))
   ((get-text-property (line-beginning-position) 't3-shell-sidebar-children)
    (pcase-let* ((`(,env . ,row) (t3-shell-sidebar--entry))
                 (key (t3-shell-sidebar--key env row)))
      (setq t3-shell-sidebar--expanded
            (if (member key t3-shell-sidebar--expanded) (delete key t3-shell-sidebar--expanded)
              (cons key t3-shell-sidebar--expanded)))))
   (t
    (let ((key (or (t3-shell-sidebar--goto-header) (user-error "Nothing to fold here"))))
      (setq t3-shell-sidebar--folded
            (if (member key t3-shell-sidebar--folded) (delete key t3-shell-sidebar--folded)
              (cons key t3-shell-sidebar--folded))))))
  (t3-shell-sidebar-render))

(defun t3-shell-sidebar-cycle-all ()
  "Fold all visible groups, or expand them if all are folded."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (when t3-shell-sidebar--filter (user-error "The filter shows every match; clear it to fold"))
  (t3-shell-sidebar--goto-header)
  (let (keys match)
    (save-excursion
      (goto-char (point-min))
      (while (setq match (text-property-search-forward 't3-shell-sidebar-group))
        (push (prop-match-value match) keys)))
    (unless keys (user-error "Nothing to fold here"))
    (setq t3-shell-sidebar--folded
          (if (seq-every-p (lambda (key) (member key t3-shell-sidebar--folded)) keys)
              (seq-difference t3-shell-sidebar--folded keys)
            (cl-union keys t3-shell-sidebar--folded :test #'equal))))
  (t3-shell-sidebar-render))

(defun t3-shell-sidebar-toggle-layout ()
  "Switch between one Inbox and separate Needs input and Completed sections."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (setq t3-shell-sidebar--layout (if (t3-shell-sidebar--inbox-p) 'sections 'inbox)
        t3-shell-sidebar--view 'sections)
  (t3-shell-sidebar-render))

(defun t3-shell-sidebar-toggle-working ()
  "Toggle the Working section on all connected servers for this Emacs session."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (setq t3-shell-working-shelf (not t3-shell-working-shelf))
  (t3-shell-sidebar-refresh))

(defun t3-shell-sidebar-toggle-view ()
  "Switch between agent-view sections and projects."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (setq t3-shell-sidebar--view (if (eq t3-shell-sidebar--view 'sections) 'projects 'sections))
  (t3-shell-sidebar-render))

(defvar t3-shell-sidebar-filter-history nil
  "Minibuffer history of the sidebar's and project index's filters.")

(defun t3-shell-sidebar-filter (text)
  "Show only the threads matching TEXT; empty clears the filter.
Words are `status:' (or `s:', a status label such as done or approval, a
section or shelf), `name:' (`n:', the title), `output:' (`o:', the last message
or error), `agent:' (`a:', the provider instance), `project:' (`p:'), and free
words, each of which must be in the title, the detail line or the project."
  (interactive (progn (t3-shell-sidebar--check)
                      (list (read-string "Filter threads (status: name: output: agent: project:): "
                                         t3-shell-sidebar--filter 't3-shell-sidebar-filter-history)))
               t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (setq t3-shell-sidebar--filter (and (t3-shell-sidebar-filter-parse text) (string-trim text)))
  (t3-shell-sidebar-render))

(defun t3-shell-sidebar-refresh ()
  "Reload rows from every connected server."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (mapc #'t3-shell-refresh-rows (t3-shell-connected-environments))
  (t3-shell-sidebar-render))

;;;; Opening

(defun t3-shell-sidebar--main-window ()
  "The window to show threads in.
That is the last used one that is neither a side window nor dedicated."
  (let ((windows (seq-remove (lambda (w) (window-parameter w 'window-side))
                             (sort (window-list nil 'nomini) :key #'window-use-time :reverse t))))
    (or (seq-find (lambda (w) (not (window-dedicated-p w))) windows)
        (car windows)
        (selected-window))))

(defun t3-shell-sidebar-activate ()
  "Open the thread at point in the main window, or fold the section at point."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (cond ((get-text-property (line-beginning-position) 't3-shell-sidebar-more)
         (t3-shell-sidebar-load-older))
        ((get-text-property (line-beginning-position) 't3-shell-connection-row)
         (t3-shell-connections-act-at-point))
        ((or (get-text-property (line-beginning-position) 't3-shell-sidebar-group)
             (get-text-property (line-beginning-position) 't3-shell-sidebar-thread-group))
         (t3-shell-sidebar-toggle-group))
        (t (t3-shell-sidebar--open-entry (t3-shell-sidebar--entry)))))

(defun t3-shell-sidebar-open-other-window ()
  "Open the thread at point in another window."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--open-entry (t3-shell-sidebar--entry) t))

(defun t3-shell-sidebar--open-entry (entry &optional other-window)
  "Show ENTRY's thread in the main window (or OTHER-WINDOW) and select it.
Opening a woken thread acknowledges the wake, as stock's visit on open does;
the shell itself sends a visit only for unseen output."
  (t3-shell-sidebar--check-server entry)
  (pcase-let* ((`(,env . ,row) entry)
               (id (alist-get 'id row))
               (buffer (t3-shell-open-thread env id)))
    (when (functionp t3-shell-before-display-function)
      (funcall t3-shell-before-display-function buffer))
    (cond
     (other-window
      (select-window (t3-shell-sidebar--main-window))
      (switch-to-buffer-other-window buffer))
     ((equal t3-shell-display-action '(display-buffer-same-window))
      (select-window (t3-shell-sidebar--main-window))
      (switch-to-buffer buffer))
     (t
      (pop-to-buffer buffer t3-shell-display-action)))
    (when (and (t3-shell-sidebar-woke-p (or (t3-shell-row env id) row))
               (not (t3-shell-truthy (alist-get 'unread (t3-shell-row env id)))))
      (t3-shell-sidebar--check-server entry)
      (t3-shell-thread-call env id "thread-organize" '((action . "visit")) #'ignore))))

(defun t3-shell-sidebar--read-checkout ()
  "One of the scope's checkouts as (ENV . PROJECT-ID).
Ask when there are several."
  (t3-shell-read-checkout
   "Checkout: "
   (or (delq nil (mapcar (lambda (key) (when-let* ((env (t3-shell-env-by-url (car key)))) (cons env (cdr key))))
                         t3-shell-sidebar--scope))
       (user-error "None of these checkouts is connected"))))

(defun t3-shell-sidebar-new (&optional choose)
  "Open a draft for a new thread in the project of the row at point.
Off a row, use one of a scoped buffer's checkouts, else do as
`t3-shell-new-thread' does in the main window.  With a prefix argument
\(CHOOSE), pick from every connected server's projects."
  (interactive "P" t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let ((target (unless choose
                  (if-let* ((entry (t3-shell-sidebar--entry-at-point)))
                      (progn (t3-shell-sidebar--check-server entry)
                             (t3-shell--checkout (car entry) (alist-get 'projectId (cdr entry))))
                    (and t3-shell-sidebar--scope (t3-shell-sidebar--read-checkout))))))
    (select-window (t3-shell-sidebar--main-window))
    (if target (t3-shell-new (car target) (cdr target) nil t)
      (with-current-buffer (window-buffer) (t3-shell--new-here choose)))))

(defun t3-shell-sidebar-search (query)
  "Search thread titles and messages for QUERY and open a match.
Search within the scope if any. A message match opens its thread at the
message, paging history in as needed."
  (interactive (progn (t3-shell-sidebar--check) (list (read-string "Search threads: ")))
               t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (when (< (length (string-trim query)) 2) (user-error "Type at least two characters"))
  (pcase-let ((`(,hits . ,coverage) (t3-shell-recall--query query t3-shell-sidebar--scope))
              (choices nil))
    (dolist (hit hits)
      (let* ((env (plist-get hit :env))
             (match (plist-get hit :match))
             (base (format "%s  %s%s" (or (plist-get hit :title) "")
                           (propertize (t3-shell-project-name env (plist-get hit :project)) 'face 't3-shell-dim)
                           (if match (concat "  " (t3-shell--one-line (alist-get 'snippet match))) "")))
             (label (if (assoc base choices)
                        (concat base (propertize (char-to-string (+ #x100000 (length choices))) 'invisible t))
                      base)))
        (push (cons label (list env (plist-get hit :thread) (alist-get 'messageId match))) choices)))
    (setq choices (nreverse choices))
    (let ((prompt (if coverage (format "Open thread (%s): " coverage) "Open thread: ")))
      (pcase-let ((`(,env ,id ,message) (cdr (assoc (t3-shell-read-choice prompt choices) choices))))
        (select-window (t3-shell-sidebar--main-window))
        (t3-shell-recall-open env id message query)))))

(defun t3-shell-sidebar-load-older ()
  "Show the next 25 Settled threads across all servers in this view."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (unless t3-shell-sidebar--page-error (cl-incf t3-shell-sidebar--settled-limit 25))
  (setq t3-shell-sidebar--folded (delq 'settled t3-shell-sidebar--folded))
  (if (or t3-shell-sidebar--page-error (eq t3-shell-sidebar--view 'projects)
          (and t3-shell-sidebar--scope (zerop t3-shell-sidebar--older-pages)))
      (progn
        (unless t3-shell-sidebar--page-error (cl-incf t3-shell-sidebar--older-pages))
        (t3-shell-sidebar--fetch-older))
    (t3-shell-sidebar-render)))

(defun t3-shell-sidebar--snapshot ()
  (cl-loop for env in (t3-shell-connected-environments)
           collect (list (t3-shell-env-id env) (t3-shell-env-connect-generation env)
                         (gethash env t3-shell--older-settled))))

(defun t3-shell-sidebar--reset-pages ()
  "Discard paged rows and outstanding requests when the scope changes."
  (cl-incf t3-shell-sidebar--page-generation)
  (setq t3-shell-sidebar--loading nil t3-shell-sidebar--page-error nil
        t3-shell-sidebar--older nil t3-shell-sidebar--older-pages 0
        t3-shell-sidebar--frontiers nil t3-shell-sidebar--settled-limit 10))

(defun t3-shell-sidebar--fetch-older ()
  "Fetch the scope's older settled pages into this buffer."
  (let* ((buffer (current-buffer))
         (generation (cl-incf t3-shell-sidebar--page-generation))
         (scope (copy-tree t3-shell-sidebar--scope))
         (pages t3-shell-sidebar--older-pages)
         (targets (or scope (mapcar (lambda (env) (cons (t3-shell-env-url env) nil))
                                    (t3-shell-connected-environments))))
         (left (length targets))
         older error-text frontiers)
    (setq t3-shell-sidebar--loading (and targets t) t3-shell-sidebar--page-error nil
          t3-shell-sidebar--page-snapshot (t3-shell-sidebar--snapshot))
    (cl-labels ((finish ()
                  (when (and (zerop (cl-decf left)) (buffer-live-p buffer))
                    (with-current-buffer buffer
                      (when (and (= generation t3-shell-sidebar--page-generation)
                                 (equal scope t3-shell-sidebar--scope))
                        (setq t3-shell-sidebar--loading nil t3-shell-sidebar--page-error error-text)
                        (if error-text (message "T3: %s" error-text)
                          (setq t3-shell-sidebar--older (nreverse older)
                                t3-shell-sidebar--frontiers frontiers))
                        (t3-shell-sidebar-render))))))
      (dolist (key targets)
        (if-let* ((env (t3-shell-env-by-url (car key)))
                  ((eq (t3-shell-env-state env) 'connected)))
            (let ((id (t3-shell-env-id env)))
              (t3-shell-request
               env "threads" `(,@(and (cdr key) `((projectId . ,(cdr key))))
                               (archived . :false) (olderPages . ,pages)
                               (workingShelf . ,(if t3-shell-working-shelf t :false)))
               (lambda (result failure)
                 (cond (failure (setq error-text failure))
                       ((equal id (t3-shell-env-id env))
                        (when-let* (((t3-shell-truthy (alist-get 'more result)))
                                    (cursor (t3-shell-get result 'olderSettled 'cursor)))
                          (push (list (alist-get 'settledAt cursor) (alist-get 'threadId cursor)) frontiers))
                        (dolist (row (append (alist-get 'threads result) nil))
                          (unless (t3-shell-row env (alist-get 'id row)) (push (cons env row) older)))))
                 (finish))))
          (finish))))))

(defun t3-shell-sidebar--scoped-buffer (label scope)
  "The buffer for the threads of SCOPE under LABEL.
Another project may have the same name; its list keeps its own buffer.  One
that shares a checkout with SCOPE is this project, grown or shrunk."
  (let* ((name (format "*T3 Group: %s*" label))
         (namesakes (seq-filter (lambda (buffer)
                                  (string-match-p (format "\\`%s\\(?:<[0-9]+>\\)?\\'" (regexp-quote name))
                                                  (buffer-name buffer)))
                                (t3-shell-sidebar--buffers)))
         (its-scope (lambda (buffer) (buffer-local-value 't3-shell-sidebar--scope buffer))))
    (or (seq-find (lambda (buffer) (equal scope (funcall its-scope buffer))) namesakes)
        (seq-find (lambda (buffer) (seq-intersection scope (funcall its-scope buffer))) namesakes)
        (generate-new-buffer name))))

;;;###autoload
(defun t3-shell-sidebar-scoped (label scope)
  "Show a sidebar buffer named after LABEL listing the threads of SCOPE.
SCOPE is ((URL . PROJECT-ID) ...)."
  (let ((buffer (t3-shell-sidebar--scoped-buffer label scope)))
    (with-current-buffer buffer
      (unless (derived-mode-p 't3-shell-sidebar-mode) (t3-shell-sidebar-mode))
      (setq t3-shell-sidebar--scope scope)
      (t3-shell-sidebar--reset-pages)
      (t3-shell-sidebar--watch)
      (t3-shell-sidebar-render))
    buffer))

;;;; Marks

(defun t3-shell-sidebar--set-mark (marked)
  "Mark the thread at point when MARKED, else unmark it; move to the next row."
  (let* ((entry (t3-shell-sidebar--entry))
         (key (t3-shell-sidebar--key (car entry) (cdr entry))))
    (setq t3-shell-sidebar--marks (if marked
                                      (if (member key t3-shell-sidebar--marks) t3-shell-sidebar--marks
                                        (append t3-shell-sidebar--marks (list key)))
                                    (delete key t3-shell-sidebar--marks)))
    (t3-shell-sidebar-render)
    (t3-shell-sidebar-next-row)))

(defun t3-shell-sidebar-mark ()
  "Mark the thread at point and move to the next row."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--set-mark t))

(defun t3-shell-sidebar-unmark ()
  "Unmark the thread at point and move to the next row."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--set-mark nil))

(defun t3-shell-sidebar-unmark-all ()
  "Clear every mark."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (setq t3-shell-sidebar--marks nil)
  (t3-shell-sidebar-render))

(defun t3-shell-sidebar-toggle-marks ()
  "Mark the listed threads that are unmarked and unmark the marked ones.
Marks on threads not drawn here, such as in a folded section, stay."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let ((listed (mapcar (lambda (pos) (let ((entry (get-text-property pos 't3-shell-sidebar-row)))
                                        (t3-shell-sidebar--check-server entry)
                                        (t3-shell-sidebar--key (car entry) (cdr entry))))
                        (t3-shell-sidebar--row-starts))))
    (setq t3-shell-sidebar--marks
          (append (seq-remove (lambda (key) (member key listed)) t3-shell-sidebar--marks)
                  (seq-remove (lambda (key) (member key t3-shell-sidebar--marks)) (delete-dups listed))))
    (t3-shell-sidebar-render)))

;;;; Actions

(defun t3-shell-sidebar--drop-marks (entries)
  "Unmark ENTRIES, which a finished command was about."
  (setq t3-shell-sidebar--marks
        (seq-difference t3-shell-sidebar--marks
                        (mapcar (lambda (e) (t3-shell-sidebar--key (car e) (cdr e))) entries))))

;; T3 undoes only for a few seconds, and only what this Emacs did last on that server.

(defconst t3-shell-sidebar--undo-seconds 5 "How long T3 keeps an action undoable.")

(defconst t3-shell-sidebar--undoable
  '(("settle" . "settling") ("snooze" . "snoozing") ("unpin" . "unpinning") ("archive" . "archiving"))
  "The actions T3 can undo, and what undoing calls them.")

(defvar t3-shell-sidebar--undos nil
  "What T3 may still undo, newest first: (TIME ACTION GENERATION ENV . ROW).
GENERATION counts the connections to the server, which forgets this with each.")

(defun t3-shell-sidebar--undo-problem (undo)
  "Why T3 cannot take back the recent UNDO, or nil when it can."
  (pcase-let* ((`(,_ ,_ ,generation . ,entry) undo) (env (car entry)))
    (cond ((not (t3-shell-env-ready-p env)) (t3-shell--not-connected env))
          ((t3-shell-sidebar--server-changed entry))
          ((not (eql generation (t3-shell-env-connect-generation env)))
           (format "%s reconnected, so T3 can no longer undo it" (t3-shell-env-display-label env))))))

(defun t3-shell-sidebar--undo-latest ()
  "The entries of `t3-shell-sidebar--undos' that undoing is about now.
T3 undoes a server's latest actions of one kind together."
  (let ((oldest (- (float-time) t3-shell-sidebar--undo-seconds)))
    (setq t3-shell-sidebar--undos (seq-filter (lambda (undo) (> (car undo) oldest)) t3-shell-sidebar--undos)))
  (when-let* ((action (cadr (car t3-shell-sidebar--undos))))
    (let ((same (lambda (undo) (equal action (cadr undo)))))
      (cl-loop for env in (delete-dups (mapcar #'cadddr (seq-take-while same t3-shell-sidebar--undos)))
               append (seq-take-while same (seq-filter (lambda (undo) (eq env (cadddr undo)))
                                                       t3-shell-sidebar--undos))))))

(defun t3-shell-sidebar--undo-run ()
  "What undoing now restores: (ACTION . ENTRIES), or nil if T3 cannot."
  (when-let* ((latest (t3-shell-sidebar--undo-latest))
              ((not (seq-some #'t3-shell-sidebar--undo-problem latest))))
    (cons (cadr (car latest)) (mapcar #'cdddr latest))))

(defun t3-shell-sidebar--undo-push (action generation entry)
  "Note that ACTION on ENTRY, sent on connection GENERATION, can be undone.
What T3 forgot before then no longer matters."
  (setq t3-shell-sidebar--undos
        (cons `(,(float-time) ,action ,generation . ,entry)
              (seq-remove #'t3-shell-sidebar--undo-problem t3-shell-sidebar--undos))))

(defun t3-shell-sidebar--undo-key ()
  "The key that undoes in the buffer the selected window shows."
  (with-current-buffer (window-buffer (selected-window))
    (cond ((derived-mode-p 't3-shell-sidebar-mode) (substitute-command-keys "\\[t3-shell-sidebar-undo]"))
          ;; In an archived thread the key unarchives that one.
          ((when-let* (((not (t3-shell-lifecycle-archived-p (ignore-errors (t3-shell-lifecycle--session)))))
                       (key (t3-shell-thread-key 't3-shell-undo)))
             (key-description key)))
          (t "M-x t3-shell-undo-last"))))

(defun t3-shell-sidebar--name-entries (entries)
  "ENTRIES in a message: the title of one, the number of several."
  (if (cdr entries) (format "%d threads" (length entries)) (format "“%s”" (t3-shell-sidebar--title (cdar entries)))))

(defun t3-shell-sidebar--report (verb done)
  "Say that DONE ended as VERB tells, and how to undo it when T3 can."
  (let* ((last (t3-shell-sidebar--undo-run)) (run (cdr last))
         (undo (and (seq-some (lambda (entry) (memq entry done)) run)
                    (format " · %s undoes%s" (t3-shell-sidebar--undo-key)
                            (cond ((seq-difference done run #'eq)
                                   ;; Part of a slow batch can already have expired.
                                   (format " %s %s" (cdr (assoc (car last) t3-shell-sidebar--undoable))
                                           (t3-shell-sidebar--name-entries run)))
                                  ((= (length run) (length done)) "")
                                  ((= 2 (length run)) " both")
                                  (t (format " all %d" (length run))))))))
    (message "%s %s%s" verb (t3-shell-sidebar--name-entries done) (or undo ""))))

;; As in T3's web client, putting away the thread you read shows the next one.

(defun t3-shell-sidebar--shows-p (window entry)
  "Whether live WINDOW shows ENTRY's thread, in its shell or viewport."
  (when-let* (((window-live-p window))
              (session (with-current-buffer (window-buffer window)
                         (and (derived-mode-p 't3-shell-mode 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)
                              (t3-shell-lifecycle--session)))))
    (and (eq (car entry) (t3-shell-session-env session))
         (equal (alist-get 'id (cdr entry)) (t3-shell-session-thread-id session)))))

(defun t3-shell-sidebar--same-p (a b)
  "Whether entries A and B are the same thread."
  (and (eq (car a) (car b)) (equal (alist-get 'id (cdr a)) (alist-get 'id (cdr b)))))

(defun t3-shell-sidebar--around (entry)
  "The threads after ENTRY in the sidebar's order, then those before it.
With ENTRY nil or not listed, all of them.  A child listed with its parent is
left out: it is read with its parent, not on its own turn.  So is what a folded
section or group hides."
  (let* ((order (t3-shell-sidebar--display-order
                 nil (lambda (place)
                       (and (t3-shell-sidebar--place-folded-p place)
                            (not (and entry (t3-shell-sidebar--same-p entry (car place))))))))
         (index (or (and entry (seq-position order entry #'t3-shell-sidebar--same-p)) -1))
         (listed (mapcar (lambda (e) (t3-shell-sidebar--key (car e) (cdr e))) order)))
    (seq-remove (lambda (e) (member (t3-shell-sidebar--parent e) listed))
                (append (nthcdr (1+ index) order) (take (max 0 index) order)))))

(defun t3-shell-sidebar--forward-plan (action targets)
  "Where to go after ACTION on TARGETS, as (WINDOW ENTRY . CANDIDATES), or nil.
WINDOW shows ENTRY, one of TARGETS.  CANDIDATES are the threads after it in the
sidebar's order, then those before it.  A thread archived or deleted leads only
to threads of its own project."
  (when-let* (((member action '("settle" "snooze" "archive" "delete")))
              (window (seq-find (lambda (w) (seq-some (lambda (e) (t3-shell-sidebar--shows-p w e)) targets))
                                (list (selected-window) (t3-shell-sidebar--main-window))))
              (entry (seq-find (lambda (e) (t3-shell-sidebar--shows-p window e)) targets)))
    (cons window
          (cons entry
                (seq-remove
                 (lambda (e)
                   (or (seq-contains-p targets e #'t3-shell-sidebar--same-p)
                       (and (member action '("archive" "delete"))
                            (not (and (eq (car e) (car entry))
                                      (equal (alist-get 'projectId (cdr e)) (alist-get 'projectId (cdr entry))))))))
                 (t3-shell-sidebar--around entry))))))

(defun t3-shell-sidebar--open-p (entry)
  "Whether ENTRY's thread is still listed and not put away."
  (when-let* (((t3-shell-env-ready-p (car entry)))
              ((not (t3-shell-sidebar--server-changed entry)))
              (row (t3-shell-row (car entry) (alist-get 'id (cdr entry)))))
    (not (t3-shell-sidebar--quiet-p row))))

(defun t3-shell-sidebar--show-in (window buffer &optional draft)
  "Show shell BUFFER in WINDOW, as a viewport when WINDOW shows one.
With DRAFT, that is the viewport's compose page.  Any other viewport stays on
the page you left it on."
  (let* ((viewport (with-current-buffer (window-buffer window)
                     (derived-mode-p 't3-shell-viewport-view-mode 't3-shell-viewport-compose-mode)))
         (page (and viewport (t3-shell-viewport-buffer buffer t))))
    (with-selected-window window
      (when (functionp t3-shell-before-display-function) (funcall t3-shell-before-display-function buffer))
      (if (and page (not draft)) (switch-to-buffer page)
        (switch-to-buffer buffer)
        (when viewport (if draft (t3-shell-viewport-compose) (t3-shell-viewport-view)))))))

(defun t3-shell-sidebar--show-neighbour (backward)
  "Show the open thread after the one in this window, or with BACKWARD before it.
The order is the sidebar's, and wraps.  From the sidebar, move the window
beside it.  A window that shows no thread goes to the first one, or the last."
  (let* ((window (if (window-parameter nil 'window-side) (t3-shell-sidebar--main-window) (selected-window)))
         (session (with-current-buffer (window-buffer window) (ignore-errors (t3-shell-lifecycle--session))))
         (id (and session (t3-shell-session-thread-id session)))
         (around (t3-shell-sidebar--around (and id (cons (t3-shell-session-env session) `((id . ,id))))))
         (next (or (seq-find #'t3-shell-sidebar--open-p (if backward (reverse around) around))
                   (user-error "No other open thread"))))
    (t3-shell-sidebar--show-in window (t3-shell-open-thread (car next) (alist-get 'id (cdr next))))))

(defun t3-shell-sidebar--go-forward (plan done)
  "Follow PLAN of `t3-shell-sidebar--forward-plan' now that DONE are put away.
Do nothing when its window has moved on.  Without a next thread, show a new
draft in the same project.  A viewport shows the next thread's viewport."
  (pcase-let ((`(,window ,entry . ,candidates) plan))
    (when (and entry (memq entry done) (not (t3-shell-sidebar--server-changed entry))
               (t3-shell-sidebar--shows-p window entry))
      (let* ((next (seq-find #'t3-shell-sidebar--open-p candidates))
             (env (car (or next entry)))
             (project (alist-get 'projectId (cdr entry))))
        ;; The caller still has to report, and clean up after, what it did.
        (condition-case err
            (t3-shell-sidebar--show-in
             window (if next (t3-shell-open-thread env (alist-get 'id (cdr next)))
                      (t3-shell-new env (unless (t3-shell-truthy (alist-get 'scratch (t3-shell-project env project)))
                                          project)))
             (null next))
          (error (message "T3: %s" (error-message-string err))))))))

(defun t3-shell-sidebar--apply (verb action targets &optional params-fn already)
  "Send thread-organize ACTION for each of TARGETS and report VERB about them.
PARAMS-FN maps an entry to extra params.  ALREADY lists chosen entries that need
no change.  Marks go from the entries that end as asked; the others keep theirs.
A window that shows a thread put away goes on to the next one."
  (mapc #'t3-shell-sidebar--check-server targets)
  (let* ((buffer (current-buffer))
         (plan (t3-shell-sidebar--forward-plan action targets))
         (row-menu t3-shell-sidebar--menu-entry)
         (left (length targets)) (done nil) (failures nil))
    (dolist (entry targets)
      (let* ((env (car entry)) (id (alist-get 'id (cdr entry)))
             (generation (t3-shell-env-connect-generation env))
             ;; The row can turn unread before the answer comes.
             (kept (and (equal action "unread") (t3-shell-keep-unread env id))))
        (t3-shell-thread-call
         env id "thread-organize"
         `((action . ,action) ,@(and params-fn (funcall params-fn entry)))
         (lambda (_result failure)
           (if failure (progn (push failure failures) (t3-shell-release-unread kept))
             (push entry done)
             (when (assoc action t3-shell-sidebar--undoable)
               (t3-shell-sidebar--undo-push action generation entry)))
           (when (zerop (cl-decf left))
             (when (and (buffer-live-p buffer) (not row-menu))
               (with-current-buffer buffer (t3-shell-sidebar--drop-marks (append done already))))
             (t3-shell-sidebar--changed)
             (t3-shell-sidebar--go-forward plan done)
             (if failures
                 (message "T3: %s (%d of %d failed)" (car failures) (length failures) (length targets))
               (t3-shell-sidebar--report verb done)))))))))

(defun t3-shell-sidebar--pinned-p (entry)
  "Whether (ENV . ROW) ENTRY is pinned."
  (equal (alist-get 'shelf (cdr entry)) "pinned"))

(defun t3-shell-sidebar-pin ()
  "Pin the targets, or unpin them when they are all pinned."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let* ((targets (t3-shell-sidebar--targets))
         (loose (seq-remove #'t3-shell-sidebar--pinned-p targets)))
    (if loose (t3-shell-sidebar--apply "Pinned" "pin" loose nil (seq-difference targets loose #'eq))
      (t3-shell-sidebar--apply "Unpinned" "unpin" targets))))

(defun t3-shell-sidebar-settle ()
  "Settle the targets, or un-settle them when they are all settled."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let* ((targets (t3-shell-sidebar--targets))
         (settled (seq-every-p (lambda (e) (equal (alist-get 'shelf (cdr e)) "settled")) targets)))
    (t3-shell-sidebar--apply (if settled "Un-settled" "Settled") (if settled "unsettle" "settle") targets)))

(defun t3-shell-sidebar-mark-unread ()
  "Mark the targets unread."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--apply "Marked unread" "unread" (t3-shell-sidebar--targets)))

(defun t3-shell-sidebar--read-wake (env)
  "Read a wake time from ENV's snooze presets; return an ISO time string."
  (let* ((presets (append (or (t3-shell-request-sync env "thread-snooze-presets" nil 10) nil) nil))
         (choices (mapcar (lambda (p) (cons (string-join (delq nil (list (alist-get 'label p) (t3-shell-string (alist-get 'whenLabel p))))
                                                  " — ")
                                     p))
                          presets))
         (choice (t3-shell-read-choice "Snooze until: " (append (mapcar #'car choices) '("Custom…"))))
         (preset (cdr (assoc choice choices)))
         (minutes (alist-get 'minutes preset)))
    (cond (minutes (format-time-string "%Y-%m-%dT%H:%M:%S.%3NZ" (time-add nil (* 60 minutes)) t))
          (preset (alist-get 'snoozedUntil preset))
          (t (let ((text (read-string "Wake time (YYYY-MM-DD HH:MM): ")))
               (format-time-string "%Y-%m-%dT%H:%M:%S.%3NZ"
                                   (condition-case nil (date-to-time text)
                                     (error (user-error "Not a date and time: %s" text)))
                                   t))))))

(defun t3-shell-sidebar-snooze ()
  "Snooze the targets until a preset or custom time.
Wake them when they are all snoozed."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let ((targets (t3-shell-sidebar--targets)))
    (if (seq-every-p (lambda (e) (equal (alist-get 'shelf (cdr e)) "snoozed")) targets)
        (t3-shell-sidebar--apply "Woke" "wake" targets)
      (unless (seq-every-p (lambda (e) (t3-shell-truthy (alist-get 'canSnooze (cdr e)))) targets)
        (user-error "A thread that is working or waits for you cannot be snoozed"))
      ;; The presets come from the server too.
      (mapc #'t3-shell-sidebar--check-server targets)
      (let ((until (t3-shell-sidebar--read-wake (car (car targets)))))
        (t3-shell-sidebar--apply "Snoozed" "snooze" targets (lambda (_) `((snoozedUntil . ,until))))))))

(defun t3-shell-sidebar-dismiss-wake ()
  "Dismiss the Woke label of the targets without opening them.
This is stock's Dismiss Woke."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let ((targets (seq-filter (lambda (e) (t3-shell-sidebar-woke-p (cdr e))) (t3-shell-sidebar--targets))))
    (unless targets (user-error "No woken thread here"))
    (mapc #'t3-shell-sidebar--check-server targets)
    (dolist (entry targets)
      (t3-shell-thread-call (car entry) (alist-get 'id (cdr entry)) "thread-organize"
                            `((action . "dismiss-wake") (wokeAt . ,(alist-get 'wokeAt (cdr entry))))
                            (lambda (_r failure) (when failure (message "T3: %s" failure)))))
    (when (and (not t3-shell-sidebar--menu-entry) t3-shell-sidebar--marks)
      (t3-shell-sidebar--drop-marks targets)
      (t3-shell-sidebar-render))))

(defun t3-shell-sidebar-copy-path ()
  "Copy the path of the thread at point (stock's Copy path).
That is its worktree, else its project's root."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (pcase-let* ((`(,env . ,row) (t3-shell-sidebar--entry))
               (path (or (t3-shell-string (alist-get 'worktreePath row))
                         (t3-shell-string (alist-get 'workspaceRoot (t3-shell-project env (alist-get 'projectId row))))
                         (user-error "This thread has no path to copy"))))
    (kill-new path)
    (message "Copied %s" path)))

(defun t3-shell-sidebar-copy ()
  "Copy the link, ID, branch or checkout path of the thread at point."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (pcase-let* ((entry (t3-shell-sidebar--entry)) (`(,env . ,row) entry)
               (id (alist-get 'id row)) (session (t3-shell-find-session env id)))
    ;; Only the live shell knows if the project checkout changed branch.
    (if (and session (t3-shell-session-live-p session))
        (with-current-buffer (t3-shell-session-buffer session) (t3-shell-links-copy))
      (let* ((path (or (t3-shell-string (alist-get 'worktreePath row))
                       (t3-shell-string (alist-get 'workspaceRoot (t3-shell-project env (alist-get 'projectId row))))))
             (choices (t3-shell-links-copy-values id (t3-shell-string (alist-get 'branch row)) path))
             (value (cdr (assoc (t3-shell-read-choice "Copy: " choices) choices))))
        (t3-shell-sidebar--check-server entry)
        (if (eq value 'link) (t3-shell-links-copy-thread-link-of env id)
          (t3-shell-links-copy-value value))))))

(defun t3-shell-sidebar-rename (title &optional entry)
  "Rename the thread at point, or ENTRY, to TITLE."
  ;; The row can move or go while the minibuffer is open: keep the one asked about.
  (interactive (progn (t3-shell-sidebar--check)
                      (let ((entry (t3-shell-sidebar--entry)))
                        (list (read-string "Title: " (t3-shell-sidebar--title (cdr entry))) entry)))
               t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (when (string-blank-p title) (user-error "A title cannot be empty"))
  (t3-shell-sidebar--apply "Renamed" "rename" (list (or entry (t3-shell-sidebar--entry)))
                           (lambda (_) `((title . ,title)))))

(defun t3-shell-sidebar-regenerate-title ()
  "Ask T3 to write new titles for the targets."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--apply "Retitling" "regenerate-title" (t3-shell-sidebar--targets)))

(defun t3-shell-sidebar-archive ()
  "Archive the targets; \\[t3-shell-sidebar-undo] brings them back."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--apply "Archived" "archive" (t3-shell-sidebar--targets)))

(defun t3-shell-sidebar-delete ()
  "Permanently delete the targets after confirmation.
For each, T3 says whether a worktree only it used can go too; that is asked
separately.  Every question comes before the first deletion, so \\[keyboard-quit]
deletes nothing.  A lone thread open in a shell is deleted from the shell, which
then closes."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let* ((targets (or (t3-shell-sidebar--targets) (user-error "No marked thread is still listed")))
         (_ (mapc #'t3-shell-sidebar--check-server targets))
         (session (and (null (cdr targets))
                       (t3-shell-find-session (car (car targets)) (alist-get 'id (cdr (car targets)))))))
    (if (and session (t3-shell-session-live-p session))
        (with-current-buffer (t3-shell-session-buffer session) (t3-shell-delete))
      (unless (t3-shell-confirm-delete-threads (mapcar (lambda (e) (t3-shell-sidebar--title (cdr e))) targets))
        (user-error "Not deleted"))
      (t3-shell-sidebar--delete-next (current-buffer) targets (t3-shell-sidebar--delete-worktrees targets) nil nil
                                     (t3-shell-sidebar--forward-plan "delete" targets)))))

(defun t3-shell-sidebar--delete-worktrees (targets)
  "Ask which worktrees go with TARGETS; return ((ENTRY . PATH) ...) for those.
A worktree several targets share goes with the last of them.  T3 checks again
when it deletes, and keeps a worktree another thread uses."
  (cl-loop for (entry . rest) on targets
           for (env . row) = entry
           for root = (alist-get 'workspaceRoot (t3-shell-project env (alist-get 'projectId row)))
           for path = (when-let* ((path (t3-shell-string (alist-get 'worktreePath row)))
                                  ((not (equal (file-name-as-directory path)
                                               (file-name-as-directory (or root ""))))))
                        path)
           for same = (lambda (e) (and (eq env (car e)) (equal path (alist-get 'worktreePath (cdr e)))))
           for sharers = (and path (seq-count same targets))
           for offered = (and path (= sharers 1)
                              ;; Without an answer the worktree is kept, as T3 does.
                              (ignore-errors
                                (t3-shell-sidebar--check-server entry)
                                (t3-shell-request-sync env "thread-delete-worktree"
                                                       `((threadId . ,(alist-get 'id row))) 10)))
           when (cond ((null path) nil)
                      ((= sharers 1)
                       (and (stringp offered)
                            (t3-shell-confirm-delete-worktree (t3-shell-sidebar--title row) offered)))
                      ((not (seq-some same rest))
                       (yes-or-no-p (format "%d of these threads share this worktree: %s. Delete it too, unless another thread uses it? "
                                            sharers path))))
           collect (cons entry (or offered path))))

(defun t3-shell-sidebar--delete-next (buffer targets worktrees done failures plan)
  "Delete the first of TARGETS, then the rest, unmarking each in sidebar BUFFER.
WORKTREES are the paths to delete with them.  DONE and FAILURES are the entries
deleted and the errors so far.  Then follow PLAN, of the forward plan."
  (if (null targets)
      (progn
        (t3-shell-sidebar--go-forward plan done)
        (if failures (message "T3: %s (%d failed, %d deleted)" (car failures) (length failures) (length done))
          (message "Deleted %s" (t3-shell-sidebar--name-entries done))))
    (pcase-let* ((entry (car targets))
                 (path (alist-get entry worktrees nil nil #'eq))
                 (next (lambda (result failure)
                         (when-let* ((warning (and (not failure) (alist-get 'warning result))))
                           (message "T3: %s" warning))
                         (when (and (not failure) (buffer-live-p buffer))
                           (with-current-buffer buffer (t3-shell-sidebar--drop-marks (list entry))))
                         (t3-shell-sidebar--delete-next buffer (cdr targets) worktrees
                                                        (if failure done (cons entry done))
                                                        (if failure (cons failure failures) failures) plan))))
      ;; The server can go away between two deletions: count the rest as failed.
      (if-let* ((problem (if (t3-shell-env-ready-p (car entry)) (t3-shell-sidebar--server-changed entry)
                           (format "%s is not connected" (t3-shell-env-label (car entry))))))
          (funcall next nil problem)
        (t3-shell-thread-call (car entry) (alist-get 'id (cdr entry)) "thread-organize"
                              `((action . "delete") ,@(and path `((worktreePath . ,path)))) next)))))

(defun t3-shell-sidebar--move (action)
  (let ((entry (t3-shell-sidebar--entry)))
    (t3-shell-sidebar--check-server entry)
    (t3-shell-thread-call (car entry) (alist-get 'id (cdr entry)) "thread-organize"
                          `((action . ,action) (workingShelf . ,(if t3-shell-working-shelf t :false)))
                          (lambda (_r failure) (when failure (message "T3: %s" failure))))))

(defun t3-shell-sidebar-move-up ()
  "Move the pinned or active thread at point up its shelf."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--move "move-up"))

(defun t3-shell-sidebar-move-down ()
  "Move the pinned or active thread at point down its shelf."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--move "move-down"))

(defun t3-shell-sidebar-undo ()
  "Undo the last settle, snooze, unpin or archive, from the sidebar or a thread.
Also undo the same kind done just before it.  T3 keeps an action undoable for
five seconds."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (t3-shell-sidebar--undo))

(defun t3-shell-sidebar--undo ()
  "Undo the latest thread action, in any buffer.
When that is no longer possible say why, and leave the action before alone."
  (let* ((latest (or (t3-shell-sidebar--undo-latest)
                     (user-error "Nothing to undo; T3 undoes for %d seconds" t3-shell-sidebar--undo-seconds)))
         (action (cadr (car latest))) (entries (mapcar #'cdddr latest))
         (_ (when-let* ((problem (seq-some #'t3-shell-sidebar--undo-problem latest)))
              (user-error "Cannot undo %s %s: %s" (cdr (assoc action t3-shell-sidebar--undoable))
                          (t3-shell-sidebar--name-entries entries) problem)))
         (envs (delete-dups (mapcar #'car entries)))
         (left (length envs)) (count 0) (undone 0) (actions nil) (failures nil))
    ;; Claim them, as T3 does, so a second undo reaches the action before.
    (setq t3-shell-sidebar--undos
          (seq-remove (lambda (undo) (memq (cdddr undo) entries)) t3-shell-sidebar--undos))
    (dolist (env envs)
      (t3-shell-request
       env "thread-undo" nil
       (lambda (result failure)
         ;; T3 answers with what it undid, which can be more, less or older.
         (if failure
             (progn (push failure failures)
                    (cl-incf count (seq-count (lambda (entry) (eq env (car entry))) entries)))
           (cl-incf undone (alist-get 'undone result))
           (cl-incf count (alist-get 'count result))
           (cl-pushnew (alist-get 'action result) actions :test #'equal)
           (setq failures (append (alist-get 'failures result) failures)))
         (when (zerop (cl-decf left))
           (let ((what (if (cdr actions) "changes to" (cdr (assoc (car actions) t3-shell-sidebar--undoable)))))
             (cond ((zerop undone) (message "T3: %s" (car failures)))
                   (failures (message "T3: undid %s %d of %d threads; %s" what undone count (car failures)))
                   ((and (equal actions (list action)) (= undone (length entries)))
                    (message "Undid %s %s" what (t3-shell-sidebar--name-entries entries)))
                   (t (message "Undid %s %d thread%s" what undone (if (= undone 1) "" "s")))))))))))

;;;; Row actions from stock's thread menu

(defun t3-shell-sidebar-auto-settle ()
  "Choose the thread's Auto-settle behavior: Follow settings, or Never."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let* ((entry (t3-shell-sidebar--entry))
         (row (cdr entry))
         (current (if (t3-shell-string (alist-get 'autoSettleDisabledAt row)) "Never" "Follow settings")))
    (unless (t3-shell-truthy (alist-get 'canSetAutoSettle row))
      (user-error "This T3 server cannot change one thread's auto-settle behavior"))
    (let ((choice (completing-read (format-prompt "Auto-settle" current)
                                   '("Follow settings" "Never") nil t nil nil current)))
      (t3-shell-sidebar--apply (if (equal choice "Never") "Never auto-settles" "Auto-settle follows settings for")
                               "auto-settle" (list entry)
                               (lambda (_) `((enabled . ,(if (equal choice "Never") :false t))))))))

(defun t3-shell-sidebar--group-scope (env project-id)
  "Checkouts of PROJECT-ID's project group on every connected server.
The value is ((URL . ID) ...)."
  (let ((key (t3-shell-string (alist-get 'groupKey (t3-shell-project env project-id)))))
    (or (and key
             (cl-loop for server in (t3-shell-connected-environments)
                      nconc (cl-loop for project in (t3-shell-projects server)
                                     when (equal key (alist-get 'groupKey project))
                                     collect (cons (t3-shell-env-url server) (alist-get 'id project)))))
        (list (cons (t3-shell-env-url env) project-id)))))

(defun t3-shell-sidebar-filter-by-project ()
  "Show only the threads of the row's project group.
This is stock's Filter by PROJECT; again shows all."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (cond
   (t3-shell-sidebar--project-filter
    (setq t3-shell-sidebar--project-filter nil t3-shell-sidebar--scope nil)
    (t3-shell-sidebar--reset-pages)
    (t3-shell-sidebar-render)
    (message "Showing all projects"))
   (t3-shell-sidebar--scope (user-error "This list already shows one project group"))
   (t (let* ((entry (t3-shell-sidebar--entry))
             (label (t3-shell-sidebar-group-label (car entry) (alist-get 'projectId (cdr entry)))))
        (setq t3-shell-sidebar--project-filter label
              t3-shell-sidebar--scope (t3-shell-sidebar--group-scope (car entry) (alist-get 'projectId (cdr entry))))
        (t3-shell-sidebar--reset-pages)
        (t3-shell-sidebar-render)
        (message "Filtered by %s" label)))))

(defun t3-shell-sidebar-find (query &optional entry)
  "Search the messages of the thread at point, or of ENTRY, for QUERY.
Open the thread at the first match. History pages in as needed (stock's Find in
thread)."
  (interactive (progn (t3-shell-sidebar--check)
                      (let ((entry (t3-shell-sidebar--entry)))
                        (list (read-string "Search this thread: ") entry)))
               t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (when (< (length (string-trim query)) 2) (user-error "Type at least two characters"))
  (pcase-let* ((entry (or entry (t3-shell-sidebar--entry)))
               (`(,env . ,row) entry)
               (id (alist-get 'id row))
               (_ (t3-shell-sidebar--check-server entry))
               (result (t3-shell-request-sync env "search" `((query . ,query) (projectId . ,(alist-get 'projectId row))) 10))
               (match (seq-find (lambda (m) (equal (alist-get 'threadId m) id)) (alist-get 'matches result))))
    (t3-shell-sidebar--check-server entry)
    (unless match (user-error "No message in %s matches %S" (t3-shell-sidebar--title row) query))
    (select-window (t3-shell-sidebar--main-window))
    (t3-shell-recall-open env id (alist-get 'messageId match) query)))

(defun t3-shell-sidebar-open-parent ()
  "Open the thread the row came from.
That is a fork's source, a side chat's or subagent's parent, or the thread on
another server that delegated it (stock's Delegated from row)."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (pcase-let* ((`(,env . ,row) (t3-shell-sidebar--entry))
               (lineage (alist-get 'lineage row))
               (parent (or (t3-shell-string (alist-get 'parentThreadId lineage))
                           (t3-shell-string (alist-get 'threadId (alist-get 'forkedFrom row))))))
    (unless parent
      (pcase (t3-shell-row-delegator env row)
        (`(nil ,_ ,title) (user-error "Delegated from %s, on a server not connected here" (or title "a thread")))
        (`(,delegator ,id ,_) (setq env delegator parent id))))
    (unless parent (user-error "%s has no source thread" (t3-shell-sidebar--title row)))
    (t3-shell-sidebar--open-entry (cons env (or (t3-shell-row env parent) `((id . ,parent)))))))

(autoload 't3-shell-sidebar-group-threads "t3-shell-groups" nil t)
(autoload 't3-shell-sidebar-group-menu "t3-shell-groups" nil t)

(defun t3-shell-sidebar--menu-items (entry)
  "Stock's thread menu (threadActionMenu.logic) for ENTRY: (LABEL . COMMAND) pairs."
  (let* ((row (cdr entry))
         (shelf (alist-get 'shelf row)))
    (delq nil
          (list (cons "Search this thread" #'t3-shell-sidebar-find)
                (cons (if t3-shell-sidebar--project-filter "Show all projects"
                        (format "Filter by %s" (t3-shell-sidebar-group-label (car entry) (alist-get 'projectId row))))
                      #'t3-shell-sidebar-filter-by-project)
                (cons (if (equal shelf "pinned") "Unpin this thread" "Pin this thread") #'t3-shell-sidebar-pin)
                (cons (if (equal shelf "settled") "Un-settle this thread" "Settle this thread") #'t3-shell-sidebar-settle)
                (cond ((equal shelf "snoozed") (cons "Wake this thread" #'t3-shell-sidebar-snooze))
                      ((t3-shell-truthy (alist-get 'canSnooze row)) (cons "Snooze this thread" #'t3-shell-sidebar-snooze)))
                (and (t3-shell-sidebar-woke-p row) (cons "Dismiss this thread's Woke label" #'t3-shell-sidebar-dismiss-wake))
                (and (t3-shell-truthy (alist-get 'canGroup row))
                     (cons (if (alist-get 'group row) "Move this thread to another group" "Add this thread to a group")
                           #'t3-shell-sidebar-group-threads))
                (cons "Copy…" #'t3-shell-sidebar-copy)
                (cons "Rename this thread" #'t3-shell-sidebar-rename)
                (cons "Regenerate this thread's title" #'t3-shell-sidebar-regenerate-title)
                (cons "Mark this thread unread" #'t3-shell-sidebar-mark-unread)
                (and (t3-shell-truthy (alist-get 'canSetAutoSettle row))
                     (cons "Choose whether this thread settles by itself" #'t3-shell-sidebar-auto-settle))
                (and (or (alist-get 'forkedFrom row) (t3-shell-string (alist-get 'parentThreadId (alist-get 'lineage row)))
                         (t3-shell-row-delegator (car entry) row))
                     (cons "Open the parent thread" #'t3-shell-sidebar-open-parent))
                (and (t3-shell-workspace-movable-p (car entry) row)
                     (cons "Move this thread to another project" #'t3-shell-sidebar-move-to-project))
                (and (t3-shell-workspace-promotable-p (car entry) row)
                     (cons "Turn this thread into a project" #'t3-shell-sidebar-turn-into-project))
                (cons "Archive this thread" #'t3-shell-sidebar-archive)
                (cons "Delete this thread" #'t3-shell-sidebar-delete)))))

(defun t3-shell-sidebar-move-to-project ()
  "Choose the project that the thread at point belongs to, or none."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let ((entry (t3-shell-sidebar--entry)))
    (t3-shell-workspace-move-to-project (car entry) (cdr entry))))

(defun t3-shell-sidebar-turn-into-project ()
  "Make the folder of the thread at point, which has no project, a project."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (let ((entry (t3-shell-sidebar--entry)))
    (t3-shell-workspace-promote (car entry) (cdr entry))))

(defun t3-shell-sidebar--marked-items ()
  "What the sidebar's bulk commands do to the marked threads: (LABEL . COMMAND)."
  (when-let* ((targets (and t3-shell-sidebar--marks
                            (let (t3-shell-sidebar--menu-entry) (ignore-errors (t3-shell-sidebar--targets))))))
    (let* ((count (length targets))
           (what (if (= count 1) "the marked thread" (format "the %d marked threads" count)))
           (all (lambda (shelf) (seq-every-p (lambda (e) (equal shelf (alist-get 'shelf (cdr e)))) targets)))
           (can (lambda (field) (seq-every-p (lambda (e) (t3-shell-truthy (alist-get field (cdr e)))) targets))))
      (mapcar (pcase-lambda (`(,format . ,command)) (cons (format format what) command))
              (delq nil
                    (list (cons (if (seq-every-p #'t3-shell-sidebar--pinned-p targets) "Unpin %s" "Pin %s") #'t3-shell-sidebar-pin)
                          (cons (if (funcall all "settled") "Un-settle %s" "Settle %s") #'t3-shell-sidebar-settle)
                          (cond ((funcall all "snoozed") (cons "Wake %s" #'t3-shell-sidebar-snooze))
                                ((funcall can 'canSnooze) (cons "Snooze %s" #'t3-shell-sidebar-snooze)))
                          (and (funcall can 'canGroup) (cons "Group %s" #'t3-shell-sidebar-group-threads))
                          (cons "Mark %s unread" #'t3-shell-sidebar-mark-unread)
                          (cons "Archive %s" #'t3-shell-sidebar-archive)
                          (cons "Delete %s" #'t3-shell-sidebar-delete)
                          (cons "Unmark %s" #'t3-shell-sidebar-unmark-all)))))))

(defun t3-shell-sidebar-menu (&optional event)
  "Choose an action for the thread at point from stock's thread menu.
With a click EVENT, the thread at the click.  \\[t3-shell-actions] has these too."
  (interactive (list last-nonmenu-event) t3-shell-sidebar-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (t3-shell-sidebar--check)
  (if (get-text-property (point) 't3-shell-sidebar-thread-group)
      (t3-shell-sidebar-group-menu)
    (let* ((entry (t3-shell-sidebar--entry))
           (items (t3-shell-sidebar--menu-items entry))
           (choice (t3-shell-read-choice "Thread action: " (mapcar #'car items)))
           (t3-shell-sidebar--menu-entry entry))
      (call-interactively (cdr (assoc choice items))))))

;;;; Peek

(defconst t3-shell-sidebar--peek-buffer-name "*T3 Peek*")

(defvar-local t3-shell-sidebar--peek nil "The (ENV . THREAD-ID) this peek buffer shows.")
(defvar-local t3-shell-sidebar--peek-token nil "Session subscription that redraws this peek.")
(defvar-local t3-shell-sidebar--peek-owned nil "Hidden shell buffer opened by this peek, to kill when closed.")

(defvar-keymap t3-shell-sidebar-peek-mode-map
  :doc "Keymap for `t3-shell-sidebar-peek-mode'."
  "y" #'t3-shell-sidebar-peek-allow
  "!" #'t3-shell-sidebar-peek-allow-always
  "n" #'t3-shell-sidebar-peek-reject
  "r" #'t3-shell-sidebar-peek-reply
  "RET" #'t3-shell-sidebar-peek-open
  "g" #'t3-shell-sidebar-peek-refresh
  "q" #'t3-shell-sidebar-peek-quit
  "1" #'t3-shell-sidebar-peek-answer-key "2" #'t3-shell-sidebar-peek-answer-key
  "3" #'t3-shell-sidebar-peek-answer-key "4" #'t3-shell-sidebar-peek-answer-key
  "5" #'t3-shell-sidebar-peek-answer-key "6" #'t3-shell-sidebar-peek-answer-key
  "7" #'t3-shell-sidebar-peek-answer-key "8" #'t3-shell-sidebar-peek-answer-key
  "9" #'t3-shell-sidebar-peek-answer-key)

(t3-shell--evil-panel-keys t3-shell-sidebar-peek-mode-map
                           "RET" "y" "!" "n" "r" "1" "2" "3" "4" "5" "6" "7" "8" "9")

(defun t3-shell-sidebar--check-peek ()
  "Signal a `user-error' unless this is a T3 peek buffer."
  (unless (derived-mode-p 't3-shell-sidebar-peek-mode)
    (user-error "Not in a T3 peek buffer")))

(define-derived-mode t3-shell-sidebar-peek-mode special-mode "T3 Peek"
  "What a thread asks and last said, answerable without opening (or reading) it.
\\{t3-shell-sidebar-peek-mode-map}"
  ;; What an approval allows must be readable to its end, however narrow the sidebar.
  (t3-shell-wrap-lines)
  (add-hook 'kill-buffer-hook #'t3-shell-sidebar--peek-unsubscribe nil t))

(defun t3-shell-sidebar--peek-release (shell)
  "Kill SHELL, opened by a peek, unless the user has shown it or typed in it."
  (when (and (buffer-live-p shell) (zerop (buffer-local-value 'buffer-display-count shell)))
    (with-current-buffer shell
      (unless (or (not (string-blank-p (t3-shell--input))) (bound-and-true-p t3-shell-compose--files))
        (kill-buffer shell)))))

(defun t3-shell-sidebar--peek-release-owned ()
  "Let go of the hidden shell this peek opened."
  (let ((owned t3-shell-sidebar--peek-owned))
    (setq t3-shell-sidebar--peek-owned nil)
    (t3-shell-sidebar--peek-release owned)))

(defun t3-shell-sidebar--peek-unsubscribe ()
  (when t3-shell-sidebar--peek-token (t3-shell-unsubscribe t3-shell-sidebar--peek-token))
  (setq t3-shell-sidebar--peek-token nil)
  (t3-shell-sidebar--peek-release-owned)
  (unless (seq-some (lambda (b) (and (not (eq b (current-buffer)))
                                     (with-current-buffer b (derived-mode-p 't3-shell-sidebar-peek-mode))))
                    (buffer-list))
    (remove-hook 't3-shell-rows-changed-hook #'t3-shell-sidebar--refresh-peeks)))

(defun t3-shell-sidebar--peek-session ()
  (pcase-let ((`(,env . ,id) (or t3-shell-sidebar--peek (user-error "Nothing is peeked"))))
    (or (t3-shell-find-session env id) (user-error "The peeked thread is gone"))))

(defun t3-shell-sidebar--peek-request (session)
  "SESSION's pending runtime request and its transcript item, or nil.
The value is (REQUEST . ITEM)."
  (when-let* ((projection (t3-shell-session-projection session))
              (request (seq-find (lambda (r) (equal (alist-get 'status r) "pending"))
                                 (alist-get 'runtimeRequests projection))))
    (cons request
          (seq-find (lambda (item) (equal (alist-get 'requestId item) (alist-get 'id request)))
                    (mapcar (lambda (row) (alist-get 'item row)) (alist-get 'visibleTurnItems projection))))))

(defun t3-shell-sidebar--peek-decisions (pending)
  "Offered approval decisions for PENDING, never a broader fallback."
  (when (and pending (not (alist-get 'questions (cdr pending)))
             (not (member (alist-get 'kind (car pending)) '("user_input" "auth_refresh" "dynamic_tool_call")))
             (member (t3-shell-get (car pending) 'responseCapability 'type) '(nil "live")))
    (t3-shell-ui--approval-options (cdr pending))))

(defun t3-shell-sidebar--peek-key (command)
  "COMMAND's key in the peek, for the footer."
  (substitute-command-keys (format "\\<t3-shell-sidebar-peek-mode-map>\\[%s]" command)))

(defun t3-shell-sidebar--peek-lines (env row session)
  "The peek of ROW on ENV, whose open SESSION supplies the pending request."
  (let* ((label (t3-shell-sidebar-status-label row))
         (pending (and session (t3-shell-sidebar--peek-request session)))
         (item (cdr pending))
         (assistant (and session
                         (seq-find (lambda (item) (and (equal (alist-get 'type item) "assistant_message")
                                                       (t3-shell-string (alist-get 'text item))))
                                   (reverse (mapcar (lambda (r) (alist-get 'item r))
                                                    (alist-get 'visibleTurnItems (t3-shell-session-projection session)))))))
         ;; Stock rows often omit latestVisibleMessage; the open transcript has the last reply.
         (message (let ((text (or (alist-get 'text assistant)
                                  (t3-shell-string (alist-get 'text (alist-get 'latestVisibleMessage row))))))
                    (and text (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " text)))))
         (keys nil)
         (lines (list (concat (propertize (t3-shell-sidebar--title row) 'face 'bold)
                              (if label (concat "  " (propertize label 'face (t3-shell-sidebar--label-face label))) ""))
                      (propertize (t3-shell-sidebar--project-line env row) 'face 't3-shell-sidebar-detail)
                      "")))
    (when (and pending (t3-shell-ui--answers-for-another-p session))
      (setq lines (append lines (list (concat "Responds in: " (t3-shell-request-owner-label env row)) ""))))
    (when-let* ((children (t3-shell-child-inputs env (alist-get 'id row))))
      (setq lines (append lines (mapcar #'t3-shell-child-attention-label children)
                          (list (substitute-command-keys
                                 "\\<t3-shell-sidebar-mode-map>\\[t3-shell-actions] in the sidebar → Open waiting child")
                                ""))))
    (cond
     ((and pending (or (alist-get 'questions item)
                       (equal (alist-get 'kind (car pending)) "user_input")))
      (if-let* ((questions (append (alist-get 'questions item) nil)))
          (dolist (question questions)
            (setq lines (append lines (list (concat (propertize (or (alist-get 'header question) "") 'face 'bold) "  "
                                                    (or (alist-get 'question question) "")))
                                (cl-loop for option in (append (alist-get 'options question) nil) for n from 1
                                         collect (format "  %d. %s" n (alist-get 'label option)))
                                (list ""))))
        (setq lines (append lines (list (propertize "Waiting for your answer…" 'face 't3-shell-dim) ""))))
      (let ((questions (append (alist-get 'questions item) nil)))
        (setq keys (if (and (= 1 (length questions)) (seq-first (alist-get 'options (car questions)))
                            (not (t3-shell-truthy (alist-get 'multiSelect (car questions))))
                            (not (equal "not_resumable" (t3-shell-get (car pending) 'responseCapability 'type))))
                       (format "1-9 answer  %s reply" (t3-shell-sidebar--peek-key 't3-shell-sidebar-peek-reply))
                     (format "Inspect the form in its thread  %s reply" (t3-shell-sidebar--peek-key 't3-shell-sidebar-peek-reply))))))
     (pending
      (let ((t3-shell-ui--checkout (and session (t3-shell-ui--session-checkout session))))
        (setq lines (append lines (list (concat (propertize (t3-shell-ui-request-what item) 'face 'bold) " "
                                                (t3-shell-ui-request-text item)))
                            (t3-shell-ui-request-notes item) (list "")))
        (let ((options (t3-shell-sidebar--peek-decisions pending)))
          ;; ! in the peek has always meant *this session*.  Never silently
          ;; substitute a persistent acceptAlways; open the card to choose it.
          (setq keys (mapconcat #'identity
                                (append (cl-loop for (decision . command)
                                                 in '(("accept" . t3-shell-sidebar-peek-allow)
                                                      ("acceptForSession" . t3-shell-sidebar-peek-allow-always)
                                                      ("decline" . t3-shell-sidebar-peek-reject))
                                                 for label = (cdr (assoc decision options))
                                                 when label collect (format "%s %s" (t3-shell-sidebar--peek-key command) label))
                                        (list (format "%s reply" (t3-shell-sidebar--peek-key 't3-shell-sidebar-peek-reply))))
                                "  ")))))
     ((and (null session) (t3-shell-sidebar-needs-you-p row))
      (setq lines (append lines (list (propertize "Loading the request…" 'face 't3-shell-dim) "")))))
    (when message (setq lines (append lines (list (propertize "Last message" 'face 't3-shell-dim) message ""))))
    (append lines (list (propertize (format "%s  %s open  %s close"
                                            (or keys (format "%s reply" (t3-shell-sidebar--peek-key 't3-shell-sidebar-peek-reply)))
                                            (t3-shell-sidebar--peek-key 't3-shell-sidebar-peek-open)
                                            (t3-shell-sidebar--peek-key 't3-shell-sidebar-peek-quit))
                                    'face 't3-shell-dim)))))

(defun t3-shell-sidebar-peek-refresh ()
  "Redraw the peek buffer, leaving its window where it is read."
  (interactive nil t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (when t3-shell-sidebar--peek
    (pcase-let* ((`(,env . ,id) t3-shell-sidebar--peek)
                 (row (t3-shell-row env id))
                 (session (t3-shell-find-session env id))
                 (inhibit-read-only t))
      (t3-shell-rendered session)
      (t3-shell-redraw #'ignore
        (erase-buffer)
        (if (null row) (insert "This thread is gone.\n")
          (insert (mapconcat #'identity
                             (t3-shell-sidebar--peek-lines env row (and session (t3-shell-session-opened session) session))
                             "\n")
                  "\n"))))))

(defun t3-shell-sidebar--refresh-peeks ()
  (when-let* ((buffer (get-buffer t3-shell-sidebar--peek-buffer-name)))
    (with-current-buffer buffer (t3-shell-sidebar-peek-refresh))))

(defun t3-shell-sidebar-peek ()
  "Peek at the thread at point below the sidebar: what it asks and last said.
The peek answers approvals and questions and sends replies without showing the
thread, so it is not marked read.  Point stays in the sidebar."
  (interactive nil t3-shell-sidebar-mode)
  (t3-shell-sidebar--check)
  (pcase-let* ((`(,env . ,row) (t3-shell-sidebar--entry))
               (id (alist-get 'id row))
               (peek (get-buffer-create t3-shell-sidebar--peek-buffer-name))
               (prev-owned (buffer-local-value 't3-shell-sidebar--peek-owned peek))
               (existing (t3-shell-find-session env id))
               ;; Opening subscribes the thread's detail; the buffer stays undisplayed, so no visit is sent.
               (shell-buf (t3-shell-open-thread env id)))
    (with-current-buffer peek
      (unless (derived-mode-p 't3-shell-sidebar-peek-mode) (t3-shell-sidebar-peek-mode))
      (setq t3-shell-sidebar--peek-owned nil)
      (t3-shell-sidebar--peek-unsubscribe)
      (unless (eq prev-owned shell-buf) (t3-shell-sidebar--peek-release prev-owned))
      (setq t3-shell-sidebar--peek-owned
            (cond ((eq prev-owned shell-buf) prev-owned)
                  ((null existing) shell-buf)))
      (setq t3-shell-sidebar--peek (cons env id))
      (when-let* ((session (t3-shell-find-session env id)))
        (setq t3-shell-sidebar--peek-token
              (t3-shell-subscribe-to
               :session session
               :on-event (lambda (event)
                           (when (buffer-live-p peek)
                             (with-current-buffer peek
                               (pcase (plist-get event :event)
                                 ;; A "projection" follows each item's update.
                                 ((or "agent-message-chunk" "tool-call-update"))
                                 ("projection"
                                  (t3-shell-schedule-render session #'t3-shell-sidebar-peek-refresh))
                                 (_ (t3-shell-sidebar-peek-refresh)))))))))
      (let ((inhibit-read-only t)) (erase-buffer)) ; start at the top, whatever was peeked before
      (t3-shell-sidebar-peek-refresh))
    (add-hook 't3-shell-rows-changed-hook #'t3-shell-sidebar--refresh-peeks)
    (display-buffer-in-side-window peek `((side . ,t3-shell-sidebar-side) (slot . 1)
                                          (window-height . 0.4) (preserve-size . (nil . t))))
    peek))

(defun t3-shell-sidebar-peek-quit ()
  "Close the peek."
  (interactive nil t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (let* ((buffer (current-buffer))
         (window (get-buffer-window buffer)))
    ;; Quit the peek's own window: the peek is usually driven from the sidebar's.
    (when window (quit-window nil window))
    (kill-buffer buffer)))

(defun t3-shell-sidebar-peek-open ()
  "Open the peeked thread in the main window and close the peek."
  (interactive nil t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (pcase-let ((`(,env . ,id) (or t3-shell-sidebar--peek (user-error "Nothing is peeked"))))
    (setq t3-shell-sidebar--peek-owned nil)
    (t3-shell-sidebar-peek-quit)
    (t3-shell-sidebar--open-entry (cons env (or (t3-shell-row env id) `((id . ,id)))))))

(defun t3-shell-sidebar--not-sent (failure text)
  "Report FAILURE to send TEXT, which goes to the kill ring to try again."
  (kill-new text)
  (message "T3: %s. Your text is on the kill ring" (string-remove-suffix "." failure)))

(defun t3-shell-sidebar--peek-call (method params)
  (let ((session (t3-shell-sidebar--peek-session)))
    (t3-shell-thread-call (t3-shell-session-check-server session) (t3-shell-session-thread-id session) method params
                          (lambda (_r failure)
                            (cond ((not failure) (message "T3: sent"))
                                  ((alist-get 'text params)
                                   (t3-shell-sidebar--not-sent failure (alist-get 'text params)))
                                  (t (message "T3: %s" failure)))))))

(defun t3-shell-sidebar--peek-respond (decision)
  (let ((pending (t3-shell-sidebar--peek-request (t3-shell-sidebar--peek-session))))
    (unless (assoc decision (t3-shell-sidebar--peek-decisions pending))
      (user-error "This request does not offer that decision; RET opens its thread"))
    (t3-shell-sidebar--peek-call "respond" `((requestId . ,(alist-get 'id (car pending))) (decision . ,decision)))))

(defun t3-shell-sidebar-peek-allow ()
  "Allow the peeked thread's pending tool request."
  (interactive nil t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (t3-shell-sidebar--peek-respond "accept"))

(defun t3-shell-sidebar-peek-allow-always ()
  "Always allow the peeked thread's pending tool request for this session."
  (interactive nil t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (t3-shell-sidebar--peek-respond "acceptForSession"))

(defun t3-shell-sidebar-peek-reject ()
  "Reject the peeked thread's pending tool request."
  (interactive nil t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (t3-shell-sidebar--peek-respond "decline"))

(defun t3-shell-sidebar-peek-answer (n)
  "Answer the peeked thread's single-choice question with option N."
  (interactive
   (progn
     (t3-shell-sidebar--check-peek)
     (let* ((session (t3-shell-sidebar--peek-session))
            (pending (t3-shell-sidebar--peek-request session))
            (number (read-number "Option: ")))
       (unless (and (eq session (t3-shell-sidebar--peek-session)) (equal pending (t3-shell-sidebar--peek-request session)))
         (user-error "The question changed.  Choose again"))
       (list number)))
   t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (let* ((pending (t3-shell-sidebar--peek-request (t3-shell-sidebar--peek-session)))
         (questions (append (alist-get 'questions (cdr pending)) nil))
         (question (car questions))
         (option (and question (nth (1- n) (append (alist-get 'options question) nil)))))
    (unless (and question (not (equal "not_resumable" (t3-shell-get (car pending) 'responseCapability 'type))))
      (user-error "No answerable question here"))
    (when (or (cdr questions) (t3-shell-truthy (alist-get 'multiSelect question)))
      (user-error "Answer this form in the thread: RET opens it"))
    (unless option (user-error "No option %d" n))
    (t3-shell-sidebar--peek-call "answer-questions"
                                 `((requestId . ,(alist-get 'id (car pending)))
                                   (answers . ((,(intern (alist-get 'id question))
                                                . ,(or (alist-get 'value option) (alist-get 'label option)))))))))

(defun t3-shell-sidebar-peek-answer-key ()
  "Answer the peeked thread's single-choice question with the option typed.
Bind it to the digits 1 to 9: the digit is the option's number."
  (interactive nil t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (unless (and (characterp last-command-event) (<= ?1 last-command-event ?9))
    (user-error "Type the option's number"))
  (t3-shell-sidebar-peek-answer (- last-command-event ?0)))

(defun t3-shell-sidebar-peek-reply ()
  "Send a prompt to the peeked thread.
While it works or waits, the prompt steers it."
  (interactive nil t3-shell-sidebar-peek-mode)
  (t3-shell-sidebar--check-peek)
  (let* ((session (t3-shell-sidebar--peek-session))
         (text (string-trim (read-string "Reply: "))))
    (when (string-empty-p text) (user-error "Nothing to send"))
    (condition-case err
        (progn
          (unless (eq session (t3-shell-sidebar--peek-session)) (user-error "The preview changed"))
          (t3-shell-workspace-check-folder session)
          (t3-shell-sidebar--peek-call
           "send" `((text . ,text)
                    ,@(and (memq (car (t3-shell-row-status (t3-shell-session-row session))) '(working blocked))
                           '((mode . "steer"))))))
      (user-error (t3-shell-sidebar--not-sent (error-message-string err) text)))))

;;;; Jumps

(defcustom t3-shell-sidebar-jump-keys '(?1 ?2 ?3 ?4 ?5 ?6 ?7 ?8 ?9 ?a ?s ?d ?f ?g ?h ?j ?k ?l)
  "Keys `t3-shell-sidebar-jump-by-key' draws on the rows, top row first.
More rows than keys get two-key labels, so N keys reach N*N rows."
  :type '(repeat character))

(defcustom t3-shell-sidebar-jump-dim-others t
  "Whether `t3-shell-sidebar-jump-by-key' dims what you cannot choose.
That is the frame's other windows and any row without a key.  Rows with a key
keep their colours, since you choose one by reading it."
  :type 'boolean)

(defface t3-shell-sidebar-jump-key '((t :inherit (bold error default)))
  "Face for the key drawn over a row's status while a jump reads it.
`default' comes last, to give back the ordinary background.")
(defface t3-shell-sidebar-jump-dimmed '((t :inherit shadow))
  "Face for what `t3-shell-sidebar-jump-by-key' dims.")

(defun t3-shell-sidebar--display-places ()
  "Every entry this buffer lists, in the order it draws them, with its heading.
Each is (ENTRY SECTION . GROUP-ID).  Threads in folded sections and groups are
included."
  (mapcan (lambda (group)
            (let ((items (t3-shell-sidebar--visible-items
                          (t3-shell-sidebar--nest (nth 2 group))
                          (and (eq (car group) 'settled) t3-shell-sidebar--settled-limit))))
              (mapcan (lambda (block)
                        (mapcar (lambda (item) (cons (t3-shell-sidebar--stamp (car item))
                                                     (cons (car group) (alist-get 'id (car block)))))
                                (cdr block)))
                      (t3-shell-sidebar--blocks items (car group)))))
          (t3-shell-sidebar--groups (t3-shell-sidebar--entries))))

(defun t3-shell-sidebar--place-folded-p (place)
  "Whether PLACE of `t3-shell-sidebar--display-places' is folded away."
  (pcase-let ((`(,_ ,section . ,group) place))
    (or (t3-shell-sidebar--folded-p section) (t3-shell-sidebar--group-closed-p (cons section group)))))

(defun t3-shell-sidebar--display-order (&optional all hide)
  "Every listed entry in the order the sidebar draws them.
Folded sections are included.  With ALL, so are the threads a filter or scope
hides.  HIDE is a predicate on `t3-shell-sidebar--display-places' to leave out."
  (let ((buffer (or (and (derived-mode-p 't3-shell-sidebar-mode) (current-buffer))
                    (get-buffer t3-shell-sidebar--buffer-name))))
    (with-current-buffer (or buffer (current-buffer))
      (let ((t3-shell-sidebar--view (if buffer t3-shell-sidebar--view 'sections))
            (t3-shell-sidebar--filter (and (not all) t3-shell-sidebar--filter))
            (t3-shell-sidebar--scope (and (not all) t3-shell-sidebar--scope))
            (t3-shell-sidebar--older (and (not all) t3-shell-sidebar--older)))
        (mapcar #'car (if hide (seq-remove hide (t3-shell-sidebar--display-places))
                        (t3-shell-sidebar--display-places)))))))

;;;###autoload
(defun t3-shell-sidebar-jump-to-index (index &optional other-window)
  "Show the thread at INDEX (from 1) in the sidebar's order.
With OTHER-WINDOW, show it in another window. Works with the sidebar hidden:
folded sections still count their threads.
Interactively, a numeric prefix argument is INDEX; otherwise read it.  With
a plain prefix argument (\\[universal-argument]), read INDEX and show the
thread in another window."
  (interactive (let ((arg current-prefix-arg))
                 (if (or (integerp arg) (eq arg '-))
                     (list (prefix-numeric-value arg) nil)
                   (list (read-number "Jump to thread #: ") (consp arg)))))
  (let ((entry (nth (1- index) (t3-shell-sidebar--display-order))))
    (unless (and entry (> index 0)) (user-error "No thread #%d" index))
    (t3-shell-sidebar--open-entry entry other-window)))

(defun t3-shell-sidebar--row-starts ()
  "Positions where the rows drawn in this buffer start, top first."
  (let ((pos (point-min)) starts)
    (while (setq pos (next-single-property-change pos 't3-shell-sidebar-row))
      (when (t3-shell-sidebar--row-start-p pos) (push pos starts)))
    (when (t3-shell-sidebar--row-start-p (point-min)) (push (point-min) starts))
    (sort starts #'<)))

;; Drawn as agent-shell-vertico's sidebar draws its own: a key takes the cell of the status
;; glyph, so the keys stand in one column whatever comes before the glyph.

(defun t3-shell-sidebar--jump-labels (starts)
  "(KEYS . START) for the rows at STARTS, in order.
KEYS is one key when every row can have its own, else two.  Rows past
those get none."
  (let* ((keys t3-shell-sidebar-jump-keys) (n (length keys)))
    (if (<= (length starts) n)
        (cl-mapcar (lambda (key start) (cons (string key) start)) keys starts)
      (cl-loop for start in starts for i below (* n n)
               collect (cons (string (nth (/ i n) keys) (nth (% i n) keys)) start)))))

(defun t3-shell-sidebar--draw-jump-label (label)
  "Draw LABEL, a (KEYS . START), and return its overlay.
Two keys move the rest of the line one cell to the right."
  (pcase-let* ((`(,keys . ,start) label)
               (glyph (text-property-any start (point-max) 't3-shell-sidebar-glyph t))
               (overlay (make-overlay glyph (1+ glyph))))
    (overlay-put overlay 't3-shell-sidebar-jump-key keys)
    (overlay-put overlay 'display keys)
    (overlay-put overlay 'face 't3-shell-sidebar-jump-key)
    ;; Above any dimming.
    (overlay-put overlay 'priority 100)
    overlay))

(defun t3-shell-sidebar--jump-dim (window starts labels)
  "Dim WINDOW's frame but for it, and the rows at STARTS that LABELS lack.
Return the overlays.  WINDOW is nil when no window shows the sidebar."
  (when t3-shell-sidebar-jump-dim-others
    (let ((dim (lambda (start end)
                 (let ((overlay (make-overlay start end nil nil t)))
                   (overlay-put overlay 'face 't3-shell-sidebar-jump-dimmed)
                   overlay))))
      (append
       (mapcar (lambda (other)
                 ;; All of the buffer: showing the sidebar may yet scroll this window.
                 (let ((overlay (with-current-buffer (window-buffer other)
                                  (funcall dim (point-min) (point-max)))))
                   ;; A buffer shown twice is dimmed in this window only.
                   (overlay-put overlay 'window other)
                   overlay))
               (and window (remq window (window-list (window-frame window) 'nomini))))
       (mapcar (lambda (start)
                 (funcall dim start (next-single-property-change start 't3-shell-sidebar-row nil (point-max))))
               (seq-remove (lambda (start) (rassq start labels)) starts))))))

(defun t3-shell-sidebar--read-jump (window)
  "Draw a key on each row of this sidebar, shown in WINDOW, and read one.
Return the row's entry."
  (let (overlays)
    (unwind-protect
        (let* ((t3-shell-sidebar--held (current-buffer))
               (starts (t3-shell-sidebar--row-starts))
               (labels (or (t3-shell-sidebar--jump-labels starts) (user-error "No threads")))
               (prompt "Jump to thread (key): "))
          (setq overlays (t3-shell-sidebar--jump-dim window starts labels))
          (dolist (label labels) (push (t3-shell-sidebar--draw-jump-label label) overlays))
          (let* ((first (read-key prompt))
                 (keys (and (characterp first) (string first))))
            (when (and keys (seq-some (lambda (label) (and (> (length (car label)) 1)
                                                           (string-prefix-p keys (car label))))
                                      labels))
              (dolist (overlay overlays)
                (when-let* ((label (overlay-get overlay 't3-shell-sidebar-jump-key)))
                  (if (string-prefix-p keys label)
                      (overlay-put overlay 'display (concat " " (substring label 1)))
                    ;; No longer an answer, so the row gets its status back.
                    (overlay-put overlay 'display nil)
                    (overlay-put overlay 'face nil))))
              (let ((second (read-key (concat prompt keys))))
                (setq keys (and (characterp second) (string first second)))))
            (get-text-property (or (cdr (assoc keys labels)) (user-error "No thread on that key"))
                               't3-shell-sidebar-row)))
      (mapc #'delete-overlay overlays)
      (when t3-shell-sidebar--stale (t3-shell-sidebar-render)))))

;;;###autoload
(defun t3-shell-sidebar-jump-by-key (&optional other-window)
  "Show a thread by the key drawn on its row, `ace-window' style.
With a prefix argument, show it in another window.  When there are more
rows than `t3-shell-sidebar-jump-keys', every row gets two keys instead,
avy style: the first key narrows the labels to the rows it starts.

You stay in your window while the key is read, and the rest of the frame is
dimmed (see `t3-shell-sidebar-jump-dim-others').  A hidden sidebar is shown
for the read and goes again after it."
  (interactive "P")
  (let* ((here (and (derived-mode-p 't3-shell-sidebar-mode) (current-buffer)))
         (open (get-buffer-window (or here t3-shell-sidebar--buffer-name)))
         (entry (if (or here open)
                    (with-current-buffer (or here (window-buffer open))
                      (when (and (not here) t3-shell-sidebar--stale) (t3-shell-sidebar-render))
                      (t3-shell-sidebar--read-jump open))
                  ;; The side window may already belong to another buffer.
                  (save-window-excursion
                    (let ((window (t3-shell-sidebar--show t)))
                      (with-current-buffer (window-buffer window)
                        (t3-shell-sidebar--read-jump window)))))))
    (t3-shell-sidebar--open-entry entry (and other-window t))))

;;;; Dispatch

(defun t3-shell-sidebar--dispatch-here (&optional preset)
  "Project of this row or shell, or nil.  PRESET allows a new choice."
  (if (derived-mode-p 't3-shell-sidebar-mode)
      (when-let* ((entry (t3-shell-sidebar--entry-at-point)))
        (t3-shell-sidebar--check-server entry)
        (cons (car entry) (alist-get 'projectId (cdr entry))))
    (when-let* ((session (t3-shell--project-session preset))
                (project (t3-shell-session-project-id session)))
      (cons (t3-shell-session-env session) project))))

(defun t3-shell-sidebar--dispatch-project (&optional choose)
  "(ENV . PROJECT-ID) for a dispatched prompt.
That is the sidebar row's or the shell's, else one of the scope's checkouts,
else one read.  With CHOOSE, read it, offering the row's or shell's first."
  (let ((here (t3-shell-sidebar--dispatch-here choose)))
    (cond ((and here (not choose)) here)
          ((and (not choose) (derived-mode-p 't3-shell-sidebar-mode) t3-shell-sidebar--scope)
           (t3-shell-sidebar--read-checkout))
          (t (t3-shell-read-checkout "Dispatch to: " (t3-shell-checkouts) here)))))

;;;###autoload
(defun t3-shell-sidebar-dispatch (prompt &optional choose target server-id)
  "Start a new thread with PROMPT in the project of the row or shell here.
No shell is opened for it. The thread runs hidden and shows up in the sidebar;
RET there opens it.  Elsewhere, or with a prefix argument (CHOOSE), read the
server and project; the row's or shell's are the defaults.
TARGET is an (ENV . PROJECT-ID) already chosen, on the server with SERVER-ID."
  ;; The project is settled first: rows move while the prompt is typed.
  (interactive (let* ((target (t3-shell-sidebar--dispatch-project current-prefix-arg))
                      (id (t3-shell-env-id (car target))))
                 (list (read-string (format "Dispatch to %s: "
                                            (t3-shell-project-name (car target) (cdr target))))
                       nil target id)))
  (when (string-blank-p prompt) (user-error "Type a prompt first"))
  (pcase-let ((`(,env . ,project) (or target (t3-shell-sidebar--dispatch-project choose))))
    (if (and server-id (or (not (t3-shell-env-ready-p env)) (not (equal server-id (t3-shell-env-id env)))))
        (t3-shell-sidebar--not-sent "The selected server changed" prompt)
      (t3-shell-request env "launch" `((projectId . ,project) (text . ,(string-trim prompt)))
                        (lambda (_result failure)
                          (if failure (t3-shell-sidebar--not-sent failure prompt)
                            (message "T3: dispatched to a new thread in %s" (t3-shell-project-name env project))))))))

;;;; Mode-line count

(defun t3-shell-sidebar-need-you-count ()
  "How many listed threads on every connected server wait for you."
  (let ((t3-shell-sidebar--scope nil) (t3-shell-sidebar--filter nil) (t3-shell-sidebar--older nil))
    (seq-count #'t3-shell-sidebar--counts-p (t3-shell-sidebar--entries))))

(defun t3-shell-sidebar--workflow-envs ()
  "The connected servers where workflow runs wait for you."
  (seq-filter (lambda (env) (> (t3-shell-workflow-needs env) 0)) (t3-shell-connected-environments)))

(defvar t3-shell-sidebar--mode-line-cache nil
  "Cached (ROWS-VERSION . STRING) for `t3-shell-sidebar--mode-line-text'.")

(defun t3-shell-sidebar--mode-line-text ()
  (if (and t3-shell-sidebar--mode-line-cache
           (eql (car t3-shell-sidebar--mode-line-cache) t3-shell--rows-version))
      (cdr t3-shell-sidebar--mode-line-cache)
    (let* ((count (+ (t3-shell-sidebar-need-you-count)
                     (apply #'+ (mapcar #'t3-shell-workflow-needs (t3-shell-sidebar--workflow-envs)))))
           (offline (t3-shell-sidebar--offline-count
                     (let ((t3-shell-sidebar--scope nil)) (t3-shell-sidebar--offline-urls))))
           (text (if (and (zerop count) (zerop offline)) ""
                   (propertize (concat " T3:" (if (> count 0) (format " %d need you" count) "")
                                       (if (and (> count 0) (> offline 0)) " ·" "")
                                       (if (> offline 0) (format " %d offline" offline) ""))
                               'face 'warning
                               'help-echo "mouse-1: jump to the first thread or workflow run that needs you"
                               'mouse-face 'mode-line-highlight
                               'local-map (let ((map (make-sparse-keymap)))
                                            (define-key map [mode-line mouse-1] #'t3-shell-sidebar-jump-to-attention)
                                            map)))))
      (setq t3-shell-sidebar--mode-line-cache (cons t3-shell--rows-version text))
      text)))

(defconst t3-shell-sidebar--mode-line-format '(:eval (t3-shell-sidebar--mode-line-text))
  "The entry `t3-shell-sidebar-mode-line-mode' adds to `global-mode-string'.")

(defun t3-shell-sidebar--update-mode-line (&rest _)
  (setq t3-shell-sidebar--mode-line-cache nil)
  (force-mode-line-update t))

;;;###autoload
(define-minor-mode t3-shell-sidebar-mode-line-mode
  "Show in every mode line how many T3 threads and workflow runs need you.
This works whether or not the sidebar is open."
  :global t
  (if t3-shell-sidebar-mode-line-mode
      (progn (unless global-mode-string (setq global-mode-string '("")))
             (add-to-list 'global-mode-string 't3-shell-sidebar--mode-line-format t)
             (add-hook 't3-shell-rows-changed-hook #'t3-shell-sidebar--update-mode-line)
             (add-hook 't3-shell-client-state-functions #'t3-shell-sidebar--update-mode-line))
    (setq global-mode-string (delete 't3-shell-sidebar--mode-line-format global-mode-string))
    (remove-hook 't3-shell-rows-changed-hook #'t3-shell-sidebar--update-mode-line)
    (remove-hook 't3-shell-client-state-functions #'t3-shell-sidebar--update-mode-line))
  (force-mode-line-update t))

;;;###autoload
(defun t3-shell-sidebar-jump-to-attention (&optional other-window)
  "Show the thread that most needs you.
Threads waiting on an answer come first, then the workflow runs of a server
where some wait, then threads with a finished turn you have not read (outside
Snoozed and Settled), each in the sidebar's order, whatever its filter hides.
From one of them, go to the next, so repeating the command visits them all.
With a prefix argument (OTHER-WINDOW), show it in another window."
  (interactive "P")
  (let* ((order (t3-shell-sidebar--display-order t))
         (unread (lambda (e) (and (not (t3-shell-sidebar--quiet-p (cdr e)))
                                  (t3-shell-truthy (alist-get 'unread (cdr e))))))
         (candidates (append (seq-filter (lambda (e) (t3-shell-sidebar-needs-you-p (cdr e))) order)
                             (mapcar (lambda (env) (cons env 'workflows)) (t3-shell-sidebar--workflow-envs))
                             (seq-filter (lambda (e) (and (not (t3-shell-sidebar-needs-you-p (cdr e)))
                                                          (funcall unread e)))
                                         order)))
         (here (with-current-buffer (window-buffer (selected-window))
                 (if (derived-mode-p 't3-shell-workflows-mode 't3-shell-workflow-run-mode)
                     (cons (t3-shell-context-environment) 'workflows)
                   (when-let* ((session (ignore-errors (t3-shell-current-session))))
                     (cons (t3-shell-session-env session) (t3-shell-session-thread-id session))))))
         (position (and here (seq-position candidates here
                                           (lambda (e here)
                                             (and (eq (car e) (car here))
                                                  (equal (if (consp (cdr e)) (alist-get 'id (cdr e)) (cdr e)) (cdr here)))))))
         (target (if position (or (nth (1+ position) candidates) (and (> position 0) (car candidates)))
                   (car candidates))))
    (cond ((eq 'workflows (cdr target))
           (let ((display-buffer-overriding-action (if other-window '(nil (inhibit-same-window . t)) display-buffer-overriding-action)))
             (t3-shell-workflows (car target))))
          (target (t3-shell-sidebar--open-entry target (and other-window t)))
          (candidates (user-error "No other thread needs you"))
          (t (user-error "No thread needs you")))))

(provide 't3-shell-sidebar)
;;; t3-shell-sidebar.el ends here
