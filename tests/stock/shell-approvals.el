;;; shell-approvals.el --- T3 Shell: decline, always allow, view, decline by typing, steer marker -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))

(defun t3-shell-test-approval-key (shell key)
  "Wait for SHELL's permission box and press KEY on it."
  (t3-shell-test-wait "the permission box" (lambda () (t3-shell-test-text shell "Tool Permission")) 90)
  (t3-shell-test-wait "blocked" (lambda () (eq (t3-shell-test-status shell) 'blocked)) 30)
  (with-current-buffer shell (t3-shell-jump-to-request))
  (t3-shell-test-key shell key))

(defun t3-shell-test-done-after (shell text)
  (t3-shell-test-wait text (lambda () (t3-shell-test-text shell text)) 90)
  (t3-shell-test-wait "idle" (lambda () (eq (t3-shell-test-status shell) 'done)) 30))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (root (getenv "T3_TEST_APPROVALS"))
          (project (t3-shell-test-project env root))
          (shell (t3-shell-new env project '(:runtime-mode "approval-required") t))
          (file (lambda (name) (expand-file-name name root))))
     ;; Decline: n on the box; the command never runs.
     (t3-shell-test-type shell "APPROVAL decline")
     (t3-shell-test-wait "the permission box" (lambda () (t3-shell-test-text shell "Tool Permission")) 90)
     (unless (t3-shell-test-text shell "to decline") (error "The permission box does not say typing declines"))
     (t3-stock-snap "01-permission" :path (t3-shell-test-web-path shell) :waitText "APPROVAL decline")
     (t3-shell-test-approval-key shell "n")
     (t3-shell-test-done-after shell "DECLINE-AFTER")
     (when (file-exists-p (funcall file "declined-file")) (error "The declined command ran"))
     (princ "n declined the command; it did not run and the turn finished.\n")
     ;; Always allow: ! runs it, and the same command later runs without asking.
     (t3-shell-test-type shell "APPROVAL always")
     (t3-shell-test-approval-key shell "!")
     (t3-shell-test-done-after shell "ALWAYS-ONE")
     (unless (file-exists-p (funcall file "always-file")) (error "The always-allowed command did not run"))
     ;; The Claude CLI under the fake asks again for a repeated command, so check what T3 recorded.
     (let ((request (car (last (alist-get 'runtimeRequests (t3-shell-session-projection (t3-shell-test-session shell)))))))
       (unless (equal "acceptForSession" (alist-get 'decision request))
         (error "! did not answer acceptForSession: %S" (alist-get 'decision request))))
     (princ "! answered acceptForSession and the command ran.\n")
     ;; View: v shows the whole request; then y allows it.
     (t3-shell-test-type shell "APPROVAL view")
     (let ((window (t3-shell-test-approval-key shell "v")))
       (unless (and (window-live-p window) (t3-shell-test-text (window-buffer window) "printf w >> view-file"))
         (error "v did not show the whole command in a request detail buffer")))
     (t3-shell-test-approval-key shell "y")
     (t3-shell-test-done-after shell "VIEW-AFTER")
     (unless (file-exists-p (funcall file "view-file")) (error "The viewed command did not run after y"))
     (princ "v showed the full command; y then ran it.\n")
     ;; Typing at the prompt while a permission waits declines it (stock's composer).
     (t3-shell-test-type shell "APPROVAL redirect")
     (t3-shell-test-wait "the permission box" (lambda () (t3-shell-test-text shell "Tool Permission")) 90)
     (t3-shell-test-wait "blocked" (lambda () (eq (t3-shell-test-status shell) 'blocked)) 30)
     (t3-shell-test-type shell "REDIRECT-NOTE use another way")
     (t3-shell-test-wait "the request to be answered"
                         (lambda () (null (t3-shell--pending-approvals (t3-shell-test-session shell)))) 60)
     (t3-shell-test-wait "the provider to see the note"
                         (lambda () (seq-some (lambda (r) (string-match-p "REDIRECT-NOTE"
                                                                          (format "%s %s" (alist-get 'lastUserText r) (alist-get 'toolResult r))))
                                              (t3-shell-test-fake-requests)))
                         90)
     (t3-shell-test-wait "idle" (lambda () (memq (t3-shell-test-status shell) '(done stopped))) 90)
     (when (file-exists-p (funcall file "redirect-file")) (error "The declined command ran"))
     (princ "Typing at the prompt declined the pending command and the agent got the text.\n")
     ;; Steer marker: a steer sent during an approved slow command waits to be read.
     (t3-shell-test-type shell "APPROVAL slow")
     (t3-shell-test-approval-key shell "y")
     (t3-shell-test-wait "working" (lambda () (eq (t3-shell-test-status shell) 'working)) 30)
     (t3-shell-test-type shell "STEER-NOTE after the step")
     (t3-shell-test-wait "the waiting marker" (lambda () (t3-shell-test-text shell "Steer · waiting to be read")) 30)
     (t3-stock-snap "02-steer-waiting" :path (t3-shell-test-web-path shell) :waitText "STEER-NOTE after the step")
     (t3-shell-test-wait "the steer to be read"
                         (lambda () (and (t3-shell-test-text shell "↪ Steer") (not (t3-shell-test-text shell "waiting to be read"))))
                         90)
     (t3-shell-test-wait "idle" (lambda () (eq (t3-shell-test-status shell) 'done)) 90)
     (t3-stock-snap "03-steer-read" :path (t3-shell-test-web-path shell) :waitText "STEER-NOTE after the step")
     (princ "A steer showed \"waiting to be read\" until the agent read it, then \"Steer\".\n")
     (princ "PASS shell-approvals\n"))))
