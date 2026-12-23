;;; t3-shell-voice.el --- External dictation for T3 drafts -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell)

(defvar-local t3-shell-voice--process nil)
(defvar-local t3-shell-voice--pending nil)

(defun t3-shell-voice--cancel ()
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

(defun t3-shell-voice--start ()
  (unless (and (consp t3-shell-voice-command) (seq-every-p #'stringp t3-shell-voice-command))
    (user-error "Configure t3-shell-voice-command with a local dictation program and arguments"))
  (let ((default-directory temporary-file-directory)
        (source (current-buffer)) (draft (t3-shell--input))
        (edit t3-shell-compose--editing) (offset (- (point) t3-shell--input-start))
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
                                 (cond ((not (and (eq (process-status process) 'exit) (= (process-exit-status process) 0)))
                                        (message "T3: Dictation failed (exit %d)" (process-exit-status process)))
                                       ((string-empty-p text) (message "T3: No speech recognized"))
                                       ((and (equal draft (t3-shell--input)) (eq edit t3-shell-compose--editing))
                                        (t3-shell-voice--insert text (+ t3-shell--input-start offset))
                                        (message "T3: Dictation inserted for review"))
                                       (t (setq t3-shell-voice--pending text)
                                          (message "T3: Draft changed. Use M-x t3-shell-insert-transcript")))))))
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
Finishing sends EOF to `t3-shell-voice-command'.  With a prefix argument,
cancel the recording and discard any pending transcript."
  (interactive "P" t3-shell-mode t3-shell-viewport-compose-mode)
  (with-current-buffer (t3-shell-voice--composer)
    (t3-shell-voice--dictate cancel)))

(defun t3-shell-voice--dictate (cancel)
  "Start, finish or (with CANCEL) cancel dictation in this composer."
  (unless (derived-mode-p 't3-shell-mode 't3-shell-viewport-compose-mode)
    (user-error "Open a T3 composer first"))
  (cond (cancel (t3-shell-voice--cancel) (setq t3-shell-voice--pending nil) (message "T3: Dictation cancelled"))
        (t3-shell-voice--process (process-send-eof t3-shell-voice--process))
        (t3-shell-voice--pending (user-error "Insert pending dictation first or discard with a prefix argument"))
        ((not (t3-shell--in-input-p)) (user-error "Move to the prompt before dictating"))
        (t (t3-shell-voice--start))))

(provide 't3-shell-voice)
;;; t3-shell-voice.el ends here
