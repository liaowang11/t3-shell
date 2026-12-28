;;; t3-shell-diff.el --- Read a thread's changes and comment on them -*- lexical-binding: t; -*-

;;; Commentary:
;; One read-only `diff-mode' child shows both the changes T3 recorded for a run
;; and the uncommitted changes of a checkout.  The paths belong to the thread's
;; server, so diff-mode's commands that patch or commit local files are refused;
;; RET opens the source line through the thread's own file links, and `c' puts a
;; comment on the lines at point in the thread's draft for the agent.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'diff-mode)
(require 't3-shell-util)
(require 't3-shell-client)
(require 't3-shell-session)

(declare-function t3-shell--follow-source-link "t3-shell" (dest env owner-id source &optional own-session))
(declare-function t3-shell--stage-text "t3-shell" (shell text &optional send prompt show))
(declare-function evil-define-key* "ext:evil-core" (state keymap key def &rest bindings))

(define-obsolete-variable-alias 't3-shell-checkpoint-files 't3-shell-diff-files "0.4.0")
(define-obsolete-variable-alias 't3-shell-checkpoint-mode-map 't3-shell-diff-mode-map "0.4.0")
(define-obsolete-function-alias 't3-shell-checkpoint-mode #'t3-shell-diff-mode "0.4.0")
(define-obsolete-function-alias 't3-shell-checkpoint-goto-file #'t3-shell-diff-goto-file "0.4.0")

(defcustom t3-shell-diff-hide-whitespace nil
  "Non-nil hides changes of whitespace alone in the diffs of a thread.
\\<t3-shell-diff-mode-map>\\[t3-shell-diff-toggle-whitespace] in a diff changes this until Emacs quits."
  :type 'boolean :group 't3-shell)

(defcustom t3-shell-diff-hide-tests nil
  "Non-nil hides test files, mocks and fixtures in diffs.
\\<t3-shell-diff-mode-map>\\[t3-shell-diff-toggle-tests] in a diff changes this until Emacs quits."
  :type 'boolean :group 't3-shell)

(defvar-local t3-shell-diff-files nil
  "Alist of server paths and the positions of their sections in this diff.")

(defvar-local t3-shell-diff--context nil
  "Plist of what this buffer shows: :key, :session, :source thread and :read.
:folder is the checkout's own folder when it is not its repository's root.
:generation counts its reads.  :mode is the buffer's mode, if not
`t3-shell-diff-mode', :shown a function to call after each read, and
:start one that returns where to begin, or nil.  :whitespace is non-nil
when the server can hide whitespace changes here, and :ignore-whitespace
when it was asked to for this diff alone.  :base is a command to choose what
the diff is against.  :text, :header, :tests and :whitespace-hidden are what
was read last, and :path the file that was asked for.")
(put 't3-shell-diff--context 'permanent-local t)

;;;; Files and lines

(defun t3-shell-diff--header-path (name &optional side)
  "Git's file NAME from a patch header, unquoted, without the SIDE prefix."
  (let* ((name (string-trim-right name "\t+"))
         (name (if (string-prefix-p "\"" name)
                   (ignore-errors (decode-coding-string (string-to-unibyte (car (read-from-string name))) 'utf-8))
                 name)))
    (when (and name (not (string-empty-p name)) (not (equal name "/dev/null")))
      (if (and side (string-prefix-p side name)) (substring name (length side)) name))))

(defun t3-shell-diff-index ()
  "Each file section of the Git patch in this buffer as (PATH . START)."
  (save-excursion
    (goto-char (point-min))
    (let (files)
      (while (re-search-forward "^diff --git \\(.*\\)$" nil t)
        (let ((start (match-beginning 0))
              (header (match-string-no-properties 1))
              (next (save-excursion (if (re-search-forward "^diff --git " nil t) (match-beginning 0) (point-max))))
              old new)
          (forward-line 1)
          (while (and (< (point) next) (not (looking-at-p "^@@")))
            (cond ((looking-at "^\\(?:rename to\\|copy to\\) \\(.*\\)$")
                   (setq new (t3-shell-diff--header-path (match-string-no-properties 1))))
                  ((looking-at "^[+][+][+] \\(.*\\)$")
                   (setq new (t3-shell-diff--header-path (match-string-no-properties 1) "b/")))
                  ((looking-at "^--- \\(.*\\)$")
                   (setq old (t3-shell-diff--header-path (match-string-no-properties 1) "a/"))))
            (forward-line 1))
          (when-let* ((name (or new old
                                (and (string-match "\\` *\\(\"\\(?:[^\"\\]\\|\\\\.\\)*\"\\) \\(\"\\(?:[^\"\\]\\|\\\\.\\)*\"\\)\\'" header)
                                     (t3-shell-diff--header-path (match-string 2 header) "b/"))
                                (and (string-match "\\`a/\\(.+\\) b/\\1\\'" header) (match-string 1 header)))))
            (push (cons name start) files))
          (goto-char next)))
      (nreverse files))))

