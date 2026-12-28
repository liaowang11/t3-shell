;;; t3-shell-attachment-controls-unit.el --- Shared composer controls -*- lexical-binding: t; -*-

(require 'ert)
(require 'dnd)
(require 'url-util)
(require 't3-shell-viewport)
(require 't3-shell-voice)

(defmacro t3-shell-attachment-test--each-composer (&rest body)
  "Run BODY in a fresh shell and again in its viewport composer."
  (declare (indent 0))
  `(dolist (viewport-p '(nil t))
     (ert-info ((if viewport-p "viewport composer" "shell composer"))
       (save-window-excursion
         (let* ((env (t3-shell-env--make :url "https://attachments.invalid" :state 'connected))
                (shell (t3-shell--session-buffer (t3-shell-make-session env "attachment-test")))
                (source (make-temp-file "t3 user attachment "))
                viewport)
           (unwind-protect
               (progn
                 (switch-to-buffer shell)
                 (when viewport-p (setq viewport (t3-shell-viewport-compose)))
                 ,@body)
             (when (buffer-live-p viewport) (kill-buffer viewport))
             (when (buffer-live-p shell) (kill-buffer shell))
             (delete-file source)))))))

(defun t3-shell-attachment-test--key (key command)
  "Invoke COMMAND through KEY in the selected composer's active keymaps."
  (let ((binding (key-binding (kbd key))))
    (should (eq binding command))
    (call-interactively binding)))

(defun t3-shell-attachment-test--dictate-key ()
  "Dictate through the thread-command key, as a user does in this composer.
A viewport composer's \\`C-c C-x' runs the command in its shell."
  (if (derived-mode-p 't3-shell-viewport-compose-mode)
      (progn (should (eq 't3-shell-viewport-thread-commands (key-binding (kbd "C-c C-x"))))
             (call-interactively (lookup-key (t3-shell-viewport--thread-map) "V")))
    (t3-shell-attachment-test--key "C-c C-x V" 't3-shell-dictate)))

(defun t3-shell-attachment-test--paste ()
  ;; Supply just the OS clipboard and image capability.  Let real `yank-media'
  ;; discover the registered handler and execute it (also on a nox CI runner).
  (let ((lookup (symbol-function 'executable-find)))
    (cl-letf (((symbol-function 'executable-find)
               (lambda (name &rest args) (unless (equal name "pngpaste") (apply lookup name args))))
              ((symbol-function 'image-type-available-p) (lambda (type) (eq type 'png)))
              ((symbol-function 'gui-get-selection)
               (lambda (selection type)
                 (should (eq selection 'CLIPBOARD))
                 (pcase type ('TARGETS [image/png]) ('image/png (unibyte-string 137 80 78 71 0 255))))))
      (t3-shell-attachment-test--key "C-c C-y" 't3-shell-paste-image))))

(defun t3-shell-attachment-test--drop (source)
  ;; Exercise Emacs's dispatch, not just T3's drop callback.
  (should (eq 'private (dnd-handle-multiple-urls
                        (selected-window) (list (url-encode-url (concat "file://" source))) 'copy))))

(ert-deftest t3-shell-dictation-inserts-only-into-the-original-composer ()
  (t3-shell-attachment-test--each-composer
    (goto-char (point-max))
    (insert "Review ")
    (let ((t3-shell-voice-command '("sh" "-c" "printf 'one line\\n'; printf 'diagnostic' >&2")))
      (t3-shell-attachment-test--dictate-key)
      (while t3-shell-voice--process (accept-process-output nil 0.02))
      (should (equal "Review one line" (t3-shell--input)))
      (let ((t3-shell-voice-command '("sh" "-c" "read line; printf 'late result'")))
        (t3-shell-dictate)
        (t3-shell--set-input "replacement")
        (t3-shell-dictate)
        (while t3-shell-voice--process (accept-process-output nil 0.02))
        (should (equal "replacement" (t3-shell--input)))
        (should (equal "late result" t3-shell-voice--pending))
        (goto-char (point-max))
        (t3-shell-insert-transcript)
        (should (equal "replacement late result" (t3-shell--input)))))))

(ert-deftest t3-shell-dictation-disabled-and-cancel-leave-the-draft-alone ()
  (t3-shell-attachment-test--each-composer
    (let ((t3-shell-voice-command nil))
      (should-error (t3-shell-dictate) :type 'user-error))
    (let ((t3-shell-voice-command '("sh" "-c" "read line; printf cancelled")))
      (goto-char (point-max)) (insert "Draft")
      (t3-shell-dictate)
      (t3-shell-dictate t)
      (should (equal "Draft" (t3-shell--input)))
      (should-not t3-shell-voice--pending))))

(ert-deftest t3-shell-attachment-controls-stage-and-remove-in-both-composers ()
  (t3-shell-attachment-test--each-composer
    (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) source)))
      (t3-shell-attachment-test--key "C-c C-f" 't3-shell-attach-file))
    (t3-shell-attachment-test--drop source)
    (should (= 1 (length t3-shell-compose--files))) ; same path, not a second attachment
    (t3-shell-attachment-test--paste)
    (let* ((image (cadr t3-shell-compose--files))
           (path (plist-get image :path)))
      (should (plist-get image :temp))
      (should (file-in-directory-p path (buffer-local-value 't3-shell-compose--temp-dir shell)))
      (should (equal (plist-get image :mime) "image/png"))
      (should (equal source (plist-get (car t3-shell-compose--files) :path)))
      ;; Canceling the removal picker must leave both attachments intact.
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (signal 'quit nil))))
        (should (eq 'quit (condition-case nil (t3-shell-attachment-test--key "C-c C-d" 't3-shell-detach)
                            (quit 'quit)))))
      (should (file-exists-p path))
      (should (= 2 (length t3-shell-compose--files)))
      (if viewport-p
          (progn
            (insert "keep?")
            (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) nil)))
              (should-error (t3-shell-viewport-compose-cancel) :type 'user-error))
            (should (file-exists-p path))
            (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
              (t3-shell-viewport-compose-cancel))
            (should (derived-mode-p 't3-shell-viewport-view-mode))
            (should-not (rassq 't3-shell-compose-drop dnd-protocol-alist))
            (should-not (eq (key-binding (kbd "C-c C-y")) 't3-shell-paste-image)))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt choices &rest _) (car (rassq image choices)))))
          (t3-shell-attachment-test--key "C-c C-d" 't3-shell-detach)))
      (should-not (file-exists-p path))
      (should (file-exists-p source)))
    (with-temp-buffer
      (text-mode)
      (should-not (rassq 't3-shell-compose-drop dnd-protocol-alist))
      (should-not (eq (key-binding (kbd "C-c C-y")) 't3-shell-paste-image)))))

(ert-deftest t3-shell-attachment-controls-upload-failure-and-retry-in-both-composers ()
  (t3-shell-attachment-test--each-composer
    (t3-shell-attachment-test--drop source)
    (t3-shell-attachment-test--paste)
    (let ((image (plist-get (cadr t3-shell-compose--files) :path))
          paths finish)
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env method params &optional callback _timeout)
                   (when (equal method "send")
                     (push (seq-map (lambda (f) (alist-get 'path f)) (alist-get 'files params)) paths)
                     (setq finish callback)))))
        (if viewport-p (t3-shell-viewport-compose-send) (t3-shell-send-input))
        (when viewport-p (kill-buffer viewport))
        (should (equal paths (list (list source image))))
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (insert-file-contents-literally image)
          (should (equal (buffer-string) (unibyte-string 137 80 78 71 0 255))))
        (funcall finish nil "Upload interrupted")
        (with-current-buffer shell
          (should (equal (mapcar (lambda (f) (plist-get f :path)) t3-shell-compose--files)
                         (list source image)))
          (should (file-readable-p image))
          (setq finish nil)
          (t3-shell-send-input))
        (should (equal paths (list (list source image) (list source image))))
        (funcall finish nil nil)
        (should-not (file-exists-p image))
        (should (file-exists-p source))))))

;;; t3-shell-attachment-controls-unit.el ends here

(ert-deftest t3-shell-newline-continues-a-list ()
  (t3-shell-attachment-test--each-composer
    (pcase-dolist (`(,typed ,expected)
                   '(("- first" "- first\n- ") ("* a" "* a\n* ") ("9. nine" "9. nine\n10. ") ("2) two" "2) two\n3) ")
                     ("intro\n  - deep" "intro\n  - deep\n  - ")
                     ;; A newline after an empty item ends the list.
                     ("- first\n- " "- first\n\n") ("1. " "\n")
                     ("plain" "plain\n") ("-5 degrees" "-5 degrees\n") ("1.5 times" "1.5 times\n")))
      (let ((start (or t3-shell--input-start (point-min))))
        (delete-region start (point-max))
        (goto-char (point-max))
        (insert typed)
        (call-interactively #'newline)
        (should (equal expected (buffer-substring-no-properties start (point-max))))
        (should (eobp))))
    ;; Splitting an item keeps both halves in the list, also right after the marker.
    (pcase-dolist (`(,back ,expected) '((3 "- one\n- two") (7 "-\n- one two")))
      (let ((start (or t3-shell--input-start (point-min))))
        (delete-region start (point-max))
        (insert "- one two")
        (backward-char back)
        (call-interactively #'newline)
        (should (equal expected (replace-regexp-in-string " +$" "" (buffer-substring-no-properties start (point-max)))))))
    ;; Text that arrives whole is left alone.
    (let ((start (or t3-shell--input-start (point-min))))
      (delete-region start (point-max))
      (insert-for-yank "- pasted\n")
      (should (equal "- pasted\n" (buffer-substring-no-properties start (point-max)))))))

(ert-deftest t3-shell-screenshot-is-attached-when-taken ()
  (t3-shell-attachment-test--each-composer
    (cl-flet ((shoot (script)
                (let ((t3-shell-screenshot-command (list "sh" "-c" script)) messages)
                  (cl-letf (((symbol-function 'message)
                             (lambda (format &rest args) (when format (push (apply #'format-message format args) messages)))))
                    (t3-shell-attachment-test--key "C-c M-p" 't3-shell-attach-screenshot)
                    (with-timeout (5 (ert-fail "No outcome"))
                      (while (null messages) (accept-process-output nil 0.01))))
                  (car messages))))
      (let ((files (lambda () (with-current-buffer shell t3-shell-compose--files))) staged)
        ;; Escape leaves no picture: nothing is attached, and nothing fails.
        (should (equal "No screenshot attached" (shoot "exit 1")))
        (should (equal "No screenshot attached: no permission" (shoot "echo no permission >&2; exit 1")))
        (should-not (or (funcall files) t3-shell-compose--files))
        (should (string-prefix-p "Attached screenshot-" (shoot "printf PNG > \"$0\"")))
        (setq staged (car (or t3-shell-compose--files (funcall files))))
        (should (equal "image/png" (plist-get staged :mime)))
        (should (equal "PNG" (with-temp-buffer (insert-file-contents (plist-get staged :path)) (buffer-string)))))
      (let ((t3-shell-screenshot-command '("t3-no-such-program")))
        (should-error (t3-shell-attach-screenshot) :type 'user-error)))))

(defmacro t3-shell-attachment-test--with-recorder (answer &rest body)
  "Run BODY in each composer of a server that transcribes.
A stand-in records until it is interrupted.  ANSWER, a function of the method
and its parameters, returns (RESULT ERROR); `requests' lists the methods."
  (declare (indent 1))
  `(t3-shell-attachment-test--each-composer
    (let ((t3-shell-voice-command nil) requests files
          (t3-shell-voice-recorder
           '("sh" "-c" "trap 'printf sound > \"$0\"; exit 1' INT; echo noise; while :; do sleep 0.02; done")))
      (ignore requests files)
      (setf (t3-shell-env-capabilities env) '((voiceTranscription . t)))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env method params callback &rest _)
                   (push method requests)
                   (when-let* ((file (alist-get 'path params)))
                     (push file files)
                     (should (equal "sound" (with-temp-buffer (insert-file-contents file) (buffer-string)))))
                   (apply callback (funcall ,answer method params)))))
        ,@body))))

(defun t3-shell-attachment-test--record ()
  "Dictate, and finish as soon as the stand-in is recording."
  (t3-shell-attachment-test--dictate-key)
  (let ((process t3-shell-voice--process) (deadline (+ (float-time) 5)))
    (should (process-live-p process))
    (add-function :before (process-filter process) (lambda (process _) (process-put process 'heard t)))
    ;; Its first output says that it waits for the interrupt.
    (while (and (not (process-get process 'heard)) (< (float-time) deadline)) (accept-process-output process 0.02))
    (t3-shell-dictate)
    (while (and (process-live-p process) (< (float-time) deadline)) (accept-process-output process 0.02))
    (accept-process-output nil 0.01)
    (should-not (process-live-p process))))

(ert-deftest t3-shell-dictation-is-transcribed-by-the-server ()
  (t3-shell-attachment-test--with-recorder
      (lambda (method _) (if (equal method "voice-ready") '(nil nil) '("one line" nil)))
    (goto-char (point-max)) (insert "Review ")
    (t3-shell-attachment-test--record)
    (should (equal "Review one line" (t3-shell--input)))
    (should (equal '("voice-transcribe" "voice-ready") requests))
    (should-not (file-exists-p (car files)))))

(ert-deftest t3-shell-dictation-keeps-a-recording-the-server-did-not-transcribe ()
  (let ((failure "The server is busy"))
    (t3-shell-attachment-test--with-recorder
        (lambda (method _) (if (equal method "voice-ready") '(nil nil) (if failure (list nil failure) '("spoken" nil))))
      (goto-char (point-max))
      (setq failure "The server is busy")
      (t3-shell-attachment-test--record)
      (should (equal "" (t3-shell--input)))
      (should (file-exists-p (car files)))
      ;; Dictating again sends the same recording.
      (setq failure nil)
      (t3-shell-dictate)
      (should (equal "spoken" (t3-shell--input)))
      (should (equal (car files) (cadr files)))
      (should-not (file-exists-p (car files)))
      (setq failure "The server is busy")
      (t3-shell--set-input "") (goto-char (point-max))
      (t3-shell-attachment-test--record)
      (t3-shell-dictate t)
      (should-not (file-exists-p (car files))))))

(ert-deftest t3-shell-dictation-says-what-is-missing-before-recording ()
  (let ((ready "This server has no speech model yet."))
    (t3-shell-attachment-test--with-recorder (lambda (_ _) (list ready nil))
      (goto-char (point-max))
      (let (shown)
        (cl-letf (((symbol-function 'message) (lambda (format &rest args) (setq shown (apply #'format format args)))))
          (t3-shell-dictate))
        (should (equal "T3: This server has no speech model yet." shown))
        (should-not t3-shell-voice--process))
      (let ((t3-shell-voice-recorder nil))
        (cl-letf (((symbol-function 'executable-find) #'ignore))
          (should (string-search "ffmpeg" (cadr (should-error (t3-shell-dictate) :type 'user-error))))))
      (setf (t3-shell-env-capabilities env) nil)
      (should (string-search "t3-shell-voice-command" (cadr (should-error (t3-shell-dictate) :type 'user-error)))))))

(ert-deftest t3-shell-dictation-goes-to-the-server-it-was-started-for ()
  (let ((failure nil) servers)
    (t3-shell-attachment-test--with-recorder
        (lambda (method _) (if (equal method "voice-ready") '(nil nil) (if failure (list nil failure) '("spoken" nil))))
      (let ((request (symbol-function 't3-shell-request))
            (other (t3-shell-env--make :url "https://other.invalid" :id "b" :state 'connected))
            (session (t3-shell-buffer-session shell)) shown)
        (setf (t3-shell-env-id env) "a")
        (setq servers nil failure "The server is busy")
        (cl-letf (((symbol-function 't3-shell-request)
                   (lambda (env &rest args) (push (t3-shell-env-id env) servers) (apply request env args)))
                  ((symbol-function 'message) (lambda (format &rest args) (when format (setq shown (apply #'format format args))))))
          (goto-char (point-max))
          (t3-shell-attachment-test--record)
          (should (equal '("a" "a") servers))
          ;; The draft goes to another server: the recording does not.
          (setf (t3-shell-session-env session) other)
          (t3-shell-dictate)
          (should (equal '("a" "a" "a") servers))
          ;; Another server answers where the first did: it does not get it either.
          (setf (t3-shell-env-id env) "c")
          (setq shown nil)
          (t3-shell-dictate)
          (should (length= servers 3))
          (should (string-search "different T3 server" shown))
          (should (file-exists-p (car files)))
          (t3-shell-dictate t)
          (should-not (file-exists-p (car files))))))))

(ert-deftest t3-shell-dictation-leaves-no-recording-when-emacs-exits ()
  (t3-shell-attachment-test--with-recorder
      (lambda (method _) (if (equal method "voice-ready") '(nil nil) '(nil "The server is busy")))
    (goto-char (point-max))
    (t3-shell-attachment-test--record)
    (should (file-exists-p (car files)))
    (should (memq #'t3-shell-voice--forget-all kill-emacs-hook))
    (t3-shell-voice--forget-all)
    (should-not (file-exists-p (car files)))))
