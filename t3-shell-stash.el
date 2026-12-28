;;; t3-shell-stash.el --- T3 Shell: stash prompts for later -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Stock's composer stash (Mod+S): set the prompt aside with its attachments and context
;; records, and restore it later into any composer.  Stock keeps at most 20 entries in local
;; storage; T3 Shell keeps them in `t3-shell-stash-directory', one directory per entry holding
;; copies of the attached files, so an entry survives Emacs restarts and the original files.
;; Restoring takes the entry out of the stash, as stock does.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell-util)
(require 't3-shell-compose)

(defvar t3-shell--input-start)
(declare-function t3-shell--input "t3-shell")
(declare-function t3-shell--set-input "t3-shell")
(declare-function t3-shell-rerender "t3-shell")
(declare-function t3-shell-viewport--live-shell "t3-shell-viewport")
(declare-function t3-shell-links--input-chips "t3-shell-links")
(declare-function t3-shell-links-records "t3-shell-links")
(declare-function t3-shell-compose-check-keys "t3-shell-compose" (&optional verb))
(autoload 't3-shell-secret-redact "t3-shell-secret")

(defcustom t3-shell-stash-directory (locate-user-emacs-file "t3-shell/stash/")
  "Where stashed prompts and copies of their attachments are kept."
  :type 'directory :group 't3-shell)

(defconst t3-shell-stash-max-entries 20
  "Stock MAX_STASH_ENTRIES.
Prompts saved when their shell died have a limit of their own, this many too.")

(defun t3-shell-stash--index-file () (expand-file-name "index.eld" t3-shell-stash-directory))

(defun t3-shell-stash-entries ()
  "Stashed prompts, newest first: plists (:id :created :string :files :thread).
THREAD identifies a draft saved on close or after a failed send."
  (let ((file (t3-shell-stash--index-file)))
    (when (file-readable-p file)
      (with-temp-buffer
        (let ((coding-system-for-read 'utf-8-emacs-unix)) (insert-file-contents file))
        (ignore-errors (read (current-buffer)))))))

(defun t3-shell-stash-entry-for-thread (thread-id)
  "The newest entry holding an unsent prompt of THREAD-ID, or nil."
  (seq-find (lambda (entry) (equal thread-id (plist-get entry :thread))) (t3-shell-stash-entries)))

(defun t3-shell-stash--save (entries)
  (make-directory t3-shell-stash-directory t)
  (set-file-modes t3-shell-stash-directory #o700)
  ;; A prompt may quote a coding cookie, or hold characters that no other system can write.
  (let ((print-length nil) (print-level nil) (print-circle nil) (coding-system-for-write 'utf-8-emacs-unix))
    (with-temp-file (t3-shell-stash--index-file)
      (prin1 entries (current-buffer)))))

(defun t3-shell-stash--printable (string)
  "STRING with only T3 Shell's own text properties, which print readably.
Those are mentions and references."
  (let ((copy (substring-no-properties string))
        (props (delete-dups (cl-loop for interval in (object-intervals string)
                                     append (cl-loop for (prop _) on (nth 2 interval) by #'cddr
                                                     when (string-prefix-p "t3-shell-" (symbol-name prop))
                                                     collect prop)))))
    ;; One put per run, so a run keeps one (eq) value after reading back: mention checks
    ;; walk runs with `next-single-property-change'.
    (dolist (prop props)
      (let ((pos 0))
        (while (< pos (length string))
          (let ((next (next-single-property-change pos prop string (length string)))
                (value (get-text-property pos prop string)))
            (when value (put-text-property pos next prop value copy))
            (setq pos next)))))
    copy))

(defun t3-shell-stash--entry-dir (id) (expand-file-name id t3-shell-stash-directory))

(defconst t3-shell-stash--key-char #x100000
  "First private-use character used to disambiguate stash candidates.")

(defun t3-shell-stash--drop (entry)
  (ignore-errors (delete-directory (t3-shell-stash--entry-dir (plist-get entry :id)) t)))

(defun t3-shell-stash--unique-id ()
  "Return a unique stash entry identifier."
  (let ((base (format-time-string "%Y%m%dT%H%M%S%3N"))
        (existing (mapcar (lambda (e) (plist-get e :id)) (t3-shell-stash-entries)))
        (suffix 0)
        id)
    (setq id base)
    (while (or (member id existing) (file-exists-p (t3-shell-stash--entry-dir id)))
      (setq id (format "%s-%d" base (cl-incf suffix))))
    id))

