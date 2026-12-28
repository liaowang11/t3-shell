;;; t3-shell-pull-request.el --- Review, change and work on a pull request -*- lexical-binding: t; -*-

;;; Commentary:
;; The page of a pull request is t3-shell-forge.el's.  This file has its files
;; changed, a review written on their lines, and what else can be done with it.
;; Comments on lines stay on this machine, also when Emacs quits, until the
;; whole review is submitted.

;;; Code:

(require 't3-shell-forge)
(require 't3-shell-diff)

(defvar t3-shell-remote-file-name-function)
(declare-function evil-define-key* "ext:evil-core" (state keymap key def &rest bindings))

;;;; Comments not yet submitted

(defvar t3-shell-pull-request-file (locate-user-emacs-file "t3-shell/reviews.eld")
  "Where comments that are not submitted yet are kept.")

(defvar t3-shell-pull-request--reviews 'unread
  "The contents of `t3-shell-pull-request-file'.
An alist from (SERVER HOST REPOSITORY NUMBER) to a list of comments, plists
with :path, :old-path, :start, :end, :body and :head.  The places are
\(KIND OLD NEW) as `t3-shell-diff--line' returns them; :start is nil for one
line.  :head is the commit the comment was written on.")

(defun t3-shell-pull-request--read-reviews ()
  "Read `t3-shell-pull-request-file'."
  (setq t3-shell-pull-request--reviews
        (when (file-readable-p t3-shell-pull-request-file)
          (with-temp-buffer
            (let ((coding-system-for-read 'utf-8-emacs-unix)) (insert-file-contents t3-shell-pull-request-file))
            (condition-case nil (read (current-buffer))
              (error (user-error "Cannot read %s; move it away to start again" t3-shell-pull-request-file)))))))

(defun t3-shell-pull-request--key (env ref)
  "What the comments on the pull request REF of ENV are kept under."
  (cons (t3-shell-env-id env) (mapcar (lambda (key) (alist-get key ref)) '(host repository number))))

(defun t3-shell-pull-request--pending (env ref)
  "The comments not yet submitted on the pull request REF of ENV."
  (when (eq 'unread t3-shell-pull-request--reviews) (t3-shell-pull-request--read-reviews))
  (alist-get (t3-shell-pull-request--key env ref) t3-shell-pull-request--reviews nil nil #'equal))

(defun t3-shell-pull-request--keep (env ref change)
  "Pass the comments not yet submitted on REF of ENV to CHANGE; keep its value."
  ;; Another Emacs may have saved comments of its own.
  (t3-shell-pull-request--read-reviews)
  (let ((key (t3-shell-pull-request--key env ref)))
    (setf (alist-get key t3-shell-pull-request--reviews nil t #'equal)
          (funcall change (alist-get key t3-shell-pull-request--reviews nil nil #'equal))))
  (make-directory (file-name-directory t3-shell-pull-request-file) t)
  (let ((print-length nil) (print-level nil) (print-circle nil) (coding-system-for-write 'utf-8-emacs-unix))
    (with-temp-file t3-shell-pull-request-file (prin1 t3-shell-pull-request--reviews (current-buffer))))
  (set-file-modes t3-shell-pull-request-file #o600)
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and (derived-mode-p 't3-shell-pull-diff-mode)
                 (equal (cons env ref) (plist-get t3-shell-diff--context :pull)))
        (t3-shell-pull-diff--show-comments))
      (when (and (derived-mode-p 't3-shell-forge-detail-mode) (eq env t3-shell-dashboard--env)
                 (equal ref t3-shell-forge--ref) t3-shell-forge--detail)
        (t3-shell-forge--render t3-shell-forge--detail)))))

(defun t3-shell-pull-request--count (comments)
  "How many COMMENTS there are, in words."
  (format "%d comment%s" (length comments) (if (cdr comments) "s" "")))

(defun t3-shell-pull-request-insert-pending (env ref)
  "Insert how many comments on REF of ENV wait to be submitted, if any."
  (when-let* ((comments (t3-shell-pull-request--pending env ref)))
    (insert (propertize (substitute-command-keys
                         (format "Review  %s not submitted; \\<t3-shell-forge-detail-mode-map>\\[t3-shell-pull-request-review] submits"
                                 (t3-shell-pull-request--count comments)))
                        'face 'warning)
            "\n")))

;;;; What this buffer is about

(defun t3-shell-pull-request--same-server-p (env id)
  "Non-nil when ENV is connected and still the server that had ID."
  (and (t3-shell-env-ready-p env) (equal id (t3-shell-env-id env))))

(defun t3-shell-pull-request--check-server (env id)
  "Signal a user error unless ENV is still the connected server that had ID."
  (unless (t3-shell-pull-request--same-server-p env id)
    (user-error "Reconnect %s or reopen this view" (t3-shell-env-display-label env t))))

(defun t3-shell-pull-request--here ()
  "The pull request this buffer is about: (ENV REF DETAIL).
DETAIL is the page's, or in a diff what T3 said when it was read."
  (cond ((derived-mode-p 't3-shell-pull-diff-mode)
         (pcase-let ((`(,env . ,ref) (plist-get t3-shell-diff--context :pull)))
           (t3-shell-pull-request--check-server env (plist-get t3-shell-diff--context :id))
           (list env ref (or (plist-get t3-shell-diff--context :result) (user-error "These changes are still loading")))))
        ((and (derived-mode-p 't3-shell-forge-detail-mode) (eq t3-shell-forge--kind 'pr))
         (t3-shell-forge--ensure-page)
         (list (t3-shell-dashboard-host) t3-shell-forge--ref t3-shell-forge--detail))
        (t (user-error "Not on the page or the changes of a pull request"))))

;;;; Files changed

(defun t3-shell-pull-request-files (&optional event)
  "Show the files this pull request changes.
On a review thread, or at mouse EVENT on one, go to its line."
  (interactive (list last-nonmenu-event) t3-shell-forge-mode t3-shell-forge-detail-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (t3-shell-dashboard-ensure "a list or page of pull requests" 't3-shell-forge-mode 't3-shell-forge-detail-mode)
  (unless (eq t3-shell-forge--kind 'pr) (user-error "An issue changes no files"))
  (let* ((env (t3-shell-dashboard-host)) (ref (or t3-shell-forge--ref (t3-shell-forge--reference (t3-shell-forge--row))))
         (thread (and (derived-mode-p 't3-shell-forge-detail-mode) (get-text-property (point) 't3-shell-forge-thread)))
         (path (t3-shell-string (alist-get 'path thread))))
    (t3-shell-diff-open
     (list 'pull (t3-shell-env-url env) (t3-shell-env-id env) ref)
     (format "*T3 Changes · %s*" (t3-shell-forge--label ref)) nil nil
     (lambda (show)
       (if (not (t3-shell-pull-request--same-server-p env (plist-get t3-shell-diff--context :id)))
           (funcall show nil nil "Reconnect to this pull request's server, or reopen it")
         (t3-shell-request env "pr-diff" ref
                           (lambda (result failure)
                             (funcall show (or (t3-shell-string (alist-get 'patch result)) "No changes in text files.\n")
                                      "" failure (alist-get 'folder result) (alist-get 'tests result) result))
                           300)))
     nil path
     :mode #'t3-shell-pull-diff-mode :shown #'t3-shell-pull-diff--shown
     :pull (cons env ref) :id (t3-shell-env-id env)
     :start (lambda ()
              (when-let* ((line (alist-get 'line thread)))
                (t3-shell-diff-find-line path (if (equal "left" (alist-get 'side thread)) 'old 'new) line))))))

(defun t3-shell-pull-diff--title (ref result)
  "Name the pull request REF and what RESULT shows of it."
  (let ((files (t3-shell-diff-count (or (alist-get 'patch result) ""))) (missing (length (alist-get 'omitted result))))
    (concat (t3-shell-forge--label ref) " · " (or (alist-get 'title result) "")
            (format " · %d file%s" files (if (= files 1) "" "s"))
            (if (> missing 0) (format " · %d file%s not shown" missing (if (= missing 1) "" "s")) "")
            (if (t3-shell-truthy (alist-get 'truncated result)) " · cut short" ""))))

(defun t3-shell-pull-diff--shown ()
  "Finish showing the changes just read."
  (pcase-let ((`(,_ . ,ref) (plist-get t3-shell-diff--context :pull)))
    (setq header-line-format
          (list (concat " " (t3-shell-mode-line-escape (t3-shell-pull-diff--title ref (plist-get t3-shell-diff--context :result)))
                        (t3-shell-diff-notes))
                '(:eval (t3-shell-pull-diff--pending-label))
                (substitute-command-keys
                 (concat "   \\<t3-shell-pull-diff-mode-map>\\[t3-shell-pull-diff-comment] comment  "
                         "\\[t3-shell-pull-request-review] submit review  \\[t3-shell-pull-diff-goto-source] source  "
                         (if (t3-shell-diff--tests) "\\[t3-shell-diff-toggle-tests] tests  " "")
                         (if (bound-and-true-p evil-local-mode) "g r" "g") " refresh")))))
  (t3-shell-pull-diff--show-comments))

(defun t3-shell-pull-diff--pending-label ()
  "How many comments wait in this diff, for its header line."
  (pcase-let ((`(,env . ,ref) (plist-get t3-shell-diff--context :pull)))
    (if-let* ((comments (t3-shell-pull-request--pending env ref)))
        (propertize (format "   %d pending" (length comments)) 'face 'warning)
      "")))

;;;; Comments on lines

(defun t3-shell-pull-diff--find (comment place)
  "Where PLACE, the :start or :end of COMMENT, is in this diff, or nil."
  (pcase-let ((`(,kind ,old ,new) place))
    (if (eq kind ?-) (t3-shell-diff-find-line (plist-get comment :path) 'old old)
      (t3-shell-diff-find-line (plist-get comment :path) 'new new))))

(defun t3-shell-pull-diff--show-comments ()
  "Show the comments not yet submitted below their lines.
Those whose lines are no longer in this diff come before all of it."
  (remove-overlays (point-min) (point-max) 't3-shell-pull-comment t)
  (pcase-let ((`(,env . ,ref) (plist-get t3-shell-diff--context :pull)) (lost nil)
              (text (lambda (title comment)
                      (propertize (replace-regexp-in-string "^" "  ┃ " (concat title "\n" (plist-get comment :body)))
                                  'face 'font-lock-doc-face))))
    (dolist (comment (t3-shell-pull-request--pending env ref))
      (if-let* ((end (t3-shell-pull-diff--find comment (plist-get comment :end))))
          (let* ((start (or (and (plist-get comment :start) (t3-shell-pull-diff--find comment (plist-get comment :start))) end))
                 (overlay (make-overlay start (save-excursion (goto-char end) (pos-eol)))))
            (overlay-put overlay 't3-shell-pull-comment t)
            (overlay-put overlay 't3-shell-comment comment)
            (overlay-put overlay 'after-string (concat "\n" (funcall text "Not submitted" comment))))
        (push (concat (funcall text (concat (if (and (t3-shell-diff--tests-hidden-p) (member (plist-get comment :path) (t3-shell-diff--tests)))
                                                "Not submitted; its file is hidden here: "
                                              "Not submitted; its line is no longer here: ")
                                            (t3-shell-pull-request--comment-place comment))
                               comment)
                      "\n")
              lost)))
    (when lost
      (let ((overlay (make-overlay (point-min) (point-min))))
        (overlay-put overlay 't3-shell-pull-comment t)
        (overlay-put overlay 'before-string (string-join (nreverse lost))))))
  (force-mode-line-update))

(defun t3-shell-pull-request--comment-place (comment)
  "The file and line that COMMENT is on."
  (pcase-let ((`(,kind ,old ,new) (plist-get comment :end)))
    (format "%s:%d%s" (plist-get comment :path) (if (eq kind ?-) old new) (if (eq kind ?-) " (removed)" ""))))

(defun t3-shell-pull-diff--comment-at-point ()
  "The comment not yet submitted on the line at point, or nil."
  (when-let* ((overlay (seq-find (lambda (overlay) (overlay-get overlay 't3-shell-comment))
                                 (overlays-in (pos-bol) (max (pos-eol) (1+ (pos-bol)))))))
    (overlay-get overlay 't3-shell-comment)))

(defun t3-shell-pull-diff--old-path ()
  "The name the file at point had before, if this change renames it."
  (save-excursion
    (let ((path (t3-shell-diff--path)))
      (goto-char (cdr (assoc path t3-shell-diff-files)))
      (forward-line 1)
      (let (old)
        (while (and (not old) (not (eobp)) (not (looking-at-p "@@\\|diff --git ")))
          (when (looking-at "rename from \\(.*\\)$")
            (setq old (t3-shell-diff--header-path (match-string-no-properties 1))))
          (forward-line 1))
        old))))

(defun t3-shell-pull-diff--place (position)
  "The line at POSITION as a comment names it."
  (pcase (save-excursion (goto-char position) (unless (looking-at-p "@@") (t3-shell-diff--line position)))
    ((and place `(,(or ?+ ?- ?\s) ,_ ,_)) place)
    (_ (user-error "Move to a line of a change"))))

(defun t3-shell-pull-diff--new-comment (beg end range)
  "A comment without text on the lines from BEG to END.
RANGE says whether the host takes one on several lines."
  (let* ((first (save-excursion (goto-char beg) (pos-bol)))
         ;; A region that ends at the start of a line does not include it.
         (last (save-excursion (goto-char (if (> end beg) (1- end) end)) (pos-bol)))
         (path (t3-shell-diff--path first)))
    (unless (= first last)
      (unless range (user-error "This host takes comments on one line only"))
      (unless (and (equal path (t3-shell-diff--path last))
                   (not (save-excursion (goto-char first) (re-search-forward "^@@" last t))))
        (user-error "Select lines of one part of a file")))
    (let ((start (unless (= first last) (t3-shell-pull-diff--place first))) (end (t3-shell-pull-diff--place last)))
      ;; A host refuses the whole review for a range from the new file to the old one.
      (when (and start (eq ?+ (car start)) (eq ?- (car end)))
        (user-error "Lines from an added to a removed one cannot take one comment; comment on fewer lines"))
      (list :path path :old-path (save-excursion (goto-char first) (t3-shell-pull-diff--old-path)) :start start :end end))))

(defun t3-shell-pull-diff-comment (beg end)
  "Write a comment on the lines from BEG to END, for your review.
Interactively, use the region or the line at point; on a line that has one
of your comments, edit that.  \\<t3-shell-pull-diff-mode-map>\
\\[t3-shell-pull-request-review] submits all of them."
  (interactive (if (use-region-p) (list (region-beginning) (region-end)) (list (point) (point))) t3-shell-pull-diff-mode)
  (unless (derived-mode-p 't3-shell-pull-diff-mode) (user-error "Not in the changes of a pull request"))
  (pcase-let* ((`(,env ,ref ,result) (t3-shell-pull-request--here))
               (old (unless (use-region-p) (t3-shell-pull-diff--comment-at-point)))
               (_ (unless (t3-shell-truthy (t3-shell-get result 'can 'comment)) (user-error "This host takes no comments on lines")))
               (comment (or old (t3-shell-pull-diff--new-comment beg end (t3-shell-truthy (t3-shell-get result 'can 'range))))))
    (deactivate-mark)
    (t3-shell-dashboard-compose
     env (format "Comment · %s · %s" (t3-shell-forge--label ref) (t3-shell-pull-request--comment-place comment))
     "keep for the review"
     (lambda (body done)
       (let ((kept (append comment nil)))
         (setf (plist-get kept :body) body)
         (unless old (setf (plist-get kept :head) (alist-get 'headSha result)))
         (t3-shell-pull-request--keep
          env ref (lambda (all) (if (and old (member old all)) (mapcar (lambda (one) (if (equal one old) kept one)) all)
                                  (append all (list kept))))))
       (funcall done nil))
     (plist-get old :body))))

(defun t3-shell-pull-diff-remove-comment ()
  "Take away your comment on the line at point, or choose one that is elsewhere.
Its text can be yanked back."
  (interactive nil t3-shell-pull-diff-mode t3-shell-forge-detail-mode)
  (pcase-let* ((`(,env ,ref ,_) (t3-shell-pull-request--here))
               (comment (or (and (derived-mode-p 't3-shell-pull-diff-mode) (t3-shell-pull-diff--comment-at-point))
                            (t3-shell-pull-request--choose-comment env ref))))
    (kill-new (plist-get comment :body))
    (t3-shell-pull-request--keep env ref (lambda (all) (remove comment all)))
    (message "Comment removed; its text is in the kill ring")))

(defun t3-shell-pull-request--choose-comment (env ref)
  "Ask for one of the comments not yet submitted on the pull request REF of ENV."
  (let ((choices (seq-map-indexed
                  (lambda (comment nth)
                    ;; Two comments can be on one line and begin alike.
                    (cons (format "%d. %s  %s" (1+ nth) (t3-shell-pull-request--comment-place comment)
                                  (truncate-string-to-width (t3-shell--one-line (plist-get comment :body)) 60 nil nil t))
                          comment))
                  (or (t3-shell-pull-request--pending env ref) (user-error "No comment waits to be submitted")))))
    (cdr (assoc (t3-shell-read-choice "Remove the comment: " choices) choices))))

;;;; Submitting

(defconst t3-shell-pull-request--verdicts
  '(("Comment" . "comment") ("Approve" . "approve") ("Request changes" . "request-changes"))
  "What a review can say, as T3 names it.")

(defun t3-shell-pull-request--position (place &optional side)
  "PLACE of a comment, as T3 takes it; an unchanged line is on SIDE."
  (pcase-let ((`(,kind ,old ,new) place))
    (pcase kind
      (?+ `((kind . "added") (newLine . ,new)))
      (?- `((kind . "deleted") (oldLine . ,old)))
      (_ `((kind . "context") (oldLine . ,old) (newLine . ,new) (side . ,(or side "right")))))))

(defun t3-shell-pull-request--draft (comment)
  "COMMENT, as T3 takes it."
  `((path . ,(plist-get comment :path))
    ,@(when-let* ((old (plist-get comment :old-path))) `((oldPath . ,old)))
    ,@(when-let* ((start (plist-get comment :start)))
        ;; To end on the old file, a range must begin there too.
        `((startPosition . ,(t3-shell-pull-request--position start (when (eq ?- (car (plist-get comment :end))) "left")))))
    (position . ,(t3-shell-pull-request--position (plist-get comment :end)))
    (body . ,(plist-get comment :body))))

(defun t3-shell-pull-request-review ()
  "Submit your review: comment, approve or request changes.
It has the comments written on lines and a summary, written in a buffer.
When T3 refuses it, everything stays as it was; if someone pushed meanwhile,
refresh the page or the changes you started from and submit it again."
  (interactive nil t3-shell-forge-detail-mode t3-shell-pull-diff-mode)
  (pcase-let* ((`(,env ,ref ,detail) (t3-shell-pull-request--here))
               (origin (current-buffer))
               (page (if (derived-mode-p 't3-shell-forge-detail-mode) origin (t3-shell-pull-request--page env ref)))
               (allowed (t3-shell-get detail 'can 'verdicts))
               (offered (seq-filter (lambda (verdict) (member (cdr verdict) allowed)) t3-shell-pull-request--verdicts))
               (_ (unless offered (user-error "This account cannot review this pull request")))
               (verdict (assoc (t3-shell-read-choice "Review: " offered) offered))
               ;; The server may be another one by now.
               (_ (t3-shell-pull-request--here)))
    (t3-shell-dashboard-compose
     env (format "Review · %s · %s" (alist-get 'host ref) (t3-shell-forge--label ref))
     (concat (downcase (car verdict)) " with " (t3-shell-pull-request--count (t3-shell-pull-request--pending env ref)))
     (lambda (body done)
       (let* ((comments (t3-shell-pull-request--pending env ref))
              ;; What was read there since: a refusal for new commits asks for that.
              (head (alist-get 'headSha (or (t3-shell-pull-request--detail-in origin ref) detail)))
              (moved (seq-count (lambda (comment) (not (equal head (plist-get comment :head)))) comments)))
         (when (string-blank-p body)
           (when (member (cdr verdict) (t3-shell-get detail 'can 'summaryRequired)) (user-error "This host needs a summary; write one"))
           (when (and (not (equal "approve" (cdr verdict))) (null comments))
             (user-error "Write a summary, or comment on a line first")))
         (unless (t3-shell-forge--confirm
                  (concat (car verdict) " with " (t3-shell-pull-request--count comments)
                          (if (> moved 0) (format ", %d written on an older version whose lines may have moved" moved) ""))
                  detail env)
           (user-error "Not submitted"))
         (t3-shell-forge--request
          env "pr-review" `(,@ref ,@(and head `((expectedHeadSha . ,head))) (verdict . ,(cdr verdict)) (body . ,body)
                            (comments . ,(vconcat (mapcar #'t3-shell-pull-request--draft comments))))
          page (and (buffer-live-p page) (buffer-local-value 't3-shell-forge--source page))
          (lambda (failure)
            ;; A comment written or changed meanwhile was not in it.
            (unless failure
              (t3-shell-pull-request--keep env ref (lambda (all) (seq-difference all comments))))
            (funcall done failure)))))
     nil t)))

(defun t3-shell-pull-request--detail-in (buffer ref)
  "What BUFFER last read of the pull request REF, or nil if it shows another."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (cond ((derived-mode-p 't3-shell-pull-diff-mode)
             (and (equal ref (cdr (plist-get t3-shell-diff--context :pull))) (plist-get t3-shell-diff--context :result)))
            ((equal ref t3-shell-forge--ref) t3-shell-forge--detail)))))

(defun t3-shell-pull-request--page (env ref)
  "The open page of the pull request REF of ENV, or nil."
  (seq-find (lambda (buffer)
              (with-current-buffer buffer
                (and (derived-mode-p 't3-shell-forge-detail-mode) (eq env t3-shell-dashboard--env) (equal ref t3-shell-forge--ref))))
            (buffer-list)))

;;;; Source

(defun t3-shell-pull-request--threads (env ref)
  "The rows of ENV whose threads are linked to the pull request REF."
  (seq-filter (lambda (row)
                (seq-some (lambda (link)
                            (and (not (equal "stack-dismissed" (alist-get 'source link)))
                                 (seq-every-p (lambda (key) (equal (alist-get key ref) (alist-get key link)))
                                              '(host repository number))))
                          (alist-get 'pullRequests row)))
              (t3-shell-row-list env)))

(defun t3-shell-pull-request--checkouts (env ref root)
  "Directories on the server of ENV that may hold the pull request REF.
Those of its threads come first, then ROOT, its project's."
  (delete-dups
   (delq nil `(,@(mapcar (lambda (row) (t3-shell-string (alist-get 'worktreePath row))) (t3-shell-pull-request--threads env ref))
               ,(t3-shell-string root)))))

(defun t3-shell-pull-diff-goto-source (&optional event)
  "Visit the file at point, or at mouse EVENT, at that line.
It must be in a checkout on this machine or one that
`t3-shell-remote-file-name-function' maps."
  (interactive (list last-nonmenu-event) t3-shell-pull-diff-mode)
  (when (mouse-event-p event) (mouse-set-point event))
  (pcase-let* ((`(,env ,ref ,result) (t3-shell-pull-request--here))
               (path (t3-shell-diff--path)) (line (nth 2 (t3-shell-diff--line (point))))
               ;; The project can be a folder of the repository that names these files.
               (paths (delete-dups (list (t3-shell-diff--checkout-path path) path)))
               (file (seq-some (lambda (root)
                                 (seq-some (lambda (path)
                                             (when-let* ((file (if (t3-shell-env-local-p env) (expand-file-name path root)
                                                                 (and t3-shell-remote-file-name-function
                                                                      (funcall t3-shell-remote-file-name-function env root path))))
                                                         ((file-exists-p file)))
                                               file))
                                           paths))
                               (t3-shell-pull-request--checkouts env ref (alist-get 'workspaceRoot result)))))
    (unless file (user-error "No checkout on this machine has %s" path))
    (find-file-other-window file)
    (when line (goto-char (point-min)) (forward-line (1- line)))))

(defun t3-shell-pull-diff-browse ()
  "Open this pull request in the browser."
  (interactive nil t3-shell-pull-diff-mode)
  (browse-url (or (t3-shell-string (alist-get 'url (nth 2 (t3-shell-pull-request--here)))) (user-error "No web URL"))))

;;;; Its texts, people and labels

(defun t3-shell-pull-request--edit (title key text method extra)
  "Edit TEXT, titled TITLE, in a buffer and send it as KEY by METHOD with EXTRA."
  (let ((ref t3-shell-forge--ref) (env (t3-shell-dashboard-host)) (page (current-buffer)) (source t3-shell-forge--source))
    (t3-shell-dashboard-compose
     env (format "%s · %s · %s" title (alist-get 'host ref) (t3-shell-forge--label (append ref t3-shell-forge--detail))) "save"
     (lambda (new done)
       (when (eq key 'title) (setq new (string-join (split-string new) " ")))
       (when (and (string-blank-p new) (not (eq key 'body))) (user-error "Write a title first"))
       (let ((editor (current-buffer)) (was (and (null extra) t3-shell-dashboard--original)))
         (t3-shell-forge--request
          env method `(,@ref ,@extra (,key . ,new) ,@(when was `((was . ((,key . ,was)))))) page source
          (lambda (failure)
            (when (and failure (equal "text_changed" (t3-shell-env-last-error-code env)))
              ;; The user is told; sent again, it replaces the other text.
              (when (buffer-live-p editor) (with-current-buffer editor (setq t3-shell-dashboard--original nil)))
              (when (and (buffer-live-p page) (t3-shell-env-ready-p env))
                (with-current-buffer page (ignore-error user-error (t3-shell-dashboard-refresh)))))
            (funcall done failure)))))
     text (null extra))))

(defun t3-shell-pull-request-edit ()
  "Edit your comment at point, or the title or description of this page.
That is a pull request's or an issue's; T3 cannot edit comments of issues.
The buffer keeps the text until the server accepts it."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-forge--ensure-page)
  (let* ((update (format "%s-update" t3-shell-forge--kind)) (detail t3-shell-forge--detail) (id (get-text-property (point) 't3-shell-forge-comment))
         (comment (seq-find (lambda (comment) (equal id (alist-get 'id comment)))
                            (append (alist-get 'comments detail)
                                    (seq-mapcat (lambda (thread) (alist-get 'comments thread)) (alist-get 'reviewThreads detail))))))
    (cond ((and comment (t3-shell-truthy (alist-get 'canEdit comment)))
           (t3-shell-pull-request--edit (format "Edit comment %s" id) 'body (alist-get 'body comment) "pr-update-comment"
                                        `((commentId . ,id) (kind . ,(alist-get 'kind comment)))))
          ((not (t3-shell-truthy (t3-shell-get detail 'can 'edit))) (user-error "This account cannot edit this %s" (t3-shell-forge--noun)))
          ((equal "Title" (t3-shell-read-choice "Edit: " '("Title" "Description")))
           (t3-shell-pull-request--edit "Edit title" 'title (alist-get 'title detail) update nil))
          (t (t3-shell-pull-request--edit "Edit description" 'body (or (alist-get 'body detail) "") update nil)))))

(defun t3-shell-pull-request--change-names (what read write)
  "Edit the list of WHAT of this page, read by READ and changed by WRITE."
  (t3-shell-forge--ensure-page)
  (let ((page (current-buffer)) (ref t3-shell-forge--ref))
    (t3-shell-request
     (t3-shell-dashboard-host) read ref
     (lambda (result failure)
       (if failure (message "T3: %s" failure)
         (t3-shell--continue-later
          (lambda ()
            (when (and (buffer-live-p page) (eq page (window-buffer)))
              (with-current-buffer page
                (t3-shell-dashboard-host)
                (when (equal ref t3-shell-forge--ref)
                  (t3-shell-pull-request--read-names what write result)))))))))))

(defun t3-shell-pull-request--read-names (what write result)
  "Ask which of RESULT's names are the WHAT to be, and send the change by WRITE."
  (let* ((ref t3-shell-forge--ref) (plain (lambda (names) (seq-remove (lambda (name) (string-search "," name)) names)))
         ;; A name with a comma cannot be given here, so it is neither added nor removed.
         (current (funcall plain (alist-get 'current result)))
         (chosen (delete "" (completing-read-multiple (format "%s (comma separated): " what) (funcall plain (alist-get 'names result))
                                                      nil nil (mapconcat (lambda (name) (concat name ",")) current))))
         (add (seq-difference chosen current)) (remove (seq-difference current chosen))
         ;; Logins differ by more than case: "ann" for "Ann" changes nobody.
         (same (unless (equal what "Labels") (seq-intersection add remove #'string-equal-ignore-case))))
    (setq add (seq-difference add same #'string-equal-ignore-case) remove (seq-difference remove same #'string-equal-ignore-case))
    (unless (equal ref t3-shell-forge--ref) (user-error "This page shows something else now. Choose again"))
    (if (not (or add remove)) (message "Nothing changed")
      (t3-shell-forge--write write `((add . ,(vconcat add)) (remove . ,(vconcat remove))) nil))))

(defun t3-shell-pull-request-set-reviewers ()
  "Edit who is asked to review this pull request."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-pull-request--here)
  (t3-shell-pull-request--change-names "Reviewers" "pr-reviewers" "pr-set-reviewers"))

(defun t3-shell-pull-request-set-labels ()
  "Edit the labels of this pull request or issue."
  (interactive nil t3-shell-forge-detail-mode)
  (t3-shell-pull-request--change-names "Labels" (format "%s-labels" t3-shell-forge--kind) (format "%s-set-labels" t3-shell-forge--kind)))

;;;; Working on it

(defun t3-shell-pull-request--target ()
  "The pull request here, also of a list's row: (ENV REF DETAIL)."
  (if (not (derived-mode-p 't3-shell-forge-mode)) (t3-shell-pull-request--here)
    (unless (eq t3-shell-forge--kind 'pr) (user-error "Not a pull request"))
    (let ((row (t3-shell-forge--row)))
      (list (t3-shell-dashboard-host) (t3-shell-forge--reference row) row))))

(defun t3-shell-pull-request--thread-name (row rows)
  "The title of ROW; two of ROWS may have one title, so their ids tell them apart."
  (let ((title (alist-get 'title row)))
    (concat title (when (seq-some (lambda (other) (and (not (eq row other)) (equal title (alist-get 'title other)))) rows)
                    (format " (%s)" (alist-get 'id row))))))

(defun t3-shell-pull-request--place (env ref detail task)
  "Ask where to do TASK on the pull request REF of ENV with DETAIL.
Return `worktree' or `local' for a new thread with that checkout, nil for one
without, or the row of a thread already linked to it."
  (let* ((new (if (equal task "ask") '(("New thread"))
                '(("New thread in its own worktree" . worktree) ("New thread in the project's own checkout" . local))))
         (threads (unless (equal task "checkout")
                    (seq-remove (lambda (row) (t3-shell-string (alist-get 'archivedAt row)))
                                (t3-shell-pull-request--threads env ref))))
         (name (lambda (row) (concat "In thread: " (t3-shell-pull-request--thread-name row threads))))
         ;; The own checkout last: it moves the branch someone may be working on.
         (places (append (list (car new)) (mapcar (lambda (row) (cons (funcall name row) row)) threads) (cdr new)))
         (place (if (cdr places) (cdr (assoc (t3-shell-read-choice "Where: " places) places)) (cdar places))))
    (when (and (eq place 'local)
               (not (yes-or-no-p (format "Switch the project's own checkout to %s, the branch of %s? "
                                         (or (alist-get 'headBranch detail) "its branch") (t3-shell-forge--label ref)))))
      (user-error "Cancelled"))
    place))

(defun t3-shell-pull-request--work (task)
  "Prepare a draft for TASK on the pull request here.
TASK is \"checkout\", \"ask\", \"fix\" or \"conflicts\".  Nothing is sent."
  (pcase-let* ((`(,env ,ref ,detail) (t3-shell-pull-request--target)) (id (t3-shell-env-id env))
               (place (prog1 (t3-shell-pull-request--place env ref detail task)
                        ;; Another server can take its place during the questions.
                        (t3-shell-pull-request--check-server env id)))
               (window (selected-window)) (origin (current-buffer)))
    (message "Preparing %s…" (t3-shell-forge--label ref))
    (t3-shell-request
     env "pr-work" `(,@ref (task . ,task) ,@(when (symbolp place) (and place `((checkout . ,(symbol-name place))))))
     (lambda (result failure)
       (if failure (message "T3: %s" failure)
         (t3-shell--continue-later #'t3-shell-pull-request--deliver env id ref place result
                                   ;; By then the user may be elsewhere.
                                   (and (eq window (selected-window)) (eq origin (window-buffer window))))))
     150)))

(defun t3-shell-pull-request--deliver (env id ref place result show)
  "Put the prompt of RESULT in a draft for the pull request REF of ENV.
ENV must still be the server with ID.  PLACE is as
`t3-shell-pull-request--place' returns it.  Display the draft if SHOW."
  (t3-shell-pull-request--check-server env id)
  (let* ((prompt (alist-get 'prompt result))
         (shell (if (consp place) (t3-shell-open-thread env (alist-get 'id place))
                  (t3-shell-new env (alist-get 'projectId ref)
                                (when place (list :workspace-strategy (alist-get 'workspaceStrategy result)
                                                  :pull-request-url (alist-get 'url result)))))))
    (if (equal prompt "") (when show (t3-shell--display-buffer shell))
      (t3-shell--stage-text shell prompt nil nil show))
    (message "%s%s" (if show (if (equal prompt "") "Checked out" "Drafted; nothing is sent yet") (format "The draft for %s is in %s" (t3-shell-forge--label ref) (buffer-name shell)))
             (if (t3-shell-truthy (alist-get 'offHead result))
                 ".  Its checkout may not be at the latest commit: it has local commits or edits" ""))))

(defun t3-shell-pull-request-checkout ()
  "Check this pull request out and open a draft thread there."
  (interactive nil t3-shell-forge-mode t3-shell-forge-detail-mode t3-shell-pull-diff-mode)
  (t3-shell-pull-request--work "checkout"))

(defun t3-shell-pull-request-ask ()
  "Open a draft with this pull request named in it, for a question to an agent."
  (interactive nil t3-shell-forge-mode t3-shell-forge-detail-mode t3-shell-pull-diff-mode)
  (t3-shell-pull-request--work "ask"))

(defun t3-shell-pull-request-fix ()
  "Draft a prompt to fix this pull request's failing checks and review comments.
It quotes them; read it before you send it."
  (interactive nil t3-shell-forge-mode t3-shell-forge-detail-mode t3-shell-pull-diff-mode)
  (t3-shell-pull-request--work "fix"))

(defun t3-shell-pull-request-resolve-conflicts ()
  "Draft a prompt to resolve this pull request's conflicts with its base branch."
  (interactive nil t3-shell-forge-mode t3-shell-forge-detail-mode t3-shell-pull-diff-mode)
  (t3-shell-pull-request--work "conflicts"))

;;;; Those of a thread

(defun t3-shell-pull-request--thread-links (session)
  "The pull requests SESSION's thread is linked to, as T3 lists them."
  (seq-remove (lambda (link) (equal "stack-dismissed" (alist-get 'source link)))
              (or (alist-get 'pullRequests (t3-shell-session-thread session))
                  (alist-get 'pullRequests (t3-shell-session-row session)))))

(defun t3-shell-pull-request--watchable-p (session link)
  "Non-nil when T3 can start watching LINK for SESSION's thread."
  (let ((thread (append (t3-shell-session-thread session) (t3-shell-session-row session))))
    (and (t3-shell-truthy (alist-get 'threadPullRequestWatch (t3-shell-env-capabilities (t3-shell-session-env session))))
         (equal "open" (or (t3-shell-get link 'snapshot 'state) "open"))
         (not (t3-shell-string (alist-get 'archivedAt thread)))
         (not (equal "settled" (t3-shell-session-shelf session)))
         (not (equal "subagent" (t3-shell-get thread 'lineage 'relationshipToParent))))))

(defun t3-shell-pull-request--change-link (session method params done)
  "Call METHOD with PARAMS on SESSION's thread, then say DONE."
  (t3-shell-session-call session method params
                         (lambda (_ failure) (message "T3: %s" (or failure done)))))

(defun t3-shell-pull-request--link (session)
  "Read a pull request and link it to SESSION's thread."
  (let* ((branch (alist-get 'branchPullRequest (t3-shell-session-thread session)))
         (default (and (null (t3-shell-pull-request--thread-links session)) (t3-shell-string (alist-get 'url branch))))
         (reference (string-trim (read-string (format-prompt "Link the pull request (URL or number)" default) nil nil default))))
    (when (string-empty-p reference) (user-error "No pull request given"))
    (t3-shell-pull-request--change-link session "thread-pr-link" `((reference . ,reference)) "Pull request linked")))

;;;###autoload
(defun t3-shell-thread-pull-requests ()
  "Choose a pull request of this thread to read, watch or unlink, or link one.
While a pull request is watched, T3 wakes the agent when its checks finish,
someone comments or it conflicts with its base branch."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session)) (links (progn (t3-shell--require-thread-id session)
                                                            (t3-shell-pull-request--thread-links session)))
         (places (seq-uniq (mapcar (lambda (link) (alist-get 'repository link)) links)))
         (choices (mapcar (lambda (link)
                            ;; Numbers repeat across repositories.
                            (cons (concat (when (cdr places) (concat (alist-get 'repository link) " ")) (t3-shell-pull-request-label link)) link))
                          links))
         (choice (and links (t3-shell-read-choice "Pull request: " (append (mapcar #'car choices) '("Link another pull request")))))
         (link (cdr (assoc choice choices))))
    (if (null link) (t3-shell-pull-request--link session)
      (let* ((key (mapcar (lambda (name) (assq name link)) '(host repository number)))
             (watch (lambda (on done) (t3-shell-pull-request--change-link session "thread-pr-watch" `(,@key (watching . ,on)) done)))
             (actions
              `(,@(when-let* ((project (t3-shell-session-project-id session)))
                    ;; Its server can go, or another take its place, during the questions.
                    `(("Read it here" . ,(lambda () (t3-shell-forge-open-pull-request (t3-shell-session-check-server session) project link)))))
                ("Open it in the browser" . ,(lambda () (browse-url (alist-get 'url link))))
                ,@(cond ((alist-get 'watch link) `(("Stop watching it" . ,(lambda () (funcall watch :false "No longer watched")))))
                        ((t3-shell-pull-request--watchable-p session link)
                         `(("Watch it for changes" . ,(lambda () (funcall watch t "Watched: the agent is told what changes"))))))
                ("Unlink it from this thread"
                 . ,(lambda () (t3-shell-pull-request--change-link session "thread-pr-unlink" key "Pull request unlinked"))))))
        (funcall (cdr (assoc (t3-shell-read-choice (concat choice ": ") actions) actions)))))))

;;;; Actions

(defun t3-shell-pull-request-choices ()
  "What `t3-shell-actions' offers for the pull request here."
  (let* ((page (derived-mode-p 't3-shell-forge-detail-mode)) (diff (derived-mode-p 't3-shell-pull-diff-mode))
         (row (get-text-property (point) 't3-shell-forge-row))
         (detail (cond (page t3-shell-forge--detail) (diff (plist-get t3-shell-diff--context :result)) (t row)))
         (thread (and page (get-text-property (point) 't3-shell-forge-thread))))
    (when (and detail (or diff (eq t3-shell-forge--kind 'pr)))
      `(,@(unless diff '(("Show the files changed" t3-shell-pull-request-files)))
        ,@(when (or page diff) '(("Submit your review" t3-shell-pull-request-review)))
        ,@(when (t3-shell-truthy (alist-get 'canReply thread)) '(("Reply to the review thread at point" t3-shell-forge-reply)))
        ,@(when (t3-shell-truthy (alist-get 'canResolve thread))
            `((,(if (t3-shell-truthy (alist-get 'isResolved thread)) "Reopen the review thread at point" "Resolve the review thread at point")
               t3-shell-forge-resolve)))
        ("Ask an agent about this pull request" t3-shell-pull-request-ask)
        ,@(when (equal "open" (or (alist-get 'state detail) "open"))
            '(("Fix failing checks and review comments" t3-shell-pull-request-fix)))
        ,@(when (equal "conflicting" (alist-get 'mergeability detail))
            '(("Resolve conflicts with the base branch" t3-shell-pull-request-resolve-conflicts)))
        ("Check out this pull request" t3-shell-pull-request-checkout)
        ,@(when-let* (((or page diff)) (here (if diff (plist-get t3-shell-diff--context :pull) (cons t3-shell-dashboard--env t3-shell-forge--ref)))
                      ((t3-shell-pull-request--pending (car here) (cdr here))))
            '(("Remove a comment not submitted" t3-shell-pull-diff-remove-comment)))
        ,@(when page
            (append (when-let* ((actions (t3-shell-forge-pr-actions detail)))
                      `((,(concat "Change state: " (downcase (string-join (mapcar #'cdr actions) ", "))) t3-shell-forge-change-state)))
                    '(("Comment on this pull request" t3-shell-forge-comment))
                    '(("Edit the title, description or your comment at point" t3-shell-pull-request-edit))
                    (when (t3-shell-truthy (t3-shell-get detail 'can 'reviewers)) '(("Edit the reviewers" t3-shell-pull-request-set-reviewers)))
                    (when (t3-shell-truthy (t3-shell-get detail 'can 'labels)) '(("Edit the labels" t3-shell-pull-request-set-labels)))))))))

;;;; Mode

(defvar-keymap t3-shell-pull-diff-mode-map
  :doc "Keymap for `t3-shell-pull-diff-mode'."
  "RET" #'t3-shell-pull-diff-goto-source
  "c" #'t3-shell-pull-diff-comment
  "x" #'t3-shell-pull-diff-remove-comment
  "b" #'t3-shell-pull-diff-browse "t" #'t3-shell-diff-toggle-tests
  "C-c C-c" #'t3-shell-pull-request-review "C-c ." #'t3-shell-actions
  "<remap> <t3-shell-diff-comment>" #'t3-shell-pull-diff-comment
  "<remap> <t3-shell-diff-goto-source>" #'t3-shell-pull-diff-goto-source
  "<remap> <diff-goto-source>" #'t3-shell-pull-diff-goto-source)

(define-derived-mode t3-shell-pull-diff-mode t3-shell-diff-mode "T3 Changes"
  "Read the files a pull request changes and review them.

\\{t3-shell-pull-diff-mode-map}"
  (setq-local t3-shell-context-environment-function (lambda () (car (plist-get t3-shell-diff--context :pull)))))
(t3-shell--evil-panel-keys t3-shell-pull-diff-mode-map "RET" "c" "x" "b" "t")
(with-eval-after-load 'evil
  ;; The lines to comment on are often a visual selection.
  (evil-define-key* 'visual t3-shell-pull-diff-mode-map (kbd "c") #'t3-shell-pull-diff-comment))

(provide 't3-shell-pull-request)
;;; t3-shell-pull-request.el ends here
