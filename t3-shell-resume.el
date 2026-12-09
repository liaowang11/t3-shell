;;; t3-shell-resume.el --- Annotated thread picker for `t3-shell' -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; The reader behind the `t3-shell' picker (`t3-shell-session-strategy'
;; `prompt', or C-u C-u t3-shell): the picker's actions first, then the
;; project's threads, newest first, then a "Show archived threads…" entry.
;; Each thread is annotated, as agent-shell-vertico-resume annotates
;; agent-shell's session picker:
;;
;;   Live/Resumable · provider · model · first message · archived · age
;;
;; Live means a T3 Shell buffer already shows the thread.  Provider and model
;; come from the thread's T3 row.  The first message is the thread's first
;; prompt: from the open shell when its history is loaded from the start,
;; otherwise from T3's transcript of the thread, fetched once per thread and
;; kept (a thread's first prompt does not change).  Choosing the archive entry
;; reads T3's archived threads for the project and offers them too; they never
;; enter the shared row cache.
;;
;; Candidates carry an invisible key, so equal titles stay apart.  Under
;; Consult, l/r/a narrow to live, resumable and archived threads.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'json)
(require 't3-shell)

(declare-function consult--read "consult")
(defvar consult--narrow)

(defgroup t3-shell-resume nil
  "Annotations for the `t3-shell' thread picker."
  :group 't3-shell)

