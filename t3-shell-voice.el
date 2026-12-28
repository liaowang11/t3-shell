;;; t3-shell-voice.el --- Dictation for T3 drafts -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell)

(defvar-local t3-shell-voice--process nil)
(defvar-local t3-shell-voice--pending nil)
(defvar-local t3-shell-voice--asked nil "What the server is asked now, a unique object.")
(defvar-local t3-shell-voice--recording nil
  "The recording being made or sent, as (FILE PLACE SERVER).
PLACE is as `t3-shell-voice--place' returns it, SERVER as
`t3-shell-voice--server' does.")

(defun t3-shell-voice--cancel ()
  (setq t3-shell-voice--asked nil)
  (t3-shell-voice--forget-recording)
  (when-let* ((process t3-shell-voice--process))
    (setq t3-shell-voice--process nil)
    (when (process-live-p process) (delete-process process))))

(defun t3-shell-voice--insert (text position)
  (let ((advance (= position (point))))
    (save-excursion
      (save-restriction
        (widen)
        (goto-char position)
        (unless (or (= position t3-shell--input-start) (memq (char-before) '(?\s ?\t ?\n))) (insert " "))
        (insert text)
        (unless (or (eobp) (memq (char-after) '(?\s ?\t ?\n ?. ?, ?! ??))) (insert " "))
        (setq position (point))))
    (when advance (goto-char position))))

(defun t3-shell-insert-transcript ()
  "Insert this composer's pending dictation at point, without sending it."
  (interactive nil t3-shell-mode t3-shell-viewport-compose-mode)
  (unless (derived-mode-p 't3-shell-mode 't3-shell-viewport-compose-mode)
    (user-error "Open a T3 composer first"))
  (unless (and t3-shell-voice--pending (t3-shell--in-input-p))
    (user-error "No pending dictation here. Move to the original prompt"))
  (t3-shell-voice--insert t3-shell-voice--pending (point))
  (setq t3-shell-voice--pending nil))

(defun t3-shell-voice--place ()
  "Where dictation started: the draft, the prompt being edited and the offset."
  (list (t3-shell--input) t3-shell-compose--editing (- (point) t3-shell--input-start)))

(defun t3-shell-voice--deliver (text place)
  "Insert TEXT at PLACE for review, or keep it when the draft changed since."
  (pcase-let ((`(,draft ,edit ,offset) place))
    (cond ((string-empty-p text) (message "T3: No speech recognized"))
          ((and (equal draft (t3-shell--input)) (eq edit t3-shell-compose--editing))
           (t3-shell-voice--insert text (+ t3-shell--input-start offset))
           (message "T3: Dictation inserted for review"))
          (t (setq t3-shell-voice--pending text)
             (message "T3: Draft changed. Use M-x t3-shell-insert-transcript")))))

;;;; Transcribed by the server

(defun t3-shell-voice--recorder ()
  "The program that records, with its arguments but the file to write.
Nil when there is none."
  (or t3-shell-voice-recorder
      (seq-find (lambda (command) (executable-find (car command)))
                `(("rec" "-q" "-c" "1" "-r" "16000" "-b" "16" "-e" "signed-integer" "-L" "-t" "raw")
                  ("arecord" "-q" "-c" "1" "-r" "16000" "-f" "S16_LE" "-t" "raw")
                  ,@(when-let* ((input (pcase system-type
                                         ('darwin '("avfoundation" "-i" ":default"))
                                         ('gnu/linux '("pulse" "-i" "default")))))
                      `(("ffmpeg" "-nostdin" "-loglevel" "error" "-y" "-f" ,@input "-ac" "1" "-ar" "16000" "-f" "s16le")))))))

(defun t3-shell-voice--server ()
  "Who transcribes for this composer: (ENV ID PROJECT-ID).
It stays the same while the draft can move to another server."
  (let* ((session (t3-shell-current-session)) (env (t3-shell-session-env session)))
    (list env (t3-shell-env-id env) (t3-shell-session-project-id session))))

(defun t3-shell-voice--forget-recording ()
  "Delete the recording, if there is one."
  (when-let* ((file (car t3-shell-voice--recording)))
    (setq t3-shell-voice--recording nil)
    (ignore-errors (delete-file file))))

(defun t3-shell-voice--forget-all ()
  "Delete the recordings of every composer as Emacs exits."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer (t3-shell-voice--forget-recording))))

(defun t3-shell-voice--ask (server method params then &optional failed)
  "Send METHOD with PARAMS to SERVER and call THEN here with the result.
On an error call FAILED with it.  Neither runs once dictation was cancelled."
  (let* ((buffer (current-buffer)) (asked (list method)) (env (car server))
         (done (lambda (result failure)
                 (when (buffer-live-p buffer)
                   (with-current-buffer buffer
                     (when (eq asked t3-shell-voice--asked)
                       (setq t3-shell-voice--asked nil)
                       (cond ((not failure) (funcall then result))
                             (failed (funcall failed failure))
                             (t (message "T3: %s" failure)))))))))
    (setq t3-shell-voice--asked asked)
    (if (equal (nth 1 server) (t3-shell-env-id env)) (t3-shell-request env method params done 600)
      (funcall done nil (format "A different T3 server now answers at %s." (t3-shell-env-url env))))))

(defun t3-shell-voice--start-recording ()
  "Record for the server to transcribe, once it says that it can."
  (let* ((default-directory temporary-file-directory) (server (t3-shell-voice--server)) (env (car server)))
    (unless (t3-shell-truthy (alist-get 'voiceTranscription (t3-shell-env-capabilities env)))
      (user-error "%s does not transcribe speech.  Set `t3-shell-voice-command' to a local dictation program" (t3-shell-env-label env)))
    (unless (t3-shell-voice--recorder)
      (user-error "No program to record with.  Install ffmpeg or sox, or set `t3-shell-voice-recorder'"))
    (let ((place (t3-shell-voice--place)))
      (t3-shell-voice--ask server "voice-ready" nil
                           (lambda (problem)
                             (if (t3-shell-string problem) (message "T3: %s" problem)
                               (t3-shell-voice--record place server)))))))

(defun t3-shell-voice--record (place server)
  "Record what is dictated at PLACE, for SERVER, until dictation is repeated."
  (let* ((default-directory temporary-file-directory)
         (source (current-buffer)) (file (make-temp-file "t3-shell-voice-" nil ".raw"))
         (command (append (t3-shell-voice--recorder) (list file))))
    (setq t3-shell-voice--recording (list file place server))
    (add-hook 'kill-emacs-hook #'t3-shell-voice--forget-all)
    (add-hook 'kill-buffer-hook #'t3-shell-voice--cancel nil t)
    (add-hook 'change-major-mode-hook #'t3-shell-voice--cancel nil t)
    (condition-case nil
        (setq t3-shell-voice--process
              (make-process
               :name "T3 recording" :command command :connection-type 'pipe :noquery t :filter #'ignore
               :sentinel (lambda (process _event)
                           (when (and (memq (process-status process) '(exit signal failed)) (buffer-live-p source))
                             (with-current-buffer source
                               (when (eq t3-shell-voice--process process)
                                 (setq t3-shell-voice--process nil)
                                 (t3-shell-voice--transcribe)))))))
      (file-error (t3-shell-voice--forget-recording)
                  (user-error "Could not start %s" (car command))))
    (process-put t3-shell-voice--process 'recording t)
    (message "T3: Recording for %s to transcribe.  Repeat to finish, use a prefix argument to cancel"
             (t3-shell-env-label (car server)))))

(defun t3-shell-voice--transcribe ()
  "Have the server transcribe the recording, which stays until it did."
  (pcase-let ((`(,file ,place ,server) t3-shell-voice--recording))
    (if (zerop (or (file-attribute-size (file-attributes file)) 0))
        (progn (t3-shell-voice--forget-recording)
               (message "T3: Nothing was recorded.  Check the microphone, and that Emacs may use it"))
      (message "T3: Transcribing…")
      (t3-shell-voice--ask server "voice-transcribe"
                           `((path . ,file) ,@(when-let* ((project (nth 2 server))) `((projectId . ,project))))
                           (lambda (text)
                             (t3-shell-voice--forget-recording)
                             (t3-shell-voice--deliver (or text "") place))
                           (lambda (failure)
                             (message "T3: %s  The recording is kept: dictate again to resend it, with a prefix argument to discard it"
                                      failure))))))

;;;; Transcribed by a local program

(defun t3-shell-voice--start ()
  (unless (and (consp t3-shell-voice-command) (seq-every-p #'stringp t3-shell-voice-command))
    (user-error "Set `t3-shell-voice-command' to a list of a program and its arguments"))
  (let ((default-directory temporary-file-directory)
        (source (current-buffer)) (place (t3-shell-voice--place))
        (errors (make-pipe-process :name "T3 dictation diagnostics" :filter #'ignore :noquery t))
        (output (generate-new-buffer " *T3 voice*")))
    (unwind-protect
        (progn
          (setq t3-shell-voice--process
                (make-process
                 :name "T3 dictation" :command t3-shell-voice-command :buffer output
                 :connection-type 'pipe :coding 'utf-8-unix :noquery t :stderr errors
                 :sentinel
                 (lambda (process _event)
                   (when (memq (process-status process) '(exit signal failed))
                     (unwind-protect
                         (when (buffer-live-p source)
                           (with-current-buffer source
                             (when (eq t3-shell-voice--process process)
                               (setq t3-shell-voice--process nil)
                               (let ((text (with-current-buffer (process-buffer process) (string-trim (buffer-string)))))
                                 (if (and (eq (process-status process) 'exit) (= (process-exit-status process) 0))
                                     (t3-shell-voice--deliver text place)
                                   (message "T3: Dictation failed (exit %d)" (process-exit-status process)))))))
                       (when (process-live-p errors) (delete-process errors))
                       (when (buffer-live-p output) (kill-buffer output)))))))
          (add-hook 'kill-buffer-hook #'t3-shell-voice--cancel nil t)
          (add-hook 'change-major-mode-hook #'t3-shell-voice--cancel nil t)
          (message "T3: Dictating. Repeat to finish, use a prefix argument to cancel"))
      (unless t3-shell-voice--process
        (delete-process errors)
        (kill-buffer output)))))

(defvar t3-shell-viewport--session)

(defun t3-shell-voice--composer ()
  "The composer to dictate into.
A viewport runs thread commands in its shell; when the selected window shows
that shell's viewport composer, dictate there, where the user is typing."
  (let ((shown (window-buffer)))
    (if (and (derived-mode-p 't3-shell-mode)
             (not (eq shown (current-buffer)))
             (eq 't3-shell-viewport-compose-mode (buffer-local-value 'major-mode shown))
             (eq t3-shell--session (buffer-local-value 't3-shell-viewport--session shown)))
        shown
      (current-buffer))))

(defun t3-shell-dictate (&optional cancel)
  "Start dictation in this composer, or finish the one running.
`t3-shell-voice-command' transcribes it, or, when that is unset, the server.
The text goes into the draft for review.  With a prefix argument, cancel the
recording and discard any pending transcript."
  (interactive "P" t3-shell-mode t3-shell-viewport-compose-mode)
  (with-current-buffer (t3-shell-voice--composer)
    (t3-shell-voice--dictate cancel)))

(defun t3-shell-voice--dictate (cancel)
  "Start, finish or (with CANCEL) cancel dictation in this composer."
  (unless (derived-mode-p 't3-shell-mode 't3-shell-viewport-compose-mode)
    (user-error "Open a T3 composer first"))
  (cond (cancel (t3-shell-voice--cancel) (setq t3-shell-voice--pending nil) (message "T3: Dictation cancelled"))
        (t3-shell-voice--process
         (if (process-get t3-shell-voice--process 'recording) (interrupt-process t3-shell-voice--process)
           (process-send-eof t3-shell-voice--process)))
        (t3-shell-voice--asked (user-error "Wait for the server, or cancel with a prefix argument"))
        (t3-shell-voice--recording (t3-shell-voice--transcribe))
        (t3-shell-voice--pending (user-error "Insert pending dictation first or discard with a prefix argument"))
        ((not (t3-shell--in-input-p)) (user-error "Move to the prompt before dictating"))
        (t3-shell-voice-command (t3-shell-voice--start))
        (t (t3-shell-voice--start-recording))))

(provide 't3-shell-voice)
;;; t3-shell-voice.el ends here
