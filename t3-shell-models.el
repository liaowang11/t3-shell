;;; t3-shell-models.el --- One prompt to several models -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `t3-shell-send-to-models' sends the prompt of a draft to every model you
;; choose, as the web's composer does.  Each model gets its own thread in a new
;; worktree, so their changes do not meet.  When some threads did not start,
;; the prompt comes back and those models are the default of the next try.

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
(declare-function t3-shell-sending-end "t3-shell-sending")
(declare-function t3-shell-lifecycle--worktree "t3-shell-lifecycle")
(declare-function t3-shell-viewport-compose-send "t3-shell-viewport")
(defvar t3-shell-compose--files)

(defvar t3-shell-models-chosen nil
  "While a prompt is sent to several models, (STRATEGY . MODELS).
STRATEGY is the new worktree of each.")

(defvar-local t3-shell-models--failed nil
  "The labels of the models whose threads did not start last time.")

(defun t3-shell-models--strategy (session options)
  "A new worktree for SESSION's draft from the branch it would start on.
OPTIONS are the project's launch options."
  (let* ((chosen (plist-get (t3-shell-session-draft session) :workspace-strategy))
         (refs (append (alist-get 'refs options) nil))
         (base (or (seq-find (lambda (ref) (t3-shell-truthy (alist-get 'current ref))) refs)
                   (seq-find (lambda (ref) (t3-shell-truthy (alist-get 'isDefault ref))) refs))))
    (cond ((equal "worktree" (alist-get 'type chosen)) chosen)
          (base (t3-shell-lifecycle--worktree (alist-get 'name base) options))
          (t (user-error "Each model works in its own worktree, and this draft has no Git branch to start one from")))))

(defun t3-shell-models--read (models current failed)
  "Read some of MODELS; the default is those labelled FAILED, or CURRENT."
  (let* ((models (seq-sort-by (lambda (model) (or (alist-get 'rank model) 0)) #'<
                              (seq-remove (lambda (model) (and (t3-shell-truthy (alist-get 'hidden model))
                                                               (not (t3-shell-model= model current))))
                                          (append models nil))))
         (choices (mapcar (lambda (model) (cons (alist-get 'label model) model)) models))
         (default (string-join (or (seq-filter (lambda (label) (assoc label choices)) failed)
                                   (delq nil (list (alist-get 'label (seq-find (lambda (model) (t3-shell-model= model current)) models)))))
                               ","))
         (labels (completing-read-multiple
                  (format-prompt "Send to models (separate with commas)" default)
                  (t3-shell--completion-table
                   choices 't3-shell-model
                   (lambda (label) (when (t3-shell-truthy (alist-get 'favorite (cdr (assoc label choices)))) "  ★")))
                  nil t nil nil default)))
    (or (delete-dups (delq nil (mapcar (lambda (label) (cdr (assoc label choices))) labels)))
        (user-error "Nothing chosen"))))

;;;###autoload
(defun t3-shell-send-to-models ()
  "Send this draft's prompt to several models, each in a new worktree.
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
    (with-current-buffer shell
      (t3-shell--options
       (lambda (options)
         (let* ((strategy (t3-shell-models--strategy session options))
                (current (car (t3-shell--settings session)))
                (models (mapcar (lambda (model)
                                  ;; The draft's own model keeps its effort and other options.
                                  (cons (alist-get 'label model)
                                        (if (t3-shell-model= model current) current
                                          `((instanceId . ,(alist-get 'instanceId model)) (model . ,(alist-get 'model model))))))
                                (t3-shell-models--read (alist-get 'models options) current t3-shell-models--failed)))
                (t3-shell-models-chosen (cons strategy models)))
           (unless (buffer-live-p composer) (user-error "This draft is closed"))
           (with-current-buffer composer
             (if (derived-mode-p 't3-shell-viewport-compose-mode) (t3-shell-viewport-compose-send)
               (t3-shell-send-input)))))))))

(defun t3-shell-models-launch (session composition)
  "Start a thread with COMPOSITION for each of `t3-shell-models-chosen'.
SESSION is the draft that COMPOSITION left.  It gets the prompt back when a
thread did not start."
  (pcase-let* ((`(,strategy . ,models) t3-shell-models-chosen)
               (env (t3-shell-session-env session)) (buffer (t3-shell-session-buffer session))
               (params (cl-remove-if (lambda (cell) (memq (car cell) '(messageId modelSelection workspaceStrategy)))
                                     (t3-shell--launch-params session composition)))
               (waiting (length models)) (failures '()))
    ;; The prompt arrives in other threads, not here.
    (t3-shell-sending-end composition t)
    (pcase-dolist (`(,label . ,selection) models)
      (t3-shell-request
       env "launch" `(,@params (modelSelection . ,(t3-shell--json-selection selection)) (workspaceStrategy . ,strategy))
       (lambda (_result failure)
         (when failure (push (cons label failure) failures))
         (when (zerop (cl-decf waiting))
           (setq failures (nreverse failures))
           (when (buffer-live-p buffer)
             (with-current-buffer buffer (setq t3-shell-models--failed (mapcar #'car failures))))
           (t3-shell-compose-settle buffer composition (cdar failures))
           (t3-shell-refresh-rows env)
           (let ((started (- (length models) (length failures))))
             (message "%s"
                      (string-join
                       (delq nil (list (and (> started 0) (format "Started %d thread%s" started (if (= started 1) "" "s")))
                                       (and failures
                                            (format "Not started, and the prompt is kept: %s"
                                                    (mapconcat (lambda (failure) (format "%s (%s)" (car failure) (cdr failure)))
                                                               failures ", ")))))
                       ".  ")))))))))

(provide 't3-shell-models)
;;; t3-shell-models.el ends here
