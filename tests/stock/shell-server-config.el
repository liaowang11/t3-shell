;;; shell-server-config.el --- Project listing and launch defaults against stock T3 -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect t))
          (root (file-truename (getenv "T3_TEST_CONFIG_PROJECT")))
          (projects (t3-shell-request-sync env "projects" nil 10))
          (entry (seq-find (lambda (candidate) (equal root (alist-get 'workspaceRoot candidate))) projects))
          (project (or (alist-get 'id entry) (error "Projects omitted the fixture checkout: %S" projects))))
     (let* ((options (t3-shell-request-sync env "launch-options" `((projectId . ,project)) 10))
            (defaults (alist-get 'defaults options)))
       (unless (and (equal "approval-required" (alist-get 'runtimeMode defaults))
                    (equal "worktree" (alist-get 'workspaceMode defaults))
                    (eq :false (alist-get 'startFromOrigin defaults)))
         (error "Launch options did not inherit the fixture settings: %S" options)))
     (t3-shell-test-wait
      "the missing Codex provider banner"
      (lambda ()
        (seq-some (lambda (banner) (equal "codex" (alist-get 'instanceId banner)))
                  (t3-shell-provider-banners env)))
      10)
     (princ "Projects, launch defaults, and the provider banner loaded from server configuration.\n"))))
