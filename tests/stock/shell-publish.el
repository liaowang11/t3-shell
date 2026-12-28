;;; shell-publish.el --- Start Git in a folder and publish it -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lifecycle-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-git)

(defun t3-publish-act (view action answers outcome)
  "Choose ACTION in VIEW, answer its questions with ANSWERS and wait for OUTCOME.
Return the questions."
  (with-current-buffer view
    (let (asked)
      (cl-flet ((next (prompt) (push prompt asked) (if answers (pop answers) (error "Unexpected question: %s" prompt))))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt options &rest _)
                     (if (string-search "Git action" prompt) (or (car (rassoc action options)) (error "%s is not offered" action))
                       (next prompt))))
                  ((symbol-function 'read-string) (lambda (prompt &optional initial &rest _) (next (concat prompt initial))))
                  ((symbol-function 'yes-or-no-p) #'next))
          (call-interactively (key-binding (kbd "a")))
          ;; The questions come after T3 answered.
          (t3-shell-test-wait outcome (lambda () (and (not t3-shell-git--busy) (t3-shell-test-text view outcome))) 30)))
      (nreverse asked))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect)) (folder (getenv "T3_TEST_NEW_APP")) (published (getenv "T3_TEST_PUBLISHED"))
          (project (alist-get 'id (t3-shell-request-sync env "project-add" `((workspaceRoot . ,folder) (title . "New app")) 20)))
          (thread (alist-get 'threadId (t3-shell-request-sync env "launch" `((projectId . ,project) (title . "Publish")
                                                                            (workspaceStrategy (type . "root"))) 30)))
          (shell (t3-shell-open-thread env thread t)))
     (t3-shell-test-wait "thread" (lambda () (t3-shell-test-thread shell)) 15)
     (let ((view (with-current-buffer shell (t3-shell-git))))
       (t3-shell-test-wait "no repository" (lambda () (t3-shell-test-text view "no Git repository")) 15)
       (t3-publish-act view "init" '(t) "Git repository created")
       (unless (file-directory-p (expand-file-name ".git" folder)) (error "T3 started no repository"))
       (t3-shell-test-wait "repository" (lambda () (t3-shell-test-text view "publish this repository")) 15)
       (princ "A folder became a Git repository.\n")
       (t3-lc-git folder "add" "README.md")
       (t3-lc-git folder "commit" "-m" "Start")
       (t3-shell-test-key view "g")
       (t3-shell-test-wait "clean checkout" (lambda () (t3-shell-test-text view "No changes.")) 15)
       ;; A name that is taken: the outcome says so, and the name typed is offered again.
       (let ((asked (t3-publish-act view "publish" '("example/fixture" "Private" t) "the name may be taken")))
         (unless (string-search "fixture-bot/new-app" (car asked)) (error "The name did not start from the account: %S" asked)))
       (let ((asked (t3-publish-act view "publish" '("example/new-app" "Private" t) "Published example/new-app")))
         (unless (string-search "example/fixture" (car asked)) (error "The name typed before is gone: %S" asked))
         (unless (string-search "private repository github.com/example/new-app" (car (last asked)))
           (error "The confirmation does not say what happens: %S" asked)))
       (let ((bare (expand-file-name "example-new-app.git" published)))
         (unless (and (equal (t3-lc-git folder "rev-parse" "HEAD") (t3-lc-git bare "rev-parse" (concat "refs/heads/" (t3-lc-git folder "branch" "--show-current"))))
                      (equal (concat "file://" bare) (t3-lc-git folder "remote" "get-url" "origin")))
           (error "The commit was not published")))
       (t3-shell-test-wait "published status" (lambda () (t3-shell-test-text view "tracking upstream")) 15)
       (with-current-buffer view
         (when (member "publish" (alist-get 'actions t3-shell-git--status)) (error "Publishing is still offered")))
       (princ "The repository was published to the organization, its branch pushed. PASS shell-publish\n")))))
