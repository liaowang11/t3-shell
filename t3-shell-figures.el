;;; t3-shell-figures.el --- Inline images and Mermaid diagrams for T3 Shell -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Rendered Markdown marks figures with a `t3-shell-figure' text property and
;; keeps its fallback text: `🖼 label' for an image, the fenced source for a
;; Mermaid diagram.  Rendered strings are cached and reinserted on every
;; update, so they never carry the figure itself.  After `t3-shell-ui-update'
;; inserts text, `t3-shell-figures-apply' looks each marked run up in a
;; bounded cache and puts the image or diagram in a `display' property over
;; the fallback text.  A miss starts one asynchronous job per cache key; when
;; it settles, the buffers that waited are patched in place once, without a
;; re-render.  A tty frame ignores image display properties and shows the
;; fallback text.
;;
;; Mermaid tries, in order: the optional `pele-native' module (SVG, graphic
;; frames only), the `omp figure mermaid' program (text art), then the source.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(declare-function pele--native-submit "pele-native" (id source options timeout))
(declare-function pele--native-poll "pele-native" ())
(declare-function pele--native-channel "pele-native" (process))
(declare-function pele--native-shutdown "pele-native" ())
(declare-function ansi-color-apply "ansi-color" (string))
(declare-function color-name-to-rgb "color" (color &optional frame))
(declare-function color-rgb-to-hex "color" (red green blue &optional digits-per-component))

(defgroup t3-shell-figures nil
  "Inline images and Mermaid diagrams in T3 Shell."
  :group 't3-shell)

(defcustom t3-shell-figures-inline-images t
  "Non-nil to show Markdown images and image attachments inline.
Only graphic frames show them; the `🖼 label' link stays underneath."
  :type 'boolean)