(defcustom t3-shell-resume-first-message-fetches 20
  "How many threads' first prompts one picker read may fetch from T3.
Each fetch reads the thread's transcript; 0 turns fetching off."
  :type 'natnum)

(defcustom t3-shell-resume-fetch-wait 1.5
  "Seconds the picker waits for first prompts before it opens.
Answers that arrive later are kept for the next read."
  :type 'number)

(defconst t3-shell-resume--key-char #x100000)
(defconst t3-shell-resume--title-width 50)
(defconst t3-shell-resume--message-width 50)

(defvar t3-shell-resume--first-messages (make-hash-table :test #'equal)
  "(URL . THREAD-ID) -> the thread's first prompt, or (empty . UPDATED-AT).")

(defvar t3-shell-resume--choices nil
  "Vector of the values the picker being read offers; a candidate's key indexes it.")

(defvar t3-shell-resume--env nil "The server the picker being read lists.")

(defconst t3-shell-resume--archive-entry :show-archived)

(defconst t3-shell-resume-narrow-keys '((?l . "Live") (?r . "Resumable") (?a . "Archived"))
  "Narrowing keys the picker offers under Consult.")

;;;; Rows

(defun t3-shell-resume--rows (env project-id)
  "ENV's threads in PROJECT-ID (all when nil) that are not archived, newest first."
  (let (rows)
    (maphash (lambda (_id row)
               (when (and (or (null project-id) (equal (alist-get 'projectId row) project-id))
                          (not (t3-shell-resume--archived-p row)))
                 (push row rows)))
             (t3-shell-rows env))
    (sort rows (lambda (a b) (string> (or (alist-get 'updatedAt a) "") (or (alist-get 'updatedAt b) ""))))))

(defun t3-shell-resume--archived-p (row)
  (or (equal (alist-get 'location row) "archive") (t3-shell-string (alist-get 'archivedAt row))))

(defun t3-shell-resume--archive (env project-id)
  "ENV's archived threads in PROJECT-ID, read from T3 now."
  (let ((result (t3-shell-request-sync env "threads" `(,@(and project-id `((projectId . ,project-id)))
                                                       (olderPages . 0))
                                       30)))
    (seq-filter #'t3-shell-resume--archived-p
                (append (if (and (consp result) (assq 'threads result)) (alist-get 'threads result) result) nil))))

;;;; First messages

(defun t3-shell-resume--one-line (text)
  (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " (or text ""))))

(defun t3-shell-resume--first-in-items (rows)
  "The text of the first user message among transcript ROWS."
  (seq-some (lambda (row)
              (let ((item (alist-get 'item row)))
                (and (equal (alist-get 'type item) "user_message")
                     (t3-shell-string (alist-get 'text item)))))
            rows))

(defun t3-shell-resume--parse-transcript (text)
  "The rows of `thread-transcript' TEXT (JSON Lines after a header line)."
  (delq nil (mapcar (lambda (line) (ignore-errors (json-parse-string line :object-type 'alist :null-object nil
                                                                        :false-object nil :array-type 'list)))
                    (cdr (split-string (or text "") "\n" t)))))

(defun t3-shell-resume--first-message (env row)
  "ROW's first prompt as one line, or nil when not known yet."
  (let* ((id (alist-get 'id row))
         (key (cons (t3-shell-env-url env) id))
         (cached (gethash key t3-shell-resume--first-messages)))
    (cond
     ((stringp cached) cached)
     ((equal cached (cons 'empty (alist-get 'updatedAt row))) nil)
     (t (remhash key t3-shell-resume--first-messages)
        (when-let* ((session (t3-shell-find-session env id))
                    (projection (t3-shell-session-projection session))
                    ((not (t3-shell-truthy (alist-get 'hasMoreHistory (t3-shell-session-history session)))))
                    (text (t3-shell-resume--first-in-items (alist-get 'visibleTurnItems projection))))
          (puthash key (t3-shell-resume--one-line text) t3-shell-resume--first-messages))))))

(defun t3-shell-resume--fetch-first-messages (env rows)
  "Fetch the first prompts ROWS lack, waiting at most `t3-shell-resume-fetch-wait'."
  (let* ((missing (seq-take (seq-remove (lambda (row) (or (t3-shell-resume--first-message env row)
                                                          (gethash (cons (t3-shell-env-url env) (alist-get 'id row))
                                                                   t3-shell-resume--first-messages)))
                                        rows)
                            t3-shell-resume-first-message-fetches))
         (pending (length missing))
         (deadline (+ (float-time) t3-shell-resume-fetch-wait)))
    (dolist (row missing)
      (let ((key (cons (t3-shell-env-url env) (alist-get 'id row)))
            (empty (cons 'empty (alist-get 'updatedAt row))))
        (t3-shell-thread-call env (alist-get 'id row) "thread-transcript" nil
                              (lambda (result failure)
                                (cl-decf pending)
                                (when (and (not failure) (stringp result))
                                  (let ((first (t3-shell-resume--first-in-items
                                                (t3-shell-resume--parse-transcript result))))
                                    (unless (stringp (gethash key t3-shell-resume--first-messages))
                                      (puthash key (if first (t3-shell-resume--one-line first) empty)
                                               t3-shell-resume--first-messages))))))))
    (while (and (> pending 0) (< (float-time) deadline))
      (accept-process-output nil 0.05))))

;;;; Candidates

(defun t3-shell-resume--candidate (label index)
  (concat label (propertize (char-to-string (+ t3-shell-resume--key-char index)) 'invisible t)))

(defun t3-shell-resume--value (candidate)
  "The action keyword or T3 row CANDIDATE stands for, or nil."
  (let ((key (and (stringp candidate) (> (length candidate) 0)
                  (- (aref candidate (1- (length candidate))) t3-shell-resume--key-char))))
    (and key (>= key 0) (< key (length t3-shell-resume--choices)) (aref t3-shell-resume--choices key))))

(defun t3-shell-resume--candidates (env project-id archived head)
  "Candidates for HEAD's actions, ENV's threads in PROJECT-ID, and ARCHIVED rows.
Without ARCHIVED, the last candidate offers the archive; ARCHIVED `none'
means the archive was read and is empty.  Sets the choice table."
  (let* ((rows (append (t3-shell-resume--rows env project-id) (and (listp archived) archived)))
         (values (append (mapcar #'cdr head) rows (unless archived (list t3-shell-resume--archive-entry))))
         (labels (append (mapcar (lambda (entry) (propertize (car entry) 'face 'bold)) head)
                         (mapcar (lambda (row)
                                   (truncate-string-to-width
                                    (t3-shell-resume--one-line (or (t3-shell-string (alist-get 'title row)) "Untitled"))
                                    t3-shell-resume--title-width nil nil "…"))
                                 rows)
                         (unless archived (list (propertize "Show archived threads…" 'face 'bold))))))
    (setq t3-shell-resume--choices (vconcat values)
          t3-shell-resume--env env)
    (cl-loop for label in labels for i from 0 collect (t3-shell-resume--candidate label i))))

(defun t3-shell-resume--live-p (env row)
  (when-let* ((session (t3-shell-find-session env (alist-get 'id row))))
    (t3-shell-session-live-p session)))

(defun t3-shell-resume--annotate (candidate)
  "The annotation for a thread CANDIDATE.
Live/Resumable · provider · model · first message · archived · age."
  (let ((row (t3-shell-resume--value candidate))
        (env t3-shell-resume--env))
    (if (not (and (consp row) env))
        ""
      (let* ((selection (alist-get 'modelSelection row))
             (first (t3-shell-resume--first-message env row))
             (fields (delq nil
                           (list (propertize (if (t3-shell-resume--live-p env row) "Live" "Resumable")
                                             'face (if (t3-shell-resume--live-p env row) 'success 't3-shell-dim))
                                 (t3-shell-string (or (alist-get 'providerInstanceId row) (alist-get 'instanceId selection)))
                                 (t3-shell-string (alist-get 'model selection))
                                 (and first (truncate-string-to-width first t3-shell-resume--message-width nil nil "…"))
                                 (and (t3-shell-resume--archived-p row) (propertize "archived" 'face 'warning))
                                 (t3-shell-age (or (alist-get 'latestUserMessageAt row) (alist-get 'updatedAt row)))))))
        (concat (propertize " " 'display `(space :align-to ,(+ 2 t3-shell-resume--title-width)))
                (mapconcat (lambda (field) (if (get-text-property 0 'face field) field (propertize field 'face 't3-shell-dim)))
                           fields (propertize " · " 'face 't3-shell-dim)))))))

(defun t3-shell-resume--narrow-p (key candidate)
  "Non-nil when CANDIDATE belongs to narrowing KEY; actions belong to no key."
  (if (null key) t
    (let ((row (t3-shell-resume--value candidate)))
      (and (consp row)
           (pcase key
             (?l (t3-shell-resume--live-p t3-shell-resume--env row))
             (?r (not (t3-shell-resume--live-p t3-shell-resume--env row)))
             (?a (and (t3-shell-resume--archived-p row) t)))))))

(defun t3-shell-resume--table (candidates)
  (lambda (string predicate action)
    (if (eq action 'metadata)
        '(metadata (category . t3-shell-resume)
                   (annotation-function . t3-shell-resume--annotate)
                   (display-sort-function . identity)
                   (cycle-sort-function . identity))
      (complete-with-action action candidates string predicate))))

(defun t3-shell-resume--read-candidate (prompt candidates)
  (let ((table (t3-shell-resume--table candidates)))
    (if (and (featurep 'consult) (fboundp 'consult--read))
        (consult--read table :prompt prompt :require-match t :sort nil :category 't3-shell-resume
                       :narrow (list :predicate (lambda (c) (t3-shell-resume--narrow-p consult--narrow c))
                                     :keys t3-shell-resume-narrow-keys))
      (completing-read prompt table nil t))))

;;;###autoload
(defun t3-shell-resume-read (env project-id head &optional prompt)
  "Read a choice for the `t3-shell' picker on ENV in PROJECT-ID.
HEAD is an alist of (LABEL . VALUE) actions offered first.  Returns the
chosen action's VALUE, or the chosen thread's T3 row (an archived row has
`location' \"archive\")."
  (let ((archived nil) (choice t3-shell-resume--archive-entry))
    (while (eq choice t3-shell-resume--archive-entry)
      (let ((candidates (t3-shell-resume--candidates env project-id archived head)))
        (t3-shell-resume--fetch-first-messages
         env (seq-filter #'consp (append t3-shell-resume--choices nil)))
        (setq choice (t3-shell-resume--value (t3-shell-resume--read-candidate (or prompt "T3 Shell: ") candidates)))
        (when (eq choice t3-shell-resume--archive-entry)
          (setq archived (or (t3-shell-resume--archive env project-id)
                             (progn (message "No archived threads") 'none))))))
    (or choice (user-error "Nothing chosen"))))

(provide 't3-shell-resume)
;;; t3-shell-resume.el ends here
