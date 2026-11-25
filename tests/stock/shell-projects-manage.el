;;; shell-projects-manage.el --- T3 Shell: create, browse, clone, copy path, several groups -*- lexical-binding: t; -*-
;; Ports the project-management branches of projects-history-main (MANAGED_PROJECT, folder
;; browsing, CLONE) to `t3-shell-projects-index': `+' creates a managed project, `B' browses the
;; server's folders and adds one, `C' clones a repository (by URL; hosted lookup needs an account)
;; with progress in the clone list, `w' copies a checkout's path, and C-u RET lists the threads of
;; several chosen groups together.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-projects)

(defun t3-manage-test-entry (index pred)
  "INDEX's first checkout entry whose project satisfies PRED."
  (seq-find (lambda (e) (funcall pred (cdr e))) (buffer-local-value 't3-shell-projects--data index)))

(defun t3-manage-test-at-root (index root)
  (t3-manage-test-entry index (lambda (p) (equal (file-truename root) (file-truename (alist-get 'workspaceRoot p))))))

(defun t3-manage-test-goto (index entry)
  (let ((row (list 'group (t3-shell-projects--key entry))))
    (with-current-buffer index
      (goto-char (point-min))
      (while (and (not (eobp)) (not (equal row (tabulated-list-get-id)))) (forward-line 1))
      (unless (equal row (tabulated-list-get-id)) (error "Row %S is not listed" row)))))

(defun t3-manage-test-listed (sidebar thread-id)
  (with-current-buffer sidebar
    (save-excursion
      (goto-char (point-min))
      (text-property-search-forward 't3-shell-sidebar-row thread-id
                                    (lambda (id entry) (and entry (equal id (alist-get 'id (cdr entry)))))))))

(defmacro t3-manage-test-answers (answers &rest body)
  "Run BODY with `read-string' and `completing-read' answering from ANSWERS in turn."
  (declare (indent 1))
  `(let ((queue ,answers))
     (cl-letf (((symbol-function 'read-string) (lambda (prompt &rest _) (or (pop queue) (error "Unexpected prompt %s" prompt))))
               ((symbol-function 'completing-read) (lambda (prompt &rest _) (or (pop queue) (error "Unexpected prompt %s" prompt)))))
       ,@body)))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (home-root (file-truename (getenv "T3_TEST_HOME")))
          (extra-root (file-truename (getenv "T3_TEST_EXTRA_PROJECT")))
          (destination (getenv "T3_TEST_CLONE_DESTINATION"))
          (title (format "Managed fixture %d" (truncate (float-time))))
          (index (save-window-excursion (t3-shell-projects-index)))
          created browsed cloned)
     (switch-to-buffer index)
     (delete-other-windows)
     (t3-shell-test-wait "the home project" (lambda () (t3-manage-test-at-root index home-root)) 30)
     ;; + creates a managed project; the open index lists it.
     (t3-manage-test-answers (list title)
       (with-current-buffer index (call-interactively #'t3-shell-projects-create)))
     (t3-shell-test-wait "the managed project" (lambda () (setq created (t3-manage-test-entry index (lambda (p) (equal title (alist-get 'title p)))))) 30)
     (unless (file-directory-p (alist-get 'workspaceRoot (cdr created))) (error "The managed project has no directory"))
     (t3-stock-snap "01-created" :path (concat "/settings/projects?project=" (url-hexify-string (t3-shell-projects--key created))))
     (princ "+ created a managed project, listed in the open index with its own directory.\n")
     ;; B browses the server's folders from the fixture's extra/, enters extra-project/ and adds it.
     (t3-manage-test-answers (list "extra-project/" "Add this folder" "Browsed project")
       (t3-shell-projects-browse env (file-name-as-directory (file-name-directory extra-root))))
     (t3-shell-test-wait "the browsed project" (lambda () (setq browsed (t3-manage-test-at-root index extra-root))) 30)
     (unless (equal "Browsed project" (alist-get 'title (cdr browsed))) (error "Browsed project title: %S" (alist-get 'title (cdr browsed))))
     (princ "B browsed the server's folders, entered extra-project/ and added it as a project.\n")
     ;; C clones the bare repository; the clone list follows T3's progress to done.
     (t3-manage-test-answers (list (getenv "T3_TEST_CLONE_SOURCE") destination "Cloned project")
       (with-current-buffer index (call-interactively #'t3-shell-projects-clone)))
     (let ((clones (get-buffer t3-shell-projects--clones-buffer-name)))
       (unless clones (error "C did not open the clone list"))
       (t3-shell-test-wait "the clone to finish"
                           (lambda () (seq-find (lambda (row) (and (equal "done" (aref (cadr row) 1))
                                                                   (equal (file-truename destination) (file-truename (aref (cadr row) 0)))))
                                                (buffer-local-value 'tabulated-list-entries clones)))
                           60)
       (t3-shell-test-wait "the Cloned message"
                           (lambda () (with-current-buffer "*Messages*" (save-excursion (goto-char (point-min)) (search-forward "T3: Cloned server-clone" nil t))))
                           20)
       (switch-to-buffer clones)
       (delete-other-windows)
       (t3-stock-snap "02-clones" :path "/")
       (switch-to-buffer index))
     (t3-shell-test-wait "the cloned project" (lambda () (setq cloned (t3-manage-test-at-root index destination))) 30)
     (let ((refs (mapcar (lambda (ref) (alist-get 'name ref))
                         (alist-get 'refs (t3-shell-request-sync env "launch-options" `((projectId . ,(alist-get 'id (cdr cloned)))) 20)))))
       (unless (and (member "main" refs) (file-directory-p (expand-file-name ".git" destination)))
         (error "The clone has refs %S" refs)))
     (unless (equal "Cloned project" (alist-get 'title (cdr cloned))) (error "Clone title: %S" (alist-get 'title (cdr cloned))))
     (princ "C cloned the repository on the server; the clone list showed it done and the index listed the project with branch main.\n")
     ;; w copies the checkout's directory.
     (t3-manage-test-goto index cloned)
     (let ((kill-ring nil) (interprogram-cut-function nil))
       (with-current-buffer index (t3-shell-projects-copy-path))
       (unless (equal (file-truename destination) (file-truename (current-kill 0 t))) (error "w copied %S" (current-kill 0 t))))
     (princ "w copied the cloned checkout's directory.\n")
     ;; C-u RET: the threads of the cloned and browsed projects together, not the home project's.
     (let* ((launch (lambda (entry name) (alist-get 'threadId (t3-shell-request-sync env "launch" `((projectId . ,(alist-get 'id (cdr entry))) (title . ,name)) 30))))
            (home-thread (funcall launch (t3-manage-test-at-root index home-root) "Home thread"))
            (clone-thread (funcall launch cloned "Clone thread"))
            (browse-thread (funcall launch browsed "Browsed thread"))
            (labels nil))
       (t3-shell-test-wait "the launched rows" (lambda () (and (t3-shell-row env clone-thread) (t3-shell-row env browse-thread) (t3-shell-row env home-thread))) 30)
       (cl-letf (((symbol-function 'completing-read-multiple)
                  (lambda (_prompt choices &rest _)
                    (setq labels (mapcar #'car choices))
                    (list (seq-find (lambda (l) (string-prefix-p "Cloned project" l)) labels)
                          (seq-find (lambda (l) (string-prefix-p "Browsed project" l)) labels)))))
         (with-current-buffer index (t3-shell-projects-open '(4))))
       (let ((scoped (window-buffer)))
         (unless (with-current-buffer scoped (derived-mode-p 't3-shell-sidebar-mode)) (error "C-u RET did not open a thread list"))
         (t3-shell-test-wait "both chosen groups' threads" (lambda () (and (t3-manage-test-listed scoped clone-thread) (t3-manage-test-listed scoped browse-thread))) 30)
         (when (t3-manage-test-listed scoped home-thread) (error "The two-group list showed the home project's thread"))
         (delete-other-windows)
         (t3-stock-snap "03-several-groups" :path "/")))
     (princ "C-u RET listed the threads of the two chosen groups together and not the third's.\n")
     (princ "PASS shell-projects-manage\n"))))
