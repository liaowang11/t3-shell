;;; t3-shell-models.el --- One prompt to several models -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `t3-shell-send-to-models' sends the prompt of a draft to every model you
;; choose, as the web's composer does.  Each model gets its own thread in a new
;; worktree, so their changes do not meet.  When some threads did not start,
;; the prompt comes back and those models are the default of the next try.  A
;; thread that T3 did not confirm may have started; its model is no default.

;;; Code:

(require 'cl-lib)
(require 'crm)
(require 'seq)
(require 't3-shell-util)
(require 't3-shell-client)
(require 't3-shell-session)

(declare-function t3-shell--options "t3-shell")
(declare-function t3-shell--settings "t3-shell")
(declare-function t3-shell--json-selection "t3-shell")
(declare-function t3-shell--launch-params "t3-shell")
(declare-function t3-shell--completion-table "t3-shell")
(declare-function t3-shell-model= "t3-shell")
(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell-send-input "t3-shell")
(declare-function t3-shell-compose--require-composer "t3-shell-compose")
(declare-function t3-shell-compose-settle "t3-shell-compose")
(declare-function t3-shell-compose-check-keys "t3-shell-compose" (&optional verb))
(declare-function t3-shell-compose-check-length "t3-shell-compose")
(declare-function t3-shell-compose-same-draft "t3-shell-compose")
(declare-function t3-shell-sending-end "t3-shell-sending")
(declare-function t3-shell-lifecycle--worktree "t3-shell-lifecycle")
(declare-function t3-shell-viewport-compose-send "t3-shell-viewport")
(defvar t3-shell-compose--files)

(defvar t3-shell-models-chosen nil
  "While a prompt is sent to several models, (STRATEGY . MODELS).
STRATEGY is the new worktree of each.")

(defvar-local t3-shell-models--failed nil
  "The models whose threads did not start last time.")

(defvar-local t3-shell-models--unsure nil
  "The models whose threads T3 did not confirm last time.")

(defun t3-shell-models--strategy (session options)
  "A new worktree for SESSION's draft from the branch it would start on.
OPTIONS are the project's launch options."
  (let* ((chosen (plist-get (t3-shell-session-draft session) :workspace-strategy))
         (path (alist-get 'worktreePath chosen))
         (branch (alist-get 'branch chosen))
         (refs (append (alist-get 'refs options) nil))
         (base (cond (branch (seq-find (lambda (ref) (equal branch (alist-get 'name ref))) refs))
                     (path (seq-find (lambda (ref) (equal path (alist-get 'worktreePath ref))) refs))
                     (t (or (seq-find (lambda (ref) (t3-shell-truthy (alist-get 'current ref))) refs)
                            (seq-find (lambda (ref) (t3-shell-truthy (alist-get 'isDefault ref))) refs))))))
    (cond ((equal "worktree" (alist-get 'type chosen)) chosen)
          (base (t3-shell-lifecycle--worktree (alist-get 'name base) options))
          ((or branch path)
           (user-error "Each model works in its own worktree, and T3 lists no branch %s to start one from" (or branch (concat "in " path))))
          (t (user-error "Each model works in its own worktree, and this draft has no Git branch to start one from")))))

(defun t3-shell-models--choices (models current)
  "MODELS as (LABEL . MODEL), best first, without hidden ones but CURRENT.
A comma ends a label in `completing-read-multiple', so none has one."
  (let ((plain (lambda (text) (replace-regexp-in-string "[ \t]*,[ \t]*" " · " text))))
    (t3-shell-distinct-choices
     (mapcar (lambda (model) (cons (funcall plain (alist-get 'label model)) model))
             (seq-sort-by (lambda (model) (or (alist-get 'rank model) 0)) #'<
                          (seq-remove (lambda (model) (and (t3-shell-truthy (alist-get 'hidden model))
                                                           (not (t3-shell-model= model current))))
                                      (append models nil))))
     (lambda (model) (funcall plain (format "%s · %s" (alist-get 'instanceId model) (alist-get 'model model)))))))

(defun t3-shell-models--read (models current failed unsure base)
  "Read some of MODELS as (LABEL . MODEL); each starts from the branch BASE.
The default are the FAILED ones, or CURRENT.  After a try that left FAILED or
UNSURE ones, it is never CURRENT, which has the prompt or may have it."
  (let* ((choices (t3-shell-models--choices models current))
         (labels (lambda (wanted)
                   (cl-loop for (label . model) in choices
                            when (seq-some (lambda (other) (t3-shell-model= model other)) wanted) collect label)))
         (default (string-join (or (funcall labels failed) (unless (or failed unsure) (funcall labels (list current))))
                               ","))
         (chosen (completing-read-multiple
                  (format-prompt "Send to models, each in a new worktree from %s as committed (separate with commas)"
                                 (and (not (string-empty-p default)) default) base)
                  (t3-shell--completion-table
                   choices 't3-shell-model
                   (lambda (label) (when (t3-shell-truthy (alist-get 'favorite (cdr (assoc label choices)))) "  ★")))
                  nil t nil nil default)))
    (or (mapcar (lambda (label) (or (assoc label choices) (user-error "T3 lists no model %s; nothing was sent" label)))
                (delete-dups (seq-remove #'string-blank-p chosen)))
        (user-error "Nothing chosen"))))

;;;###autoload
(defun t3-shell-send-to-models ()
  "Send this draft's prompt to several models, each in a new worktree.
The worktrees start from the draft's branch, without its uncommitted changes.
T3 starts one thread per model, and the draft stays here.  When a thread does
not start, the prompt comes back and a message names its model."
  (interactive (t3-shell-compose--require-composer) t3-shell-mode t3-shell-viewport-compose-mode)
  (let* ((composer (current-buffer))
         (session (t3-shell-current-session))
         (shell (t3-shell-session-buffer session)))
    (when (t3-shell-session-thread-id session)
      (user-error "This thread has its model.  Start a new draft to ask several"))
    (when (plist-get (t3-shell-session-draft session) :side-parent)
      (user-error "A side chat has one model"))
    (when (and (string-blank-p (t3-shell-prompt-text)) (null t3-shell-compose--files))
      (user-error "Type a prompt first"))
    (t3-shell-compose-check-keys)
    (t3-shell-compose-check-length)
    (let* ((same (t3-shell-compose-same-draft session))
           (check (lambda () (unless (funcall same) (user-error "The draft changed meanwhile; nothing was sent")))))
      (with-current-buffer shell
        (t3-shell--options
         (lambda (options)
           (funcall check)
           (let* ((strategy (t3-shell-models--strategy session options))
                  (current (car (t3-shell--settings session)))
                  (models (mapcar (pcase-lambda (`(,label . ,model))
                                    ;; The draft's own model keeps its effort and other options.
                                    (cons label
                                          (if (t3-shell-model= model current) current
                                            `((instanceId . ,(alist-get 'instanceId model)) (model . ,(alist-get 'model model))))))
                                  (t3-shell-models--read (alist-get 'models options) current t3-shell-models--failed
                                                         t3-shell-models--unsure (alist-get 'baseRef strategy))))
                  (t3-shell-models-chosen (cons strategy models)))
             (funcall check)
             (with-current-buffer composer
               (if (derived-mode-p 't3-shell-viewport-compose-mode) (t3-shell-viewport-compose-send)
                 (t3-shell-send-input))))))))))

(defun t3-shell-models--report (started failures warnings)
  "Say that STARTED threads began, with FAILURES and WARNINGS.
Both are lists of (LABEL SELECTION TEXT UNSURE)."
  (let ((names (lambda (list) (mapconcat (pcase-lambda (`(,label ,_ ,text . ,_)) (format "%s (%s)" label text)) list ", ")))
        (refused (seq-remove #'cadddr failures)) (unsure (seq-filter #'cadddr failures)))
    (message "%s"
             (string-join
              (delq nil (list (and (> started 0) (format "Started %d thread%s" started (if (= started 1) "" "s")))
                              (and warnings (concat "Look at " (funcall names warnings)))
                              (and refused (concat "Not started, and the prompt is kept: " (funcall names refused)))
                              (and unsure (concat "The prompt is kept, but these may have started, so check the thread list first: "
                                                  (funcall names unsure)))))
              ".  "))))

(defun t3-shell-models-launch (session composition)
  "Start a thread with COMPOSITION for each of `t3-shell-models-chosen'.
SESSION is the draft that COMPOSITION left.  It gets the prompt back when a
thread did not start."
  (pcase-let* ((`(,strategy . ,models) t3-shell-models-chosen)
               (env (t3-shell-session-env session)) (buffer (t3-shell-session-buffer session))
               (params (cl-remove-if (lambda (cell) (memq (car cell) '(messageId modelSelection workspaceStrategy)))
                                     (t3-shell--launch-params session composition)))
               (waiting (length models)) (failures '()) (warnings '()))
    ;; The prompt arrives in other threads, not here.
    (t3-shell-sending-end composition t)
    (pcase-dolist (`(,label . ,selection) models)
      (t3-shell-request
       env "launch" `(,@params (modelSelection . ,(t3-shell--json-selection selection)) (workspaceStrategy . ,strategy))
       (lambda (result failure)
         (when failure
           (push (list label selection failure
                       (or t3-shell-unanswered (equal "uncertain" (t3-shell-env-last-error-code env))))
                 failures))
         (when-let* ((warning (t3-shell-string (alist-get 'warning result)))) (push (list label selection warning) warnings))
         (when (zerop (cl-decf waiting))
           (setq failures (nreverse failures))
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (setq t3-shell-models--failed (mapcar #'cadr (seq-remove #'cadddr failures))
                     t3-shell-models--unsure (mapcar #'cadr (seq-filter #'cadddr failures)))))
           (t3-shell-compose-settle buffer composition (caddar failures))
           (t3-shell-refresh-rows env)
           (t3-shell-models--report (- (length models) (length failures)) failures (nreverse warnings))))))))

(provide 't3-shell-models)
;;; t3-shell-models.el ends here
