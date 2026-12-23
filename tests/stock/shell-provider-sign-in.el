;;; shell-provider-sign-in.el --- Sign in to a provider from T3 Shell -*- lexical-binding: t; -*-
;; From a thread that cannot start: to the settings, a refused code, a good one, and the thread works.
;; Then sign out, and sign in with the page that comes back by itself.
(require 't3-shell-settings)
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(defvar t3-sign-in-stock--page nil "The page that opened last.")

(defun t3-sign-in-stock--wait (settings text)
  "Wait until SETTINGS shows TEXT."
  (t3-shell-test-wait text (lambda () (t3-shell-test-text settings text)) 60))

(defun t3-sign-in-stock--press (settings button)
  "Press BUTTON of the provider in SETTINGS."
  (with-current-buffer settings
    (goto-char (point-min)) (search-forward (format "[ %s ]" button)) (backward-char 3) (t3-shell-ui-press)))

(defun t3-sign-in-stock--done (settings)
  "Wait until SETTINGS says that the provider is signed in, with no button left."
  (t3-sign-in-stock--wait settings "[claudeAgent]  ·  ready  ·  authenticated")
  (when (string-match-p "Not signed in\\|\\[ " (with-current-buffer settings (buffer-string)))
    (error "The sign-in is still shown")))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (shell (t3-shell-new env (t3-shell-test-project env (getenv "T3_TEST_SIGN_IN_APP")) nil t))
          (state (getenv "T3_TEST_SIGN_IN_STATE"))
          (code nil) (remote t) settings)
     (cl-letf (((symbol-function 'browse-url) (lambda (url &rest _) (setq t3-sign-in-stock--page url)))
               ((symbol-function 'read-string) (lambda (&rest _) code))
               ((symbol-function 'read-passwd) (lambda (&rest _) code))
               ((symbol-function 'yes-or-no-p) #'always)
               ((symbol-function 'y-or-n-p) #'always)
               ((symbol-function 't3-shell-read-choice) (lambda (_prompt choices &rest _) (caar choices)))
               ((symbol-function 't3-shell-env-local-p) (lambda (&rest _) (not remote))))
       (t3-shell-test-wait "the provider's notice" (lambda () (t3-shell-test-text shell "[ Settings ]")) 60)
       (t3-stock-snap "01-thread")
       (with-current-buffer shell
         (goto-char (point-min)) (search-forward "[ Settings") (t3-shell-ui-press))
       (t3-shell-test-wait "the settings"
                           (lambda ()
                             (setq settings (seq-find (lambda (buffer) (eq 't3-shell-settings-mode (buffer-local-value 'major-mode buffer)))
                                                      (buffer-list))))
                           30)
       (t3-sign-in-stock--wait settings "Not signed in")
       (unless (string-search "[claudeAgent]" (with-current-buffer settings (buffer-substring (line-beginning-position) (line-end-position))))
         (error "Point is not at the provider"))
       (t3-stock-snap "02-settings")
       (princ "The thread led to its provider's settings.\n")
       ;; Another machine: the page shows a code. A refused one says so, and can be tried again.
       (setq code "BAD-CODE")
       (t3-sign-in-stock--press settings "Sign in")
       (t3-sign-in-stock--wait settings "[ Paste code ]")
       (unless (equal "https://claude.ai/oauth/authorize?code=true" t3-sign-in-stock--page)
         (error "Another page opened: %s" t3-sign-in-stock--page))
       (t3-stock-snap "03-code")
       (t3-sign-in-stock--press settings "Paste code")
       (t3-sign-in-stock--wait settings "could not finish sign-in")
       (t3-stock-snap "04-refused")
       (setq code "GOOD-CODE")
       (t3-sign-in-stock--press settings "Sign in")
       (t3-sign-in-stock--wait settings "[ Paste code ]")
       (t3-sign-in-stock--press settings "Paste code")
       (t3-sign-in-stock--done settings)
       (t3-stock-snap "05-signed-in")
       (princ "A refused code said so; a good one signed in.\n")
       (switch-to-buffer shell)
       (t3-shell-test-wait "the notice to go" (lambda () (not (t3-shell-test-text shell "[ Settings ]"))) 30)
       (t3-shell-test-type shell "hello")
       (t3-shell-test-wait "the reply" (lambda () (t3-shell-test-text shell "READY-DONE")) 90)
       (t3-stock-snap "06-works")
       (princ "The thread works.\n")
       (pop-to-buffer settings)
       (goto-char (point-min)) (search-forward "[claudeAgent]")
       (t3-shell-settings-sign-out)
       (t3-sign-in-stock--wait settings "Not signed in")
       (when (file-exists-p (expand-file-name "signed-in" state)) (error "Still signed in"))
       (princ "Signed out.\n")
       ;; This machine: the page comes back by itself.
       (setq remote nil)
       (t3-sign-in-stock--press settings "Sign in")
       (t3-sign-in-stock--wait settings "[ Open page ]")
       (unless (string-search "localhost" t3-sign-in-stock--page) (error "Another page opened: %s" t3-sign-in-stock--page))
       (when (t3-shell-test-text settings "[ Paste code ]") (error "It asks for a code that the page does not show"))
       (t3-stock-snap "07-page")
       (write-region "" nil (expand-file-name "approved" state) nil 'silent)
       (t3-sign-in-stock--done settings)
       (princ "The page came back by itself.\nPASS shell-provider-sign-in\n")))))
