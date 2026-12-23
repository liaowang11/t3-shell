;;; shell-mcp-sign-in.el --- Sign in to T3's own MCP server from T3 Shell -*- lexical-binding: t; -*-
;; First from the settings, as the server did not start; then in the thread, as its sign-in ended in a turn.
(require 't3-shell-settings)
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(defun t3-mcp-stock--script (&rest rules)
  "Answer READY-DONE from now on, except by RULES."
  (write-region (json-serialize `((default . "READY-DONE") (rules . ,(vconcat rules))))
                nil (getenv "T3_TEST_FAKE_ANTHROPIC_SCRIPT") nil 'silent))

(defun t3-mcp-stock--get (url)
  "GET URL without following it; return where it redirects to."
  (with-temp-buffer
    (call-process "curl" nil t nil "-s" "--noproxy" "*" "-o" "/dev/null" "-w" "%{redirect_url}" url)
    (buffer-string)))

(defun t3-mcp-stock--signed-in () (t3-shell-test-count (messages-buffer) "Signed in to tracker"))

(defun t3-mcp-stock--sign-in (buffer)
  "Press the last sign-in button in BUFFER and approve in the browser."
  (message "Signing in") ; or Emacs folds the same message into one line
  (let ((before (t3-mcp-stock--signed-in)) page)
    (cl-letf (((symbol-function 'browse-url) (lambda (url &rest _) (setq page url)))
              ((symbol-function 'read-string) (lambda (&rest _) (t3-mcp-stock--get page))))
      (with-current-buffer buffer
        (goto-char (point-max)) (search-backward "[ Sign in") (t3-shell-ui-press))
      (t3-shell-test-wait "the sign-in" (lambda () (> (t3-mcp-stock--signed-in) before)) 60))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (shell (t3-shell-new env (t3-shell-test-project env (getenv "T3_TEST_MCP_APP")) nil t))
          (done (lambda () (t3-shell-test-wait "the turn's end" (lambda () (eq 'done (t3-shell-test-status shell))) 60)))
          (call (lambda (prompt)
                  (t3-mcp-stock--script `((match . ,prompt) (toolUse . ((name . "mcp__tracker__ping") (input . ,(make-hash-table))))
                                          (afterTool . "CALLED")))
                  (let ((before (t3-shell-test-count shell "CALLED")))
                    (t3-shell-test-type shell prompt)
                    (t3-shell-test-wait prompt (lambda () (> (t3-shell-test-count shell "CALLED") before)) 60))
                  (funcall done)
                  ;; How the tool call ended.
                  (alist-get 'status (alist-get 'item (seq-find (lambda (row) (equal "dynamic_tool" (alist-get 'type (alist-get 'item row))))
                                                                (reverse (alist-get 'visibleTurnItems (t3-shell-session-projection
                                                                                                       (t3-shell-test-session shell))))))))))
     (t3-shell-test-type shell "hello")
     (t3-shell-test-wait "the reply" (lambda () (t3-shell-test-text shell "READY-DONE")) 90)
     (funcall done)
     (let ((settings (save-window-excursion (t3-shell-settings env) (current-buffer))))
       (t3-shell-test-wait "the row" (lambda () (t3-shell-test-text settings "MCP server tracker needs a sign-in")) 30)
       (t3-mcp-stock--sign-in settings)
       (t3-shell-test-wait "the row to go" (lambda () (not (t3-shell-test-text settings "tracker"))) 30)
       (switch-to-buffer shell))
     (princ "The settings signed in to a server that did not start.\n")
     (unless (equal "completed" (funcall call "mcp: works")) (error "The tool did not work"))
     (when (t3-shell-test-text shell "[ Sign in ]") (error "It asks for a sign-in it has"))
     (t3-stock-snap "01-works")
     (princ "The agent used it.\n")
     (t3-mcp-stock--get (concat (getenv "T3_TEST_MCP_URL") "/revoke"))
     (funcall call "mcp: revoked")
     (t3-shell-test-wait "the notice" (lambda () (t3-shell-test-text shell "[ Sign in ]")) 30)
     (t3-stock-snap "02-notice")
     (t3-mcp-stock--sign-in shell)
     (unless (t3-shell-test-text shell "✓ Signed in to tracker") (error "The notice still asks"))
     (t3-stock-snap "03-signed-in")
     (princ "The thread asked for a new sign-in when that one ended, and took it.\n")
     (unless (equal "completed" (funcall call "mcp: again")) (error "The tool does not work again"))
     (when (t3-shell-test-text shell "[ Sign in ]") (error "It asks again"))
     (t3-stock-snap "04-again")
     (princ "The agent used it again.\nPASS shell-mcp-sign-in\n"))))
