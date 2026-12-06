;;; t3-shell-queue.el --- Pick and act on a shell's queued prompts -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `t3-shell-queue' offers the prompts queued in a T3 Shell as completion
;; candidates, in T3's queue order, annotated with their position, held,
;; fresh-session and attachment marks.  Choosing one asks for an action:
;; edit (in the prompt, as the queue fragment's Edit button does), steer it
;; into the running turn, start it now, view it in full, or remove it.  Two
;; extra entries act on the whole queue: `[Resume queue]' (only while T3
;; holds it) and `[Remove all]'.
;;
;; The queue moves on its own: T3 takes its head when a turn ends.  Every
;; action therefore looks its prompt up again in the queue as it stands, and
;; refuses one that has already left it.
;;
;; Embark: candidates have category `t3-shell-queued-prompt'; with Embark
;; loaded, `t3-shell-queue-embark-map' binds e (edit), s (steer), x (start),
;; v (view) and d (remove).  T3 has a reorder command (`queued-run.reorder'),
;; but the helper does not expose it yet, so there is no reorder action.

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
  (let* ((projection (t3-shell-session-projection session))
         (messages (alist-get 'messages projection))
         (runs (seq-filter (lambda (run) (and (equal (alist-get 'status run) "queued")
                                              (not (alist-get 'delegatedTaskId run))))
                           (alist-get 'runs projection))))
    (mapcar (lambda (run)
              (cons run (seq-find (lambda (m) (equal (alist-get 'id m) (alist-get 'userMessageId run))) messages)))
            (sort (copy-sequence runs)
                  (lambda (a b)
                    (let ((pa (or (alist-get 'queuePosition a) (alist-get 'ordinal a) 0))
                          (pb (or (alist-get 'queuePosition b) (alist-get 'ordinal b) 0)))
                      (if (= pa pb) (< (or (alist-get 'ordinal a) 0) (or (alist-get 'ordinal b) 0)) (< pa pb))))))))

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
            (and (seq-some (lambda (e) (t3-shell-truthy (alist-get 'queueHeld (car e)))) entries)
                 (list (propertize "[Resume queue]" 'face 'bold)))
            (and entries (list (propertize "[Remove all]" 'face 'bold))))))

(defun t3-shell-queue--table (candidates)
  (lambda (string predicate action)
    (if (eq action 'metadata)
        '(metadata (category . t3-shell-queued-prompt)
                   (annotation-function . t3-shell-queue--annotate)
                   (display-sort-function . identity)
                   (cycle-sort-function . identity))
      (complete-with-action action candidates string predicate))))

(defun t3-shell-queue--shell ()
  "The shell to act on: the current one, or one with a queue picked by the user."
  (if (t3-shell-buffer-session (current-buffer))
      (current-buffer)
    (let ((queued (seq-filter (lambda (b) (t3-shell-queue--runs (t3-shell-buffer-session b))) (t3-shell-buffers))))
      (pcase (length queued)
        (0 (user-error "No T3 Shell has queued prompts"))
        (1 (car queued))
        (_ (get-buffer (completing-read "Shell: " (mapcar #'buffer-name queued) nil t)))))))

(defun t3-shell-queue--live-run (buffer run-id)
  "RUN-ID when it is still queued in BUFFER's shell; signal otherwise."
  (unless (and (buffer-live-p buffer)
               (assoc run-id (mapcar (lambda (e) (list (alist-get 'id (car e))))
                                     (t3-shell-queue--runs (t3-shell-buffer-session buffer)))))
    (user-error "That prompt is no longer queued"))
  run-id)

(defun t3-shell-queue-act (buffer run-id action)
  "Apply ACTION to queued RUN-ID of BUFFER's shell.
ACTION is one of edit, steer, start, view, remove; RUN-ID may be `resume' or
`remove-all' for the whole queue."
  (with-current-buffer buffer
    (pcase run-id
      ('resume (t3-shell-queue-action "resume" nil))
      ('remove-all
       (dolist (entry (t3-shell-queue--runs (t3-shell-buffer-session buffer)))
         (t3-shell-queue-action "cancel" (alist-get 'id (car entry)))))
      (_
       (t3-shell-queue--live-run buffer run-id)
       (pcase action
         ('edit (pop-to-buffer buffer t3-shell-display-action) (t3-shell-queue-edit run-id))
         ('steer (t3-shell-queue-action "promote" run-id))
         ('start (t3-shell-queue-action "start" run-id))
         ('remove (t3-shell-queue-action "cancel" run-id))
         ('view (t3-shell-queue--view buffer run-id))
         (_ (error "Unknown queue action %S" action)))))))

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

(defconst t3-shell-queue--actions
  '(("edit" . edit) ("steer" . steer) ("start" . start) ("view" . view) ("remove" . remove)))

;;;###autoload
(defun t3-shell-queue ()
  "Pick one of a shell's queued prompts and act on it."
  (interactive)
  (let* ((buffer (t3-shell-queue--shell))
         (session (t3-shell-buffer-session buffer))
         (candidates (t3-shell-queue--candidates session)))
    (unless candidates (user-error "No queued prompts"))
    (setq t3-shell-queue--buffer buffer)
    (let* ((choice (completing-read "Queued prompt: " (t3-shell-queue--table candidates) nil t))
           (run-id (t3-shell-queue--run-id (or (car (member choice candidates)) choice))))
      (unless run-id (user-error "No queued prompt chosen"))
      (t3-shell-queue-act buffer run-id
                          (and (stringp run-id)
                               (cdr (assoc (completing-read "Action: " t3-shell-queue--actions nil t)
                                           t3-shell-queue--actions)))))))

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
(defalias 't3-shell-queue-embark-view (t3-shell-queue--embark 'view) "Show the queued prompt in full.")
(defalias 't3-shell-queue-embark-remove (t3-shell-queue--embark 'remove) "Remove the queued prompt.")

(defvar t3-shell-queue-embark-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "e") #'t3-shell-queue-embark-edit)
    (define-key map (kbd "s") #'t3-shell-queue-embark-steer)
    (define-key map (kbd "x") #'t3-shell-queue-embark-start)
    (define-key map (kbd "v") #'t3-shell-queue-embark-view)
    (define-key map (kbd "d") #'t3-shell-queue-embark-remove)
    map)
  "Embark actions on a `t3-shell-queued-prompt' candidate.")

(with-eval-after-load 'embark
  (add-to-list 'embark-keymap-alist '(t3-shell-queued-prompt . t3-shell-queue-embark-map)))

(provide 't3-shell-queue)
;;; t3-shell-queue.el ends here
