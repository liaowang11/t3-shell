;;; shell-browser-watch.el --- Watch an agent's browser tab on stock T3 -*- lexical-binding: t; -*-
;; The agent is scripted; the tab, its pictures and its end are the server's.  A frame that cannot show
;; pictures opens the page elsewhere; the rest then runs as if it could, so only a graphical run draws.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-browser-watch)

(defvar t3-watch-stock--frames 0 "Pictures that arrived.")
(advice-add 't3-shell-browser-watch--on-frame :before (lambda (&rest _) (cl-incf t3-watch-stock--frames)))

(defun t3-watch-stock--page (word)
  "Have the page show WORD."
  (write-region word nil (getenv "T3_TEST_PAGE_STATE") nil 'silent))

(defun t3-watch-stock--agent (shell prompt tool input)
  "Send PROMPT from SHELL, on which the scripted agent uses TOOL with INPUT."
  (let ((file (getenv "T3_TEST_FAKE_ANTHROPIC_SCRIPT")) (coding-system-for-write 'utf-8))
    (with-temp-file (concat file ".new")
      (insert (json-serialize `((default . "Scripted fixture reply.")
                                (rules . [((match . ,prompt)
                                           (toolUse . ((name . ,(concat "mcp__t3-code__" tool)) (input . ,input)))
                                           (afterTool . ,(concat "DONE " prompt)))])))))
    (rename-file (concat file ".new") file t))
  (t3-shell-test-type shell prompt)
  (t3-shell-test-wait (concat prompt " to finish") (lambda () (t3-shell-test-text shell (concat "DONE " prompt))) 90))

(defun t3-watch-stock--open (shell address)
  "Have SHELL's agent open ADDRESS, again while T3 still installs its browser."
  (let ((deadline (+ (float-time) 200)) (n 0) again)
    (while (progn
             (t3-watch-stock--agent shell (format "browser: open %d." (cl-incf n)) "preview_open" `((url . ,address)))
             (setq again (string-search "installing its headless browser"
                                        (format "%s" (alist-get 'toolResult (car (last (seq-filter (lambda (request) (alist-get 'toolResult request))
                                                                                                    (t3-shell-test-fake-requests)))))))))
      (when (< deadline (float-time)) (error "T3 did not install its browser in time"))
      (sleep-for 10))))

