;;; t3-shell-files.el --- Find and search the files of a checkout -*- lexical-binding: t; -*-

;;; Commentary:
;; The files of a thread's or project's checkout.  Where Emacs reaches the
;; checkout by a path, on this machine or through
;; `t3-shell-remote-file-name-function', these are Emacs's own project
;; commands.  Elsewhere T3 searches for them on the server.

;;; Code:

(require 'cl-lib)
(require 'project)
(require 'seq)
(require 't3-shell-util)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-file)
(require 't3-shell-compose)

(declare-function t3-shell-current-session "t3-shell" ())
(declare-function t3-shell-projects--members "t3-shell-projects" (&optional row))
(declare-function t3-shell-projects--read-checkout "t3-shell-projects" (entries))

(defvar-local t3-shell-files--search nil
  "What this buffer searches: a checkout, as `t3-shell-files--checkout' returns it.
It also has :query, :regexp and :generation, which counts the searches.")

(defvar-local t3-shell-files--visited nil "Whether a match of this list was opened yet.")

(defvar t3-shell-files-history nil "Files found with `t3-shell-find-file'.")
(defvar t3-shell-files-search-history nil "Texts searched for with `t3-shell-search-files'.")

;;;; The checkout this buffer is about

(defun t3-shell-files--checkout ()
  "The checkout this buffer is about: :env, :owner-id, :workspace and :source.
:source is the thread it belongs to, or nil for a project's own checkout."
  (cond
   (t3-shell-files--search)
   (t3-shell-file--remote-context
    (cl-loop for key in '(:env :owner-id :workspace :source) append (list key (plist-get t3-shell-file--remote-context key))))
   ((derived-mode-p 't3-shell-projects-mode)
    (pcase-let ((`(,env . ,project) (t3-shell-projects--read-checkout (t3-shell-projects--members))))
      (list :env env :owner-id (t3-shell-env-id env) :workspace (alist-get 'workspaceRoot project))))
   (t (let ((session (t3-shell-current-session)))
        (list :env (t3-shell-session-check-server session) :owner-id (t3-shell-env-id (t3-shell-session-env session))
              :workspace (or (t3-shell--context-workspace session) (user-error "This draft has no checkout yet"))
              :source (t3-shell-session-thread-id session))))))

(defun t3-shell-files--directory (checkout)
  "Where Emacs reaches CHECKOUT, or nil when only its server does."
  (let* ((env (plist-get checkout :env)) (workspace (plist-get checkout :workspace))
         (path (if (t3-shell-env-local-p env) workspace
                 (and t3-shell-remote-file-name-function
                      (funcall t3-shell-remote-file-name-function env workspace ".")))))
    (and (stringp path) (file-name-absolute-p path) (file-name-as-directory (expand-file-name path)))))

(defun t3-shell-files--ready (checkout)
  "Signal a `user-error' unless the server of CHECKOUT can be asked."
  (let ((env (plist-get checkout :env)))
    (t3-shell-file--check-host env (plist-get checkout :owner-id))
    (unless (t3-shell-file--remote-access-p env)
      (user-error "This T3 helper cannot read files on %s; update it with M-x t3-shell-install-helper" (t3-shell-env-label env)))))

(defun t3-shell-files--label (checkout)
  "Name CHECKOUT in a prompt."
  (format "%s on %s" (file-name-nondirectory (directory-file-name (plist-get checkout :workspace)))
          (t3-shell-env-label (plist-get checkout :env))))

(defmacro t3-shell-files--in-project (directory &rest body)
  "Run BODY, which calls commands of project.el, in the project at DIRECTORY."
  (declare (indent 1) (debug t))
  `(let* ((default-directory ,directory)
          (project (or (project-current nil default-directory) (cons 'transient default-directory)))
          (project-find-functions (list (lambda (_) project))))
     ,@body))

;;;; Finding

(defun t3-shell-files--table (checkout)
  "A completion table of CHECKOUT's files that asks T3 for matches as you type.
Input that ends in a slash lists that folder, with the files Git ignores."
  (let ((answers (make-hash-table :test #'equal)))
    (lambda (string pred action)
      (if (eq action 'metadata)
          '(metadata (category . t3-shell-file) (display-sort-function . identity) (cycle-sort-function . identity))
        (let ((paths (gethash string answers 'unknown)))
          (when (eq paths 'unknown)
            (let* ((ask (lambda ()
                          (condition-case err
                              (progn
                                (t3-shell-files--ready checkout)
                                (list (append (alist-get 'paths (t3-shell-request-sync
                                                                 (plist-get checkout :env) "files-find"
                                                                 `((cwd . ,(plist-get checkout :workspace)) (query . ,string))
                                                                 t3-shell-completion-timeout))
                                              nil)))
                            (user-error (message "%s" (error-message-string err)) nil))))
                   ;; A list that updates by itself gives way to the next key.
                   (answer (if non-essential (while-no-input (funcall ask)) (funcall ask))))
              (setq paths (car-safe answer))
              (when (consp answer) (puthash string paths answers))))
          ;; T3 matched STRING already, and not only as a prefix.
          (if (eq action t) (if pred (seq-filter pred paths) (copy-sequence paths))
            (complete-with-action action paths string pred)))))))

