;;; t3-shell-queue.el --- Pick and act on a shell's queued prompts -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `t3-shell-queue' offers the prompts queued in a T3 Shell as completion
;; candidates, in T3's queue order, annotated with their position, held,
;; fresh-session and attachment marks.  Choosing one asks for an action:
;; edit (in the prompt, as the queue fragment's Edit button does), steer it
;; into the running turn, start it now, move it up or down in the queue, view
;; it in full, or remove it.  Two extra entries act on the whole queue:
;; `[Resume queue]' (only while T3 holds it) and `[Remove all]'.
;;
;; The queue moves on its own: T3 takes its head when a turn ends.  Every
;; action therefore looks its prompt up again in the queue as it stands, and
;; refuses one that has already left it.
;;
;; Embark: candidates have category `t3-shell-queued-prompt'; with Embark
;; loaded, `t3-shell-queue-embark-map' binds e (edit), s (start or steer), x (start),
;; M-<up> and M-<down> (move), v (view) and d (remove).

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell)

(defvar embark-keymap-alist)

(defconst t3-shell-queue--width 70 "Columns a candidate's first line may use.")

(defvar t3-shell-queue--buffer nil "The shell the last read listed the queue of.")
(defvar t3-shell-queue--snapshot nil
  "Last candidate list snapshot: plist (:buffer BUF :entries ALIST).")

(defun t3-shell-queue--runs (session)
  "SESSION's queued runs in T3's queue order: ((RUN . MESSAGE) ...)."
  (t3-shell--queued-entries (t3-shell-session-projection session)))

(defun t3-shell-queue--first-line (text)
  (truncate-string-to-width (car (split-string (string-trim (or text "")) "\n")) t3-shell-queue--width nil nil "…"))

