;;; t3-shell-command-scope-unit.el --- Buffer-only commands declare and enforce their buffers -*- lexical-binding: t; -*-
;;   emacs -Q --batch -L . -l tests/t3-shell-command-scope-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell)
(require 't3-shell-actions)
(require 't3-shell-consult)
(require 't3-shell-file)
(require 't3-shell-files)
(require 't3-shell-git)
(require 't3-shell-review)
(require 't3-shell-tools)
(require 't3-shell-browser-watch)
(require 't3-shell-connections)
(require 't3-shell-mcp)
(require 't3-shell-access)
(require 't3-shell-pull-request)
(require 't3-shell-scheduled)
(require 't3-shell-settings)
(require 't3-shell-issue)

(defconst t3-shell-command-scope-unit--commands
  '(t3-shell-consult-line t3-shell-consult-imenu
    t3-shell-remote-file-refresh t3-shell-remote-file-preview t3-shell-remote-file-copy-location
    t3-shell-remote-file-edit t3-shell-remote-file-finish t3-shell-remote-file-comment t3-shell-remote-file-download
    t3-shell-find-file t3-shell-search-files t3-shell-files-visit
    t3-shell-git t3-shell-git-mark t3-shell-git-unmark t3-shell-git-unmark-all t3-shell-git-toggle-marks
    t3-shell-git-diff t3-shell-git-action t3-shell-git-open-pr
    t3-shell-review-work t3-shell-project-scripts t3-shell-terminal t3-shell-browser
    t3-shell-browser-watch t3-shell-browser-watch-reconnect t3-shell-browser-watch-switch-tab
    t3-shell-browser-watch-open-page t3-shell-browser-watch-copy-address
    t3-shell-connections-act-at-point
    t3-shell-forge-reply t3-shell-forge-resolve t3-shell-forge-visit
    t3-shell-pull-request-files t3-shell-pull-request-review
    t3-shell-pull-request-ask t3-shell-pull-request-checkout t3-shell-pull-request-fix t3-shell-pull-request-resolve-conflicts
    t3-shell-forge-switch-server t3-shell-thread-pull-requests t3-shell-pull-request-edit t3-shell-pull-request-set-reviewers t3-shell-pull-request-set-labels
    t3-shell-thread-issues t3-shell-issue-link t3-shell-issue-work t3-shell-issue-set-assignees
    t3-shell-pull-diff-comment t3-shell-pull-diff-remove-comment t3-shell-pull-diff-goto-source t3-shell-pull-diff-browse
    t3-shell-scheduled-copy-url t3-shell-scheduled-renew-url t3-shell-scheduled-deliveries t3-shell-delivery-show
    t3-shell-settings-update-provider t3-shell-settings-remove-provider t3-shell-settings-toggle-provider
    t3-shell-mcp-act t3-shell-mcp-add t3-shell-mcp-toggle t3-shell-mcp-remove t3-shell-mcp-sign-in t3-shell-mcp-sign-out
    t3-shell-access-act t3-shell-access-create-link t3-shell-access-revoke-others t3-shell-access-link-machine
    t3-shell-diff-toggle-whitespace t3-shell-diff-toggle-tests t3-shell-diff-set-base)
  "Commands that only work in particular buffers.")

;; M-x offers them only where they work, and elsewhere they refuse before prompting.
(ert-deftest t3-shell-command-scope-declared-and-enforced ()
  (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "Prompted outside its buffer")))
            ((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Prompted outside its buffer"))))
    (with-temp-buffer
      (dolist (command t3-shell-command-scope-unit--commands)
        (should (command-modes command))
        (should-error (call-interactively command) :type 'user-error)))))
