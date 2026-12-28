;;; t3-shell-kept-draft-unit.el --- Unsent drafts outlive their buffers -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-stash)
(require 't3-shell-viewport)

(defmacro t3-shell-kept-draft-test--with-shell (&rest body)
  "Run BODY in a new shell of SESSION's thread t1, with an empty stash."
  (declare (indent 0) (debug t))
  `(let* ((t3-shell-stash-directory (make-temp-file "t3-kept-" t))
          (t3-shell-compose-keep-drafts t)
          (t3-shell--sessions nil)
          (session (t3-shell-make-session (t3-shell-env--make :url "unit" :state 'connected) "t1"))
          (shell (t3-shell--session-buffer session)))
     (cl-letf (((symbol-function 't3-shell-request) #'ignore))
       (unwind-protect (with-current-buffer shell ,@body)
         (let ((t3-shell-compose-keep-drafts nil))
           (when (buffer-live-p shell) (kill-buffer shell)))
         (delete-directory t3-shell-stash-directory t)))))

(defun t3-shell-kept-draft-test--texts ()
  "The stashed prompts, newest first."
  (mapcar (lambda (entry) (substring-no-properties (plist-get entry :string))) (t3-shell-stash-entries)))

(defun t3-shell-kept-draft-test--open (session thread)
  "A new shell of THREAD on SESSION's server."
  (t3-shell--session-buffer (t3-shell-make-session (t3-shell-session-env session) thread)))

(ert-deftest t3-shell-kept-draft-of-a-killed-shell-is-offered-when-its-thread-reopens ()
  (t3-shell-kept-draft-test--with-shell
    ;; A clipboard image dies with the buffer; its stash copy does not.
    (let ((image (t3-shell-compose--temp-file ".png")) messages)
      (write-region "pixels" nil image nil 'silent)
      (setq t3-shell-compose--files (list (list :path image :mime "image/png" :temp t)))
      (t3-shell--set-input "a long unsent prompt")
      (cl-letf (((symbol-function 'message)
                 (lambda (format &rest args) (when format (push (apply #'format-message format args) messages)))))
        (kill-buffer shell))
      (should (= 1 (length messages)))
      (should (string-search "stash" (car messages)))
      (should-not (file-exists-p image)))
    (should (equal '("a long unsent prompt") (t3-shell-kept-draft-test--texts)))
    (t3-shell-stash-save-composition (list :string "elsewhere"))
    ;; Another thread is offered nothing.
    (with-current-buffer (t3-shell-kept-draft-test--open session "t2")
      (should-not (string-search "stash" (buffer-string)))
      (kill-buffer))
    (with-current-buffer (t3-shell-kept-draft-test--open session "t1")
      (unwind-protect
          (progn
            (should (string-match-p "unsent prompt.*C-c M-s" (buffer-string)))
            ;; RET takes this thread's entry, not the newest.
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_prompt _table _pred _match _initial _history default) default)))
              (t3-shell-stash))
            (should (equal "a long unsent prompt" (t3-shell--input)))
            (let ((copy (plist-get (car t3-shell-compose--files) :path)))
              (should (equal "pixels" (with-temp-buffer (insert-file-contents copy) (buffer-string)))))
            (should-not (string-search "unsent prompt of this thread" (buffer-string))))
        (kill-buffer)))
    ;; The restored prompt was still unsent.
    (should (equal '("a long unsent prompt" "elsewhere") (t3-shell-kept-draft-test--texts)))
    (should (file-readable-p (plist-get (car (plist-get (car (t3-shell-stash-entries)) :files)) :file)))))

(ert-deftest t3-shell-kept-draft-saves-every-draft-once ()
  (t3-shell-kept-draft-test--with-shell
    ;; The draft parked by a queue edit, the changed edit and the compose page's draft.
    (setq t3-shell-compose--editing (list :run-id "q" :text "queued" :stash "before the edit" :stash-files nil))
    (t3-shell--set-input "queued, changed")
    (with-current-buffer (save-window-excursion (t3-shell-viewport-compose)) (insert "on the compose page"))
    (kill-buffer shell)
    (should (equal '("before the edit" "on the compose page" "queued, changed")
                   (sort (t3-shell-kept-draft-test--texts) #'string<)))))

(ert-deftest t3-shell-kept-draft-skips-what-is-not-a-draft ()
  (dolist (state '(blank unchanged-edit recalled moved))
    (ert-info ((format "%s" state))
      (t3-shell-kept-draft-test--with-shell
        (pcase state
          ('blank (t3-shell--set-input "  \n"))
          ('unchanged-edit
           (setq t3-shell-compose--editing (list :run-id "q" :text "queued" :stash "" :stash-files nil))
           (t3-shell--set-input "queued"))
          ('recalled (ring-insert t3-shell--input-ring "sent before") (t3-shell-previous-input 1))
          ;; The toggle moved the draft to the compose page: it is saved from there, once.
          ('moved (t3-shell--set-input "moved") (save-window-excursion (t3-shell-viewport-toggle))))
        (kill-buffer shell)
        (should (equal (and (eq state 'moved) '("moved")) (t3-shell-kept-draft-test--texts)))))))

(ert-deftest t3-shell-kept-draft-covers-parked-hidden-and-exiting ()
  (t3-shell-kept-draft-test--with-shell
    (t3-shell--set-input "hidden by M-p")
    (ring-insert t3-shell--input-ring "sent before")
    (t3-shell-previous-input 1)
    ;; The compose page takes the recalled prompt and the draft it hides.
    (with-current-buffer (save-window-excursion (t3-shell-viewport-compose))
      (goto-char (point-max))
      (insert ", edited and parked")
      (t3-shell-viewport-previous-page)
      ;; Killing the viewport alone keeps both.
      (kill-buffer))
    (should (equal '("hidden by M-p" "sent before, edited and parked")
                   (sort (t3-shell-kept-draft-test--texts) #'string<)))
    ;; Emacs exits without killing its buffers.
    (t3-shell--set-input "typed later")
    (run-hooks 'kill-emacs-hook)
    (should (member "typed later" (t3-shell-kept-draft-test--texts)))
    (should (= 3 (length (t3-shell-kept-draft-test--texts))))))

(ert-deftest t3-shell-kept-draft-behind-an-edited-recall-follows-the-editor ()
  (dolist (action '(compose shell follow-up))
    (t3-shell-kept-draft-test--with-shell
      (let ((kill-ring nil) (interprogram-cut-function nil))
        (t3-shell--set-input "in progress")
        (ring-insert t3-shell--input-ring "sent")
        (t3-shell-previous-input 1)
        (goto-char (point-max))
        (insert ", edited")
        (save-window-excursion
          (switch-to-buffer shell)
          (if (eq action 'follow-up)
              (let (sent)
                (cl-letf (((symbol-function 't3-shell-request)
                           (lambda (_env method params &optional callback _timeout)
                             (when (equal "send" method)
                               (setq sent (alist-get 'text params))
                               (funcall callback nil nil)))))
                  (with-current-buffer (t3-shell-viewport-view)
                    (t3-shell-viewport-follow-up "separate message")))
                (should (equal "separate message" sent)))
            (switch-to-buffer (t3-shell-viewport-compose))
            (should (equal "sent, edited" (buffer-string)))
            (when (eq action 'shell)
              (t3-shell-viewport-toggle)
              (should (eq shell (current-buffer)))
              (should (equal "sent, edited" (t3-shell--input))))))
        (kill-buffer shell)
        (should (equal '("in progress" "sent, edited") (sort (t3-shell-kept-draft-test--texts) #'string<)))
        (should-not (member "in progress" kill-ring))))))

(ert-deftest t3-shell-kept-draft-parked-behind-history-keeps-its-image ()
  (t3-shell-kept-draft-test--with-shell
    (ring-insert t3-shell--input-ring "already sent")
    (with-current-buffer (save-window-excursion (t3-shell-viewport-compose))
      (insert "describe the picture")
      (t3-shell-compose--yank-image 'image/png "pixels")
      (t3-shell-viewport-compose-previous-input 1)
      (should (equal "already sent" (buffer-string)))
      (t3-shell-viewport-previous-page)
      (kill-buffer))
    (should (equal '("describe the picture") (t3-shell-kept-draft-test--texts)))
    (let* ((entry (car (t3-shell-stash-entries)))
           (file (plist-get (car (plist-get entry :files)) :file)))
      (should (equal "pixels" (with-temp-buffer (insert-file-contents file) (buffer-string)))))))

(ert-deftest t3-shell-kept-draft-that-cannot-be-stashed-waits-for-a-retry ()
  (t3-shell-kept-draft-test--with-shell
    (let ((t3-shell-compose--unsaved nil))
      (t3-shell--set-input "do not lose me")
      (cl-letf (((symbol-function 't3-shell-stash--save) (lambda (_) (error "Disk full"))))
        (kill-buffer shell))
      (should-not (t3-shell-stash-entries))
      (t3-shell-retry-unsent-stash)
      (should (equal '("do not lose me") (t3-shell-kept-draft-test--texts))))))

(ert-deftest t3-shell-kept-draft-of-a-killed-shells-compose-page-keeps-its-image ()
  (t3-shell-kept-draft-test--with-shell
    (with-current-buffer (t3-shell-viewport-compose)
      (insert "with a picture")
      (t3-shell-compose--yank-image 'image/png "pixels"))
    (let ((dir t3-shell-compose--temp-dir) (t3-shell-compose--unsaved nil))
      (kill-buffer shell)
      (should-not t3-shell-compose--unsaved)
      (should-not (file-exists-p dir)))
    (let* ((entry (car (t3-shell-stash-entries))) (file (plist-get (car (plist-get entry :files)) :file)))
      (should (equal "with a picture" (plist-get entry :string)))
      (should (equal "pixels" (with-temp-buffer (insert-file-contents file) (buffer-string)))))))

(ert-deftest t3-shell-kept-draft-retry-saves-the-text-when-a-file-is-gone ()
  (t3-shell-kept-draft-test--with-shell
    (let ((t3-shell-compose--unsaved
           (list (cons shell (list :string "the text" :files '((:path "/nonexistent/shot.png" :mime "image/png" :temp t))))))
          said)
      (cl-letf (((symbol-function 'message) (lambda (format &rest args) (setq said (apply #'format-message format args)))))
        (t3-shell-retry-unsent-stash))
      (should-not t3-shell-compose--unsaved)
      (should (string-search "shot.png" said)))
    (should (equal '("the text") (t3-shell-kept-draft-test--texts)))))

;; M-p hides the draft; reading a page or changing composer must not lose it.
(ert-deftest t3-shell-kept-draft-hidden-by-history-survives-leaving-the-composer ()
  (dolist (way '(page toggle exit))
    (t3-shell-kept-draft-test--with-shell
      (setf (t3-shell-session-projection session)
            '((thread . ((id . "t1") (title . "Unit")))
              (visibleTurnItems . (((sourceItemId . "s") (item . ((id . "u") (type . "user_message") (text . "OLD PROMPT") (status . "completed"))))))))
      (save-window-excursion
        (switch-to-buffer shell)
        (if (eq way 'toggle)
            (progn (goto-char (point-max)) (insert "MY DRAFT") (t3-shell-previous-input 1) (t3-shell-viewport-toggle))
          (switch-to-buffer (t3-shell-viewport-compose))
          (insert "MY DRAFT")
          (t3-shell-viewport-compose-previous-input 1)
          (t3-shell-viewport-previous-page))
        (when (eq way 'exit) (run-hooks 'kill-emacs-hook))
        (unless (eq way 'exit)
          ;; Coming back, the old prompt still shows, and M-n leads to the draft.
          (unless (eq way 'toggle) (t3-shell-viewport-reply))
          (should (equal "OLD PROMPT" (buffer-string)))
          (t3-shell-viewport-compose-next-input 1)
          (should (equal "MY DRAFT" (buffer-string)))
          (t3-shell-viewport-compose-previous-input 1)
          (unless (eq way 'toggle) (t3-shell-viewport-previous-page))
          (kill-buffer shell)))
      (should (equal (list way "MY DRAFT") (cons way (t3-shell-kept-draft-test--texts)))))))

(ert-deftest t3-shell-kept-draft-of-a-narrowed-shell-is-saved ()
  (t3-shell-kept-draft-test--with-shell
    (let* ((narrow (lambda (buffer)
                     (with-current-buffer buffer
                       (let ((inhibit-read-only t)) (goto-char (point-min)) (insert "an answer\n"))
                       (narrow-to-region (point-min) (+ (point-min) 5)))))
           (other (t3-shell-kept-draft-test--open session "t2")))
      (t3-shell--set-input "first draft")
      (funcall narrow shell)
      (with-current-buffer other (t3-shell--set-input "second draft"))
      ;; One buffer that fails must not cost the others their drafts.
      (let ((save (symbol-function 't3-shell-compose-keep-drafts)))
        (cl-letf (((symbol-function 't3-shell-compose-keep-drafts)
                   (lambda (&rest args) (if (eq (current-buffer) shell) (error "Broken") (apply save args))))
                  ((symbol-function 'message) #'ignore))
          (t3-shell--keep-all-drafts)))
      (should (equal '("second draft") (t3-shell-kept-draft-test--texts)))
      (let ((t3-shell-compose-keep-drafts nil)) (kill-buffer other))
      (kill-buffer shell)
      (should-not (buffer-live-p shell))
      (should (equal '("first draft" "second draft") (t3-shell-kept-draft-test--texts))))))

(provide 't3-shell-kept-draft-unit)
;;; t3-shell-kept-draft-unit.el ends here