(defun t3-shell-diff-count (patch)
  "The number of files changed in the Git PATCH."
  (let ((start 0) (count 0))
    (while (string-match "^diff --git " patch start) (setq count (1+ count) start (match-end 0)))
    count))

(defun t3-shell-diff--mark-files ()
  "Index this patch and note on each line which file it belongs to."
  (setq t3-shell-diff-files (t3-shell-diff-index))
  (with-silent-modifications
    (cl-loop for (file next) on t3-shell-diff-files
             do (put-text-property (cdr file) (if next (cdr next) (point-max)) 't3-shell-diff-path (car file)))))

(defun t3-shell-diff--path (&optional position)
  "The server path of the file section at POSITION or point."
  (or (get-text-property (or position (point)) 't3-shell-diff-path)
      (user-error "Move to a changed file")))

(defun t3-shell-diff--line (position)
  "Return (KIND OLD NEW) for the diff line at POSITION, or nil outside a hunk.
KIND is the line's first character.  OLD and NEW are its line numbers;
on the side that lacks the line, the number of the line that follows."
  (save-excursion
    (goto-char position)
    (beginning-of-line)
    (let ((line (point)) (path (get-text-property (point) 't3-shell-diff-path)))
      (when (and (not (looking-at-p "@@"))
                 (re-search-backward "^@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? [+]\\([0-9]+\\)" nil t)
                 ;; The headers of a file follow the last hunk of the one before.
                 (equal path (get-text-property (point) 't3-shell-diff-path)))
        (let ((old (string-to-number (match-string 1))) (new (string-to-number (match-string 2))))
          (forward-line 1)
          (while (< (point) line)
            (pcase (char-after)
              (?- (cl-incf old)) (?+ (cl-incf new)) (?\\) (_ (cl-incf old) (cl-incf new)))
            (forward-line 1))
          (list (or (char-after) ?\s) old new))))))

(defun t3-shell-diff-find-line (path side number)
  "The position of line NUMBER of PATH in this diff, or nil.
SIDE is `new' for the changed file or `old' for the one before."
  (when-let* ((start (cdr (assoc path t3-shell-diff-files)))
              (end (or (next-single-property-change start 't3-shell-diff-path) (point-max))))
    (save-excursion
      (goto-char start)
      (let (old new found)
        (while (and (not found) (< (point) end))
          (if (looking-at "@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? [+]\\([0-9]+\\)")
              (setq old (string-to-number (match-string 1)) new (string-to-number (match-string 2)))
            (when old
              (let ((kind (char-after)))
                (unless (eq kind ?\\)
                  (when (if (eq side 'old) (and (/= kind ?+) (= old number)) (and (/= kind ?-) (= new number)))
                    (setq found (point)))
                  (unless (eq kind ?+) (cl-incf old))
                  (unless (eq kind ?-) (cl-incf new))))))
          (forward-line 1))
        found))))

(defun t3-shell-diff-goto-file (path)
  "Move to PATH's section of this diff."
  (interactive
   (progn (unless (derived-mode-p 't3-shell-diff-mode) (user-error "Not in a T3 diff"))
          ;; Sections move when a hunk is hidden with k.
          (t3-shell-diff--mark-files)
          (unless t3-shell-diff-files (user-error "No files in this diff"))
          (list (t3-shell-read-choice "File: " t3-shell-diff-files)))
   t3-shell-diff-mode)
  (goto-char (or (cdr (assoc path t3-shell-diff-files)) (user-error "No recorded patch for %s" path))))

;;;; Source and comments

(defun t3-shell-diff--session ()
  "The live session of the thread whose changes this buffer shows."
  (let* ((session (or (plist-get t3-shell-diff--context :session) (user-error "This diff belongs to no thread"))))
    (cond ((t3-shell-session-live-p session) session)
          ((t3-shell-find-session (t3-shell-session-env session) (t3-shell-session-thread-id session)))
          (t (user-error "Reopen the thread of these changes first")))))

(defun t3-shell-diff--checkout-path (path)
  "PATH as the checkout names it; Git names it from its repository's root."
  (if-let* ((folder (t3-shell-string (plist-get t3-shell-diff--context :folder))))
      (file-relative-name (concat "/" path) (concat "/" folder))
    path))

(defun t3-shell-diff-goto-source (&optional event)
  "Open the file of the change at point, or at mouse EVENT, at that line.
The line is the changed file's; a removed line opens where it was.
A file on another host opens as its links in the thread do, and a prefix
argument offers the same choices."
  (interactive (list last-nonmenu-event) t3-shell-diff-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (let* ((path (t3-shell-diff--path)) (line (nth 2 (t3-shell-diff--line (point))))
         (path (t3-shell-diff--checkout-path path))
         (session (t3-shell-diff--session)) (source (plist-get t3-shell-diff--context :source)))
    (t3-shell--follow-source-link
     ;; File links are URLs: escape what a path may hold and a URL may not.
     (concat (mapconcat #'url-hexify-string (split-string path "/") "/") (if line (format ":%d" line) ""))
     (t3-shell-session-env session) (t3-shell-session-env-id session) source
     (and (equal source (t3-shell-session-thread-id session)) session))))

(defun t3-shell-diff--range (beg end)
  "Return (LOCATION . EXCERPT) for the diff lines from BEG to END.
LOCATION names the file and its lines, or for removed lines alone those
they had before."
  (let* ((path (t3-shell-diff--path beg)) old new)
    (unless (equal path (t3-shell-diff--path (max beg (1- end)))) (user-error "Select lines of one file"))
    (save-excursion
      (goto-char beg)
      ;; The numbers of the line at point, or nil in a header.
      (pcase-let ((`(,_ ,before ,after) (t3-shell-diff--line (point))))
        (while (< (point) end)
          (if (looking-at "@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? [+]\\([0-9]+\\)")
              (setq before (string-to-number (match-string 1)) after (string-to-number (match-string 2)))
            (when before
              (pcase (char-after)
                (?- (push before old) (cl-incf before))
                (?\\)
                (?+ (push after new) (cl-incf after))
                (_ (push after new) (cl-incf before) (cl-incf after)))))
          (forward-line 1))))
    (let ((lines (or new old (user-error "Move to a changed line"))))
      (cons (format "@%s:L%d%s%s" (t3-shell-diff--checkout-path path) (apply #'min lines)
                    (if (cdr lines) (format "-L%d" (apply #'max lines)) "")
                    (if new "" " (removed)"))
            (string-trim-right (buffer-substring-no-properties beg end) "\n+")))))

(defun t3-shell-diff-comment (beg end)
  "Add a comment on the lines from BEG to END to the thread's draft.
Interactively, use the region or the line at point.  The draft gets the
file, its lines, this part of the diff and the comment; nothing is sent,
so several comments can go to the agent as one message."
  (interactive (if (use-region-p) (list (region-beginning) (region-end)) (list (point) (point))) t3-shell-diff-mode)
  (unless (derived-mode-p 't3-shell-diff-mode) (user-error "Not in a T3 diff"))
  (let* ((session (t3-shell-diff--session))
         (range (save-excursion
                  (t3-shell-diff--range
                   (progn (goto-char beg) (pos-bol))
                   ;; A region that ends at the start of a line does not include it.
                   (progn (goto-char (if (> end beg) (1- end) end)) (min (point-max) (1+ (pos-eol)))))))
         (comment (string-trim (read-string (format "Comment on %s: " (string-remove-prefix "@" (car range))))))
         (fence "```"))
    (when (string-empty-p comment) (user-error "Write a comment; nothing was added"))
    (while (string-search fence (cdr range)) (setq fence (concat fence "`")))
    (t3-shell--stage-text (t3-shell-session-buffer session)
                          (concat (car range) "\n" fence "diff\n" (cdr range) "\n" fence "\n" comment "\n"))
    (deactivate-mark)
    (message "Added to the draft of %s; send it from there" (t3-shell-session-title session))))

(defun t3-shell-diff-refuse ()
  "Refuse to patch or commit local files with a diff of a server's checkout."
  (interactive nil t3-shell-diff-mode)
  (user-error (substitute-command-keys
               "This diff is for reading. \\<t3-shell-diff-mode-map>\\[t3-shell-diff-comment] asks the agent to change something")))

;;;; What is hidden

(defun t3-shell-diff-ignore-whitespace-p ()
  "Non-nil when this diff is to be read without whitespace changes."
  (and (plist-get t3-shell-diff--context :whitespace)
       (or (plist-get t3-shell-diff--context :ignore-whitespace) t3-shell-diff-hide-whitespace)))

(defun t3-shell-diff-toggle-whitespace ()
  "Hide changes of whitespace alone in diffs, or show them again."
  (interactive nil t3-shell-diff-mode)
  (unless (derived-mode-p 't3-shell-diff-mode) (user-error "Not in a T3 diff"))
  (unless (plist-get t3-shell-diff--context :whitespace) (user-error "T3 cannot hide whitespace changes here"))
  (setq t3-shell-diff-hide-whitespace (not (plist-get t3-shell-diff--context :whitespace-hidden)))
  (setf (plist-get t3-shell-diff--context :ignore-whitespace) nil)
  (t3-shell-diff--read))

(defun t3-shell-diff--tests ()
  "The test files of this diff that can be hidden: not the file it was asked for."
  (remove (plist-get t3-shell-diff--context :path) (plist-get t3-shell-diff--context :tests)))

(defun t3-shell-diff--tests-hidden-p ()
  "Non-nil when test files are taken out of this very diff."
  (> (or (plist-get t3-shell-diff--context :tests-hidden) 0) 0))

(defun t3-shell-diff-toggle-tests ()
  "Hide test files, mocks and fixtures in diffs, or show them again."
  (interactive nil t3-shell-diff-mode)
  (unless (derived-mode-p 't3-shell-diff-mode) (user-error "Not in a T3 diff"))
  (unless (t3-shell-diff--tests) (user-error "This diff has no test files to hide"))
  (setq t3-shell-diff-hide-tests (not (t3-shell-diff--tests-hidden-p)))
  (t3-shell-diff--show (plist-get t3-shell-diff--context :text) (plist-get t3-shell-diff--context :header)))

(defun t3-shell-diff-set-base ()
  "Choose the branch these changes are counted from."
  (interactive nil t3-shell-diff-mode)
  (funcall (or (plist-get t3-shell-diff--context :base) (user-error "These changes have no base branch to choose"))))

(defun t3-shell-diff--drop-tests ()
  "Take the test files out of this buffer if they are hidden; return how many.
The file that was asked for stays."
  (let ((tests (and t3-shell-diff-hide-tests (t3-shell-diff--tests)))
        (count 0) (end (point-max)))
    (when tests
      (dolist (file (reverse (t3-shell-diff-index)))
        (when (member (car file) tests)
          (delete-region (cdr file) end)
          (cl-incf count))
        (setq end (cdr file)))
      (when (= (point-min) (point-max)) (insert "Only test files changed, and they are hidden.\n")))
    count))

(defun t3-shell-diff-notes ()
  "What of these changes is hidden, for the header line."
  (let ((tests (or (plist-get t3-shell-diff--context :tests-hidden) 0)))
    (concat (if (plist-get t3-shell-diff--context :whitespace-hidden) " · whitespace changes hidden" "")
            (if (> tests 0) (format " · %d test file%s hidden" tests (if (= tests 1) "" "s")) ""))))

(defun t3-shell-diff-choices ()
  "What `t3-shell-actions' offers for the diff here."
  `(,@(when (plist-get t3-shell-diff--context :base) '(("Choose the base branch" t3-shell-diff-set-base)))
    ,@(when (plist-get t3-shell-diff--context :whitespace)
        `((,(if (plist-get t3-shell-diff--context :whitespace-hidden) "Show whitespace changes" "Hide whitespace changes") t3-shell-diff-toggle-whitespace)))
    ,@(when (t3-shell-diff--tests)
        `((,(if (t3-shell-diff--tests-hidden-p) "Show test files" "Hide test files") t3-shell-diff-toggle-tests)))))

;;;; Mode

;; In a read-only diff, diff-mode's own keys (n, p, N, P, k, RET, ...) outrank this
;; map, so its commands are remapped rather than rebound.
(defvar-keymap t3-shell-diff-mode-map
  :doc "Keymap for `t3-shell-diff-mode', added to those of a read-only diff."
  "RET" #'t3-shell-diff-goto-source
  "c" #'t3-shell-diff-comment
  "g" #'revert-buffer
  "q" #'quit-window
  "TAB" #'diff-hunk-next
  "<backtab>" #'diff-hunk-prev
  "M-g f" #'t3-shell-diff-goto-file
  "i" #'t3-shell-diff-toggle-whitespace
  "t" #'t3-shell-diff-toggle-tests
  "B" #'t3-shell-diff-set-base
  "C-c ." #'t3-shell-actions
  "<remap> <diff-goto-source>" #'t3-shell-diff-goto-source
  "<remap> <diff-apply-hunk>" #'t3-shell-diff-refuse
  "<remap> <diff-apply-buffer>" #'t3-shell-diff-refuse
  "<remap> <diff-test-hunk>" #'t3-shell-diff-refuse
  "<remap> <diff-revert-and-kill-hunk>" #'t3-shell-diff-refuse
  "<remap> <diff-delete-other-hunks>" #'t3-shell-diff-refuse
  "<remap> <diff-ediff-patch>" #'t3-shell-diff-refuse
  "<remap> <diff-add-change-log-entries-other-window>" #'t3-shell-diff-refuse
  "<remap> <vc-next-action>" #'t3-shell-diff-refuse)

(define-derived-mode t3-shell-diff-mode diff-mode "T3 Diff"
  "Read changes made on a thread's server, whose paths are not local files.

\\{t3-shell-diff-mode-map}"
  (t3-shell-diff--mark-files)
  (setq default-directory temporary-file-directory)
  (setq-local revert-buffer-function #'t3-shell-diff--revert)
  ;; diff-mode turns its read-only keys on from this command, not from the variable.
  (let ((view-read-only nil)) (read-only-mode 1)))
(t3-shell--evil-panel-keys t3-shell-diff-mode-map "RET" "c" "TAB" "<backtab>" "i" "t" "B")
(with-eval-after-load 'evil
  ;; Evil keeps n, p, N and P for searches and pasting.
  (evil-define-key* '(normal motion) t3-shell-diff-mode-map (kbd "] ]") #'diff-file-next (kbd "[ [") #'diff-file-prev)
  ;; The lines to comment on are often a visual selection.
  (evil-define-key* 'visual t3-shell-diff-mode-map (kbd "c") #'t3-shell-diff-comment))

;;;; Buffers

(defun t3-shell-diff-open (key name session source read &optional callback path &rest more)
  "Show the diff KEY in the buffer already used for it, or in a new one.
NAME names a new buffer.  SESSION owns the comments made in it, and SOURCE is
the thread whose files it changes.  READ is called with a function that
takes the diff text, a header, an error message, the checkout's folder in
its repository, the paths of its test files and what to keep as :result.  When
CALLBACK is given, call it with the buffer and an error message instead of
showing the buffer.  Start at PATH's changes, if given.
MORE is added to `t3-shell-diff--context'."
  (let ((buffer (or (seq-find (lambda (b) (equal key (plist-get (buffer-local-value 't3-shell-diff--context b) :key)))
                              (buffer-list))
                    (generate-new-buffer name))))
    (with-current-buffer buffer
      (setq t3-shell-diff--context
            `(:key ,key :session ,session :source ,source :read ,read
              :path ,path :generation ,(or (plist-get t3-shell-diff--context :generation) 0) ,@more))
      (unless (derived-mode-p 't3-shell-diff-mode) (t3-shell-diff--start-mode))
      (unless header-line-format (setq header-line-format " Loading…")))
    ;; Now, not when the reply arrives: by then the user may be elsewhere.
    (unless callback (pop-to-buffer buffer))
    (with-current-buffer buffer
      (t3-shell-diff--read (lambda (failure)
                             (when (and path (not failure))
                               (when-let* ((start (or (when-let* ((start (plist-get more :start))) (funcall start))
                                                      (cdr (assoc path t3-shell-diff-files)))))
                                 (goto-char start)
                                 (dolist (window (get-buffer-window-list nil nil t)) (set-window-point window start))))
                             (when (and failure (not callback) (= (point-min) (point-max)))
                               (message "T3: %s" failure))
                             (when callback
                               (when (and failure (= (point-min) (point-max))) (kill-buffer buffer))
                               (funcall callback (and (not failure) buffer) failure)))))
    buffer))

(defun t3-shell-diff--start-mode ()
  "Turn on the mode of this diff."
  (funcall (or (plist-get t3-shell-diff--context :mode) #'t3-shell-diff-mode)))

(defun t3-shell-diff--read (&optional done)
  "Read this diff again, then call DONE with nil or an error message."
  (let ((buffer (current-buffer))
        (whitespace-hidden (t3-shell-diff-ignore-whitespace-p))
        (generation (cl-incf (plist-get t3-shell-diff--context :generation))))
    (setq mode-line-process " Loading…")
    (force-mode-line-update)
    (funcall (plist-get t3-shell-diff--context :read)
             (lambda (text header failure &optional folder tests result)
               (when (and (buffer-live-p buffer)
                          (= generation (plist-get (buffer-local-value 't3-shell-diff--context buffer) :generation)))
                 (with-current-buffer buffer
                   (if failure
                       (progn (setq mode-line-process " Refresh failed")
                              (when (equal header-line-format " Loading…") (setq header-line-format " Not loaded"))
                              (unless (and done (= (point-min) (point-max))) (message "T3: %s" failure)))
                     (setf (plist-get t3-shell-diff--context :folder) folder
                           (plist-get t3-shell-diff--context :tests) tests
                           (plist-get t3-shell-diff--context :whitespace-hidden) whitespace-hidden)
                     (when result (setf (plist-get t3-shell-diff--context :result) result))
                     (t3-shell-diff--show text header))
                   (when done (funcall done failure))))))))

(defun t3-shell-diff--show (text header)
  "Replace this diff with TEXT under HEADER, keeping each window's place."
  (setf (plist-get t3-shell-diff--context :text) text (plist-get t3-shell-diff--context :header) header)
  (t3-shell-redraw (lambda () (get-text-property (point) 't3-shell-diff-path))
    ;; diff-mode would mend hunk headers on each change; it starts anew below.
    (let ((inhibit-read-only t) (inhibit-modification-hooks t)) (erase-buffer) (insert text)
         (setf (plist-get t3-shell-diff--context :tests-hidden) (t3-shell-diff--drop-tests)))
    (t3-shell-diff--start-mode)
    (setq header-line-format
          ;; The checkout, on the second line of HEADER, may be long: it comes last.
          (concat " " (t3-shell-mode-line-escape (car (split-string header "\n"))) (t3-shell-diff-notes) "   "
                  (substitute-command-keys
                   "\\<t3-shell-diff-mode-map>\\[t3-shell-diff-comment] comment  \\[t3-shell-diff-goto-source] source  \
\\[t3-shell-diff-goto-file] file  ")
                  (mapconcat (pcase-lambda (`(,key ,command ,label))
                               (if (if (eq key :tests) (t3-shell-diff--tests) (plist-get t3-shell-diff--context key))
                                   (substitute-command-keys (format "\\<t3-shell-diff-mode-map>\\[%s] %s  " command label)) ""))
                             '((:base t3-shell-diff-set-base "base") (:whitespace t3-shell-diff-toggle-whitespace "whitespace")
                               (:tests t3-shell-diff-toggle-tests "tests")))
                  (if (bound-and-true-p evil-local-mode) "g r" "g") " refresh"
                  (mapconcat (lambda (line) (concat "   " (t3-shell-mode-line-escape line))) (cdr (split-string header "\n"))))
          buffer-undo-list nil)
    (set-buffer-modified-p nil))
  (when-let* ((shown (plist-get t3-shell-diff--context :shown))) (funcall shown)))

(defun t3-shell-diff--revert (&rest _)
  "Read this diff again, for `revert-buffer'."
  (unless t3-shell-diff--context (user-error "This diff has no source to read again"))
  (t3-shell-diff--read))

(provide 't3-shell-diff)
;;; t3-shell-diff.el ends here
