;;; shell-environments.el --- T3 Shell: two servers at once -*- lexical-binding: t; -*-
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-projects)

(t3-shell-test-run
 (lambda ()
   (let* ((listener (make-network-process :name "unresponsive T3 endpoint"
                                          :host "127.0.0.1" :service t :server t
                                          :noquery t :filter #'ignore))
          (offline-url (format "http://127.0.0.1:%s" (process-contact listener :service)))
          (first-url (getenv "T3_TEST_URL"))
          (second-url (getenv "T3_TEST_SECOND_URL"))
          (t3-shell-servers
           `((:url ,offline-url :name "offline" :token ,(lambda () "fixture"))
             (:url ,first-url :name "first" :token-file ,(getenv "T3_TEST_TOKEN_FILE"))))
          first second)
     (unwind-protect
         (progn
           (save-window-excursion (t3-shell-sidebar))
           (let ((default-directory (file-name-as-directory (getenv "T3_TEST_FIRST")))
                 (t3-shell-session-strategy 'new))
             (t3-shell)
             (t3-shell-test-wait "a local shell while the other endpoint hangs" #'t3-shell-buffers 10))
           (setq first (t3-shell-env-by-url first-url))
           (unless (and (eq first (t3-shell-session-env (t3-shell-test-session (car (t3-shell-buffers)))))
                        (eq 'connecting (t3-shell-env-state (t3-shell-env-by-url offline-url))))
             (error "The local shell did not open independently"))
           (kill-buffer (car (t3-shell-buffers))))
       (when-let* ((offline (t3-shell-env-by-url offline-url))) (t3-shell-disconnect offline))
       (delete-process listener))
     (push `(:url ,second-url :name "second" :token-file ,(getenv "T3_TEST_SECOND_TOKEN_FILE")) t3-shell-servers)
     (let ((index (save-window-excursion (t3-shell-projects-index))))
       (t3-shell-test-wait
        "both stock servers in the open project index"
        (lambda ()
          (with-current-buffer index
            (let ((urls (mapcar (lambda (entry) (t3-shell-env-url (car entry))) t3-shell-projects--data)))
              (and (member first-url urls) (member second-url urls)))))
        10))
     (setq second (t3-shell-env-by-url second-url))
     ;; M-x t3-shell in each checkout picks the server that owns it, without asking.
     (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (error "Asked which environment")))
               (t3-shell-session-strategy 'new))
       (let ((default-directory (file-name-as-directory (getenv "T3_TEST_SECOND"))))
         (t3-shell))
       (t3-shell-test-wait "the second shell" (lambda () (seq-find (lambda (b) (eq second (t3-shell-session-env (t3-shell-test-session b))))
                                                                   (t3-shell-buffers)))
                           30)
       (let ((default-directory (file-name-as-directory (getenv "T3_TEST_FIRST"))))
         (t3-shell))
       (t3-shell-test-wait "the first shell" (lambda () (seq-find (lambda (b) (eq first (t3-shell-session-env (t3-shell-test-session b))))
                                                                  (t3-shell-buffers)))
                           30))
     (let ((a (seq-find (lambda (b) (eq first (t3-shell-session-env (t3-shell-test-session b)))) (t3-shell-buffers)))
           (b (seq-find (lambda (b) (eq second (t3-shell-session-env (t3-shell-test-session b)))) (t3-shell-buffers))))
       (unless (string-match-p "@ second" (with-current-buffer b (t3-shell--header-line))) (error "The header does not name the server"))
       ;; Both run at once; each reply comes from its own server's provider.
       (t3-shell-test-type a "hello first")
       (t3-shell-test-type b "hello second")
       (t3-shell-test-wait "both replies" (lambda () (and (t3-shell-test-text a "FIRST-SERVER-REPLY") (t3-shell-test-text b "SECOND-SERVER-REPLY"))) 120)
       (when (or (t3-shell-test-text a "SECOND-SERVER-REPLY") (t3-shell-test-text b "FIRST-SERVER-REPLY")) (error "Replies crossed servers"))
       (t3-stock-snap "01-two-servers" :path (t3-shell-test-web-path a) :waitText "FIRST-SERVER-REPLY")
       ;; A mutation goes to the shell's own server only.
       (let ((id (t3-shell-session-thread-id (t3-shell-test-session b))))
         (with-current-buffer b (t3-shell-rename "Renamed on second"))
         (t3-shell-test-wait "the rename on second" (lambda () (string-match-p "Renamed on second" (buffer-name b))) 30)
         (when (gethash id (gethash (t3-shell-env-url first) t3-shell--rows)) (error "The second thread shows on the first server"))
         (unless (gethash id (gethash (t3-shell-env-url second) t3-shell--rows)) (error "The second thread is missing from its server")))
       (princ "Two servers at once: M-x t3-shell picked each checkout's server, replies stayed apart, and a rename went to its own server.\n")
       (princ "PASS shell-environments\n")))))