;;;###autoload
(defun t3-shell-find-file ()
  "Find a file of this thread's or project's checkout.
A checkout that Emacs can reach opens with Emacs's own project commands.
On another server T3 completes the name as you type: a name that ends in a
slash lists that folder, and what you choose opens for reading, where `e'
edits it."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode t3-shell-projects-mode
               t3-shell-remote-file-mode t3-shell-remote-file-edit-mode t3-shell-file-search-mode)
  (let ((checkout (t3-shell-files--checkout)))
    (if-let* ((directory (t3-shell-files--directory checkout)))
        (t3-shell-files--in-project directory (project-find-file-in nil (list directory) project))
      (t3-shell-files--ready checkout)
      (let ((table (t3-shell-files--table checkout)) (path ""))
        (while (or (string-empty-p path) (string-suffix-p "/" path))
          (setq path (completing-read (format "Find file in %s: " (t3-shell-files--label checkout))
                                      table nil nil path 't3-shell-files-history))
          (when (string-empty-p path) (user-error "Nothing chosen")))
        (t3-shell-files--open checkout path)))))

(defun t3-shell-files--open (checkout path &optional line column)
  "Open PATH of CHECKOUT at LINE and COLUMN, as far as they are given."
  (t3-shell-file--view-remote (plist-get checkout :env) (plist-get checkout :owner-id) (plist-get checkout :source)
                              (plist-get checkout :workspace) path path t "" line column nil))

;;;; Searching

;;;###autoload
(defun t3-shell-search-files (query &optional regexp)
  "List the lines with QUERY in the files of this thread's or project's checkout.
With a prefix argument, QUERY is a regular expression (REGEXP).  Capitals
in QUERY must match.  A checkout that Emacs can reach is searched with
`project-find-regexp'; on another server T3 searches, and `next-error'
visits the matches."
  (interactive (list nil current-prefix-arg)
               t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode t3-shell-projects-mode
               t3-shell-remote-file-mode t3-shell-remote-file-edit-mode t3-shell-file-search-mode)
  (let ((checkout (t3-shell-files--checkout)))
    (if-let* ((directory (t3-shell-files--directory checkout)))
        (t3-shell-files--in-project directory
          ;; `project-find-regexp' reads with the history of this file, but does not load it first.
          (require 'grep)
          (let (current-prefix-arg) (call-interactively #'project-find-regexp)))
      (t3-shell-files--ready checkout)
      (let* ((symbol (thing-at-point 'symbol t))
             (query (or query (read-string (format-prompt "%s in %s" symbol (if regexp "Search for regexp" "Search for")
                                                          (t3-shell-files--label checkout))
                                           nil 't3-shell-files-search-history symbol)))
             (buffer (get-buffer-create (format "*T3 Search · %s*" (t3-shell-files--label checkout)))))
        (when (string-empty-p query) (user-error "Nothing to search for"))
        (with-current-buffer buffer
          (let ((generation (or (plist-get t3-shell-files--search :generation) 0)))
            (unless (derived-mode-p 't3-shell-file-search-mode) (t3-shell-file-search-mode))
            (setq t3-shell-files--search
                  (append (list :query query :regexp (and regexp t) :generation generation)
                          (cl-loop for key in '(:env :owner-id :workspace :source) append (list key (plist-get checkout key)))))
            (setq t3-shell-files--visited nil)
            (let ((inhibit-read-only t)) (erase-buffer))
            (t3-shell-files--run-search)))
        (pop-to-buffer buffer)))))

(defun t3-shell-files--run-search (&rest _)
  "Search again for what this buffer lists."
  (let* ((search t3-shell-files--search) (buffer (current-buffer)) (query (plist-get search :query))
         (generation (cl-incf (plist-get t3-shell-files--search :generation))))
    (t3-shell-files--ready search)
    (setq mode-line-process " Searching…")
    (force-mode-line-update)
    (t3-shell-request
     (plist-get search :env) "files-search"
     `((cwd . ,(plist-get search :workspace)) (query . ,query) (regexp . ,(if (plist-get search :regexp) t :false))
       (caseSensitive . ,(if (let (case-fold-search) (string-match-p "[[:upper:]]" query)) t :false)))
     (lambda (result failure)
       (when (and (buffer-live-p buffer) (= generation (plist-get (buffer-local-value 't3-shell-files--search buffer) :generation)))
         (with-current-buffer buffer
           (setq mode-line-process nil)
           (if failure (message "T3: %s" failure) (t3-shell-files--show-matches result))))))))

(defun t3-shell-files--show-matches (result)
  "List the matches of RESULT in this buffer."
  (let ((matches (append (alist-get 'matches result) nil)) (query (plist-get t3-shell-files--search :query)))
    (t3-shell-redraw (lambda () (get-text-property (point) 't3-shell-files-match))
      (let ((inhibit-read-only t))
        (erase-buffer)
        (dolist (match matches)
          (let ((start (point)) (path (alist-get 'path match)) (line (alist-get 'line match))
                (ranges (mapcar (lambda (range) (append range nil)) (alist-get 'ranges match))))
            (insert (propertize path 'face 'compilation-info) ":" (propertize (number-to-string line) 'face 'compilation-line-number) ": ")
            (let ((text (point)))
              (insert (alist-get 'text match) "\n")
              (pcase-dolist (`(,from ,to) ranges) (add-face-text-property (+ text from) (min (1- (point)) (+ text to)) 'match)))
            (put-text-property start (point) 't3-shell-files-match (list path line (and ranges (1+ (caar ranges)))))
            (put-text-property start (1- (point)) 'mouse-face 'highlight)))
        (unless matches (insert (format "Nothing found for %s\n" query)))
        (when-let* ((reason (t3-shell-string (alist-get 'literal result))))
          (insert (format "\nT3 searched for this as plain text, for it is no regular expression: %s\n" reason)))
        (when (t3-shell-truthy (alist-get 'truncated result))
          (insert (format "\nOnly the first %d matches are listed\n" (length matches))))))
    (setq next-error-last-buffer (current-buffer))
    (setq header-line-format
          (format " %s: %s · %s   RET open  %s again" (t3-shell-file--escape-header (t3-shell-files--label t3-shell-files--search))
                  (t3-shell-file--escape-header query) (t3-shell--count (length matches) "match" "matches")
                  (t3-shell-refresh-key)))))

(defun t3-shell--count (n one many)
  "N followed by the word ONE or MANY."
  (format "%d %s" n (if (= n 1) one many)))

(defun t3-shell-files-visit (&optional event)
  "Open the file of the match on this line, or at mouse EVENT."
  (interactive (list last-nonmenu-event) t3-shell-file-search-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (pcase (get-text-property (pos-bol) 't3-shell-files-match)
    (`(,path ,line ,column)
     (setq t3-shell-files--visited t)
     (t3-shell-files--ready t3-shell-files--search)
     (t3-shell-files--open t3-shell-files--search path line column))
    (_ (user-error "No match on this line"))))

(defun t3-shell-files--next (count &optional reset)
  "Visit the match COUNT after this one, from the start on RESET, for `next-error'."
  (when reset (goto-char (point-min)) (setq t3-shell-files--visited nil))
  (let ((step (if (< count 0) -1 1)) (left (abs count)) (start (point)))
    ;; The first match is visited, not passed, when none was yet.
    (when (and (not t3-shell-files--visited) (> count 0) (get-text-property (pos-bol) 't3-shell-files-match)) (cl-decf left))
    (while (> left 0)
      (unless (and (zerop (forward-line step)) (get-text-property (pos-bol) 't3-shell-files-match))
        (goto-char start)
        (user-error "No %s match" (if (< count 0) "earlier" "more")))
      (cl-decf left))
    ;; Selecting the list's window would bring back that window's own point.
    (dolist (window (get-buffer-window-list nil nil t)) (set-window-point window (point)))
    (t3-shell-files-visit)))

(defvar-keymap t3-shell-file-search-mode-map
  :doc "Keymap for `t3-shell-file-search-mode'."
  :parent special-mode-map
  "RET" #'t3-shell-files-visit
  "<mouse-1>" #'t3-shell-files-visit
  "n" #'next-line
  "p" #'previous-line
  "C-c ." #'t3-shell-actions)
(t3-shell--evil-panel-keys t3-shell-file-search-mode-map "RET")

(define-derived-mode t3-shell-file-search-mode special-mode "T3 Search"
  "The lines that hold a text in a checkout on a T3 server.

\\{t3-shell-file-search-mode-map}"
  (setq-local revert-buffer-function #'t3-shell-files--run-search
              next-error-function #'t3-shell-files--next
              truncate-lines t))

(provide 't3-shell-files)
;;; t3-shell-files.el ends here
