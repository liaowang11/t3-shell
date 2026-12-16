;;; shell-subagent-attention.el --- T3 Shell: nested subagent attention -*- lexical-binding: t; -*-
;; The scripted agent delegates through T3's delegate_task tool: parent > Child A > Child B.
;; A grandchild's approval flags Child A and the parent (stock threadShell pendingSubagentRequests);
;; a grandchild's ordinary question flags no one, since its coordinator answers it. The parent's
;; shell shows stock's "Approval needed from Child B" card and answers it.
(eval-and-compile (load (expand-file-name "shell-sidebar-lib" (file-name-directory (macroexp-file-name))) nil t))

(defun t3-nest-test-row (env title)
  (seq-find (lambda (row) (equal title (alist-get 'title row))) (t3-shell-row-list env)))

(defun t3-nest-test-line (sidebar title)
  "SIDEBAR's row TITLE: its title line and the next one."
  (when (t3-sidebar-test-goto sidebar title)
    (with-current-buffer sidebar (buffer-substring-no-properties (line-beginning-position) (line-end-position 2)))))

(defun t3-nest-test-indent (sidebar title)
  (when (t3-sidebar-test-goto sidebar title)
    (with-current-buffer sidebar (string-search title (buffer-substring-no-properties (line-beginning-position) (line-end-position))))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_NEST_ROOT")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t))
          (sidebar (t3-shell-sidebar))
          (header (lambda (buffer) (with-current-buffer buffer (substring-no-properties (t3-shell--header-line))))))
     ;; Approval: the supervised grandchild asks to run a command.
     (t3-shell-test-type shell "nest: approval")
     (t3-shell-test-wait "Child B's approval"
                         (lambda () (alist-get 'pendingRuntimeRequest (t3-nest-test-row env "Child B"))) 120)
     (let* ((parent (t3-shell-session-row (t3-shell-test-session shell)))
            (child-a (t3-nest-test-row env "Child A"))
            (child-b (t3-nest-test-row env "Child B")))
       (unless (equal "mcp" (alist-get 'creationSource child-b)) (error "Child B is not a T3 subagent: %S" child-b))
       (unless (equal (alist-get 'id child-a) (alist-get 'parentThreadId (alist-get 'lineage child-b)))
         (error "Child B is not Child A's subagent"))
       (t3-shell-test-wait "the flags on Child A and the parent"
                           (lambda () (and (equal "approval" (alist-get 'attention (t3-nest-test-row env "Child A")))
                                           (equal "approval" (alist-get 'attention (t3-shell-session-row (t3-shell-test-session shell)))))) 30)
       (ignore parent))
     (princ "Child B's approval flagged Child A and the parent.\n")
     ;; Sidebar: one family under Needs input, children nested, stock's wording, counted once.
     (t3-sidebar-test-wait-section sidebar "nest: approval" 'attention)
     (dolist (title '("nest: approval" "Child A"))
       (t3-sidebar-test-in sidebar title #'t3-shell-sidebar-toggle-group))
     (dolist (title '("Child A" "Child B"))
       (unless (eq 'attention (t3-sidebar-test-section sidebar title)) (error "%s left its family" title)))
     (unless (< (t3-nest-test-indent sidebar "nest: approval") (t3-nest-test-indent sidebar "Child A")
                (t3-nest-test-indent sidebar "Child B"))
       (error "The children are not nested: %S" (with-current-buffer sidebar (buffer-string))))
     (let ((line (t3-nest-test-line sidebar "nest: approval")))
       (unless (and (string-match-p "Approval" line) (string-match-p "Subagent needs approval" line))
         (error "The parent's row: %S" line)))
     (when (t3-shell-test-text sidebar "side chat") (error "The sidebar calls a subagent a side chat"))
     (unless (string-search "1 need you" (with-current-buffer sidebar header-line-format))
       (error "The sidebar header: %S" (with-current-buffer sidebar header-line-format)))
     (princ "The sidebar lists the family once under Needs input: Child A and Child B under the parent, \"Subagent needs approval\".\n")
     ;; The parent's shell names the child that waits, as stock's child-input line.
     (unless (string-search "Subagent needs approval: Child B" (funcall header shell))
       (error "The parent's header: %S" (funcall header shell)))
     ;; Stock's "Approval needed from Child B" card in the parent: answer it there; Child B resumes.
     (t3-shell-test-wait "the child's card in the parent" (lambda () (t3-shell-test-text shell "Approval needed from Child B")) 60)
     (unless (t3-shell-test-text shell "touch nested-file") (error "The card lacks the command"))
     (t3-stock-snap "01-nested-approval" :path (t3-shell-test-web-path shell) :waitText "Approval needed from Child B")
     (with-current-buffer shell (t3-shell-jump-to-request))
     (unless (eq 'child-permission (get-text-property (with-current-buffer shell (point)) 't3-shell-request-kind shell))
       (error "Point is not on the child's card"))
     (t3-shell-test-key shell "y")
     (t3-shell-test-wait "the approved command"
                         (lambda () (file-exists-p (expand-file-name "nested-file" (getenv "T3_TEST_NEST_ROOT")))) 60)
     (t3-shell-test-wait "Child B to finish" (lambda () (equal "completed" (alist-get 'status (t3-nest-test-row env "Child B")))) 90)
     (t3-shell-test-wait "the flags to clear"
                         (lambda () (not (or (alist-get 'attention (t3-nest-test-row env "Child A"))
                                             (alist-get 'attention (t3-shell-session-row (t3-shell-test-session shell))))))
                         90)
     (t3-shell-test-wait "the card to go" (lambda () (not (t3-shell-test-text shell "Approval needed from"))) 30)
     (when (t3-shell-find-session env (alist-get 'id (t3-nest-test-row env "Child B")))
       (error "Child B's detail stayed open after its request settled"))
     (princ "y on the \"Approval needed from Child B\" card in the parent accepted Child B's request; Child B ran the command and finished, and the flags and the card cleared.\n")
     (t3-shell-test-wait "Needs input to empty" (lambda () (not (t3-shell-test-text sidebar "Needs input"))) 30)
     (when (string-search "Subagent needs" (funcall header shell)) (error "The parent still names a waiting child"))
     (princ "Needs input emptied.\n")
     ;; Question: the grandchild asks; its coordinator answers, so nothing is flagged or counted.
     (let ((asker (t3-shell-new env project '(:runtime-mode "full-access") t)))
       (t3-shell-test-type asker "nest: question")
       (t3-shell-test-wait "Child QB's question"
                           (lambda () (equal "user_input" (alist-get 'kind (alist-get 'pendingRuntimeRequest (t3-nest-test-row env "Child QB")))))
                           120)
       (t3-shell-test-wait "the coordinator's wake turn" (lambda () (alist-get 'latestRunCompletedAt (t3-nest-test-row env "Child QA"))) 60)
       (sit-for 2)
       (let ((parent (t3-shell-session-row (t3-shell-test-session asker))))
         (unless (equal "user_input" (alist-get 'kind (alist-get 'pendingRuntimeRequest (t3-nest-test-row env "Child QB"))))
           (error "Child QB's question went away"))
         (when (alist-get 'attention parent) (error "The question flagged the parent: %S" (alist-get 'attention parent)))
         (when (alist-get 'attention (t3-nest-test-row env "Child QA")) (error "The question flagged Child QA")))
       (when (eq 'attention (t3-sidebar-test-section sidebar "nest: question")) (error "The question parent is under Needs input"))
       (dolist (title '("nest: question" "Child QA"))
         (t3-sidebar-test-in sidebar title #'t3-shell-sidebar-toggle-group))
       (unless (eq (t3-sidebar-test-section sidebar "nest: question") (t3-sidebar-test-section sidebar "Child QB"))
         (error "Child QB left its family"))
       (when (string-search "need you" (with-current-buffer sidebar header-line-format))
         (error "The sidebar counts the question: %S" (with-current-buffer sidebar header-line-format)))
       (unless (string-search "Subagent needs input: Child QB" (funcall header asker))
         (error "The parent's header: %S" (funcall header asker)))
       (princ "Child QB's question flagged neither Child QA nor the parent and counted for no one; the parent's shell names it (stock \"Subagent needs input\").\n")
       (t3-stock-snap "02-nested-question" :path (t3-shell-test-web-path asker) :waitText "Subagent needs input"))
     (princ "PASS shell-subagent-attention\n"))))