(defun t3-shell-queue--candidate (entry index)
  "ENTRY's candidate: position and first line; the run id rides on a text property."
  (propertize (format "%d. %s" (1+ index) (t3-shell-queue--first-line (alist-get 'text (cdr entry))))
              't3-shell-queue-run (alist-get 'id (car entry))))

(defun t3-shell-queue--annotate (candidate)
  "Marks for CANDIDATE's queued run: held, fresh session, steer when ready, files."
  (when-let* ((buffer t3-shell-queue--buffer)
              (session (t3-shell-buffer-session buffer))
              (entry (assoc (t3-shell-queue--run-id candidate) (mapcar (lambda (e) (cons (alist-get 'id (car e)) e))
                                                                         (t3-shell-queue--runs session)))))
    (let* ((run (cadr entry))
           (message (cddr entry))
           (files (length (alist-get 'attachments message)))
           (marks (delq nil (list (and (t3-shell-truthy (alist-get 'queueHeld run)) "held")
                                  (and (t3-shell-truthy (alist-get 'freshContext run)) "fresh session")
                                  (and (alist-get 'steerWhenReadyRunId run) "steers when ready")
                                  (and (> files 0) (format "%d file%s" files (if (= files 1) "" "s")))))))
      (when marks
        (concat (propertize " " 'display `(space :align-to ,(+ 6 t3-shell-queue--width)))
                (propertize (string-join marks " · ") 'face 't3-shell-dim))))))

(defun t3-shell-queue--run-id (candidate)
  "The run id of CANDIDATE, or the queue-wide symbol for an extra entry."
  (let ((plain (substring-no-properties candidate)))
    (or (get-text-property 0 't3-shell-queue-run candidate)
        (pcase plain ("[Resume queue]" 'resume) ("[Remove all]" 'remove-all))
        (and (or (null t3-shell-queue--buffer)
                 (eq t3-shell-queue--buffer (plist-get t3-shell-queue--snapshot :buffer)))
             (cdr (assoc plain (plist-get t3-shell-queue--snapshot :entries))))
        ;; Embark may strip properties: fall back to the position only when first-line matches.
        (when-let* ((n (and (string-match "\\`\\([0-9]+\\)\\. \\(.*\\)\\'" plain)
                            (string-to-number (match-string 1 plain))))
                    (session (and t3-shell-queue--buffer (t3-shell-buffer-session t3-shell-queue--buffer)))
                    (entry (nth (1- n) (t3-shell-queue--runs session)))
                    ((equal (t3-shell-queue--first-line (alist-get 'text (cdr entry)))
                            (match-string 2 plain))))
          (alist-get 'id (car entry))))))

(defun t3-shell-queue--candidates (session)
  (let* ((entries (t3-shell-queue--runs session))
         (numbered (cl-loop for entry in entries for i from 0
                            collect (t3-shell-queue--candidate entry i))))
    (setq t3-shell-queue--snapshot
          (list :buffer (t3-shell-session-buffer session)
                :entries (cl-loop for cand in numbered for entry in entries
                                  collect (cons (substring-no-properties cand)
                                                (alist-get 'id (car entry))))))
    (append numbered
            (and (eq (t3-shell-ui-queue-delivery (t3-shell-session-projection session)) 'start)
                 (seq-some (lambda (e) (t3-shell-truthy (alist-get 'queueHeld (car e)))) entries)
                 (list (propertize "[Resume queue]" 'face 'bold)))
            (and entries (list (propertize "[Remove all]" 'face 'bold))))))

(defun t3-shell-queue--table (candidates)
  (t3-shell--completion-table candidates 't3-shell-queued-prompt #'t3-shell-queue--annotate))

(defun t3-shell-queue--shell ()
  "The shell to act on: this buffer's, or one with a queue picked by the user."
  (if (ignore-errors (t3-shell-current-session))
      (t3-shell--in-session-shell (current-buffer))
    (let ((queued (seq-filter (lambda (b) (t3-shell-queue--runs (t3-shell-buffer-session b))) (t3-shell-buffers))))
      (pcase (length queued)
        (0 (user-error "No T3 Shell has queued prompts"))
        (1 (car queued))
        (_ (get-buffer (t3-shell-read-choice "Shell: " (mapcar #'buffer-name queued))))))))

(defun t3-shell-queue--live-run (buffer run-id)
  "Queued entry for RUN-ID in BUFFER's shell, or an error if it has gone."
  (or (and (buffer-live-p buffer)
           (seq-find (lambda (entry) (equal run-id (alist-get 'id (car entry))))
                     (t3-shell-queue--runs (t3-shell-buffer-session buffer))))
      (user-error "That prompt is no longer queued")))

(defun t3-shell-queue-act (buffer run-id action)
  "Apply ACTION to queued RUN-ID of BUFFER's shell.
ACTION is one of edit, steer, start, up, down, view, remove; RUN-ID may be
`resume' or `remove-all' for the whole queue.  Removal always asks first."
  (with-current-buffer buffer
    (pcase run-id
      ('resume (t3-shell-queue-action "resume" nil))
      ('remove-all
       (let* ((session (t3-shell-buffer-session buffer))
              (entries (t3-shell-queue--runs session)))
         (when (y-or-n-p (format "Remove all %d queued prompt%s? " (length entries)
                                 (if (cdr entries) "s" "")))
           (dolist (entry entries)
             (t3-shell-queue-action "cancel" (alist-get 'id (car entry)))))))
      (_
       (let ((entry (t3-shell-queue--live-run buffer run-id)))
         (pcase action
           ('edit
            ;; A visible viewport hands over its draft when the edit arrives.
            (unless (eq buffer (t3-shell--shell-read)) (pop-to-buffer buffer t3-shell-display-action))
            (t3-shell-queue-edit run-id))
           ((or 'steer 'start)
            (unless (eq action (t3-shell-ui-queue-delivery (t3-shell-session-projection t3-shell--session)))
              (user-error "The turn changed; check the queue again"))
            (t3-shell-queue-action (if (eq action 'start) "start" "promote") run-id))
           ('remove
            (let ((text (t3-shell-ui--first-line (alist-get 'text (cdr entry)) 40)))
              (when (y-or-n-p (format "Remove “%s”? " text))
                (unless (equal (cdr entry) (cdr (t3-shell-queue--live-run buffer run-id)))
                  (user-error "The queued prompt changed; check it again"))
                (t3-shell-queue-action "cancel" run-id))))
           ((or 'up 'down)
            (let ((session (t3-shell-buffer-session buffer)))
              (t3-shell-session-call
               session "reorder-queued-prompt"
               `((runId . ,run-id)
                 (beforeRunId . ,(or (t3-shell-ui-queue-before (t3-shell-queue--runs session) run-id action)
                                     (user-error (if (eq action 'up) "It is already first" "It is already last"))))))))
           ('view (t3-shell-queue--view buffer run-id))
           (_ (error "Unknown queue action %S" action))))))))

(defun t3-shell-queue--view (buffer run-id)
  "Show queued RUN-ID of BUFFER in full."
  (let* ((entry (seq-find (lambda (e) (equal (alist-get 'id (car e)) run-id))
                          (t3-shell-queue--runs (t3-shell-buffer-session buffer))))
         (message (cdr entry)))
    (with-current-buffer (get-buffer-create "*T3 Queued Prompt*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (or (alist-get 'text message) "") "\n")
        (dolist (file (alist-get 'attachments message))
          (insert (format "\n[%s]" (or (alist-get 'name file) (alist-get 'id file)))))
        (goto-char (point-min))
        (special-mode))
      (display-buffer (current-buffer)))))

(defun t3-shell-queue--actions (session run-id)
  "Actions on the queued prompt RUN-ID in SESSION."
  (let ((delivery (t3-shell-ui-queue-delivery (t3-shell-session-projection session)))
        (queued (t3-shell-queue--runs session)))
    `(("edit" . edit) ,@(and delivery (list (cons (symbol-name delivery) delivery)))
      ,@(and (t3-shell-ui-queue-before queued run-id 'up) '(("move up" . up)))
      ,@(and (t3-shell-ui-queue-before queued run-id 'down) '(("move down" . down)))
      ("view" . view) ("remove" . remove))))

;;;###autoload
(defun t3-shell-queue ()
  "Pick one of a shell's queued prompts and act on it."
  (interactive)
  (let* ((buffer (t3-shell-queue--shell))
         (session (t3-shell-buffer-session buffer))
         (_ (t3-shell--require-thread-id session))
         (candidates (t3-shell-queue--candidates session)))
    (unless candidates (user-error "No queued prompts"))
    (setq t3-shell-queue--buffer buffer)
    (let* ((choice (completing-read "Queued prompt: " (t3-shell-queue--table candidates) nil t))
           (run-id (t3-shell-queue--run-id (or (car (member choice candidates)) choice))))
      (unless run-id (user-error "No queued prompt chosen"))
      (t3-shell-queue-act buffer run-id
                          (when (stringp run-id)
                            (let ((actions (t3-shell-queue--actions session run-id)))
                              (cdr (assoc (t3-shell-read-choice "Action: " actions) actions))))))))

;;;; Embark

(defun t3-shell-queue--embark (action)
  (lambda (candidate)
    (interactive "s")
    (let* ((buffer (or t3-shell-queue--buffer (plist-get t3-shell-queue--snapshot :buffer)))
           (session (and (buffer-live-p buffer) (t3-shell-buffer-session buffer)))
           (run-id (t3-shell-queue--run-id candidate)))
      (unless (and run-id
                   (or (not (stringp run-id))
                       (and session
                            (seq-some (lambda (e) (equal (alist-get 'id (car e)) run-id))
                                      (t3-shell-queue--runs session)))))
        (user-error "That queued prompt is no longer in the queue"))
      (t3-shell-queue-act buffer run-id action))))

(defalias 't3-shell-queue-embark-edit (t3-shell-queue--embark 'edit) "Edit the queued prompt.")
(defalias 't3-shell-queue-embark-steer (t3-shell-queue--embark 'steer) "Steer the queued prompt into the running turn.")
(defalias 't3-shell-queue-embark-start (t3-shell-queue--embark 'start) "Start the queued prompt now.")
(defalias 't3-shell-queue-embark-up (t3-shell-queue--embark 'up) "Move the queued prompt up.")
(defalias 't3-shell-queue-embark-down (t3-shell-queue--embark 'down) "Move the queued prompt down.")
(defalias 't3-shell-queue-embark-view (t3-shell-queue--embark 'view) "Show the queued prompt in full.")
(defalias 't3-shell-queue-embark-remove (t3-shell-queue--embark 'remove) "Remove the queued prompt.")

(defvar-keymap t3-shell-queue-embark-map
  :doc "Embark actions on a `t3-shell-queued-prompt' candidate."
  "e" #'t3-shell-queue-embark-edit
  "s" '(menu-item "" ignore :filter
         (lambda (_)
           (when-let* ((session (t3-shell-buffer-session t3-shell-queue--buffer)))
             (pcase (t3-shell-ui-queue-delivery (t3-shell-session-projection session))
               ('start #'t3-shell-queue-embark-start)
               ('steer #'t3-shell-queue-embark-steer)))))
  "x" #'t3-shell-queue-embark-start
  "M-<up>" #'t3-shell-queue-embark-up
  "M-<down>" #'t3-shell-queue-embark-down
  "v" #'t3-shell-queue-embark-view
  "d" #'t3-shell-queue-embark-remove)

(with-eval-after-load 'embark
  (add-to-list 'embark-keymap-alist '(t3-shell-queued-prompt . t3-shell-queue-embark-map)))

(provide 't3-shell-queue)
;;; t3-shell-queue.el ends here
