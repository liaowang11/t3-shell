;;; t3-shell-browser-watch.el --- T3 Shell: watch an agent's browser tab -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; T3 streams pictures of a browser tab to whoever watches it.  The helper runs stock's stream
;; client, keeps only the newest picture, and writes it to a private directory that this file
;; makes; here a picture is a `display' property, replaced when the next one comes.  Watching
;; never takes control of the tab.

;;; Code:

(require 'cl-lib)
(require 'image)
(require 'seq)
(require 'subr-x)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-tools)

(declare-function t3-shell-current-session "t3-shell" ())
(defvar evil-normal-state-cursor)
(defvar evil-motion-state-cursor)

(defcustom t3-shell-browser-watch-frame-rate 10
  "Most pictures a second that `t3-shell-browser-watch' shows.
Pictures that come faster are dropped, except the newest."
  :type 'number
  :group 't3-shell)

(defcustom t3-shell-browser-watch-max-size 2560
  "Largest width and height, in screen pixels, of the pictures asked for.
A smaller window asks for no more than it can show."
  :type 'natnum
  :group 't3-shell)

(defconst t3-shell-browser-watch--stale-pixels 8000000
  "How many pixels of replaced pictures Emacs may keep.
Flushing one redraws the whole frame, so they go together.")

(defvar t3-shell-browser-watch--all nil "The buffers of this kind, live or not.")
(defvar t3-shell-browser-watch--counter 0)

(cl-defstruct (t3-shell-browser-watch--state
               (:constructor t3-shell-browser-watch--make-state) (:copier nil))
  session env env-id thread-id
  tab                 ; as the helper lists it
  openers             ; tabs to return to when popups close, latest first
  followed            ; ids of the popups followed so far
  subscription directory connect-generation
  status              ; connecting, live, reconnecting, disconnected or ended
  message control dialog
  viewport            ; the page's own (WIDTH . HEIGHT)
  source              ; the picture: a file name, or its bytes once the file is gone
  size                ; the picture's (WIDTH . HEIGHT)
  image               ; the image shown
  box                 ; room for it, (WIDTH . HEIGHT)
  stale (stale-pixels 0)
  sent                ; (PAUSED WIDTH HEIGHT) the helper last heard
  timer)

(defvar-local t3-shell-browser-watch--state nil)
(put 't3-shell-browser-watch--state 'permanent-local t)

(defun t3-shell-browser-watch--buffers ()
  (setq t3-shell-browser-watch--all (seq-filter #'buffer-live-p t3-shell-browser-watch--all)))

;;;; The picture

(defun t3-shell-browser-watch--scale (frame)
  "Screen pixels for each of FRAME's pixels."
  (max 1 (or (and (fboundp 'frame-scale-factor) (frame-scale-factor frame))
             (let ((monitor (frame-monitor-attributes frame)))
               (or (alist-get 'backing-scale-factor monitor) (alist-get 'scale-factor monitor)))
             (if (eq 'ns (framep frame)) 2 1))))

(defun t3-shell-browser-watch--windows ()
  "Windows in which someone can see the current buffer's picture."
  (seq-filter (lambda (window) (display-images-p (window-frame window)))
              (get-buffer-window-list nil nil 'visible)))

(defun t3-shell-browser-watch--fit (page box)
  "The largest size with PAGE's proportions in BOX, both (WIDTH . HEIGHT)."
  (let ((scale (min (/ (float (car box)) (car page)) (/ (float (cdr box)) (cdr page)))))
    (cons (max 1 (min (car box) (round (* scale (car page)))))
          (max 1 (min (cdr box) (round (* scale (cdr page))))))))

(defun t3-shell-browser-watch--flush (state)
  "Let go of the pictures STATE has replaced."
  (when (fboundp 'image-flush)
    (dolist (image (t3-shell-browser-watch--state-stale state)) (image-flush image t)))
  (setf (t3-shell-browser-watch--state-stale state) nil
        (t3-shell-browser-watch--state-stale-pixels state) 0))

(defun t3-shell-browser-watch--draw (state)
  "Show STATE's picture in the current buffer."
  (when-let* ((source (t3-shell-browser-watch--state-source state))
              (size (t3-shell-browser-watch--state-size state))
              (box (t3-shell-browser-watch--state-box state)))
    ;; While a page moves T3 sends smaller pictures of it, so the page's own size counts.
    (pcase-let ((`(,width . ,height)
                 (t3-shell-browser-watch--fit (or (t3-shell-browser-watch--state-viewport state) size) box))
                (old (t3-shell-browser-watch--state-image state))
                (file (file-name-absolute-p source)))
      (let ((image (list 'image :type 'jpeg (if file :file :data) source
                         :width width :height height :scale 1 :ascent 'center)))
        (unless (equal image old)
          (with-silent-modifications
            (put-text-property (point-min) (point-max) 'display image))
          (setf (t3-shell-browser-watch--state-image state) image)
          (when old
            (push old (t3-shell-browser-watch--state-stale state))
            (when (< t3-shell-browser-watch--stale-pixels
                     (cl-incf (t3-shell-browser-watch--state-stale-pixels state) (* (car size) (cdr size))))
              (t3-shell-browser-watch--flush state))))))))

(defun t3-shell-browser-watch--on-frame (state frame)
  "Show the picture that FRAME names in STATE's buffer."
  (let ((path (alist-get 'path frame)))
    ;; Emacs was busy and the helper has since written newer ones.
    (when (file-exists-p path)
      (setf (t3-shell-browser-watch--state-source state) path
            (t3-shell-browser-watch--state-size state) (cons (alist-get 'width frame) (alist-get 'height frame)))
      (t3-shell-browser-watch--draw state)
      ;; Hiding a frame runs no hook.
      (unless (t3-shell-browser-watch--windows) (t3-shell-browser-watch--sync state)))))

;;;; What the helper should send

(defun t3-shell-browser-watch--wanted (state windows)
  "What STATE needs for WINDOWS, as (PAUSED WIDTH HEIGHT)."
  (let* ((box (t3-shell-browser-watch--state-box state))
         (scale (t3-shell-browser-watch--scale (window-frame (or (car windows) (selected-window)))))
         (cap (lambda (length) (max 1 (min t3-shell-browser-watch-max-size (ceiling (* scale length)))))))
    (list (if windows :false t) (funcall cap (car box)) (funcall cap (cdr box)))))

(defun t3-shell-browser-watch--measure (state windows)
  "Store the room WINDOWS have in STATE; return non-nil if it changed."
  (when-let* ((windows (or windows (and (null (t3-shell-browser-watch--state-box state)) (list (selected-window)))))
              (box (cons (apply #'min (mapcar (lambda (window) (window-body-width window t)) windows))
                         (apply #'min (mapcar (lambda (window) (window-body-height window t)) windows))))
              ((not (equal box (t3-shell-browser-watch--state-box state)))))
    (setf (t3-shell-browser-watch--state-box state) box)))

(defun t3-shell-browser-watch--tell (buffer)
  "Tell the helper what BUFFER needs now, if that is new."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* ((state t3-shell-browser-watch--state) (subscription (t3-shell-browser-watch--state-subscription state)))
        (let ((wanted (t3-shell-browser-watch--wanted state (t3-shell-browser-watch--windows))))
          (when (timerp (t3-shell-browser-watch--state-timer state))
            (cancel-timer (t3-shell-browser-watch--state-timer state))
            (setf (t3-shell-browser-watch--state-timer state) nil))
          (unless (equal wanted (t3-shell-browser-watch--state-sent state))
            (setf (t3-shell-browser-watch--state-sent state) wanted)
            (t3-shell-request (t3-shell-browser-watch--state-env state) "browser-watch-update"
                              `((subscriptionId . ,subscription) (paused . ,(nth 0 wanted))
                                (maxWidth . ,(nth 1 wanted)) (maxHeight . ,(nth 2 wanted)))
                              #'ignore)))))))

(defun t3-shell-browser-watch--sync (state)
  "Fit the current buffer's STATE to the windows that show it."
  (let ((windows (t3-shell-browser-watch--windows)))
    (when (t3-shell-browser-watch--measure state windows) (t3-shell-browser-watch--draw state))
    (when-let* ((sent (t3-shell-browser-watch--state-sent state)))
      (let ((wanted (t3-shell-browser-watch--wanted state windows)))
        (cond ((equal wanted sent))
              ((not (eq (car wanted) (car sent))) (t3-shell-browser-watch--tell (current-buffer)))
              ;; A new size may start another stream: wait until the resizing is over.
              ((null (t3-shell-browser-watch--state-timer state))
               (setf (t3-shell-browser-watch--state-timer state)
                     (run-at-time 0.3 nil #'t3-shell-browser-watch--tell (current-buffer)))))))))

(defun t3-shell-browser-watch--on-windows (&rest _)
  "Pause, resume or resize after windows or frames changed."
  (dolist (buffer (t3-shell-browser-watch--buffers))
    (with-current-buffer buffer
      (when t3-shell-browser-watch--state (t3-shell-browser-watch--sync t3-shell-browser-watch--state)))))

;;;; The header

(defun t3-shell-browser-watch--address (state)
  "The address of STATE's page, or nil."
  (t3-shell-string (alist-get 'url (t3-shell-browser-watch--state-tab state))))

(defun t3-shell-browser-watch--title (tab)
  "One line that names TAB."
  (truncate-string-to-width (t3-shell--one-line (or (t3-shell-string (alist-get 'title tab))
                                                    (t3-shell-string (alist-get 'url tab)) "Browser tab"))
                            50 nil nil t))

(defun t3-shell-browser-watch--header (state)
  "Say in the current buffer's header what STATE shows."
  (let* ((tab (t3-shell-browser-watch--state-tab state))
         (status (t3-shell-browser-watch--state-status state))
         (state-text
          (pcase status
            ('ended (t3-shell-browser-watch--state-message state))
            ('disconnected "disconnected — will resume")
            ('live (string-join (delq nil (list "live" (t3-shell-browser-watch--state-control state)
                                                (when-let* ((dialog (t3-shell-browser-watch--state-dialog state)))
                                                  (concat "page asks: " (t3-shell--one-line dialog)))))
                                " · "))
            (_ (format "%s…" status))))
         (failure (and (not (eq status 'ended)) (t3-shell-string (alist-get 'error tab))))
         (address (t3-shell-browser-watch--address state))
         (quote (lambda (text) (string-replace "%" "%%" text))))
    (setq header-line-format
          (list (propertize (funcall quote (format " %s " (t3-shell-browser-watch--title tab))) 'face 'bold)
                (propertize (funcall quote (format " %s" state-text))
                            'face (pcase status ('live 'success) ('ended 'error) (_ 'warning)))
                (if failure (propertize (funcall quote (concat " · " (t3-shell--one-line failure))) 'face 'error) "")
                (if address (funcall quote (concat "   " (truncate-string-to-width address 60 nil nil t))) "")
                (format "    %s reconnect   o open   w copy   t tabs   q close" (t3-shell-refresh-key))))
    (force-mode-line-update)))

;;;; The stream

(defun t3-shell-browser-watch--release (state &optional forget)
  "End STATE's stream and remove its files.
Keep its last picture on show unless FORGET is non-nil."
  (let ((source (t3-shell-browser-watch--state-source state))
        (directory (t3-shell-browser-watch--state-directory state))
        (process (t3-shell-env-process (t3-shell-browser-watch--state-env state))))
    (when (timerp (t3-shell-browser-watch--state-timer state)) (cancel-timer (t3-shell-browser-watch--state-timer state)))
    ;; Before the helper is told: it removes the file.
    (when (and source (not forget) (file-name-absolute-p source))
      (setf (t3-shell-browser-watch--state-source state)
            (ignore-errors (with-temp-buffer
                             (set-buffer-multibyte nil)
                             (insert-file-contents-literally source)
                             (buffer-string))))
      (t3-shell-browser-watch--draw state))
    (when (and directory (process-live-p process))
      (t3-shell-request (t3-shell-browser-watch--state-env state) "browser-unwatch"
                        `((subscriptionId . ,(t3-shell-browser-watch--state-subscription state))) #'ignore))
    (when directory (ignore-errors (delete-directory directory t)))
    (setf (t3-shell-browser-watch--state-subscription state) nil
          (t3-shell-browser-watch--state-directory state) nil
          (t3-shell-browser-watch--state-sent state) nil
          (t3-shell-browser-watch--state-timer state) nil
          (t3-shell-browser-watch--state-control state) nil
          (t3-shell-browser-watch--state-dialog state) nil)))

(defun t3-shell-browser-watch--stop (state status &optional message)
  "End the current buffer's stream, leaving STATE with STATUS and MESSAGE."
  (t3-shell-browser-watch--release state)
  (setf (t3-shell-browser-watch--state-status state) status
        (t3-shell-browser-watch--state-message state) message)
  (t3-shell-browser-watch--header state))

(defun t3-shell-browser-watch--attach (state tab)
  "Watch TAB in the current buffer, whose STATE this is."
  (let ((env (t3-shell-browser-watch--state-env state)) (buffer (current-buffer))
        (subscription (format "browser-%d" (cl-incf t3-shell-browser-watch--counter)))
        (windows (t3-shell-browser-watch--windows))
        (same (equal (alist-get 'tabId tab) (alist-get 'tabId (t3-shell-browser-watch--state-tab state)))))
    (t3-shell-browser-watch--release state)
    (unless same (setf (t3-shell-browser-watch--state-viewport state) nil))
    (setf (t3-shell-browser-watch--state-tab state) tab
          (t3-shell-browser-watch--state-status state) 'connecting)
    ;; The header takes a line from the window, so it comes before the measuring.
    (t3-shell-browser-watch--header state)
    (t3-shell-browser-watch--measure state windows)
    (let ((wanted (t3-shell-browser-watch--wanted state windows))
          ;; Emacs owns it: a helper that is killed cannot clean up.
          (directory (make-temp-file "t3-shell-browser-" t)))
      (setf (t3-shell-browser-watch--state-subscription state) subscription
            (t3-shell-browser-watch--state-directory state) directory
            (t3-shell-browser-watch--state-connect-generation state) (t3-shell-env-connect-generation env)
            (t3-shell-browser-watch--state-sent state) wanted)
      (t3-shell-request
       env "browser-watch"
       `((subscriptionId . ,subscription) (threadId . ,(t3-shell-browser-watch--state-thread-id state))
         (tabId . ,(alist-get 'tabId tab)) (directory . ,directory)
         (frameRate . ,t3-shell-browser-watch-frame-rate)
         (paused . ,(nth 0 wanted)) (maxWidth . ,(nth 1 wanted)) (maxHeight . ,(nth 2 wanted)))
       (lambda (_ failure)
         (when (and failure (buffer-live-p buffer)
                    (equal subscription (t3-shell-browser-watch--state-subscription state)))
           (with-current-buffer buffer
             ;; A helper that stops fails its requests before the connection is said to be lost.
             (if (and (process-live-p (t3-shell-env-process env)) (t3-shell-env-ready-p env))
                 (t3-shell-browser-watch--stop state 'ended failure)
               (t3-shell-browser-watch--stop state 'disconnected)))))))))

(defun t3-shell-browser-watch--on-closed (state)
  "The tab of the current buffer's STATE closed: return to its opener, or say so."
  (if-let* ((opener (pop (t3-shell-browser-watch--state-openers state))))
      (t3-shell-browser-watch--attach state opener)
    (t3-shell-browser-watch--stop state 'ended "tab closed")))

(defun t3-shell-browser-watch--on-popup (state popup)
  "Follow POPUP, a tab that the page of the current buffer's STATE opened."
  (let ((id (alist-get 'tabId popup)))
    (unless (member id (t3-shell-browser-watch--state-followed state))
      (push id (t3-shell-browser-watch--state-followed state))
      (push (t3-shell-browser-watch--state-tab state) (t3-shell-browser-watch--state-openers state))
      (t3-shell-browser-watch--attach state popup))))

(defun t3-shell-browser-watch--on-event (_env frame)
  "Act on FRAME if it is about a watched tab."
  (when-let* (((equal (alist-get 'event frame) "browser-watch"))
              (id (alist-get 'subscriptionId frame))
              (buffer (seq-find (lambda (buffer)
                                  (when-let* ((state (buffer-local-value 't3-shell-browser-watch--state buffer)))
                                    (equal id (t3-shell-browser-watch--state-subscription state))))
                                (t3-shell-browser-watch--buffers))))
    (with-current-buffer buffer
      (let ((state t3-shell-browser-watch--state))
        (pcase (alist-get 'type frame)
          ("frame" (t3-shell-browser-watch--on-frame state frame))
          ("viewport"
           (setf (t3-shell-browser-watch--state-viewport state) (cons (alist-get 'width frame) (alist-get 'height frame)))
           (t3-shell-browser-watch--draw state))
          ("closed" (t3-shell-browser-watch--on-closed state))
          ("popup" (t3-shell-browser-watch--on-popup state (alist-get 'tab frame)))
          ("failed" (t3-shell-browser-watch--stop state 'ended (t3-shell--one-line (alist-get 'message frame))))
          (type
           (pcase type
             ("status" (setf (t3-shell-browser-watch--state-status state) (intern (alist-get 'status frame))))
             ("tab" (setf (t3-shell-browser-watch--state-tab state) (alist-get 'tab frame)))
             ("control" (setf (t3-shell-browser-watch--state-control state) (alist-get 'control frame)
                              (t3-shell-browser-watch--state-dialog state) (t3-shell-string (alist-get 'dialog frame)))))
           (t3-shell-browser-watch--header state)))))))

(defun t3-shell-browser-watch--on-state (env)
  "Stop or resume the watches of ENV when its connection changes."
  (dolist (buffer (t3-shell-browser-watch--buffers))
    (with-current-buffer buffer
      (when-let* ((state t3-shell-browser-watch--state)
                  ((eq env (t3-shell-browser-watch--state-env state)))
                  ((not (eq 'ended (t3-shell-browser-watch--state-status state)))))
        (cond
         ((not (eq 'connected (t3-shell-env-state env)))
          (unless (eq 'disconnected (t3-shell-browser-watch--state-status state))
            (t3-shell-browser-watch--stop state 'disconnected)))
         ((not (t3-shell-env-ready-p env)))
         ((not (equal (t3-shell-env-id env) (t3-shell-browser-watch--state-env-id state)))
          (t3-shell-browser-watch--stop state 'ended "T3 server changed"))
         ((not (eql (t3-shell-env-connect-generation env) (t3-shell-browser-watch--state-connect-generation state)))
          (t3-shell-browser-watch--attach state (t3-shell-browser-watch--state-tab state))))))))

(add-hook 't3-shell-client-event-functions #'t3-shell-browser-watch--on-event)
(add-hook 't3-shell-client-state-functions #'t3-shell-browser-watch--on-state)

;;;; The buffer

(defvar-keymap t3-shell-browser-watch-mode-map
  :parent special-mode-map
  "g" #'t3-shell-browser-watch-reconnect
  "t" #'t3-shell-browser-watch-switch-tab
  "o" #'t3-shell-browser-watch-open-page
  "w" #'t3-shell-browser-watch-copy-address
  "C-c ." #'t3-shell-actions)
(t3-shell--evil-panel-keys t3-shell-browser-watch-mode-map "t" "o" "w")

(define-derived-mode t3-shell-browser-watch-mode special-mode "T3 Browser"
  "Watch a browser tab that an agent has open.

\\{t3-shell-browser-watch-mode-map}"
  (setq-local buffer-undo-list t
              truncate-lines t
              line-spacing nil
              cursor-type nil
              evil-normal-state-cursor '(nil)
              evil-motion-state-cursor '(nil)
              revert-buffer-function (lambda (&rest _) (t3-shell-browser-watch-reconnect))
              t3-shell-context-environment-function
              (lambda () (and t3-shell-browser-watch--state
                              (t3-shell-browser-watch--state-env t3-shell-browser-watch--state))))
  (let ((inhibit-read-only t))
    (erase-buffer)
    ;; A picture covers this text wherever pictures can be shown.
    (insert "The page's picture appears here, on graphical frames only.")
    (set-buffer-modified-p nil))
  (goto-char (point-min))
  (add-hook 'kill-buffer-hook #'t3-shell-browser-watch--on-kill nil t)
  (push (current-buffer) t3-shell-browser-watch--all)
  (add-hook 'window-state-change-hook #'t3-shell-browser-watch--on-windows)
  (add-hook 'kill-emacs-hook #'t3-shell-browser-watch--on-exit)
  (add-function :after after-focus-change-function #'t3-shell-browser-watch--on-windows))

(defun t3-shell-browser-watch--on-kill ()
  "End the current buffer's watch."
  (when-let* ((state t3-shell-browser-watch--state))
    (t3-shell-browser-watch--release state t)
    (when-let* ((image (t3-shell-browser-watch--state-image state)))
      (push image (t3-shell-browser-watch--state-stale state)))
    (t3-shell-browser-watch--flush state)
    (setq t3-shell-browser-watch--state nil))
  (setq t3-shell-browser-watch--all (delq (current-buffer) t3-shell-browser-watch--all))
  (unless (t3-shell-browser-watch--buffers)
    (remove-hook 'window-state-change-hook #'t3-shell-browser-watch--on-windows)
    (remove-hook 'kill-emacs-hook #'t3-shell-browser-watch--on-exit)
    (remove-function after-focus-change-function #'t3-shell-browser-watch--on-windows)))

(defun t3-shell-browser-watch--on-exit ()
  "Remove every watch's files as Emacs exits."
  (dolist (buffer (t3-shell-browser-watch--buffers))
    (when-let* ((state (buffer-local-value 't3-shell-browser-watch--state buffer)))
      (t3-shell-browser-watch--release state t))))

(defun t3-shell-browser-watch--here ()
  "The current buffer's state, or a `user-error'."
  (or t3-shell-browser-watch--state (user-error "Not watching a browser tab here")))

;;;; Commands

(defun t3-shell-browser-watch--tabs (env thread)
  "The browser tabs open in THREAD on ENV, or a `user-error' if there are none."
  (or (append (t3-shell-request-sync env "browser-tabs" `((threadId . ,thread)) 20) nil)
      (user-error "This thread has no browser tab open")))

(defun t3-shell-browser-watch--read-tab (session tabs)
  "Return the one of SESSION's TABS to watch, asking if there are several."
  (prog1 (t3-shell-browser-watch--read-tab-1 tabs)
    ;; The server can go, or another take its place, during the question.
    (t3-shell-tools--host session)))

(defun t3-shell-browser-watch--read-tab-1 (tabs)
  "Return the one of TABS to watch, asking if there are several."
  (if (null (cdr tabs)) (car tabs)
    (let (choices)
      (dolist (tab tabs)
        (let* ((title (t3-shell-browser-watch--title tab)) (url (t3-shell-string (alist-get 'url tab)))
               (label (if (or (null url) (equal title url)) title (format "%s  %s" title url))) (name label) (n 1))
          (while (assoc name choices) (setq name (format "%s (%d)" label (cl-incf n))))
          (push (cons name tab) choices)))
      (setq choices (nreverse choices))
      (cdr (assoc (t3-shell-read-choice "Browser tab: " (mapcar #'car choices)) choices)))))

(defun t3-shell-browser-watch--open-page (session tab)
  "Open TAB's page, as SESSION's machine reaches it, in the system browser."
  (browse-url-default-browser
   (t3-shell-tools--preview-url session (or (t3-shell-string (alist-get 'url tab)) (user-error "This tab has no page yet")))))

(defun t3-shell-browser-watch--missing (env)
  "Why ENV cannot stream its browser tabs, or nil."
  (let ((info (t3-shell-env-helper-info env)))
    (cond ((not (t3-shell-truthy (alist-get 'serverBrowser (t3-shell-env-capabilities env))))
           "This T3 server does not stream its browser tabs")
          ((and info (not (t3-shell-truthy (alist-get 'browserWatch (alist-get 'helperCapabilities info)))))
           "The T3 helper is too old to watch a browser tab"))))

;;;###autoload
(defun t3-shell-browser-watch ()
  "Watch the browser tab that this thread's agent has open.
Its pictures follow the page while a window shows them, and nothing you do
there reaches the page.  Where pictures cannot be shown, say why and open
the page in the system browser."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode)
  (let* ((session (t3-shell-current-session)) (env (t3-shell-tools--host session))
         (thread (or (t3-shell-session-thread-id session) (user-error "This draft has no agent yet, so no browser tab")))
         (missing (t3-shell-browser-watch--missing env)))
    (if missing
        (progn (message "%s; choose a page for the system browser" missing)
               (call-interactively #'t3-shell-browser))
      (let ((tab (t3-shell-browser-watch--read-tab session (t3-shell-browser-watch--tabs env thread))))
        (if (and (display-images-p) (image-type-available-p 'jpeg))
            (t3-shell-browser-watch--show session tab)
          (t3-shell-browser-watch--open-page session tab)
          (message "This frame cannot show the page's pictures; opened the page in the system browser"))))))

(defun t3-shell-browser-watch--show (session tab)
  "Show TAB of SESSION's thread in the thread's own buffer, and return that."
  (let* ((env (t3-shell-session-env session)) (thread (t3-shell-session-thread-id session))
         (buffer (or (seq-find (lambda (buffer)
                                 (when-let* ((state (buffer-local-value 't3-shell-browser-watch--state buffer)))
                                   (and (eq env (t3-shell-browser-watch--state-env state))
                                        (equal (t3-shell-env-id env) (t3-shell-browser-watch--state-env-id state))
                                        (equal thread (t3-shell-browser-watch--state-thread-id state)))))
                               (t3-shell-browser-watch--buffers))
                     (generate-new-buffer (format "*T3 Browser · %s · %s*" (t3-shell-env-label env)
                                                  (t3-shell--one-line (t3-shell-session-title session)))))))
    (with-current-buffer buffer
      (unless t3-shell-browser-watch--state
        (t3-shell-browser-watch-mode)
        (setq t3-shell-browser-watch--state
              (t3-shell-browser-watch--make-state :env env :env-id (t3-shell-env-id env) :thread-id thread)))
      (setf (t3-shell-browser-watch--state-session t3-shell-browser-watch--state) session))
    ;; First, since the size asked for is the window's.
    (pop-to-buffer buffer)
    (t3-shell-browser-watch--choose t3-shell-browser-watch--state tab)
    buffer))

(defun t3-shell-browser-watch--choose (state tab)
  "Watch TAB, which the user chose, in the current buffer with STATE."
  (setf (t3-shell-browser-watch--state-openers state) nil)
  (t3-shell-browser-watch--attach state tab))

(defun t3-shell-browser-watch-reconnect ()
  "Start this buffer's stream again; if its tab is gone, watch another."
  (declare (modes t3-shell-browser-watch-mode))
  (interactive)
  (let* ((state (t3-shell-browser-watch--here))
         (tabs (t3-shell-browser-watch--tabs (t3-shell-tools--host (t3-shell-browser-watch--state-session state))
                                             (t3-shell-browser-watch--state-thread-id state)))
         (id (alist-get 'tabId (t3-shell-browser-watch--state-tab state)))
         (tab (seq-find (lambda (tab) (equal id (alist-get 'tabId tab))) tabs)))
    (if tab (t3-shell-browser-watch--attach state tab)
      (t3-shell-browser-watch--choose state (t3-shell-browser-watch--read-tab (t3-shell-browser-watch--state-session state) tabs)))))

(defun t3-shell-browser-watch-switch-tab ()
  "Watch another of this thread's browser tabs in this buffer."
  (declare (modes t3-shell-browser-watch-mode))
  (interactive)
  (let* ((state (t3-shell-browser-watch--here))
         (tabs (t3-shell-browser-watch--tabs (t3-shell-tools--host (t3-shell-browser-watch--state-session state))
                                             (t3-shell-browser-watch--state-thread-id state))))
    (if (and (null (cdr tabs)) (t3-shell-browser-watch--state-subscription state)
             (equal (alist-get 'tabId (car tabs)) (alist-get 'tabId (t3-shell-browser-watch--state-tab state))))
        (message "This is the thread's only browser tab")
      (t3-shell-browser-watch--choose state (t3-shell-browser-watch--read-tab (t3-shell-browser-watch--state-session state) tabs)))))

(defun t3-shell-browser-watch-open-page ()
  "Open the watched page in the system browser."
  (declare (modes t3-shell-browser-watch-mode))
  (interactive)
  (let ((state (t3-shell-browser-watch--here)))
    (t3-shell-browser-watch--open-page (t3-shell-browser-watch--state-session state)
                                       (t3-shell-browser-watch--state-tab state))))

(defun t3-shell-browser-watch-copy-address ()
  "Copy the watched page's address."
  (declare (modes t3-shell-browser-watch-mode))
  (interactive)
  (let ((address (or (t3-shell-browser-watch--address (t3-shell-browser-watch--here)) (user-error "This tab has no page yet"))))
    (kill-new address)
    (message "Copied %s" address)))

(provide 't3-shell-browser-watch)
;;; t3-shell-browser-watch.el ends here