(defcustom t3-shell-figures-web-images nil
  "Non-nil to fetch http(s) Markdown images from the web.
Agent output is untrusted: fetching its URLs tells their hosts that and
when you read it, so this is off by default.  Workspace files and
attachments do not need it.  SVG is never accepted from the web."
  :type 'boolean)

(defcustom t3-shell-figures-image-max-width nil
  "Maximum image width in pixels, or nil for the window's text width."
  :type '(choice (const :tag "Window width" nil) integer))

(defcustom t3-shell-figures-image-max-height 480
  "Maximum image height in pixels."
  :type 'integer)

(defcustom t3-shell-figures-max-bytes (* 8 1024 1024)
  "Largest image, in bytes, that is fetched or read."
  :type 'integer)

(defcustom t3-shell-figures-fetch-timeout 15
  "Seconds a single image fetch may take."
  :type 'integer)

(defcustom t3-shell-figures-curl-program "curl"
  "Program that downloads images from URLs."
  :type 'string)

(defcustom t3-shell-figures-cache-size 64
  "Settled images and diagrams kept in the figure cache."
  :type 'integer)

(defcustom t3-shell-figures-mermaid t
  "Non-nil to draw closed ```mermaid fences as diagrams."
  :type 'boolean)

(defcustom t3-shell-figures-mermaid-program "omp"
  "Program run as PROGRAM figure mermaid -w COLUMNS for text diagrams.
It reads the source on stdin.  nil skips this fallback."
  :type '(choice (const :tag "None" nil) string))

(defcustom t3-shell-figures-mermaid-columns nil
  "Columns for text diagrams, or nil for the window's width."
  :type '(choice (const :tag "Window width" nil) integer))

(defcustom t3-shell-figures-mermaid-timeout 10
  "Seconds a text diagram program may run."
  :type 'integer)

(defcustom t3-shell-figures-pele-timeout 2000
  "Milliseconds `pele-native' may spend on one diagram."
  :type 'integer)

(defcustom t3-shell-figures-pele-font-size 14
  "Base font size in pixels for `pele-native' diagrams."
  :type 'integer)

(defcustom t3-shell-figures-pele-font-family nil
  "Proportional font families for `pele-native' diagrams.
nil uses the `variable-pitch' face's family."
  :type '(choice (const :tag "From faces" nil) string))

(defcustom t3-shell-figures-pele-font-family-mono nil
  "Monospace font families for `pele-native' diagrams.
nil uses the `default' face's family."
  :type '(choice (const :tag "From faces" nil) string))

(defface t3-shell-figures-diagram '((t :inherit fixed-pitch))
  "Text diagrams drawn by `t3-shell-figures-mermaid-program'.")

(defvar t3-shell-figures-image-source-function nil
  "Function of (DESTINATION) locating a Markdown image's file.
It runs while text is shown and must not block.  It returns nil when
DESTINATION has no image source, else (KEY . FETCHER): KEY identifies
the image in the cache and FETCHER, called later with a callback,
calls it with (:file FILE), (:url URL) or nil.")

(defvar t3-shell-figures-attachment-source-function nil
  "Function of (ATTACHMENT) locating an image T3 keeps.
ATTACHMENT is the id of a sent file, or (THREAD-ID ITEM-ID INDEX) for an
image in a tool's output.  The contract is that of
`t3-shell-figures-image-source-function'.")

(defvar-keymap t3-shell-figures-map
  :doc "Keymap on drawn Mermaid diagrams."
  "C-c M-f" #'t3-shell-figures-toggle)

;;;; Cache

(defvar t3-shell-figures--cache (make-hash-table :test #'equal)
  "Cache key -> (STATE VALUE MEMO); STATE is pending, ready or failed.")
(defvar t3-shell-figures--order nil
  "Settled cache keys, newest first, for eviction.")
(defvar t3-shell-figures--waiters (make-hash-table :test #'equal)
  "Cache key -> buffers to patch when it settles.")
(defvar-local t3-shell-figures--sources-shown nil
  "Table of figures toggled to show their source in this transcript.")
(defvar t3-shell-figures--source-thread nil
  "Source thread ID of the row being resolved, if known.")
(defvar t3-shell-figures--item nil
  "Item ID of the row being resolved, if known.")
(defvar t3-shell-figures--dirty nil "Buffers waiting for a refresh.")
(defvar t3-shell-figures--fresh nil "Keys settled since the last refresh.")
(defvar t3-shell-figures--refresh-timer nil)
(defvar t3-shell-figures--pele-state 'untested
  "Whether `pele-native' loads: `untested', t or nil.")
(defvar t3-shell-figures--programs (make-hash-table :test #'equal)
  "Program name -> executable or `missing'.")

(defun t3-shell-figures--program (name)
  "The executable for program NAME, remembered, or nil."
  (when (t3-shell-figures--string-p name)
    (let ((found (or (gethash name t3-shell-figures--programs)
                     (puthash name (or (executable-find name) 'missing) t3-shell-figures--programs))))
      (and (stringp found) found))))

(defun t3-shell-figures--string-p (value)
  (and (stringp value) (not (string-empty-p value))))

(defun t3-shell-figures--defer (fn)
  "Run FN soon, outside the current redisplay or process filter."
  (run-at-time 0 nil fn))

(defun t3-shell-figures--wait (key)
  "Patch the current buffer when KEY settles."
  (let ((buffers (gethash key t3-shell-figures--waiters)))
    (unless (memq (current-buffer) buffers)
      (puthash key (cons (current-buffer) buffers) t3-shell-figures--waiters))))

(defun t3-shell-figures--start (key starter)
  "Mark KEY pending and call STARTER with a function settling KEY.
STARTER runs later; its function takes a value, or nil on failure."
  (puthash key (list 'pending nil nil) t3-shell-figures--cache)
  (t3-shell-figures--wait key)
  (t3-shell-figures--defer
   (lambda ()
     (condition-case nil
         (funcall starter (lambda (value) (t3-shell-figures--settle key value)))
       (error (t3-shell-figures--settle key nil))))))

(defun t3-shell-figures--settle (key value)
  "Store VALUE (nil for a failure) under KEY and refresh its waiters."
  (when (eq (car (gethash key t3-shell-figures--cache)) 'pending)
    (puthash key (list (if value 'ready 'failed) (or value (float-time)) nil) t3-shell-figures--cache)
    (setq t3-shell-figures--order (cons key (delete key t3-shell-figures--order)))
    (push key t3-shell-figures--fresh)
    (t3-shell-figures--trim)
    (let ((buffers (gethash key t3-shell-figures--waiters)))
      (remhash key t3-shell-figures--waiters)
      (dolist (buffer buffers)
        (unless (memq buffer t3-shell-figures--dirty)
          (push buffer t3-shell-figures--dirty))))
    (unless (timerp t3-shell-figures--refresh-timer)
      (setq t3-shell-figures--refresh-timer
            (run-at-time 0.05 nil #'t3-shell-figures--refresh)))))

(defun t3-shell-figures--trim ()
  "Evict the oldest settled entries beyond `t3-shell-figures-cache-size'.
Entries settled since the last refresh stay until it has drawn them."
  (let ((room (max 1 t3-shell-figures-cache-size)) kept)
    (dolist (key t3-shell-figures--order)
      (if (or (> room 0) (member key t3-shell-figures--fresh))
          (progn (push key kept) (cl-decf room))
        (remhash key t3-shell-figures--cache)))
    (setq t3-shell-figures--order (nreverse kept))))

(defun t3-shell-figures--refresh ()
  "Patch the waiting figures of every buffer whose figures settled."
  (setq t3-shell-figures--refresh-timer nil)
  (let ((buffers (nreverse t3-shell-figures--dirty)))
    (setq t3-shell-figures--dirty nil)
    (dolist (buffer buffers)
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (save-restriction
            (widen)
            (t3-shell-figures-apply (point-min) (point-max) t))))))
  (setq t3-shell-figures--fresh nil)
  (t3-shell-figures--trim))

(defun t3-shell-figures-clear-cache ()
  "Forget drawn figures, failures and looked-up programs."
  (interactive)
  (clrhash t3-shell-figures--cache)
  (clrhash t3-shell-figures--programs)
  (setq t3-shell-figures--order nil
        t3-shell-figures--fresh nil
        t3-shell-figures--pele-state 'untested)
  (message "T3 figure cache cleared"))

(defun t3-shell-figures-reload-images ()
  "Read the images shown in this buffer again."
  (dolist (key (copy-sequence t3-shell-figures--order))
    (unless (memq (car-safe key) '(pele omp))
      (remhash key t3-shell-figures--cache)
      (setq t3-shell-figures--order (delete key t3-shell-figures--order))))
  (save-restriction
    (widen)
    (t3-shell-figures-apply (point-min) (point-max))))

;;;; Applying figures to buffer text

(defun t3-shell-figures--graphic-p ()
  "Non-nil when a frame showing this buffer can show images.
With no such frame, ask the selected frame."
  (let ((frames (delete-dups (mapcar #'window-frame (get-buffer-window-list nil nil t)))))
    (if frames (seq-some #'display-images-p frames) (display-images-p))))

(defun t3-shell-figures--text (figure)
  "The fallback text FIGURE's run must hold to be drawn."
  (if (eq (car figure) 'mermaid) (nth 1 figure) (nth 2 figure)))

(defun t3-shell-figures--identity (figure)
  (cons (car figure) (nth 1 figure)))

(defun t3-shell-figures--underline (start end show)
  "Let the faces between START and END underline the text when SHOW is non-nil.
Emacs draws a link's underline across an image that covers it.
Font Lock can drop `face', which leaves `font-lock-face' to show."
  (dolist (property '(face font-lock-face))
    (let ((pos start))
      (while (< pos end)
        (let* ((next (next-single-property-change pos property nil end))
               (face (get-text-property pos property))
               (faces (remove '(:underline nil) (if (and (listp face) (not (keywordp (car face)))) face (list face)))))
          (when face
            (put-text-property pos next property (if show faces (cons '(:underline nil) faces))))
          (setq pos next))))))

(defun t3-shell-figures-apply (start end &optional waiting-only)
  "Draw the figures marked between START and END from the figure cache.
Runs whose fallback text is split (for example by a quote prefix) stay text.
With WAITING-ONLY, visit only runs left waiting for a job: a settled job
must not refetch figures that were drawn and later evicted."
  (when (and (or t3-shell-figures-inline-images t3-shell-figures-mermaid)
             (text-property-not-all start end 't3-shell-figure nil))
    (condition-case err
        (let ((inhibit-read-only t)
              (gui (t3-shell-figures--graphic-p))
              (pos start))
          (with-silent-modifications
            (while (< pos end)
              (let ((waiting (and waiting-only (get-text-property pos 't3-shell-figure-waiting)))
                    (next (next-single-property-change pos 't3-shell-figure nil end))
                    (figure (get-text-property pos 't3-shell-figure)))
                (when (and (consp figure)
                           (or (not waiting-only) waiting)
                           (equal (buffer-substring-no-properties pos next) (t3-shell-figures--text figure)))
                  ;; Resume the text stage even if its result evicted the
                  ;; native failure that caused the fallback.
                  (let* ((row (get-text-property pos 't3-shell-row))
                         (t3-shell-figures--source-thread (alist-get 'sourceThreadId row))
                         (t3-shell-figures--item (alist-get 'id (alist-get 'item row)))
                         (display (unless (and t3-shell-figures--sources-shown
                                               (gethash (t3-shell-figures--identity figure)
                                                        t3-shell-figures--sources-shown))
                                    (t3-shell-figures--display figure (and gui (not (eq waiting 'pending-text))))))
                         (pending (memq display '(pending pending-text))))
                    (if pending
                        (put-text-property pos next 't3-shell-figure-waiting display)
                      (remove-text-properties pos next '(t3-shell-figure-waiting nil)))
                    (if (and display (not pending))
                        (progn (put-text-property pos next 'display display)
                               (t3-shell-figures--underline pos next nil)
                               (t3-shell-figures--track-width))
                      (remove-text-properties pos next '(display nil))
                      (t3-shell-figures--underline pos next t))
                    (when (and (eq (car figure) 'mermaid) (not (get-text-property pos 'keymap)))
                      (put-text-property pos next 'keymap t3-shell-figures-map))))
                (setq pos next)))))
      (error (message "T3 figures: %s" (error-message-string err))))))

(defvar-local t3-shell-figures--width nil
  "Image width and diagram columns the buffer's figures were drawn for.")

(defun t3-shell-figures--sizes ()
  (cons (t3-shell-figures--max-width) (t3-shell-figures--columns)))

(defun t3-shell-figures--track-width ()
  "Redraw this buffer's figures when its window width changes."
  (unless t3-shell-figures--width
    (setq t3-shell-figures--width (t3-shell-figures--sizes))
    (add-hook 'window-size-change-functions #'t3-shell-figures--resize nil t)))

(defun t3-shell-figures--resize (window)
  "Redraw the figures of WINDOW's buffer for its new width."
  (with-current-buffer (window-buffer window)
    (let ((sizes (t3-shell-figures--sizes)))
      (unless (equal sizes t3-shell-figures--width)
        (setq t3-shell-figures--width sizes)
        (save-restriction
          (widen)
          (t3-shell-figures-apply (point-min) (point-max)))))))

(defun t3-shell-figures--display (figure gui)
  "Return FIGURE's display property or nil to show its source.
Pending jobs return `pending' or `pending-text' for a text diagram.
GUI is non-nil when images can show."
  (pcase (car figure)
    ('mermaid (and t3-shell-figures-mermaid (t3-shell-figures--mermaid-display (nth 1 figure) gui)))
    ((or 'image 'attachment)
     (and gui t3-shell-figures-inline-images (t3-shell-figures--image-display figure)))))

(defun t3-shell-figures-toggle (&optional pos)
  "Toggle the figure at POS (default point) between drawing and text."
  (interactive nil t3-shell-mode t3-shell-viewport-view-mode)
  (let* ((pos (or pos (point)))
         (figure (or (get-text-property pos 't3-shell-figure)
                     (and (> pos (point-min)) (get-text-property (1- pos) 't3-shell-figure)))))
    (unless (consp figure) (user-error "No image or diagram here"))
    (unless t3-shell-figures--sources-shown
      (setq t3-shell-figures--sources-shown (make-hash-table :test #'equal)))
    (let ((id (t3-shell-figures--identity figure)))
      (if (gethash id t3-shell-figures--sources-shown)
          (remhash id t3-shell-figures--sources-shown)
        (puthash id t t3-shell-figures--sources-shown))
      (save-restriction
        (widen)
        (t3-shell-figures-apply (point-min) (point-max)))
      (message (if (gethash id t3-shell-figures--sources-shown) "Showing the source" "Showing the figure")))))

;;;; Images

(defun t3-shell-figures-image-attachment-p (attachment)
  "Non-nil when sent ATTACHMENT (an alist) is an image."
  (let ((mime (alist-get 'mimeType attachment)) (name (alist-get 'name attachment)))
    (or (equal (alist-get 'type attachment) "image")
        (and (stringp mime) (string-prefix-p "image/" mime))
        (and (stringp name) (string-match-p "\\.\\(?:png\\|jpe?g\\|gif\\|webp\\|bmp\\|tiff?\\)\\'" (downcase name))))))

(defun t3-shell-figures--image-source (figure)
  "(KEY . FETCHER) for image FIGURE, or nil."
  (let ((dest (nth 1 figure)))
    (pcase (car figure)
      ('attachment (and t3-shell-figures-attachment-source-function
                        (funcall t3-shell-figures-attachment-source-function dest)))
      ('image
       (if (string-match-p "\\`https?://" dest)
           (and t3-shell-figures-web-images
                (cons (list 'web dest) (lambda (callback) (funcall callback (list :web dest)))))
         (and t3-shell-figures-image-source-function
              (funcall t3-shell-figures-image-source-function dest)))))))

(defconst t3-shell-figures--retry-after 60
  "Seconds before a failed image fetch may be tried again.")

(defun t3-shell-figures--image-display (figure)
  (when-let* ((source (t3-shell-figures--image-source figure)))
    ;; Each message has its own copy: an agent often writes a new image to the
    ;; path that an earlier message shows.
    (let* ((key (if t3-shell-figures--item (append (car source) (list t3-shell-figures--item)) (car source)))
           (entry (gethash key t3-shell-figures--cache)))
      ;; A fetch can fail for a passing reason (a timeout, a reconnect): retry
      ;; after a while, when the figure is shown again.
      (when (and (eq (car entry) 'failed)
                 (> (- (float-time) (nth 1 entry)) t3-shell-figures--retry-after))
        (setq entry nil))
      (pcase (car entry)
        ('ready (t3-shell-figures--image-spec entry))
        ('failed nil)
        ('pending (t3-shell-figures--wait key) 'pending)
        (_ (t3-shell-figures--start key (lambda (done) (t3-shell-figures--fetch (cdr source) done)))
           'pending)))))

(defun t3-shell-figures--max-width ()
  (or t3-shell-figures-image-max-width
      (let ((window (get-buffer-window nil t)))
        (and window (max 64 (- (window-body-width window t) (* 2 (frame-char-width (window-frame window)))))))
      (* 80 (frame-char-width))))

(defun t3-shell-figures--image-spec (entry)
  "ENTRY's image scaled for this buffer, made once per size."
  (pcase-let* ((`(,data . ,type) (nth 1 entry))
               (size (cons (t3-shell-figures--max-width) t3-shell-figures-image-max-height)))
    (or (cdr (assoc size (nth 2 entry)))
        (let ((spec (create-image data type t :max-width (car size) :max-height (cdr size) :ascent 'center)))
          (setf (nth 2 entry) (cons (cons size spec) (nth 2 entry)))
          spec))))

(defun t3-shell-figures--image-data (data web)
  "(DATA . TYPE) when DATA is an image Emacs can show, else nil.
WEB data may not be SVG."
  (when-let* (((stringp data))
              ((<= 1 (length data) t3-shell-figures-max-bytes))
              (type (image-type-from-data data))
              ((not (and web (eq type 'svg))))
              ((image-type-available-p type)))
    (cons data type)))

(defun t3-shell-figures--fetch (fetcher done)
  "Call FETCHER for a location, read it and call DONE with (DATA . TYPE) or nil."
  (funcall fetcher
           (lambda (location)
             (pcase location
               (`(:file ,file) (funcall done (t3-shell-figures--image-data (t3-shell-figures--read-file file) nil)))
               (`(:url ,url)
                (t3-shell-figures--download url nil (lambda (data) (funcall done (t3-shell-figures--image-data data nil)))))
               (`(:web ,url)
                (t3-shell-figures--download url t (lambda (data) (funcall done (t3-shell-figures--image-data data t)))))
               (_ (funcall done nil))))))

(defun t3-shell-figures--read-file (file)
  "FILE's bytes when it is a small local regular file, else nil."
  (let ((attrs (and (stringp file) (not (file-remote-p file)) (file-attributes file))))
    (when (and attrs (string-prefix-p "-" (file-attribute-modes attrs))
               (<= (file-attribute-size attrs) t3-shell-figures-max-bytes))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally file nil 0 t3-shell-figures-max-bytes)
        (buffer-string)))))

(defun t3-shell-figures--download (url web done)
  "Download URL with curl and call DONE with its bytes or nil.
WEB allows a few http(s) redirects; T3 asset URLs allow none."
  (let ((program (t3-shell-figures--program t3-shell-figures-curl-program)))
    (if (not program)
        (funcall done nil)
      (let* ((buffer (generate-new-buffer " *t3-shell-figure*" t))
             (stderr (make-pipe-process :name "t3-shell-figure-stderr" :noquery t :filter #'ignore))
             (max t3-shell-figures-max-bytes)
             finished timer process
             (finish (lambda (data)
                       (unless finished
                         (setq finished t)
                         (when (timerp timer) (cancel-timer timer))
                         (when (process-live-p process) (delete-process process))
                         (delete-process stderr)
                         (kill-buffer buffer)
                         (funcall done data)))))
        (with-current-buffer buffer (set-buffer-multibyte nil))
        (condition-case nil
            (setq process
                  (make-process
                   :name "t3-shell-figure" :buffer buffer :stderr stderr :noquery t
                   :coding 'binary :connection-type 'pipe
                   :command `(,program "--globoff" "--silent" "--fail" "--proto" "=http,https"
                                       "--max-time" ,(number-to-string t3-shell-figures-fetch-timeout)
                                       "--max-filesize" ,(number-to-string max)
                                       ,@(if web '("--location" "--max-redirs" "3" "--proto-redir" "=http,https")
                                           '("--max-redirs" "0"))
                                       "--" ,url)
                   :filter (lambda (proc string)
                             (when (buffer-live-p buffer)
                               (with-current-buffer buffer
                                 (goto-char (point-max))
                                 (insert string)
                                 (when (> (buffer-size) max) (delete-process proc)))))
                   :sentinel (lambda (proc _event)
                               (unless (process-live-p proc)
                                 (funcall finish
                                          (and (eq (process-status proc) 'exit)
                                               (zerop (process-exit-status proc))
                                               (buffer-live-p buffer)
                                               (with-current-buffer buffer (buffer-string))))))))
          (error (funcall finish nil)))
        (unless finished
          (setq timer (run-at-time (+ 2 t3-shell-figures-fetch-timeout) nil (lambda () (funcall finish nil)))))))))

;;;; Mermaid

(defun t3-shell-figures--mermaid-display (source gui)
  "Display for Mermaid SOURCE: SVG when GUI, else text art, else nil.
Return `pending' for a native job or `pending-text' for a text job."
  (or (and gui (t3-shell-figures--pele-stage source))
      (t3-shell-figures--omp-stage source)))

(defun t3-shell-figures--stage (key starter)
  "The settled value of KEY, `pending', or nil when it failed.
Start it with STARTER when KEY is new."
  (let ((entry (gethash key t3-shell-figures--cache)))
    (pcase (car entry)
      ('ready entry)
      ('failed nil)
      ('pending (t3-shell-figures--wait key) 'pending)
      (_ (t3-shell-figures--start key starter) 'pending))))

(defun t3-shell-figures--pele-stage (source)
  (when (t3-shell-figures--pele-available-p)
    (let* ((options (t3-shell-figures--pele-options))
           (entry (t3-shell-figures--stage
                   (list 'pele options source)
                   (lambda (done) (t3-shell-figures--pele-render source options done)))))
      (if (consp entry) (t3-shell-figures--svg-spec entry) entry))))

(defun t3-shell-figures--svg-spec (entry)
  (let ((width (t3-shell-figures--max-width)))
    (or (cdr (assoc width (nth 2 entry)))
        (let ((spec (create-image (encode-coding-string (nth 1 entry) 'utf-8) 'svg t
                                  :max-width width :ascent 'center)))
          (setf (nth 2 entry) (cons (cons width spec) (nth 2 entry)))
          spec))))

(defun t3-shell-figures--columns ()
  (or t3-shell-figures-mermaid-columns
      (let ((window (get-buffer-window nil t)))
        ;; Steps of 10 columns, so resizing does not redraw on every column.
        (and window (min 160 (max 30 (* 10 (/ (- (window-body-width window) 2) 10))))))
      80))

(defun t3-shell-figures--omp-stage (source)
  (when (t3-shell-figures--program t3-shell-figures-mermaid-program)
    (let* ((columns (t3-shell-figures--columns))
           (entry (t3-shell-figures--stage
                   (list 'omp columns source)
                   (lambda (done) (t3-shell-figures--omp-render source columns done)))))
      (if (eq entry 'pending) 'pending-text (nth 1 entry)))))

;;;;; Text diagrams

(defconst t3-shell-figures--omp-limit 4 "Text diagram programs run at once.")
(defvar t3-shell-figures--omp-running 0)
(defvar t3-shell-figures--omp-queue nil "Waiting (SOURCE COLUMNS DONE) jobs.")

(defun t3-shell-figures--omp-render (source columns done)
  "Draw SOURCE as text art COLUMNS wide; call DONE with a string or nil."
  (setq t3-shell-figures--omp-queue
        (nconc t3-shell-figures--omp-queue (list (list source columns done))))
  (t3-shell-figures--omp-dispatch))

(defun t3-shell-figures--omp-dispatch ()
  (while (and t3-shell-figures--omp-queue
              (< t3-shell-figures--omp-running t3-shell-figures--omp-limit))
    (cl-incf t3-shell-figures--omp-running)
    (apply #'t3-shell-figures--omp-run (pop t3-shell-figures--omp-queue))))

(defun t3-shell-figures--omp-run (source columns done)
  (let* ((program (t3-shell-figures--program t3-shell-figures-mermaid-program))
         (buffer (generate-new-buffer " *t3-shell-mermaid*" t))
         (stderr (make-pipe-process :name "t3-shell-mermaid-stderr" :noquery t :filter #'ignore))
         finished timer process
         (finish (lambda (text)
                   (unless finished
                     (setq finished t)
                     (cl-decf t3-shell-figures--omp-running)
                     (when (timerp timer) (cancel-timer timer))
                     (when (process-live-p process) (delete-process process))
                     (delete-process stderr)
                     (kill-buffer buffer)
                     (funcall done text)
                     (t3-shell-figures--omp-dispatch)))))
    (condition-case nil
        (progn
          (unless program (error "No program"))
          (setq process
                (make-process
                 :name "t3-shell-mermaid" :buffer buffer :stderr stderr :noquery t
                 :coding 'utf-8 :connection-type 'pipe
                 :command (list program "figure" "mermaid" "-w" (number-to-string columns))
                 :sentinel (lambda (proc _event)
                             (unless (process-live-p proc)
                               (funcall finish
                                        (and (eq (process-status proc) 'exit)
                                             (zerop (process-exit-status proc))
                                             (buffer-live-p buffer)
                                             (t3-shell-figures--diagram-text
                                              (with-current-buffer buffer (buffer-string)))))))))
          (process-send-string process source)
          (process-send-eof process))
      (error (funcall finish nil)))
    (unless finished
      (setq timer (run-at-time t3-shell-figures-mermaid-timeout nil (lambda () (funcall finish nil)))))))

(defun t3-shell-figures--diagram-text (output)
  "Program OUTPUT as a display string, or nil when it is blank."
  (require 'ansi-color)
  (let ((text (string-trim-right (ansi-color-apply output))))
    (unless (string-blank-p text)
      (add-face-text-property 0 (length text) 't3-shell-figures-diagram t text)
      text)))

;;;;; pele-native

(defvar t3-shell-figures--pele-channel nil)
(defvar t3-shell-figures--pele-next-id 0)
(defvar t3-shell-figures--pele-pending (make-hash-table :test #'eql)
  "Request id -> (STATE . CALLBACK); STATE is waiting or native.")
(defvar t3-shell-figures--pele-queue nil "Waiting (ID SOURCE OPTIONS TIMEOUT) jobs.")
(defvar t3-shell-figures--pele-in-flight 0)
(defvar t3-shell-figures--pele-timer nil)
(defconst t3-shell-figures--pele-limit 8 "Jobs submitted to `pele-native' at once.")

(defun t3-shell-figures--pele-available-p ()
  "Non-nil when `pele-native' loads and SVG images can show."
  (when (eq t3-shell-figures--pele-state 'untested)
    (setq t3-shell-figures--pele-state
          (and module-file-suffix (image-type-available-p 'svg)
               (require 'pele-native nil t) t)))
  t3-shell-figures--pele-state)

(defconst t3-shell-figures--pele-light
  '(("--pele-bg" . "#fffcf0") ("--pele-fg" . "#100f0f") ("--pele-muted" . "#6f6e69")
    ("--pele-line" . "#100f0f") ("--pele-surface" . "#f2f0e5") ("--pele-surface-alt" . "#e6e4d9")
    ("--pele-border" . "#cecdc3") ("--pele-accent" . "#205ea6") ("--pele-critical" . "#af3029")
    ("--pele-radius" . "6px")
    ("--pele-series-1" . "#af3029") ("--pele-series-2" . "#bc5215") ("--pele-series-3" . "#ad8301")
    ("--pele-series-4" . "#66800b") ("--pele-series-5" . "#24837b") ("--pele-series-6" . "#205ea6")
    ("--pele-series-7" . "#5e409d") ("--pele-series-8" . "#a02f6f"))
  "Light palette for Mermaid diagrams.")

(defconst t3-shell-figures--pele-dark
  '(("--pele-bg" . "#100f0f") ("--pele-fg" . "#cecdc3") ("--pele-muted" . "#878580")
    ("--pele-line" . "#cecdc3") ("--pele-surface" . "#1c1b1a") ("--pele-surface-alt" . "#282726")
    ("--pele-border" . "#403e3c") ("--pele-accent" . "#4385be") ("--pele-critical" . "#d14d41")
    ("--pele-radius" . "6px")
    ("--pele-series-1" . "#d14d41") ("--pele-series-2" . "#da702c") ("--pele-series-3" . "#d0a215")
    ("--pele-series-4" . "#879a39") ("--pele-series-5" . "#3aa99f") ("--pele-series-6" . "#4385be")
    ("--pele-series-7" . "#8b7ec8") ("--pele-series-8" . "#ce5d97"))
  "Dark palette for Mermaid diagrams.")

(defun t3-shell-figures--hex-rgb (color)
  "(R G B) floats in [0, 1] for #RRGGBB COLOR, or nil."
  (when (and (stringp color)
             (string-match "\\`#\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\'" color))
    (mapcar (lambda (n) (/ (string-to-number (match-string n color) 16) 255.0)) '(1 2 3))))

(defun t3-shell-figures--face-color (face attribute fallback)
  "FACE's ATTRIBUTE color as #rrggbb, or FALLBACK."
  (let ((color (face-attribute face attribute nil t)))
    (cond ((not (stringp color)) fallback)
          ((t3-shell-figures--hex-rgb color) (downcase color))
          ((string-prefix-p "unspecified" color) fallback)
          (t (require 'color)
             (if-let* ((rgb (ignore-errors (color-name-to-rgb color))))
                 (apply #'color-rgb-to-hex (append rgb '(2)))
               fallback)))))

(defun t3-shell-figures--face-family (face fallback)
  (let ((family (face-attribute face :family nil t)))
    (if (and (stringp family) (not (string-prefix-p "unspecified" family))
             (not (equal family "default")))
        (concat family ", " fallback)
      fallback)))

(defun t3-shell-figures--pele-options ()
  "`pele-native' options as JSON, with colors from the current theme."
  (let* ((dark-mode (eq (frame-parameter nil 'background-mode) 'dark))
         (background (t3-shell-figures--face-color 'default :background (if dark-mode "#100f0f" "#ffffff")))
         (foreground (t3-shell-figures--face-color 'default :foreground (if dark-mode "#cecdc3" "#100f0f")))
         (rgb (t3-shell-figures--hex-rgb background))
         (dark (if rgb (< (apply #'+ rgb) 1.5) dark-mode))
         (theme (make-hash-table :test #'equal)))
    (dolist (entry (if dark t3-shell-figures--pele-dark t3-shell-figures--pele-light))
      (puthash (car entry) (cdr entry) theme))
    (puthash "--pele-bg" background theme)
    (puthash "--pele-fg" foreground theme)
    (puthash "--pele-line" foreground theme)
    (json-serialize
     `((fontSize . ,t3-shell-figures-pele-font-size)
       (fontFamily . ,(or t3-shell-figures-pele-font-family
                          (t3-shell-figures--face-family 'variable-pitch "sans-serif")))
       (fontFamilyMono . ,(or t3-shell-figures-pele-font-family-mono
                              (t3-shell-figures--face-family 'default "monospace")))
       (measureText . t)
       (transparentBackground . t)
       (theme . ,theme))
     :false-object :false)))

(defun t3-shell-figures--pele-render (source options done)
  "Render SOURCE with OPTIONS in `pele-native'; call DONE with SVG or nil."
  (unless (process-live-p t3-shell-figures--pele-channel)
    (setq t3-shell-figures--pele-channel
          (make-pipe-process :name "t3-shell-pele" :noquery t :coding 'no-conversion
                             :filter (lambda (_proc _text) (t3-shell-figures--pele-drain))))
    (pele--native-channel t3-shell-figures--pele-channel)
    (add-hook 'kill-emacs-hook #'t3-shell-figures--pele-shutdown))
  (let ((id (cl-incf t3-shell-figures--pele-next-id)))
    (puthash id (cons 'waiting done) t3-shell-figures--pele-pending)
    (setq t3-shell-figures--pele-queue
          (nconc t3-shell-figures--pele-queue (list (list id source options t3-shell-figures-pele-timeout))))
    (t3-shell-figures--pele-dispatch)
    ;; The channel wakes us; the timer covers a missed notification.
    (unless (timerp t3-shell-figures--pele-timer)
      (setq t3-shell-figures--pele-timer (run-at-time 0.05 0.05 #'t3-shell-figures--pele-drain)))))

(defun t3-shell-figures--pele-deliver (id svg)
  (when-let* ((entry (gethash id t3-shell-figures--pele-pending)))
    (remhash id t3-shell-figures--pele-pending)
    (when (eq (car entry) 'native) (cl-decf t3-shell-figures--pele-in-flight))
    (condition-case nil (funcall (cdr entry) svg) (error nil))))

(defun t3-shell-figures--pele-dispatch ()
  (while (and t3-shell-figures--pele-queue
              (< t3-shell-figures--pele-in-flight t3-shell-figures--pele-limit))
    (let* ((job (pop t3-shell-figures--pele-queue))
           (entry (gethash (car job) t3-shell-figures--pele-pending)))
      (when entry
        (condition-case nil
            (progn (apply #'pele--native-submit job)
                   (setcar entry 'native)
                   (cl-incf t3-shell-figures--pele-in-flight))
          (error (t3-shell-figures--pele-deliver (car job) nil)))))))

(defun t3-shell-figures--pele-drain ()
  "Collect finished `pele-native' renders."
  (let ((remaining 32) result)
    (while (and (> remaining 0) (setq result (ignore-errors (pele--native-poll))))
      (cl-decf remaining)
      (let ((parsed (ignore-errors
                      (json-parse-string (cadr result) :object-type 'plist :false-object nil :null-object nil))))
        (t3-shell-figures--pele-deliver
         (car result)
         (let ((svg (and (plist-get parsed :ok) (plist-get parsed :svg))))
           (and (t3-shell-figures--string-p svg) svg))))))
  (t3-shell-figures--pele-dispatch)
  (when (and (zerop (hash-table-count t3-shell-figures--pele-pending))
             (timerp t3-shell-figures--pele-timer))
    (cancel-timer t3-shell-figures--pele-timer)
    (setq t3-shell-figures--pele-timer nil)))

(defun t3-shell-figures--pele-shutdown ()
  "Stop `pele-native' work and its channel."
  (when (timerp t3-shell-figures--pele-timer) (cancel-timer t3-shell-figures--pele-timer))
  (setq t3-shell-figures--pele-timer nil
        t3-shell-figures--pele-queue nil
        t3-shell-figures--pele-in-flight 0)
  (clrhash t3-shell-figures--pele-pending)
  (when (fboundp 'pele--native-shutdown) (ignore-errors (pele--native-shutdown)))
  (when (process-live-p t3-shell-figures--pele-channel) (delete-process t3-shell-figures--pele-channel))
  (setq t3-shell-figures--pele-channel nil))

(provide 't3-shell-figures)
;;; t3-shell-figures.el ends here
