;;; shell-workflows.el --- T3 Shell follows and answers stock workflow runs -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-sidebar)
(require 't3-shell-workflows)

(defun t3-flow-stock--start (workflow key &optional input)
  "Start WORKFLOW with KEY and INPUT through T3's own command."
  (with-temp-buffer
    (unless (eql 0 (call-process (getenv "T3_TEST_START_FLOW") nil t nil workflow "--key" key "--input" (or input "{}")))
      (error "start failed: %s" (buffer-string)))))

(defun t3-flow-stock--wait (buffer text)
  "Wait until BUFFER shows TEXT, reading it again now and then."
  (let ((next 0))
    (t3-shell-test-wait text (lambda ()
                               (when (> (float-time) next)
                                 (setq next (+ 1 (float-time)))
                                 (with-current-buffer buffer (t3-shell-dashboard-refresh)))
                               (t3-shell-test-text buffer text)))))

(defun t3-flow-stock--at (text)
  (goto-char (point-min)) (search-forward text) (beginning-of-line))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect)) list page)
     (t3-shell-sidebar-mode-line-mode 1)
     (unless (zerop (t3-shell-workflow-needs env)) (error "Something waits before anything runs"))
     (t3-shell-workflows env)
     (setq list (current-buffer))
     (t3-flow-stock--wait list "release.ts")
     (unless (t3-shell-test-text list "No runs yet") (error "The list is not empty"))
     (princ "The definitions are listed.\n")

     (t3-flow-stock--start "release" "one" "{\"name\":\"1.2\"}")
     (t3-shell-test-wait "a run that waits" (lambda () (= 1 (t3-shell-workflow-needs env))))
     (unless (string-search "1 need you" (t3-shell-sidebar--mode-line-text)) (error "The mode line does not count it"))
     (switch-to-buffer "*scratch*")
     (t3-shell-sidebar-jump-to-attention)
     (unless (eq list (window-buffer)) (error "The jump did not open the list"))
     (t3-flow-stock--wait list "Asks: Ship 1.2?")
     (princ "A run with a question counts as a thread that needs you, and the jump opens it.\n")

     (with-current-buffer list
       (t3-flow-stock--at "Release 1.2")
       (t3-shell-workflows-open)
       (setq page (window-buffer)))
     (t3-flow-stock--wait page "REVIEW-DONE")
     (with-current-buffer page
       (dolist (text '("notes" "review  agent" "Hold  Keeps it back  needs a reason"))
         (unless (t3-shell-test-text page text) (error "The run does not show %S" text)))
       (t3-flow-stock--at "✓ review  agent")
       (t3-shell-workflows-open))
     (t3-shell-test-wait "the agent's thread" (lambda () (with-current-buffer (window-buffer) (and (derived-mode-p 't3-shell-mode)
                                                                                                   (t3-shell-test-text (current-buffer) "REVIEW-DONE")))))
     (princ "A run shows its steps, and an agent's step opens its thread.\n")

     (with-current-buffer page
       (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Ship")))
         (t3-flow-stock--at "? Ship 1.2?")
         (t3-shell-workflows-answer)))
     (t3-flow-stock--wait page "shipped: 1.2")
     (t3-shell-test-wait "nothing that waits" (lambda () (zerop (t3-shell-workflow-needs env))))
     (princ "The answer let the run finish.\n")

     (t3-flow-stock--start "fragile" "two")
     (t3-shell-test-wait "a paused run" (lambda () (= 1 (t3-shell-workflow-needs env))))
     (t3-flow-stock--wait list "Paused")
     (with-temp-file (expand-file-name "ready" (getenv "FIXTURE")) (insert "yes"))
     (with-current-buffer list (t3-flow-stock--at "Paused") (t3-shell-workflows-resume))
     (t3-shell-test-wait "the resumed run's end" (lambda () (zerop (t3-shell-workflow-needs env))))
     (princ "A paused run was resumed.\n")

     (t3-flow-stock--start "release" "three" "{\"name\":\"1.3\"}")
     (t3-flow-stock--wait list "Asks: Ship 1.3?")
     (cl-letf (((symbol-function 'yes-or-no-p) #'always))
       (with-current-buffer list (t3-flow-stock--at "Release 1.3") (t3-shell-workflows-cancel)))
     (t3-flow-stock--wait list "Cancelled  Release 1.3")
     (princ "A run was cancelled.\n")

     (with-current-buffer list
       (t3-flow-stock--at "release.ts") (t3-shell-workflows-open))
     (unless (string-suffix-p "/workflows/release.ts" (or (buffer-file-name (window-buffer)) "")) (error "The definition is not open as a file"))
     (princ "A definition opens as a file.\nPASS\n"))))
