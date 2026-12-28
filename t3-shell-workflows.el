;;; t3-shell-workflows.el --- T3's workflow runs -*- lexical-binding: t; -*-

;;; Commentary:
;; T3 can run workflows: scripts that chain agents, code steps and questions
;; for people.  One page lists a server's runs, those that wait for the user
;; first, and another shows the steps of one run.  Definitions are files on the
;; server, listed here and opened as such.

;;; Code:

(require 't3-shell-dashboard)
(require 't3-shell-files)

(defvar-local t3-shell-workflows--run-id nil "The run that this buffer shows.")
(defvar-local t3-shell-workflows--shown nil "The run this buffer shows, as it was last read.")
(defvar-local t3-shell-workflows--busy nil "Whether a change of a run is on its way.")

(defconst t3-shell-workflows--sections '(("needs-you" . "Needs you") ("running" . "Running") ("finished" . "Finished"))
  "Headings of the runs, by the section the helper puts them in.")

;;;; Rows

(defun t3-shell-workflows--row (&optional type)
  "The (TYPE . DATA) of the row at point, of TYPE if given, or nil."
  (when-let* ((row (get-text-property (point) 't3-shell-workflow-row)))
    (and (or (null type) (eq type (car row))) row)))

(defun t3-shell-workflows--identity (row)
  "What names ROW across refreshes."
  (cons (car row) (seq-some (lambda (key) (alist-get key (cdr row))) '(runId name label))))

(defmacro t3-shell-workflows--as-row (type data &rest body)
  "Mark what BODY inserts as a row of TYPE about DATA."
  (declare (indent 2) (debug t))
  `(let ((start (point)))
     ,@body
     (put-text-property start (point) 't3-shell-workflow-row (cons ,type ,data))))

(defun t3-shell-workflows--line (text)
  (t3-shell--one-line (or text "")))

(defun t3-shell-workflows--indented (text indent &optional face)
  "TEXT with each line INDENT columns in, in FACE."
  (let ((pad (make-string indent ?\s)))
    (concat pad (propertize (string-replace "\n" (concat "\n" pad) (string-trim text)) 'face face) "\n")))

(defun t3-shell-workflows--when (iso)
  (if-let* ((time (t3-shell-time iso))) (format-time-string "%b %d %H:%M" time) ""))

(defun t3-shell-workflows--state (run)
  "RUN's state as one word, with its color."
  (propertize (alist-get 'state run)
              'face (pcase (alist-get 'tone run)
                      ("input" 'warning) ("failed" 'error) ("working" 't3-shell-running) ("done" 'success) (_ 'shadow))))

;;;; The list

(defun t3-shell-workflows--insert (result)
  "Insert the runs and definitions of RESULT."
  (if (not (t3-shell-truthy (alist-get 'enabled result)))
      (insert "Workflows are off on this server.  Turn them on in T3 Code under Settings, Labs, Workflows.\n")
    (insert (propertize (substitute-command-keys
                         (concat "\\<t3-shell-workflows-mode-map>\\[t3-shell-workflows-open] open   \\[t3-shell-workflows-answer] answer   "
                                 "\\[t3-shell-workflows-resume] resume   \\[t3-shell-workflows-cancel] cancel run\n"))
                        'face 'shadow))
    (dolist (section t3-shell-workflows--sections)
      (when-let* ((runs (seq-filter (lambda (run) (equal (car section) (alist-get 'section run))) (alist-get 'runs result))))
        (insert (propertize (format "\n%s (%d)\n" (cdr section) (length runs)) 'face 'bold))
        (dolist (run runs)
          (t3-shell-workflows--as-row 'run run
            (insert (t3-shell-workflows--state run) "  " (propertize (t3-shell-workflows--line (alist-get 'title run)) 'face 'bold)
                    (propertize (format "  %s · %s\n" (alist-get 'workflow run) (t3-shell-workflows--when (alist-get 'updatedAt run))) 'face 'shadow)
                    "     " (t3-shell-workflows--line (alist-get 'now run)) "\n")))))
    (unless (alist-get 'runs result) (insert "\nNo runs yet.\n"))
    (when-let* ((more (alist-get 'unlisted result)))
      (insert (propertize (format "\nT3 lists only the newest runs that wait: %d more are not shown.\n"
                                  (+ (alist-get 'runs more) (alist-get 'questions more)))
                          'face 'warning)))
    (insert (propertize "\nWorkflows\n" 'face 'bold))
    (dolist (workflow (alist-get 'workflows result))
      (insert (alist-get 'name workflow)
              (propertize (format "  %s\n" (if-let* ((triggers (alist-get 'triggers workflow))) (string-join triggers ", ") "started by hand"))
                          'face 'shadow)))
    (let ((definitions (alist-get 'definitions result)))
      (cond
       ((not definitions) (insert (propertize "T3 does not let this session read the definitions.\n" 'face 'shadow)))
       ((not (alist-get 'files definitions))
        (insert (propertize (format "Put a definition in %s on the server.\n" (alist-get 'directory definitions)) 'face 'shadow)))
       (t (insert (propertize (format "\nDefinitions in %s\n" (alist-get 'directory definitions)) 'face 'bold))
          (dolist (problem (alist-get 'problems definitions)) (insert (t3-shell-workflows--indented problem 0 'warning)))
          (dolist (file (alist-get 'files definitions))
            (t3-shell-workflows--as-row 'file `((directory . ,(alist-get 'directory definitions)) ,@file)
              (insert (alist-get 'name file)
                      (propertize (concat "  " (string-join (alist-get 'workflows file) ", ") "\n") 'face 'shadow))
              (dolist (problem (alist-get 'problems file)) (insert (t3-shell-workflows--indented problem 5 'warning))))))))))

(defun t3-shell-workflows--refresh ()
  (t3-shell-dashboard-read
   "workflows" nil
   (lambda (result)
     (t3-shell-dashboard-redraw 't3-shell-workflow-row #'t3-shell-workflows--identity
                                (lambda () (t3-shell-workflows--insert result))))))

;;;; One run

(defun t3-shell-workflows--insert-question (question run)
  "Insert QUESTION, which RUN or a run it started asks."
  (t3-shell-workflows--as-row 'question question
    (insert (propertize (concat "? " (t3-shell-workflows--line (alist-get 'title question))) 'face 'warning))
    (unless (equal (alist-get 'runId question) (alist-get 'runId run))
      (insert (propertize (concat "  asked by " (t3-shell-workflows--line (alist-get 'run question))) 'face 'shadow)))
    (insert "\n")
    (when-let* ((body (t3-shell-string (alist-get 'body question)))) (insert (t3-shell-workflows--indented body 2)))
    (dolist (choice (alist-get 'choices question))
      (insert "  - " (alist-get 'value choice)
              (if-let* ((text (t3-shell-string (alist-get 'description choice)))) (propertize (concat "  " text) 'face 'shadow) "")
              (if (t3-shell-truthy (alist-get 'requireReason choice)) (propertize "  needs a reason" 'face 'shadow) "") "\n"))
    (dolist (link (alist-get 'links question))
      (insert "  " (alist-get 'label link) "  " (buttonize (alist-get 'url link) #'browse-url (alist-get 'url link)) "\n"))))

(defun t3-shell-workflows--insert-step (step)
  "Insert STEP of a run with what came of it."
  (t3-shell-workflows--as-row 'step step
    (let ((status (alist-get 'status step)) (attempts (or (alist-get 'attempts step) 1)))
      (insert (pcase status ("completed" (propertize "✓ " 'face 'success)) ("failed" (propertize "✗ " 'face 'error))
                (_ (propertize "● " 'face 't3-shell-running)))
              (t3-shell-workflows--line (alist-get 'name step))
              (propertize (concat (pcase (alist-get 'kind step)
                                    ("agent" "  agent") ("ask" "  question") ("run" "  workflow run") ("sleep" "  sleep") ("wait" "  wait") ("queue" "  queue") (_ ""))
                                  "  " (alist-get 'time step)
                                  (if (> attempts 1) (format "  tried %d times" attempts) ""))
                          'face 'shadow)
              "\n")
      (when-let* ((told (t3-shell-string (alist-get 'told step))))
        (insert (t3-shell-workflows--indented told 4 (and (equal status "failed") 'error)))))))

(defun t3-shell-workflows--insert-run (run)
  "Insert RUN, its open questions, its steps and what it touched."
  (insert (propertize (t3-shell-workflows--line (alist-get 'title run)) 'face 'bold) "  " (t3-shell-workflows--state run) "\n"
          (propertize (format "%s, version %s   started %s%s\n" (alist-get 'workflow run) (alist-get 'version run)
                              (t3-shell-workflows--when (alist-get 'startedAt run))
                              (if-let* ((end (alist-get 'endedAt run))) (concat "   ended " (t3-shell-workflows--when end)) ""))
                      'face 'shadow)
          (t3-shell-workflows--indented (alist-get 'now run) 0))
  (when (t3-shell-truthy (alist-get 'retired run))
    (insert (propertize "The server no longer has this version of the workflow, so the run cannot go on.\n" 'face 'warning)))
  (when-let* ((resumes (alist-get 'resumesAt run)))
    (insert (format "It resumes by itself at %s.\n" (t3-shell-workflows--when resumes))))
  (insert (propertize (substitute-command-keys
                       (concat "\\<t3-shell-workflow-run-mode-map>\\[t3-shell-workflows-open] open   \\[t3-shell-workflows-answer] answer   "
                               "\\[t3-shell-workflows-resume] resume   \\[t3-shell-workflows-cancel] cancel run   \\[t3-shell-workflows-up] back\n"))
                      'face 'shadow))
  (when-let* ((questions (alist-get 'questions run)))
    (insert (propertize "\nQuestions\n" 'face 'bold))
    (dolist (question questions) (t3-shell-workflows--insert-question question run)))
  (insert (propertize "\nSteps\n" 'face 'bold))
  (if-let* ((steps (alist-get 'steps run))) (mapc #'t3-shell-workflows--insert-step steps) (insert "Nothing yet.\n"))
  (when-let* ((result (alist-get 'result run)))
    (insert (propertize "\nResult\n" 'face 'bold))
    (dolist (line result)
      (insert (t3-shell-workflows--indented (concat (if-let* ((label (alist-get 'label line))) (concat label ": ") "") (alist-get 'value line)) 0))))
  (when-let* ((references (alist-get 'references run)))
    (insert (propertize "\nTouched\n" 'face 'bold))
    (dolist (reference references)
      (t3-shell-workflows--as-row 'reference reference
        (insert (string-join (seq-uniq (delq nil (mapcar (lambda (key) (t3-shell-string (alist-get key reference))) '(label title state)))) "  ") "\n")))))

(defun t3-shell-workflows--refresh-run ()
  (let ((id t3-shell-workflows--run-id))
    (t3-shell-dashboard-read
     "workflow-run" `((runId . ,id))
     (lambda (run)
       (when (equal id t3-shell-workflows--run-id)
         (setq t3-shell-workflows--shown run)
         (t3-shell-dashboard-redraw 't3-shell-workflow-row #'t3-shell-workflows--identity
                                    (lambda () (t3-shell-workflows--insert-run run))))))))

(defun t3-shell-workflows--open-run (env id)
  "Show the run ID of ENV.  One buffer for each server shows its runs."
  (t3-shell-dashboard-open env "Workflow run" #'t3-shell-workflow-run-mode #'t3-shell-workflows--refresh-run)
  (unless (equal id t3-shell-workflows--run-id)
    (let ((inhibit-read-only t)) (erase-buffer))
    (setq t3-shell-workflows--run-id id t3-shell-workflows--shown nil))
  (t3-shell-workflows--refresh-run))

;;;; Commands

(defun t3-shell-workflows--ensure ()
  (t3-shell-dashboard-ensure "a T3 workflows view" 't3-shell-workflows-mode 't3-shell-workflow-run-mode))

(defun t3-shell-workflows--run ()
  "The run a command is about: the one at point, else the one this buffer shows."
  (or (cdr (t3-shell-workflows--row 'run)) t3-shell-workflows--shown (user-error "Select a workflow run")))

(defun t3-shell-workflows--open-thread (thread)
  "Open THREAD, which may be on another server that this one is linked to."
  (let* ((env (t3-shell-dashboard-host)) (id (t3-shell-string (alist-get 'environmentId thread)))
         (env (if (or (not id) (equal id (t3-shell-env-id env))) env
                (or (seq-find #'t3-shell-env-ready-p (ensure-list (t3-shell-env-by-id id)))
                    (user-error "This thread is on another server; connect to it first")))))
    (t3-shell-open-thread env (alist-get 'threadId thread) t)))

(defun t3-shell-workflows-open ()
  "Open what is at point: a run, a step's thread or run, a link or a file.
A question offers its answers."
  (interactive nil t3-shell-workflows-mode t3-shell-workflow-run-mode)
  (t3-shell-workflows--ensure)
  (pcase-let ((env (t3-shell-dashboard-host)) (`(,type . ,data) (or (t3-shell-workflows--row) (user-error "Nothing to open on this line"))))
    (pcase (if (button-at (point)) 'link type)
      ('link (push-button))
      ('run (t3-shell-workflows--open-run env (alist-get 'runId data)))
      ('question (t3-shell-workflows-answer))
      ('file (let ((folder (list :env env :owner-id (t3-shell-env-id env) :workspace (alist-get 'directory data))))
               (if-let* ((directory (t3-shell-files--directory folder))) (find-file (expand-file-name (alist-get 'name data) directory))
                 (t3-shell-files--ready folder)
                 (t3-shell-files--open folder (alist-get 'name data)))))
      (_ (cond ((alist-get 'childRunId data) (t3-shell-workflows--open-run env (alist-get 'childRunId data)))
               ((alist-get 'thread data) (t3-shell-workflows--open-thread (alist-get 'thread data)))
               ((alist-get 'threadId data) (t3-shell-workflows--open-thread data))
               ((alist-get 'url data) (browse-url (alist-get 'url data)))
               (t (user-error "This step has nothing to open")))))))

(defun t3-shell-workflows-up ()
  "Go to the run that started this one, or to the list of runs."
  (interactive nil t3-shell-workflow-run-mode)
  (t3-shell-workflows--ensure)
  (if-let* ((parent (t3-shell-string (alist-get 'parentRunId t3-shell-workflows--shown))))
      (t3-shell-workflows--open-run (t3-shell-dashboard-host) parent)
    (t3-shell-workflows (t3-shell-dashboard-host))))

(defun t3-shell-workflows--change (id method params done)
  "Send METHOD with PARAMS, say DONE once it is accepted, and refresh.
ID is the server that the run was read from, before any prompt."
  (let ((env (t3-shell-dashboard-host)) (buffer (current-buffer)))
    (t3-shell-check-server env id "Nothing was sent")
    (when t3-shell-workflows--busy (user-error "Wait for the previous operation"))
    (setq t3-shell-workflows--busy t)
    (t3-shell-request env method params
                      (lambda (_ failure)
                        (message "T3: %s" (or failure done))
                        (when (buffer-live-p buffer)
                          (with-current-buffer buffer
                            (when (equal id t3-shell-dashboard--id)
                              (setq t3-shell-workflows--busy nil)
                              ;; Without its server the page keeps what it shows.
                              (when (and (t3-shell-env-ready-p env) (equal id (t3-shell-env-id env)))
                                (t3-shell-dashboard-refresh)))))))))

(defun t3-shell-workflows-answer (&optional reason)
  "Answer the question at point, or one that the run at point asks.
Some answers need a reason.  With a prefix argument, REASON is asked for
with any of them."
  (interactive "P" t3-shell-workflows-mode t3-shell-workflow-run-mode)
  (t3-shell-workflows--ensure)
  (let* ((id (t3-shell-env-id (t3-shell-dashboard-host)))
         (questions (if-let* ((row (t3-shell-workflows--row 'question))) (list (cdr row))
                      (or (alist-get 'questions (t3-shell-workflows--run)) (user-error "This run asks nothing"))))
         (titles (mapcar (lambda (question) (cons (t3-shell-workflows--line (alist-get 'title question)) question)) questions))
         (question (if (cdr questions) (cdr (assoc (t3-shell-read-choice "Question: " titles) titles)) (car questions)))
         (choices (alist-get 'choices question))
         (find (lambda (value) (seq-find (lambda (choice) (equal value (alist-get 'value choice))) choices)))
         (completion-extra-properties
          (list :annotation-function (lambda (value)
                                       (when-let* ((text (t3-shell-string (alist-get 'description (funcall find value))))) (concat "  " text)))))
         (prompt (concat (string-remove-suffix ":" (t3-shell-workflows--line (alist-get 'title question))) " "))
         (choice (if choices (t3-shell-read-choice prompt (mapcar (lambda (choice) (alist-get 'value choice)) choices))
                   (read-string prompt)))
         (needed (t3-shell-truthy (alist-get 'requireReason (funcall find choice))))
         (why (if (or needed reason) (string-trim (read-string (if needed "Reason: " "Reason (optional): "))) "")))
    (when (string-blank-p choice) (user-error "Nothing chosen"))
    (when (and needed (string-empty-p why)) (user-error "%s needs a reason; nothing was sent" choice))
    (t3-shell-workflows--change id "workflow-answer"
                                `((runId . ,(alist-get 'runId question)) (name . ,(alist-get 'name question)) (choice . ,choice) (reason . ,why))
                                (format "answered %s" choice))))

(defun t3-shell-workflows-resume ()
  "Run the failed step of a paused run again; finished steps are kept."
  (interactive nil t3-shell-workflows-mode t3-shell-workflow-run-mode)
  (t3-shell-workflows--ensure)
  (let ((run (t3-shell-workflows--run)))
    (unless (t3-shell-truthy (alist-get 'canResume run)) (user-error "Only a paused run can resume"))
    (t3-shell-workflows--change t3-shell-dashboard--id "workflow-resume" `((runId . ,(alist-get 'runId run))) "the run goes on")))

(defun t3-shell-workflows-cancel ()
  "End a run for good, after a question."
  (interactive nil t3-shell-workflows-mode t3-shell-workflow-run-mode)
  (t3-shell-workflows--ensure)
  (let ((run (t3-shell-workflows--run)) (id (t3-shell-env-id (t3-shell-dashboard-host))))
    (unless (t3-shell-truthy (alist-get 'canCancel run)) (user-error "This run has ended"))
    (unless (yes-or-no-p (format "Cancel “%s” on %s?  Its agents stop, and it cannot go on later. "
                                 (t3-shell-workflows--line (alist-get 'title run)) (t3-shell-env-display-label (t3-shell-dashboard-host))))
      (user-error "Not cancelled"))
    (t3-shell-workflows--change id "workflow-cancel" `((runId . ,(alist-get 'runId run))) "the run was cancelled")))

;;;; Modes

(defvar-keymap t3-shell-workflows-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "RET" #'t3-shell-workflows-open "a" #'t3-shell-workflows-answer "r" #'t3-shell-workflows-resume "x" #'t3-shell-workflows-cancel
  "n" #'t3-shell-dashboard-next-row "p" #'t3-shell-dashboard-previous-row)

(define-derived-mode t3-shell-workflows-mode special-mode "T3 Workflows"
  "List the workflow runs of one T3 server.

\\{t3-shell-workflows-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-workflow-row))

(defvar-keymap t3-shell-workflow-run-mode-map
  :parent t3-shell-workflows-mode-map
  "^" #'t3-shell-workflows-up)

(define-derived-mode t3-shell-workflow-run-mode special-mode "T3 Run"
  "Show the steps of one workflow run.

\\{t3-shell-workflow-run-mode-map}"
  (setq-local t3-shell-dashboard-row-property 't3-shell-workflow-row))

(t3-shell--evil-panel-keys t3-shell-workflows-mode-map "RET" "a" "r" "x")
(t3-shell--evil-panel-keys t3-shell-workflow-run-mode-map "RET" "a" "r" "x" "^")

(defun t3-shell-workflows--follow (env &rest _)
  "Refresh the shown workflow pages of ENV: a run began or ceased to wait."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and (derived-mode-p 't3-shell-workflows-mode 't3-shell-workflow-run-mode) (eq env t3-shell-dashboard--env)
                 (get-buffer-window buffer t) (t3-shell-env-ready-p env) (equal (t3-shell-env-id env) t3-shell-dashboard--id))
        (t3-shell-dashboard-refresh)))))
(add-hook 't3-shell-workflow-needs-functions #'t3-shell-workflows--follow)

;;;###autoload
(defun t3-shell-workflows (env)
  "Show the workflow runs on ENV, the current buffer's server.
Those that wait for you come first.  With a prefix argument, choose the
server."
  (interactive (list (t3-shell-read-context-environment "Workflow runs on: " current-prefix-arg t)))
  (unless (t3-shell-env-has-p env "workflows.get")
    (user-error "Workflows need T3 Code 0.1.12 or later on %s" (t3-shell-env-label env)))
  (t3-shell-dashboard-open env "Workflow runs" #'t3-shell-workflows-mode #'t3-shell-workflows--refresh)
  (t3-shell-workflows--refresh))

(provide 't3-shell-workflows)
;;; t3-shell-workflows.el ends here