(defun t3-watch-stock--windows ()
  "Do what redisplay does after windows change; batch Emacs never redraws."
  (when noninteractive (run-hooks 'window-state-change-hook)))

(defun t3-watch-stock--settle ()
  "Wait until no picture has come for a while."
  (let (seen)
    (t3-shell-test-wait "a page at rest"
                        (lambda () (prog1 (equal seen t3-watch-stock--frames)
                                     (setq seen t3-watch-stock--frames)
                                     (sleep-for 0.8)))
                        30)))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (project (t3-shell-test-project env (getenv "T3_TEST_BROWSER_APP")))
          (shell (t3-shell-new env project '(:runtime-mode "full-access") t))
          (address (getenv "T3_TEST_PAGE"))
          (watch (lambda () (with-current-buffer shell (t3-shell-browser-watch))))
          opened buffer
          (state (lambda () (buffer-local-value 't3-shell-browser-watch--state buffer)))
          (bytes (lambda () (with-temp-buffer
                              (set-buffer-multibyte nil)
                              (let ((source (t3-shell-browser-watch--state-source (funcall state))))
                                (if (file-name-absolute-p source) (insert-file-contents-literally source) (insert source)))
                              (buffer-string))))
          (header (lambda (text) (lambda () (string-search text (format "%s" (buffer-local-value 'header-line-format buffer))))))
          (wait-picture (lambda (what old)
                          (t3-shell-test-wait what (lambda () (and (t3-shell-browser-watch--state-source (funcall state))
                                                                   (not (equal old (funcall bytes)))))
                                              30))))
     (switch-to-buffer shell)
     (t3-shell-test-type shell "hello")
     (t3-shell-test-wait "the first reply" (lambda () (t3-shell-test-text shell "Scripted fixture reply.")) 90)
     (condition-case err (progn (funcall watch) (error "Watched a tab that is not there"))
       (user-error (princ (format "Without a tab: %s\n" (error-message-string err)))))

     (t3-watch-stock--open shell address)
     (unless (display-graphic-p)
       (cl-letf (((symbol-function 'browse-url-default-browser) (lambda (url &rest _) (push url opened))))
         (funcall watch))
       (unless (equal opened (list address)) (error "Opened %S in the system browser" opened))
       (when (t3-shell-browser-watch--buffers) (error "Made a buffer that cannot show a picture"))
       (princ "A frame without pictures opened the page in the system browser.\n")
       (advice-add 'display-images-p :override #'always)
       (advice-add 'image-type-available-p :override #'always))

     (setq buffer (funcall watch))
     (t3-shell-test-wait "the first picture" (lambda () (t3-shell-browser-watch--state-image (funcall state))) 60)
     (t3-shell-test-wait "the live stream" (funcall header "live") 20)
     (dolist (text (list "Fixture page" (string-replace "%" "%%" address)))
       (unless (funcall (funcall header text)) (error "The header lacks %s: %S" text (buffer-local-value 'header-line-format buffer))))
     (t3-watch-stock--settle)
     (princ (format "Watching:%s\n" (string-join (mapcar #'substring-no-properties (buffer-local-value 'header-line-format buffer)))))
     (t3-stock-snap "browser-white")

     (let ((before (funcall bytes)))
       (t3-watch-stock--page "gold")
       (funcall wait-picture "a picture of the changed page" before)
       (t3-watch-stock--settle)
       (t3-stock-snap "browser-gold")
       (princ "The picture changed with the page.\n"))

     (let ((before (funcall bytes)) frames)
       (switch-to-buffer shell)
       (delete-other-windows)
       (t3-watch-stock--windows)
       (t3-shell-test-wait "the pause" (lambda () (eq t (car (t3-shell-browser-watch--state-sent (funcall state))))) 5)
       (sleep-for 0.5)
       (setq frames t3-watch-stock--frames)
       (t3-watch-stock--page "tomato")
       (sleep-for 1.5)
       (unless (= frames t3-watch-stock--frames) (error "%d pictures came while hidden" (- t3-watch-stock--frames frames)))
       (pop-to-buffer buffer)
       (t3-watch-stock--windows)
       (funcall wait-picture "a picture after coming back" before)
       (t3-watch-stock--settle)
       (princ "Hidden, it stopped; shown again, it caught up.\n"))

     ;; Frames come faster than they are shown.
     (t3-watch-stock--page "spin")
     (t3-shell-test-wait "the motion" (let ((frames t3-watch-stock--frames)) (lambda () (< (+ 5 frames) t3-watch-stock--frames))) 20)
     (let ((frames t3-watch-stock--frames) (start (float-time)) (directory (t3-shell-browser-watch--state-directory (funcall state))))
       (while (< (- (float-time) start) 3) (accept-process-output nil 0.05) (unless noninteractive (redisplay)))
       (let ((rate (/ (- t3-watch-stock--frames frames) (- (float-time) start))))
         (princ (format "In motion: %.1f pictures a second, %d files.\n" rate (length (directory-files directory nil "jpg"))))
         (when (or (< rate 2) (< (* 1.1 t3-shell-browser-watch-frame-rate) rate)) (error "Unexpected rate")))
       (when (< 6 (length (directory-files directory nil "jpg"))) (error "Pictures pile up")))
     (t3-watch-stock--page "white")

     ;; A click opens a popup; it closes itself.
     (t3-watch-stock--agent shell "browser: click" "preview_act" '((action . "click") (x . 60) (y . 60)))
     (t3-shell-test-wait "the popup" (funcall header "Fixture popup") 30)
     (t3-shell-test-wait "the popup's picture" (funcall header "live") 30)
     (t3-watch-stock--settle)
     (t3-stock-snap "browser-popup")
     (t3-watch-stock--page "back")
     (t3-shell-test-wait "the opener" (funcall header "Fixture page") 30)
     (t3-shell-test-wait "the opener's stream" (funcall header "live") 30)
     (princ "Followed a popup and came back from it.\n")

     (let ((directory (t3-shell-browser-watch--state-directory (funcall state))))
       (t3-watch-stock--agent shell "browser: close" "t3_preview_close"
                              `((tabId . ,(alist-get 'tabId (t3-shell-browser-watch--state-tab (funcall state))))))
       (t3-shell-test-wait "the tab's end" (funcall header "tab closed") 30)
       (when (file-exists-p directory) (error "Pictures left in %s" directory)))
     (unless (funcall bytes) (error "The last picture went away"))
     (t3-stock-snap "browser-closed")
     (princ "The closed tab says so and keeps its last picture.\n")

     (t3-watch-stock--agent shell "browser: again" "preview_open" `((url . ,address)))
     (with-current-buffer buffer (t3-shell-browser-watch-reconnect))
     (t3-shell-test-wait "the new tab" (funcall header "live") 30)
     (t3-watch-stock--settle)
     (let ((directory (t3-shell-browser-watch--state-directory (funcall state))))
       (unless (directory-files directory nil "jpg") (error "No picture in %s" directory))
       ;; The helper gets no chance to clean up.
       (signal-process (t3-shell-env-process env) 'KILL)
       (t3-shell-test-wait "the disconnection" (funcall header "disconnected") 20)
       (when (file-exists-p directory) (error "Pictures left after the helper was killed")))
     (t3-shell-test-wait "the stream to resume" (funcall header "live") 60)
     (princ "A killed helper left nothing behind, and the stream resumed.\n")
     (let ((directory (t3-shell-browser-watch--state-directory (funcall state))))
       (kill-buffer buffer)
       (when (file-exists-p directory) (error "Pictures left after the buffer was killed")))
     (princ "PASS: T3 Shell watched an agent's browser tab.\n"))))
