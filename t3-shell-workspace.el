;;; t3-shell-workspace.el --- Where a started thread runs -*- lexical-binding: t; -*-

;;; Commentary:

;; A started thread runs in a checkout: a project's folder or a worktree, on
;; some branch.  These are the notices for when that place is not what the
;; thread expects, and the commands that put it right.

;;; Code:

(require 'ansi-color)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-ui)

(declare-function t3-shell-current-session "t3-shell")
(declare-function t3-shell--checkout-branch "t3-shell")
(declare-function t3-shell--context-workspace "t3-shell")
(declare-function t3-shell-lifecycle-ref-label "t3-shell-lifecycle")
(declare-function t3-shell-lifecycle--mention-count "t3-shell-lifecycle")
(defvar t3-shell-lifecycle--changing-ref)
(declare-function t3-shell-checkouts "t3-shell")
(declare-function t3-shell-read-checkout "t3-shell")
(defvar t3-shell--launch-options)
(defvar t3-shell--options-requested)
(defvar t3-shell-confirm-interrupt)
(defvar t3-shell--branch)
(defvar t3-shell--branch-checked)

(defun t3-shell-workspace--thread-session ()
  "The session of the started thread shown here, or signal a `user-error'."
  (let ((session (t3-shell-current-session)))
    (unless (t3-shell-session-thread-id session) (user-error "This draft has not started yet"))
    session))

;;;; Holding a thread in its place

(declare-function t3-shell-sending-p "t3-shell-sending")
(defvar t3-shell-compose--sending)

(defvar t3-shell-workspace--changing nil
  "The threads whose checkout T3 is changing now, as (ENV . ID).")

(defun t3-shell-workspace--sessions (env id)
  "The sessions of thread ID on ENV: its shell's and a preview's."
  (seq-filter (lambda (session) (and (eq env (t3-shell-session-env session)) (equal id (t3-shell-session-thread-id session))))
              t3-shell--sessions))

(defun t3-shell-workspace--held-p (env id)
  "Non-nil while T3 changes the checkout of thread ID on ENV."
  (seq-some (lambda (thread) (and (eq (car thread) env) (equal (cdr thread) id))) t3-shell-workspace--changing))

(defun t3-shell-workspace-changing-p (session)
  "Non-nil while T3 changes the checkout of SESSION's thread or draft."
  (let ((shell (t3-shell-session-buffer session)) (id (t3-shell-session-thread-id session)))
    (or (and (buffer-live-p shell) (buffer-local-value 't3-shell-lifecycle--changing-ref shell))
        (and id (t3-shell-workspace--held-p (t3-shell-session-env session) id)))))

(defun t3-shell-workspace--check-free (env id)
  "Signal a `user-error' while thread ID's checkout, or a prompt for it, moves.
Its server is ENV."
  (when (t3-shell-workspace--held-p env id) (user-error "Wait for the checkout to change"))
  (mapc #'t3-shell-workspace--check-still (t3-shell-workspace--sessions env id)))

(defun t3-shell-workspace--hold (env id change)
  "Hold the prompts of thread ID on ENV while CHANGE runs.
CHANGE is called with a function that ends the hold.  Refuse when a prompt is
on its way, or another change."
  (t3-shell-workspace--check-free env id)
  (let* ((thread (cons env id))
         (release (lambda () (setq t3-shell-workspace--changing (delq thread t3-shell-workspace--changing)))))
    (push thread t3-shell-workspace--changing)
    (condition-case err (funcall change release)
      ((error quit) (funcall release) (signal (car err) (cdr err))))))

(defun t3-shell-workspace--check-still (session)
  "Signal a `user-error' while SESSION's checkout or a prompt for it is moving."
  (when (t3-shell-workspace-changing-p session) (user-error "Wait for the checkout to change"))
  (let ((shell (t3-shell-session-buffer session)))
    (when (or (t3-shell-sending-p session)
              (and (buffer-live-p shell) (> (buffer-local-value 't3-shell-compose--sending shell) 0)))
      (user-error "Wait until T3 has your prompt"))))

(defun t3-shell-workspace--thread (env id &optional row)
  "What is known now of thread ID on ENV, or nil.
ROW stands in for an older settled thread, which only the page that lists it
knows."
  (or (seq-some (lambda (session) (and (t3-shell-session-opened session) (t3-shell-session-thread session)))
                (t3-shell-workspace--sessions env id))
      (t3-shell-row env id) row))

(defun t3-shell-workspace--place (env id &optional row)
  "Where thread ID on ENV runs: its server, project, worktree and the folder.
ROW is as in `t3-shell-workspace--thread'."
  (when-let* ((thread (t3-shell-workspace--thread env id row)))
    (list (t3-shell-env-id env) (alist-get 'projectId thread) (t3-shell-string (alist-get 'worktreePath thread))
          (alist-get 'workspaceRoot (t3-shell-project env (alist-get 'projectId thread))))))

(defun t3-shell-workspace--stay (env id &optional session row)
  "Return a function that refuses once thread ID on ENV is elsewhere.
A question about a thread takes a while to answer; call it after each one.
With SESSION, whose shell asks, that shell must stay open and what is known of
its missing folder must stay the same.  ROW is as in
`t3-shell-workspace--thread'."
  (let ((place (t3-shell-workspace--place env id row))
        (shell (and session (t3-shell-session-buffer session)))
        (folder (and session (t3-shell-workspace-missing session) (t3-shell-session-folder session))))
    (lambda ()
      (when (and shell (not (buffer-live-p shell))) (user-error "This thread's shell is closed"))
      (unless (t3-shell-env-ready-p env) (t3-shell-not-connected env))
      (unless (and place (equal place (t3-shell-workspace--place env id row))
                   (or (null folder) (equal folder (t3-shell-session-folder session))))
        (user-error "This thread's project or checkout changed meanwhile")))))

;;;; A branch changed under the thread

(defvar t3-shell-workspace--dismissed nil
  "Branch changes whose notice was put away, for this Emacs session.")

(defun t3-shell-workspace-branch-change (session)
  "The branches (LAST . NOW) when SESSION's checkout left the thread's branch.
A worktree of the thread's own does not count: nobody else switches it."
  (let* ((thread (t3-shell-session-thread session))
         (last (t3-shell-string (alist-get 'branch thread)))
         (now (t3-shell--checkout-branch session)))
    (and last now (not (equal last now)) (not (t3-shell-string (alist-get 'worktreePath thread)))
         (cons last now))))

(defun t3-shell-workspace--branch-key (session)
  (list (t3-shell-session-env-id session) (t3-shell-session-thread-id session)
        (t3-shell-workspace-branch-change session)))

(defun t3-shell-workspace--dismiss-branch (session)
  "Put SESSION's notice away until its checkout changes branch again."
  (push (t3-shell-workspace--branch-key session) t3-shell-workspace--dismissed)
  (t3-shell--emit "notices-changed" session))

(defun t3-shell-workspace-branch-block (session)
  "The notice that SESSION's checkout is on another branch, or nil."
  (when-let* ((change (t3-shell-workspace-branch-change session))
              ((not (t3-shell-string (alist-get 'archivedAt (t3-shell-session-thread session)))))
              ((not (member (t3-shell-workspace--branch-key session) t3-shell-workspace--dismissed))))
    (concat (t3-shell-ui--indent
             (propertize (format "Branch changed from %s to %s; the next prompt runs there" (car change) (cdr change)) 'face 'warning))
            "\n  " (t3-shell-ui-button "Restore branch" #'t3-shell-restore-branch
                                     (format "Check out %s again" (car change)))
            " " (t3-shell-ui-button "Dismiss" (lambda () (interactive) (t3-shell-workspace--dismiss-branch session))
                                    "Hide this notice and stay on this branch")
            "\n\n")))

(defun t3-shell-workspace--set-branch (session branch)
  "Note that SESSION's project checkout is on BRANCH now, or nil to ask again."
  (when (buffer-live-p (t3-shell-session-buffer session))
    (with-current-buffer (t3-shell-session-buffer session)
      ;; An answer to an earlier check is out of date.
      (setq t3-shell--branch branch t3-shell--branch-checked (if branch (float-time) 0))))
  (t3-shell--emit "branch-changed" session (list :branch branch)))

;;;###autoload
(defun t3-shell-restore-branch ()
  "Check out this thread's own branch again in its project folder.
Uncommitted changes move along, so T3 Shell asks first when there are any."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let* ((session (t3-shell-workspace--thread-session))
         (change (or (t3-shell-workspace-branch-change session) (user-error "This thread's checkout is on its branch")))
         (checkout (t3-shell--context-workspace session)))
    (when (t3-shell-string (alist-get 'archivedAt (t3-shell-session-thread session)))
      (user-error "Unarchive this thread before changing its branch"))
    (t3-shell-workspace--check-still session)
    (let ((stay (t3-shell-workspace--stay (t3-shell-session-env session) (t3-shell-session-thread-id session) session)))
      (t3-shell-session-call
       session "checkout-branch" `((checkout . ,checkout))
       (lambda (result failure)
         (if failure (message "T3: %s" failure)
           (t3-shell--continue-later #'t3-shell-workspace--restore session stay (car change) checkout
                                     (t3-shell-string (alist-get 'refName result))
                                     (t3-shell-truthy (alist-get 'dirty result)))))))))

(defun t3-shell-workspace--restore (session stay branch checkout current dirty)
  "Put SESSION's CHECKOUT, now on branch CURRENT, back on BRANCH.
STAY refuses once the thread is elsewhere.  DIRTY says that the checkout has
uncommitted changes."
  (funcall stay)
  (if (equal current branch) (progn (t3-shell-workspace--set-branch session branch) (message "Already on %s" branch))
    (when (or (not dirty)
              (prog1 (yes-or-no-p
                      (format "You have uncommitted changes.  They move to %s, or stop the switch if they conflict.  Switch? "
                              branch))
                (funcall stay)))
      (let* ((env (t3-shell-session-env session)) (id (t3-shell-session-thread-id session))
             (place (t3-shell-workspace--place env id)))
        (t3-shell-workspace--change
         session "restore-branch"
         `((checkout . ,checkout) (current . ,(or current :null)) (branch . ,branch) ,@(and dirty '((dirty . t))))
         (lambda (result failure)
           (if failure (message "T3: %s" failure)
             (let ((now (alist-get 'refName result)))
               ;; The thread can run elsewhere by now.
               (t3-shell-workspace--set-branch session (and (equal place (t3-shell-workspace--place env id)) now))
               (message "Back on %s" now)))))))))

;;;; Another branch or checkout

(defun t3-shell-workspace--change (session method params callback)
  "Change SESSION's checkout with METHOD and PARAMS; hold prompts meanwhile.
When another thread works there, ask first.  CALLBACK receives (RESULT
FAILURE), and is not called when you decline."
  (let* ((env (t3-shell-session-env session)) (id (t3-shell-session-thread-id session))
         (stay (t3-shell-workspace--stay env id session)))
    (funcall stay)
    (t3-shell-workspace--hold
     env id
     (lambda (release)
       (t3-shell-session-call
        session method params
        (lambda (result failure)
          (funcall release)
          (if-let* ((title (t3-shell-string (alist-get 'working result))))
              (t3-shell--continue-later
               (lambda ()
                 (funcall stay)
                 (when (yes-or-no-p (format "\"%s\" is working in this checkout.  Change its branch anyway? " title))
                   (funcall stay)
                   (t3-shell-workspace--change session method (append (assq-delete-all 'busy (copy-sequence params))
                                                                         ;; The answer is about this turn, not one after it.
                                                                         `((busy . ,(alist-get 'turn result)))) callback))))
            (funcall callback result failure))))))))

(defun t3-shell-workspace--changed (session callback)
  "A callback that shows where SESSION runs now, or passes it to CALLBACK."
  (lambda (result failure)
    (let ((branch (alist-get 'refName result)) (path (t3-shell-string (alist-get 'worktreePath result))))
      (unless failure (t3-shell-workspace--set-branch session nil))
      (cond (callback (funcall callback branch failure))
            (failure (message "T3: %s" failure))
            (t (message "This thread now runs on %s%s" branch (if path (concat " in " (abbreviate-file-name path)) "")))))))

(defun t3-shell-workspace-choose-branch (&optional callback)
  "Put this started thread on another branch, or in the worktree that has it.
CALLBACK, when given, receives (BRANCH FAILURE)."
  (let* ((session (t3-shell-workspace--thread-session))
         (checkout (t3-shell--context-workspace session))
         (stay (t3-shell-workspace--stay (t3-shell-session-env session) (t3-shell-session-thread-id session) session)))
    (t3-shell-workspace--check-still session)
    (t3-shell-session-call
     session "thread-list-refs" `((checkout . ,checkout))
     (lambda (refs failure)
       (cond
        (failure (if callback (funcall callback nil failure) (message "T3: %s" failure)))
        ((null refs) (message "T3 lists no branches for this checkout"))
        (t (t3-shell--continue-later #'t3-shell-workspace--pick-branch session stay checkout (append refs nil) callback)))))))

(defun t3-shell-workspace--pick-branch (session stay checkout refs callback)
  "Ask which of REFS SESSION, in CHECKOUT, continues on.
STAY refuses once the thread is elsewhere.  CALLBACK is that of
`t3-shell-workspace-choose-branch'."
  (funcall stay)
  (let* ((branches (mapcar (lambda (ref) (cons (t3-shell-lifecycle-ref-label ref) ref)) refs))
         (choices `(("New branch…" . new) ,@branches))
         (default (car (seq-find (lambda (choice) (t3-shell-truthy (alist-get 'current (cdr choice)))) branches)))
         (choice (cdr (assoc (t3-shell-read-choice (format-prompt "Continue this thread on" default)
                                                   (t3-shell-table-in-order choices) nil default)
                             choices)))
         (name (and (eq choice 'new) (read-string "New branch: "))))
    (funcall stay)
    (if name (t3-shell-workspace--new-branch session checkout name callback)
      (t3-shell-workspace--change
       session "thread-switch-ref"
       `((checkout . ,checkout) (refName . ,(alist-get 'name choice))
         ,@(and (t3-shell-truthy (alist-get 'isRemote choice)) '((remote . t)))
         ;; Mentions were searched in the current checkout; T3 refuses to move them elsewhere.
         ,@(and (> (t3-shell-lifecycle--mention-count session) 0) '((keepCheckout . t))))
       (t3-shell-workspace--changed session callback)))))

(defun t3-shell-workspace-read-branch (session)
  "Read the name of a new branch for SESSION's started thread."
  (t3-shell-workspace--check-still session)
  (let ((stay (t3-shell-workspace--stay (t3-shell-session-env session) (t3-shell-session-thread-id session) session)))
    (prog1 (read-string "New branch: ") (funcall stay))))

(defun t3-shell-workspace-create-branch (name &optional callback)
  "Create branch NAME for this started thread and switch its checkout to it.
CALLBACK, when given, receives (BRANCH FAILURE)."
  (let ((session (t3-shell-workspace--thread-session)))
    (t3-shell-workspace--new-branch session (t3-shell--context-workspace session) name callback)))

(defun t3-shell-workspace--new-branch (session checkout name callback)
  "Create branch NAME in SESSION's CHECKOUT; CALLBACK as in the command."
  (when (string-blank-p name) (user-error "Enter a branch name"))
  (t3-shell-workspace--change session "thread-create-ref" `((checkout . ,checkout) (refName . ,name))
                              (t3-shell-workspace--changed session callback)))

;;;; Another project

(defun t3-shell-workspace--able-p (env capability)
  (t3-shell-truthy (alist-get capability (t3-shell-env-capabilities env))))

(defun t3-shell-workspace--relocatable-p (env row)
  "Non-nil when the server ENV can give the thread ROW another folder."
  (and (t3-shell-workspace--able-p env 'workspaceMoves)
       (not (equal "subagent" (alist-get 'relationshipToParent (alist-get 'lineage row))))
       (not (t3-shell-string (alist-get 'archivedAt row)))
       (member (alist-get 'state (alist-get 'handoff row)) '(nil "failed"))))

(defun t3-shell-workspace-movable-p (env row)
  "Non-nil when the server ENV can move the thread ROW to another project."
  (and (t3-shell-workspace--relocatable-p env row)
       (not (t3-shell-truthy (alist-get 'sideChat (alist-get 'lineage row))))))

(defun t3-shell-workspace-promotable-p (env row)
  "Non-nil when the thread ROW of ENV is in no project and can become one."
  (and (t3-shell-workspace--able-p env 'projectFromScratch)
       (t3-shell-string (alist-get 'worktreePath row))
       (not (t3-shell-truthy (alist-get 'sideChat (alist-get 'lineage row))))
       (t3-shell-truthy (alist-get 'scratch (t3-shell-project env (alist-get 'projectId row))))))

(defun t3-shell-workspace--check-idle (row)
  "Signal a `user-error' while the thread ROW works."
  (when (memq (car (t3-shell-row-status row)) '(working blocked))
    (user-error "Finish or stop the thread's current work before moving it")))

(defun t3-shell-workspace--moved (env id)
  "Forget what an open shell of thread ID on ENV knew of its old place."
  (dolist (session (t3-shell-workspace--sessions env id))
    (when (buffer-live-p (t3-shell-session-buffer session))
      (with-current-buffer (t3-shell-session-buffer session)
        (setq t3-shell--launch-options nil t3-shell--options-requested nil)))
    ;; T3 made sure of the new folder.
    (when-let* ((folder (t3-shell-session-folder session)))
      (setf (t3-shell-session-folder session) (cons (car folder) 'present)))
    (t3-shell-workspace--set-branch session nil)))

(defun t3-shell-workspace--relocate (env id method params done &optional row)
  "Give thread ID on ENV another place with METHOD and PARAMS.
Its prompts wait meanwhile.  DONE receives the result.  ROW is as in
`t3-shell-workspace--thread'."
  (let ((thread (t3-shell-workspace--thread env id row)))
    (t3-shell-workspace--hold
     env id
     (lambda (release)
       (t3-shell-thread-call
        env id method
        ;; T3 has no such check: another client can move the thread too.
        `((projectId . ,(alist-get 'projectId thread)) (worktreePath . ,(or (t3-shell-string (alist-get 'worktreePath thread)) :null))
          ,@params)
        (lambda (result failure)
          (funcall release)
          (if failure (message "T3: %s" failure)
            (t3-shell-workspace--moved env id)
            (funcall done result))))))))

(defun t3-shell-workspace--move (env id target stay &optional row)
  "Move thread ID on ENV to TARGET, a destination of T3's threads.moveWorkspace.
STAY refuses once the thread is elsewhere.  ROW is as in
`t3-shell-workspace--thread'."
  (funcall stay)
  (t3-shell-workspace--relocate
   env id "thread-move-workspace" `((target . ,target))
   (lambda (result)
     (let ((project (t3-shell-project-name env (alist-get 'projectId result)))
           (folder (abbreviate-file-name (alist-get 'cwd result))))
       (pcase (alist-get 'type target)
         ("scratch" (message "This thread now runs without a project, in %s" folder))
         ("project-directory" (message "Project %s and all its threads now use %s" project folder))
         (_ (message "This thread now runs in %s, in %s" project folder)))))
   row))

(defun t3-shell-workspace-move-to-project (env row &optional session)
  "Choose the project that the thread ROW of ENV belongs to, or none.
The conversation goes along; files stay in their folder.  SESSION is that of
the shell that asks, if one does."
  (unless (t3-shell-workspace-movable-p env row)
    (user-error (if (t3-shell-workspace--able-p env 'workspaceMoves) "This thread cannot change projects"
                  "This T3 server cannot move threads between projects")))
  (t3-shell-workspace--check-idle row)
  (t3-shell-workspace--check-free env (alist-get 'id row))
  (let* ((id (alist-get 'id row))
         (stay (t3-shell-workspace--stay env id session row))
         (project (alist-get 'projectId row))
         (in-root (not (t3-shell-string (alist-get 'worktreePath row))))
         (none (t3-shell-truthy (alist-get 'scratch (t3-shell-project env project))))
         (places (seq-filter (lambda (place)
                               (and (eq env (car place))
                                    (if (cdr place) (not (and in-root (equal project (cdr place)))) (not none))))
                             (t3-shell-checkouts t)))
         (target (t3-shell-read-checkout "Move thread to project: " places)))
    (funcall stay)
    ;; A single choice is not asked for.
    (when (or (cdr places) (yes-or-no-p (format "Move this thread to %s? "
                                                (if (cdr target) (t3-shell-project-name env (cdr target)) "no project"))))
      (t3-shell-workspace--move env id
                                (if (cdr target) `((type . "project") (projectId . ,(cdr target))) '((type . "scratch")))
                                stay row))))

(defun t3-shell-workspace-promote (env row)
  "Make the folder of the thread ROW of ENV, which has no project, a project."
  (unless (t3-shell-workspace-promotable-p env row)
    (user-error "Only a thread without a project, in its own folder, can become one"))
  (t3-shell-workspace--check-idle row)
  (t3-shell-workspace--relocate env (alist-get 'id row) "project-promote" nil
                                (lambda (_) (message "\"%s\" is a project now" (alist-get 'title row)))
                                row))

(defun t3-shell-workspace--row (session)
  "SESSION's row, which says more than the open thread, or its thread."
  (or (t3-shell-session-row session) (t3-shell-session-thread session)))

;;;###autoload
(defun t3-shell-turn-into-project ()
  "Make the folder of this thread, which has no project, a project of its own.
The other threads in that folder go along."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let ((session (t3-shell-workspace--thread-session)))
    (t3-shell-workspace-promote (t3-shell-session-check-server session) (t3-shell-workspace--row session))))

;;;; A missing folder

(defun t3-shell-workspace--folder-failure (session)
  "What ended SESSION's last turn when its folder was gone, or nil.
It is (PATH . FAILURE), for the folder the thread still runs in."
  (when-let* ((missing (alist-get 'missingWorkspace (t3-shell-session-projection session)))
              (path (alist-get 'path missing))
              ((equal path (t3-shell--context-workspace session))))
    (cons path (alist-get 'failure missing))))

(defun t3-shell-workspace-missing (session)
  "The folder of SESSION's thread when it is gone, or nil."
  (when-let* ((failure (t3-shell-workspace--folder-failure session))
              (known (t3-shell-session-folder session))
              ((equal failure (car known)))
              ((memq (cdr known) '(checking missing))))
    (car failure)))

(defun t3-shell-workspace--look (session &optional done)
  "Ask T3 whether SESSION's folder is there; DONE is called with the answer.
That is `missing', `present' or `unknown'.  A prompt is held back only while
the folder is missing or being looked at."
  (when-let* ((failure (t3-shell-workspace--folder-failure session)))
    (let ((before (t3-shell-session-folder session)) (look (cons failure 'checking)))
      (setf (t3-shell-session-folder session) look)
      (condition-case err
          (t3-shell-session-call
           session "workspace-folder" `((checkout . ,(car failure)))
           (lambda (result problem)
             ;; Another look, or a move, can have come since.
             (when (eq look (t3-shell-session-folder session))
               (let ((state (cond (problem 'unknown) ((t3-shell-truthy (alist-get 'missing result)) 'missing) (t 'present))))
                 (setf (t3-shell-session-folder session) (cons failure state))
                 (t3-shell--emit "notices-changed" session)
                 (when done (funcall done state))))))
        ((error quit) (setf (t3-shell-session-folder session) before) (signal (car err) (cdr err))))
      (when (eq look (t3-shell-session-folder session)) (t3-shell--emit "notices-changed" session)))))

(defun t3-shell-workspace-follow (session)
  "Look at SESSION's folder once after each turn that failed for want of it."
  (when-let* ((failure (t3-shell-workspace--folder-failure session))
              ((not (equal failure (car (t3-shell-session-folder session)))))
              ((t3-shell-env-ready-p (t3-shell-session-env session))))
    (t3-shell-workspace--look session)))

(defun t3-shell-workspace-check-folder (session)
  "Refuse to run SESSION's agent while its folder is missing or changes."
  (when (t3-shell-workspace-changing-p session) (user-error "Still changing checkout; nothing was sent"))
  (when-let* ((path (t3-shell-workspace-missing session)))
    (user-error (if (t3-shell-workspace--looking-p session) "Still looking for this thread's folder %s; nothing was sent"
                  "This thread's folder %s is missing; nothing was sent")
                (abbreviate-file-name path))))

(defun t3-shell-workspace--looking-p (session)
  "Non-nil while T3 looks for SESSION's folder."
  (eq 'checking (cdr (t3-shell-session-folder session))))

(defun t3-shell-workspace--in-root-p (session)
  "Non-nil when SESSION runs in the folder of its project, not one of its own."
  (let ((thread (t3-shell-session-thread session)))
    (not (or (t3-shell-string (alist-get 'worktreePath thread))
             (t3-shell-truthy (alist-get 'scratch (t3-shell-project (t3-shell-session-env session)
                                                                    (alist-get 'projectId thread))))))))

(defun t3-shell-workspace-folder-choices (session)
  "What can be done about SESSION's missing folder, as (LABEL COMMAND) lists."
  (when (and (t3-shell-workspace-missing session) (not (t3-shell-workspace--looking-p session)))
    (let ((env (t3-shell-session-env session)) (row (t3-shell-workspace--row session)))
      (append (when (t3-shell-workspace--relocatable-p env row)
                `((,(if (t3-shell-workspace--in-root-p session) "Change project folder" "Choose folder")
                   t3-shell-choose-folder)))
              (when (t3-shell-workspace-movable-p env row) '(("Continue without project" t3-shell-leave-project)))
              '(("Check again" t3-shell-check-folder))))))

(defun t3-shell-workspace-folder-block (session)
  "The notice that the folder of SESSION's thread is missing, or nil."
  (when-let* ((path (t3-shell-workspace-missing session)))
    (if (t3-shell-workspace--looking-p session)
        (concat (t3-shell-ui--indent (propertize (concat "Looking for the workspace folder " (abbreviate-file-name path)) 'face 't3-shell-dim)) "\n\n")
      (concat (t3-shell-ui--indent (propertize (concat "✗ Workspace folder missing: " (abbreviate-file-name path)) 'face 't3-shell-failed))
              "\n  "
              (mapconcat (lambda (choice) (apply #'t3-shell-ui-button choice)) (t3-shell-workspace-folder-choices session) " ")
              "\n\n"))))

(defun t3-shell-workspace--missing-session ()
  "The session here whose folder is missing, or signal a `user-error'."
  (let ((session (t3-shell-workspace--thread-session)))
    (unless (t3-shell-workspace-missing session) (user-error "This thread's folder is not missing"))
    (when (t3-shell-workspace--looking-p session) (user-error "T3 is still looking for this thread's folder"))
    (t3-shell-workspace--check-still session)
    session))

;;;###autoload
(defun t3-shell-check-folder ()
  "Look again whether this thread's missing folder is back."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (t3-shell-workspace--look (t3-shell-workspace--missing-session)
                            (lambda (state)
                              (message (pcase state
                                         ('missing "The folder is still missing")
                                         ('present "The folder is back")
                                         (_ "T3 could not look; you can send again"))))))

;;;###autoload
(defun t3-shell-choose-folder ()
  "Choose another folder on the server for this thread, whose folder is gone.
A thread in its project's folder changes the folder of the whole project."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let* ((session (t3-shell-workspace--missing-session))
         (env (t3-shell-session-check-server session))
         (id (t3-shell-session-thread-id session))
         (whole (t3-shell-workspace--in-root-p session))
         (stay (t3-shell-workspace--stay env id session)))
    (unless (t3-shell-workspace--relocatable-p env (t3-shell-workspace--row session))
      (user-error "This T3 server cannot give the thread another folder"))
    (t3-shell-workspace--browse
     env (or (file-name-directory (directory-file-name (t3-shell-workspace-missing session))) "~/")
     (if whole "Folder for this whole project" "Folder for this thread") stay
     (lambda (path)
       (t3-shell-workspace--move env id `((type . ,(if whole "project-directory" "directory")) (path . ,path)) stay)))))

(defun t3-shell-workspace--browse (env path what stay use)
  "Browse the folders of server ENV from PATH; call USE with the chosen one.
WHAT says in the prompt what the folder is for.  STAY refuses once the thread
is elsewhere."
  (funcall stay)
  (t3-shell-request
   env "project-browse" `((path . ,path))
   (lambda (listing failure)
     (t3-shell--continue-later
      (lambda ()
        (funcall stay)
        (if failure
            (t3-shell-workspace--browse env (read-string (format "%s  Browse from: " failure) "~/") what stay use)
          (let* ((folder (alist-get 'parentPath listing))
                 (entries (mapcar (lambda (entry) (cons (concat (alist-get 'name entry) "/") (alist-get 'fullPath entry)))
                                  (alist-get 'entries listing)))
                 (choice (t3-shell-read-choice (format "%s, in %s: " what folder)
                                               (append '("Use this folder" "Go to another path") (mapcar #'car entries)))))
            (pcase choice
              ("Use this folder" (funcall use (directory-file-name folder)))
              ("Go to another path" (t3-shell-workspace--browse env (read-string "Browse from: " folder) what stay use))
              (_ (t3-shell-workspace--browse env (file-name-as-directory (cdr (assoc choice entries))) what stay use))))))))))

;;;###autoload
(defun t3-shell-leave-project ()
  "Continue this thread, whose folder is gone, in an empty folder of its own."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let* ((session (t3-shell-workspace--missing-session)) (env (t3-shell-session-check-server session))
         (id (t3-shell-session-thread-id session)) (stay (t3-shell-workspace--stay env id session)))
    (unless (t3-shell-workspace-movable-p env (t3-shell-workspace--row session))
      (user-error "This thread cannot leave its project"))
    (when (yes-or-no-p "Continue in an empty folder, without the project?  The conversation stays. ")
      (t3-shell-workspace--move env id '((type . "scratch")) stay))))

;;;; Setting up a new worktree

(defun t3-shell-workspace-setup (session)
  "The setup of SESSION's worktree that is worth a notice, or nil.
One that failed is, until the next prompt."
  (when-let* ((setup (t3-shell-session-setup session)))
    (let ((ended (t3-shell-string (alist-get 'endedAt setup))))
      (and (pcase (alist-get 'phase setup)
             ((or "running" "failed") t)
             ("done" (alist-get 'step setup)))
           (not (and ended
                     (seq-some (lambda (run) (string> (or (t3-shell-string (alist-get 'requestedAt run)) "") ended))
                               (alist-get 'runs (t3-shell-session-projection session)))))
           setup))))

(defconst t3-shell-workspace--setup-echo
  (cons "\\(?:\\`\\|[ \t]\\)\\(?:( __t3_command=\\$(\\|__t3_command='\\)"
        "eval \"\\${__t3_command%_}\"\\(?: )\\(?:; printf '[^' ]\\{0,60\\}%s\\\\n' \"\\$\\?\"\\(?:; unset __t3_command\\)?\\)?\\)?")
  "How the command that T3 wraps a setup script in begins and ends.")

(defun t3-shell-workspace--setup-output (lines)
  "LINES, the last output of a setup script, without the command T3 typed.
The terminal echoes that command, broken where its line was full.  Only a
whole one goes, or its first line until the rest is there."
  (pcase-let* ((lines (mapcar #'ansi-color-filter-apply lines)) (`(,begin . ,end) t3-shell-workspace--setup-echo)
               (first (seq-position lines nil (lambda (line _) (string-match-p begin line)))))
    (if (null first) lines
      (let* ((rest (nthcdr first lines)) (text (string-join rest)) (start 0)
             (stop (if (string-match end text) (match-end 0) 1)))
        (append (take first lines)
                (seq-drop-while (lambda (line) (prog1 (< start stop) (cl-incf start (length line)))) rest))))))

(defun t3-shell-workspace-setup-block (session)
  "The step, output and outcome of setting up SESSION's worktree, or nil."
  (when-let* ((setup (t3-shell-workspace-setup session)))
    (let* ((phase (alist-get 'phase setup)) (step (t3-shell-string (alist-get 'step setup)))
           (failure (t3-shell-string (alist-get 'error setup)))
           (running (equal "running" phase))
           ;; What a failure left is all there, whatever it looks like.
           (line (lambda (text)
                   (let ((text (ansi-color-filter-apply text)))
                     (propertize (concat "    " (if running (t3-shell-ui--first-line text 120) (replace-regexp-in-string "\n" "\n    " text)) "\n")
                                 'wrap-prefix "    ")))))
      (concat "  "
              (pcase phase
                ("running" (concat (t3-shell-ui--icon "running") " Setting up the worktree"))
                ("failed" (propertize (concat "✗ Worktree setup failed" (and step " at")) 'face 't3-shell-failed))
                (_ (propertize "⚠ The worktree is ready, but its setup failed at" 'face 'warning)))
              (if step (concat ": " step) "")
              ;; T3 repeats the detail of a failed step in the failure.
              (if-let* (((not failure)) (detail (t3-shell-string (alist-get 'detail setup)))) (concat "  " detail) "")
              "\n"
              (if failure (funcall line failure) "")
              (propertize (mapconcat line (if running (t3-shell-workspace--setup-output (alist-get 'tail setup)) (alist-get 'tail setup)) "") 'face 't3-shell-dim)
              (if (t3-shell-truthy (alist-get 'cancellable setup))
                  (concat "  " (t3-shell-ui-button "Cancel setup" #'t3-shell-cancel-setup) "\n")
                "")
              "\n"))))

;;;###autoload
(defun t3-shell-cancel-setup ()
  "Stop setting up this thread's new worktree.  Its turn ends with it."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (let ((session (t3-shell-workspace--thread-session)))
    (unless (t3-shell-truthy (alist-get 'cancellable (t3-shell-workspace-setup session)))
      (user-error "No worktree is being set up for this thread, or its agent has started"))
    (when (or (not t3-shell-confirm-interrupt) (y-or-n-p "Stop setting up this worktree? "))
      (t3-shell-session-call
       session "worktree-setup-cancel" nil
       (lambda (result failure)
         (message "T3: %s" (cond (failure)
                                 ((t3-shell-truthy (alist-get 'cancelled result)) "the setup was cancelled")
                                 (t "the setup can no longer be cancelled"))))))))

(provide 't3-shell-workspace)
;;; t3-shell-workspace.el ends here