(defun t3-shell-stash--copy-files (dir files)
  "Copy FILES into numbered subdirectories under DIR."
  (make-directory dir t)
  (cl-loop for f in files
           for i from 0
           collect
           (let* ((src (plist-get f :path))
                  (name (file-name-nondirectory src))
                  (slot-dir (expand-file-name (number-to-string i) dir))
                  (copy (expand-file-name name slot-dir)))
             (make-directory slot-dir t)
             (copy-file src copy t)
             (list :name name :mime (plist-get f :mime) :file copy))))

(defun t3-shell-stash-save-composition (composition)
  "Save COMPOSITION (:string :files :thread) to the stash.
The prompt stays as it is.  Past `t3-shell-stash-max-entries' the
oldest entry of the same kind, stashed by hand or saved for a thread,
makes room.  Returns the entries count."
  (let ((string (t3-shell-secret-redact (or (plist-get composition :string) "")))
        (files (plist-get composition :files)))
    (when (and (string-blank-p string) (null files))
      (user-error "Nothing to stash"))
    (let* ((id (t3-shell-stash--unique-id))
           (dir (t3-shell-stash--entry-dir id))
           (entry (list :id id :created (format-time-string "%FT%T%z")
                        :string (t3-shell-stash--printable string)
                        :files (t3-shell-stash--copy-files dir files)
                        :thread (plist-get composition :thread)))
           (entries (cons entry (t3-shell-stash-entries)))
           (saved (and (plist-get entry :thread) t))
           (over (nthcdr t3-shell-stash-max-entries
                         (seq-filter (lambda (e) (eq saved (and (plist-get e :thread) t))) entries)))
           (kept (seq-remove (lambda (e) (memq e over)) entries)))
      (mapc #'t3-shell-stash--drop over)
      (t3-shell-stash--save kept)
      (length kept))))

(defun t3-shell-stash--require-prompt ()
  "Signal a `user-error' unless this buffer has a T3 Shell prompt."
  (unless (bound-and-true-p t3-shell--input-start)
    (t3-shell--need-shell)))

(defun t3-shell-stash-prompt ()
  "Set the prompt, its mentions, references and attachments aside.
This is stock's composer stash."
  (interactive nil t3-shell-mode t3-shell-viewport-compose-mode)
  (t3-shell-stash--require-prompt)
  (t3-shell-compose-check-keys "stashed")
  (let* ((string (t3-shell-prompt-text))
         (files t3-shell-compose--files)
         (count (t3-shell-stash-save-composition (list :string string :files files))))
    (dolist (f files) (t3-shell-compose--cleanup-temp-file f))
    (setq t3-shell-compose--files nil)
    (t3-shell--set-input "")
    (t3-shell-rerender)
    (force-mode-line-update)
    (message "Stashed the prompt (%d in the stash; %s restores)" count
             (substitute-command-keys "\\[t3-shell-stash]"))))

(defun t3-shell-stash--label (entry)
  (let ((text (string-trim (substring-no-properties (plist-get entry :string))))
        (files (plist-get entry :files)))
    (format "%s  %s%s" (string-replace "T" " " (substring (plist-get entry :created) 0 16))
            (truncate-string-to-width (car (split-string (if (string-empty-p text) "(no text)" text) "\n")) 60 nil nil "…")
            (if files (format "  [%s]" (mapconcat (lambda (f) (plist-get f :name)) files ", ")) ""))))

