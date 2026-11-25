;;; shell-recall-servers.el --- T3 Shell recall across two servers, the reader view and Markdown export -*- lexical-binding: t; -*-
;; Drives `t3-shell-recall-read' and `t3-shell-recall' against two stock servers; only the
;; picker's answers are stubbed (in a terminal Emacs the search shows in a real minibuffer).
(eval-and-compile (load (expand-file-name "shell-recall-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-recall)

(defvar t3-recall-servers-requests nil "Helper requests while recall runs: (ENV-URL METHOD PARAMS).")

(defun t3-recall-servers-connect-second ()
  (let (env failure done)
    (t3-shell-connect (getenv "T3_TEST_SECOND_URL")
                      (with-temp-buffer (insert-file-contents (getenv "T3_TEST_SECOND_TOKEN_FILE")) (string-trim (buffer-string)))
                      "second" (lambda (e f) (setq env e failure f done t)))
    (t3-shell-test-wait "second connect" (lambda () done) 30)
    (when failure (error "second connect: %s" failure))
    (t3-shell-test-wait "second projects" (lambda () (t3-shell-projects env)) 30)
    env))

(defun t3-recall-servers-finish (shell text count)
  (t3-shell-test-wait text (lambda () (and (eq 'done (t3-shell-test-status shell)) (= count (t3-shell-test-count shell text)))) 90))

(defun t3-recall-servers-indexed (env thread-id)
  "Wait until ENV's search finds a zebracorn message in THREAD-ID."
  (t3-shell-test-wait "the search index"
                      (lambda () (seq-find (lambda (m) (equal (alist-get 'threadId m) thread-id))
                                           (alist-get 'matches (t3-shell-request-sync env "search" '((query . "zebracorn")) 10))))
                      30))

(t3-shell-test-run
 (lambda ()
   (let* ((main (t3-shell-test-connect))
          (second (t3-recall-servers-connect-second))
          (main-shell (t3-recall-test-launch main (t3-shell-test-project main (getenv "T3_TEST_MAIN")) "RECALL main please"))
          (second-shell (t3-recall-test-launch second (t3-shell-test-project second (getenv "T3_TEST_SECOND")) "RECALL second please"))
          (main-id (t3-shell-session-thread-id (t3-shell-test-session main-shell)))
          (second-id (t3-shell-session-thread-id (t3-shell-test-session second-shell))))
     (t3-recall-servers-finish main-shell "RECALL-DONE" 1)
     (t3-recall-servers-finish second-shell "SECOND-DONE" 1)
     (with-current-buffer main-shell (t3-shell-rename "Main recall"))
     (with-current-buffer second-shell (t3-shell-rename "Second recall"))
     ;; Push the main answer out of the main thread's first history window.
     (dotimes (i 11)
       (t3-shell-test-type main-shell (format "recall filler turn %02d" (1+ i)))
       (t3-recall-servers-finish main-shell "RECALL-DONE" (+ 2 i)))
     (kill-buffer main-shell)
     (kill-buffer second-shell)
     (t3-shell-test-wait "titles" (lambda () (and (equal "Main recall" (alist-get 'title (t3-shell-row main main-id)))
                                                  (equal "Second recall" (alist-get 'title (t3-shell-row second second-id)))))
                         30)
     (t3-recall-servers-indexed main main-id)
     (t3-recall-servers-indexed second second-id)
     (let ((log (lambda (env method params &rest _) (push (list (t3-shell-env-url env) method params) t3-recall-servers-requests))))
       (advice-add 't3-shell-request :before log)
       (unwind-protect
           (progn
             ;; Search both servers at once; read the main hit in the reader.
             (t3-recall-test-show-picker "01-search" (list :path "/" :fill ["Search threads" "zebracorn"] :waitText "Main recall")
                                         (lambda () (t3-shell-recall-read "zebracorn"))
                                         (t3-recall-test-answer "zebracorn ledger"))
             (let* ((offered t3-recall-test-offered)
                    (main-hit (seq-find (lambda (o) (string-search "zebracorn ledger" (car o))) offered))
                    (second-hit (seq-find (lambda (o) (string-search "zebracorn atlas" (car o))) offered)))
               (unless (and main-hit second-hit) (error "Recall offered %S" offered))
               ;; Servers by label: second before stock; each annotation names its server.
               (unless (< (seq-position offered second-hit) (seq-position offered main-hit)) (error "Server order: %S" offered))
               (unless (string-match-p "agent · Second recall · recall-second · second · " (cadr second-hit))
                 (error "Second hit annotation: %S" (cadr second-hit)))
               (unless (string-match-p "agent · Main recall · recall-main · stock · " (cadr main-hit))
                 (error "Main hit annotation: %S" (cadr main-hit)))
               (let ((searches (seq-filter (lambda (r) (equal (nth 1 r) "search")) t3-recall-servers-requests)))
                 (unless (equal (list (t3-shell-env-url main) (t3-shell-env-url second)) (sort (mapcar #'car searches) #'string<))
                   (error "Searches: %S" searches)))
               (princ (format "Recall searched both servers and offered %S.\n" offered)))
             ;; The reader shows T3's whole transcript at the hit, with no shell.
             (let ((reader (window-buffer)))
               (t3-shell-test-wait "the reader at the hit"
                                   (lambda () (with-current-buffer reader
                                                (and (derived-mode-p 't3-shell-recall-reader-mode)
                                                     t3-shell-recall--overlay
                                                     (equal "zebracorn" (buffer-substring-no-properties (point) (min (point-max) (+ 9 (point))))))))
                                   30)
               (when (t3-shell-find-session main main-id) (error "The reader opened a shell"))
               (unless (equal (list (t3-shell-env-url main) "thread-transcript" `((threadId . ,main-id)))
                              (seq-find (lambda (r) (equal (nth 1 r) "thread-transcript")) t3-recall-servers-requests))
                 (error "The reader did not read the main server's transcript"))
               (with-current-buffer reader
                 (unless (and (t3-shell-test-text reader "recall filler turn 11") (t3-shell-test-text reader "RECALL main please"))
                   (error "The reader lacks the whole thread"))
                 (when (seq-some (lambda (pos) (not (invisible-p pos)))
                                 (let (found) (save-excursion (goto-char (point-min))
                                                              (while (search-forward "Preparing workspace" nil t) (push (point) found)))
                                      found))
                   (error "The clean view shows activity"))
                 ;; The web pair opens the same hit from the sidebar's search results.
                 (t3-stock-snap "02-reader" :path "/" :fill ["Search threads" "zebracorn"] :clickText '("Main recall")
                                :waitText "The main answer")
                 ;; n/p walk prompts: from the hit, p reaches the first prompt.
                 (t3-shell-recall-reader-previous-user)
                 (unless (looking-at-p "You\nRECALL main please") (error "p went to %S" (buffer-substring (point) (line-end-position 2))))
                 (t3-shell-recall-reader-next-user)
                 (unless (looking-at-p "You\nrecall filler turn 01") (error "n went to %S" (buffer-substring (point) (line-end-position 2))))
                 (let ((markdown (with-current-buffer (t3-shell-recall-reader-export) (buffer-string))))
                   (dolist (text '("# Main recall" "## You\n\nRECALL main please" "## Agent\n\nThe main answer names the **zebracorn** ledger."
                                   "## You\n\nrecall filler turn 11"))
                     (unless (string-search text markdown) (error "The export lacks %S" text)))
                   (when (string-search "Preparing workspace" markdown) (error "The clean export has activity"))
                   (princ (format "Reader: whole transcript (%d prompts), clean view, p/n by prompt; Markdown export %d chars with the hit and the newest prompt.\n"
                                  (t3-shell-test-count reader "\nYou\n") (length markdown))))))
             ;; Recall into a shell on the second server: the thread opens there.
             (setq t3-recall-servers-requests nil)
             (cl-letf (((symbol-function 'completing-read) (t3-recall-test-answer "zebracorn atlas")))
               (t3-shell-recall "zebracorn"))
             (let ((shell (window-buffer)))
               (unless (eq second (t3-shell-session-env (t3-shell-test-session shell))) (error "The second hit opened on %S" shell))
               (unless (seq-find (lambda (r) (and (equal (nth 1 r) "open") (equal (car r) (t3-shell-env-url second)))) t3-recall-servers-requests)
                 (error "No open on the second server: %S" t3-recall-servers-requests))
               (when (seq-find (lambda (r) (and (member (nth 1 r) '("open" "history")) (equal (car r) (t3-shell-env-url main)))) t3-recall-servers-requests)
                 (error "The second hit touched the main server"))
               (t3-shell-test-wait "point at the second hit"
                                   (lambda () (with-current-buffer shell
                                                (and t3-shell-recall--overlay
                                                     (equal "zebracorn" (buffer-substring-no-properties (point) (min (point-max) (+ 9 (point))))))))
                                   30)
               (t3-stock-snap "03-second-server-shell")
               (princ "The second server's hit opened in a shell on that server at the highlighted word.\n")))
         (advice-remove 't3-shell-request log)))
     (princ "PASS shell-recall-servers\n"))))
