;;; shell-server-config.el --- Project listing and launch defaults against stock T3 -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect t))
          (root (file-truename (getenv "T3_TEST_CONFIG_PROJECT"))))
     (let* ((projects (t3-shell-request-sync env "projects" nil 10))
            (entry (seq-find (lambda (candidate) (equal root (alist-get 'workspaceRoot candidate))) projects))
            (project (or (alist-get 'id entry) (error "Projects omitted the fixture checkout: %S" projects)))
            options mode-opt thought-opt)
       (t3-shell-test-wait
        "the stock server's ACP option descriptors"
        (lambda ()
          (setq options (t3-shell-request-sync env "launch-options" `((projectId . ,project)) 10))
          (let* ((model (seq-find (lambda (entry) (equal "acpStub" (alist-get 'instanceId entry)))
                                  (alist-get 'models options)))
                 (descriptors (alist-get 'optionDescriptors (alist-get 'capabilities model))))
            (setq mode-opt (seq-find (lambda (d) (equal "session_mode" (alist-get 'id d))) descriptors)
                  thought-opt (seq-find (lambda (d) (equal "thought_level" (alist-get 'id d))) descriptors))
            (and mode-opt thought-opt)))
        20)
       (let ((defaults (alist-get 'defaults options)))
         (unless (and (equal "approval-required" (alist-get 'runtimeMode defaults))
                      (equal "worktree" (alist-get 'workspaceMode defaults))
                      (eq :false (alist-get 'startFromOrigin defaults)))
           (error "Launch options did not inherit the fixture settings: %S" options)))
       (unless (equal "reasoning" (alist-get 'role thought-opt))
         (error "Launch options omitted the ACP reasoning role: %S" thought-opt))
       (let ((expected (getenv "T3_TEST_EXPECT_ACP_MODE_ROLE"))
             (role (alist-get 'role mode-opt)))
         (unless (pcase expected
                   ("mode" (equal role "mode"))
                   ("absent" (null role))
                   (_ (or (null role) (equal role "mode"))))
           (error "Launch options returned the wrong ACP mode role: %S" mode-opt)))
       (t3-shell-request-sync env "composer-commands"
                              `((projectId . ,project) (instanceId . "acpStub")) 15)
       (t3-shell-request-sync env "refresh-provider-status" '((instanceId . "acpStub")) 15))
     (t3-shell-test-wait
      "the missing Codex provider banner"
      (lambda ()
        (seq-some (lambda (banner) (equal "codex" (alist-get 'instanceId banner)))
                  (t3-shell-provider-banners env)))
      10)
     (princ "Projects, launch defaults, ACP mode options, and the provider banner loaded from server configuration.\n"))))