(defun t3-shell-stash--shell ()
  "Shell holding the saved-draft notice for this composer."
  (if (derived-mode-p 't3-shell-viewport-compose-mode) (t3-shell-viewport--live-shell) (current-buffer)))

(defun t3-shell-stash--read (prompt)
  "Read a stash entry with PROMPT; this thread's unsent prompt is the default."
  (let* ((entries (or (t3-shell-stash-entries) (user-error "Nothing stashed yet")))
         (choices (cl-loop for e in entries
                           for i from 0
                           collect (cons (concat (t3-shell-stash--label e)
                                                 (propertize (char-to-string (+ t3-shell-stash--key-char i))
                                                             'invisible t))
                                         e)))
         (table (lambda (string pred action)
                  (if (eq action 'metadata)
                      '(metadata (display-sort-function . identity) (cycle-sort-function . identity))
                    (complete-with-action action choices string pred))))
         (saved (buffer-local-value 't3-shell-compose--stashed (t3-shell-stash--shell)))
         (default (and saved (car (seq-find (lambda (choice) (equal saved (plist-get (cdr choice) :id))) choices)))))
    (cdr (assoc (t3-shell-read-choice (concat prompt (if default " (default this thread's): " ": ")) table nil default)
                choices))))

(defun t3-shell-stash--decorate (start end)
  "Reapply visual mention faces and link chips on restored text in START..END."
  (let ((pos start))
    (while (< pos end)
      (let ((next (next-single-property-change pos 't3-shell-mention nil end)))
        (when (get-text-property pos 't3-shell-mention)
          (add-text-properties pos next '(face t3-shell-mention font-lock-face t3-shell-mention rear-nonsticky t)))
        (setq pos next))))
  (when (and (fboundp 't3-shell-links--input-chips) (fboundp 't3-shell-links-records))
    (when-let* ((records (t3-shell-links-records (buffer-substring start end))))
      (t3-shell-links--input-chips start end records))))

(defun t3-shell-stash--require-empty-prompt ()
  "Signal a `user-error' unless this is a T3 shell with an empty prompt."
  (t3-shell-stash--require-prompt)
  (unless (string-blank-p (t3-shell--input)) (user-error "Clear or stash the prompt first")))

(defun t3-shell-stash-restore (entry)
  "Restore stashed ENTRY into the prompt and take it out of the stash."
  (interactive (progn (t3-shell-stash--require-empty-prompt)
                      (list (t3-shell-stash--read "Restore stashed prompt")))
               t3-shell-mode t3-shell-viewport-compose-mode)
  (t3-shell-stash--require-empty-prompt)
  (let ((missing (seq-remove (lambda (f) (file-readable-p (plist-get f :file))) (plist-get entry :files))))
    (when missing (user-error "Stashed files are gone: %s" (mapconcat (lambda (f) (plist-get f :name)) missing ", "))))
  (let ((inhibit-read-only t)
        start end)
    (goto-char (point-max))
    (setq start (point))
    (insert (plist-get entry :string))
    (setq end (point))
    (t3-shell-stash--decorate start end))
  ;; The copies belong to the prompt now; a send deletes them like any staged temporary file.
  (let ((entry-dir (t3-shell-stash--entry-dir (plist-get entry :id))))
    (setq t3-shell-compose--files
          (append t3-shell-compose--files
                  (mapcar (lambda (f) (list :path (plist-get f :file) :mime (plist-get f :mime)
                                            :temp t :temp-dir entry-dir))
                          (plist-get entry :files)))))
  (t3-shell-stash--save (seq-remove (lambda (e) (equal (plist-get e :id) (plist-get entry :id))) (t3-shell-stash-entries)))
  (unless (plist-get entry :files)
    (t3-shell-stash--drop entry))
  (with-current-buffer (t3-shell-stash--shell)
    (when (equal t3-shell-compose--stashed (plist-get entry :id)) (setq t3-shell-compose--stashed nil))
    (t3-shell-rerender))
  (force-mode-line-update)
  (goto-char (point-max))
  (message "Restored the stashed prompt"))

(defun t3-shell-stash-delete (entry)
  "Delete stashed ENTRY and its copies of files; interactively, ask first."
  (interactive (let ((entry (t3-shell-stash--read "Delete stashed prompt")))
                 (unless (yes-or-no-p (format "Delete stashed prompt \"%s\"? " (t3-shell-stash--label entry)))
                   (user-error "Not deleted"))
                 (list entry)))
  (t3-shell-stash--save (seq-remove (lambda (e) (equal (plist-get e :id) (plist-get entry :id))) (t3-shell-stash-entries)))
  (t3-shell-stash--drop entry)
  (with-current-buffer (t3-shell-stash--shell)
    (when (equal t3-shell-compose--stashed (plist-get entry :id))
      (setq t3-shell-compose--stashed nil)
      (t3-shell-rerender)))
  (message "Deleted the stashed prompt"))

(defun t3-shell-stash (&optional restore)
  "Stash the prompt, or restore a stashed one when the prompt is empty.
With a prefix argument, restore even while files are attached."
  (interactive "P" t3-shell-mode t3-shell-viewport-compose-mode)
  (t3-shell-stash--require-prompt)
  (if (or restore (and (string-blank-p (t3-shell--input)) (null t3-shell-compose--files)))
      (call-interactively #'t3-shell-stash-restore)
    (t3-shell-stash-prompt)))

(provide 't3-shell-stash)
;;; t3-shell-stash.el ends here
