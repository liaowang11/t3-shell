;;; t3-shell-figures-unit.el --- Inline images and Mermaid diagrams -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-figures-unit.el -f ert-run-tests-batch-and-exit
;; Renderers, fetchers and image support are stubs: no network, omp, pele-native
;; or image-capable Emacs build is needed.
(require 'ert)
(require 't3-shell)
(require 't3-shell-figures)
(require 'image)                        ; loaded now, so stubs of it survive
(defvar image-types)                    ; not defined in a build without images

(defconst t3-shell-figures-unit--png
  (base64-decode-string
   "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")
  "A 1x1 PNG.")

(defconst t3-shell-figures-unit--svg
  "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"><rect width=\"10\" height=\"10\"/></svg>")

(defconst t3-shell-figures-unit--doc "Before\n\n```mermaid\ngraph TD\n  A-->B\n```\n\nAfter\n")
(defconst t3-shell-figures-unit--source "graph TD\n  A-->B")

(defmacro t3-shell-figures-unit--with (options &rest body)
  "Run BODY in a fresh transcript buffer with stubbed renderers.
OPTIONS is a plist: :gui, :pele (available), :omp (program found).
BODY sees `pele-calls' and `omp-calls', lists of (SOURCE DONE), newest first."
  (declare (indent 1))
  `(let ((t3-shell-figures--cache (make-hash-table :test #'equal))
         (t3-shell-figures--waiters (make-hash-table :test #'equal))
         (t3-shell-figures--programs (make-hash-table :test #'equal))
         (t3-shell-figures--order nil)
         (t3-shell-figures--dirty nil)
         (t3-shell-figures--fresh nil)
         (t3-shell-figures--refresh-timer nil)
         (t3-shell-figures-image-source-function nil)
         (t3-shell-figures-attachment-source-function nil)
         (t3-shell-figures-web-images nil)
         (image-types (append '(png svg) (bound-and-true-p image-types)))
         (pele-calls nil) (omp-calls nil))
     (ignore pele-calls omp-calls)
     (cl-letf (((symbol-function 't3-shell-figures--defer) #'funcall)
               ((symbol-function 'image-type-available-p) (lambda (_type) t))
               ((symbol-function 'run-at-time) (lambda (&rest _) 'timer))
               ((symbol-function 't3-shell-figures--graphic-p) (lambda () ,(plist-get options :gui)))
               ((symbol-function 't3-shell-figures--pele-available-p) (lambda () ,(plist-get options :pele)))
               ((symbol-function 't3-shell-figures--pele-options) (lambda () "{}"))
               ((symbol-function 't3-shell-figures--pele-render)
                (lambda (source _options done) (push (list source done) pele-calls)))
               ((symbol-function 't3-shell-figures--program)
                (lambda (name) (and ,(plist-get options :omp) (equal name t3-shell-figures-mermaid-program) "/bin/omp")))
               ((symbol-function 't3-shell-figures--omp-render)
                (lambda (source _columns done) (push (list source done) omp-calls))))
       (with-temp-buffer
         (setq-local t3-shell-ui--end (point-min-marker))
         (set-marker-insertion-type t3-shell-ui--end t)
         ,@body))))

(defun t3-shell-figures-unit--show (&rest texts)
  "Show Markdown TEXTS as transcript blocks a, b, ..."
  (t3-shell-ui-update
   (cl-loop for text in texts for i from 0
            collect (cons (string (+ ?a i)) (t3-shell-markdown-render text)))))

(defun t3-shell-figures-unit--settle ()
  "Run the pending refresh, as its timer would."
  (setq t3-shell-figures--refresh-timer nil)
  (t3-shell-figures--refresh))

(defun t3-shell-figures-unit--at (text)
  "Buffer position of TEXT."
  (save-excursion (goto-char (point-min)) (and (search-forward text nil t) (match-beginning 0))))

(defun t3-shell-figures-unit--display (text)
  (get-text-property (t3-shell-figures-unit--at text) 'display))

(ert-deftest t3-shell-figures-mermaid-chain-pele-then-omp-then-source ()
  (t3-shell-figures-unit--with (:gui t :pele t :omp t)
    (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
    ;; Pending: the source shows and only pele was asked.
    (should (= 1 (length pele-calls)))
    (should (equal t3-shell-figures-unit--source (car (car pele-calls))))
    (should-not omp-calls)
    (should-not (t3-shell-figures-unit--display "graph TD"))
    ;; Pele fails: the refresh falls back to omp, still showing the source.
    (funcall (cadr (car pele-calls)) nil)
    (t3-shell-figures-unit--settle)
    (should (= 1 (length omp-calls)))
    (should-not (t3-shell-figures-unit--display "graph TD"))
    ;; Omp fails too: the source stays, with nothing drawn and no retries.
    (funcall (cadr (car omp-calls)) nil)
    (t3-shell-figures-unit--settle)
    (should-not (t3-shell-figures-unit--display "graph TD"))
    (t3-shell-figures-apply (point-min) (point-max))
    (should (= 1 (length pele-calls)))
    (should (= 1 (length omp-calls)))
    (should (string-search t3-shell-figures-unit--source (buffer-string)))))

(ert-deftest t3-shell-figures-text-fallback-survives-native-eviction ()
  (dolist (result '("ART" nil))
    (t3-shell-figures-unit--with (:gui t :pele t :omp t)
      (let ((t3-shell-figures-cache-size 1))
        (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
        (funcall (cadar pele-calls) nil)
        (t3-shell-figures-unit--settle)
        (funcall (cadar omp-calls) result)
        (t3-shell-figures-unit--settle)
        (should (equal result (t3-shell-figures-unit--display "graph TD")))
        (should-not (get-text-property (t3-shell-figures-unit--at "graph TD") 't3-shell-figure-waiting))
        (should (= 1 (length pele-calls)))
        (should (= 1 (hash-table-count t3-shell-figures--cache)))))))

(ert-deftest t3-shell-figures-mermaid-svg-swaps-in-and-survives-rerenders ()
  (t3-shell-figures-unit--with (:gui t :pele t :omp t)
    (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
    (funcall (cadr (car pele-calls)) t3-shell-figures-unit--svg)
    ;; Nothing changes until the one refresh runs.
    (should-not (t3-shell-figures-unit--display "graph TD"))
    (t3-shell-figures-unit--settle)
    (let ((display (t3-shell-figures-unit--display "graph TD")))
      (should (eq 'image (car-safe display)))
      (should (eq 'svg (plist-get (cdr display) :type))))
    ;; The source is still the buffer text, so a tty shows it.
    (should (string-search t3-shell-figures-unit--source (buffer-string)))
    (should-not omp-calls)
    ;; The same blocks again: no rewrite, the figure stays.
    (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
    (should (eq 'image (car-safe (t3-shell-figures-unit--display "graph TD"))))
    ;; A change ahead of it rewrites the block: drawn again from the cache.
    (t3-shell-figures-unit--show "New first block\n" t3-shell-figures-unit--doc)
    (should (eq 'image (car-safe (t3-shell-figures-unit--display "graph TD"))))
    (should (= 1 (length pele-calls)))))

(ert-deftest t3-shell-figures-mermaid-unavailable-pele-uses-omp-text ()
  (t3-shell-figures-unit--with (:gui t :pele nil :omp t)
    (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
    (should-not pele-calls)
    (should (= 1 (length omp-calls)))
    (funcall (cadr (car omp-calls)) "┌───┐\n│ A │\n└───┘")
    (t3-shell-figures-unit--settle)
    (should (equal "┌───┐\n│ A │\n└───┘"
                   (substring-no-properties (t3-shell-figures-unit--display "graph TD"))))))

(ert-deftest t3-shell-figures-tty-prefers-text-and-keeps-source ()
  (t3-shell-figures-unit--with (:gui nil :pele t :omp t)
    (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
    (should-not pele-calls)
    (funcall (cadr (car omp-calls)) "ART")
    (t3-shell-figures-unit--settle)
    (let ((pos (t3-shell-figures-unit--at "graph TD")))
      (should (equal "ART" (substring-no-properties (get-text-property pos 'display))))
      ;; The display covers exactly the source, which stays the buffer text.
      (should (equal t3-shell-figures-unit--source
                     (buffer-substring-no-properties
                      pos (next-single-property-change pos 'display nil (point-max))))))))

(ert-deftest t3-shell-figures-missing-program-is-not-retried ()
  (let ((finds 0))
    (t3-shell-figures-unit--with (:gui nil)
      ;; The real lookup's caching, counting each search of the path.
      (fset 't3-shell-figures--program
            (lambda (name)
              (let ((found (or (gethash name t3-shell-figures--programs)
                               (progn (cl-incf finds)
                                      (puthash name 'missing t3-shell-figures--programs)))))
                (and (stringp found) found))))
      (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
      (t3-shell-figures-unit--show "x\n" t3-shell-figures-unit--doc)
      (t3-shell-figures-apply (point-min) (point-max))
      (should (= 1 finds))
      (should-not omp-calls)
      (should-not (t3-shell-figures-unit--display "graph TD")))))

(ert-deftest t3-shell-figures-real-program-lookup-caches-misses ()
  (let ((t3-shell-figures--programs (make-hash-table :test #'equal)) (calls 0))
    (cl-letf (((symbol-function 'executable-find) (lambda (_) (cl-incf calls) nil)))
      (should-not (t3-shell-figures--program "no-such-figure-program"))
      (should-not (t3-shell-figures--program "no-such-figure-program"))
      (should (= 1 calls)))))

(ert-deftest t3-shell-figures-copy-block-copies-mermaid-source ()
  (t3-shell-figures-unit--with (:gui nil :omp t)
    (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
    (funcall (cadr (car omp-calls)) "ART")
    (t3-shell-figures-unit--settle)
    (goto-char (t3-shell-figures-unit--at "graph TD"))
    (should (get-text-property (point) 'display))
    (let ((kill-ring nil))
      (t3-shell-copy-block)
      (should (equal t3-shell-figures-unit--source (car kill-ring))))))

(ert-deftest t3-shell-figures-toggle-shows-source ()
  (t3-shell-figures-unit--with (:gui nil :omp t)
    (t3-shell-figures-unit--show t3-shell-figures-unit--doc)
    (funcall (cadr (car omp-calls)) "ART")
    (t3-shell-figures-unit--settle)
    (goto-char (t3-shell-figures-unit--at "graph TD"))
    (should (eq t3-shell-figures-map (get-text-property (point) 'keymap)))
    (t3-shell-figures-toggle)
    (should-not (get-text-property (point) 'display))
    ;; The same diagram stays drawn in another transcript.
    (with-temp-buffer
      (insert (t3-shell-markdown-render t3-shell-figures-unit--doc))
      (t3-shell-figures-apply (point-min) (point-max))
      (should (equal "ART" (t3-shell-figures-unit--display "graph TD"))))
    ;; A rewrite keeps the choice.
    (t3-shell-figures-unit--show "x\n" t3-shell-figures-unit--doc)
    (should-not (t3-shell-figures-unit--display "graph TD"))
    (goto-char (t3-shell-figures-unit--at "graph TD"))
    (t3-shell-figures-toggle)
    (should (t3-shell-figures-unit--display "graph TD"))))

(ert-deftest t3-shell-figures-unclosed-fence-is-not-rendered ()
  (t3-shell-figures-unit--with (:gui t :pele t :omp t)
    (let ((out (t3-shell-markdown-render "```mermaid\ngraph TD\n  A-->B")))
      (should-not (text-property-not-all 0 (length out) 't3-shell-figure nil out)))
    (t3-shell-figures-unit--show "```mermaid\ngraph TD\n  A-->B")
    (should-not pele-calls)
    (should-not omp-calls)))

(ert-deftest t3-shell-figures-quoted-diagram-is-not-drawn-per-line ()
  (t3-shell-figures-unit--with (:gui nil :omp t)
    (t3-shell-figures-unit--show "> ```mermaid\n> graph TD\n>   A-->B\n> ```\n")
    (should-not omp-calls)
    (should-not (t3-shell-figures-unit--display "graph TD"))))

(defun t3-shell-figures-unit--image-source (location &optional calls)
  "An image source function whose fetcher yields LOCATION.
CALLS, a cons, counts fetches in its car."
  (lambda (dest)
    (cons (list 'test dest)
          (lambda (callback)
            (when calls (cl-incf (car calls)))
            (funcall callback location)))))

(ert-deftest t3-shell-figures-image-failure-leaves-label-link ()
  (t3-shell-figures-unit--with (:gui t)
    (let ((calls (list 0)))
      (setq t3-shell-figures-image-source-function (t3-shell-figures-unit--image-source nil calls))
      (t3-shell-figures-unit--show "See ![shot](img/a.png) here.\n")
      (t3-shell-figures-unit--settle)
      (let ((pos (t3-shell-figures-unit--at "🖼 shot")))
        (should pos)
        (should-not (get-text-property pos 'display))
        (should (equal "img/a.png" (get-text-property pos 't3-shell-link))))
      ;; The failure is cached: a rewrite does not fetch again.
      (t3-shell-figures-unit--show "x\n" "See ![shot](img/a.png) here.\n")
      (should (= 1 (car calls))))))

(defun t3-shell-figures-unit--underline-at (pos)
  "The underline that the face at POS gives: the first one named wins."
  (let ((face (get-text-property pos 'font-lock-face)))
    (should (equal face (get-text-property pos 'face)))
    (cl-loop for f in (if (and (listp face) (not (keywordp (car face)))) face (list face))
             if (and (consp f) (plist-member f :underline)) return (plist-get f :underline)
             else if (and (symbolp f) (not (eq 'unspecified (face-attribute f :underline nil t))))
             return (face-attribute f :underline nil t))))

(ert-deftest t3-shell-figures-image-file-is-drawn-over-label ()
  (let ((file (make-temp-file "t3-figure" nil ".png")))
    (unwind-protect
        (t3-shell-figures-unit--with (:gui t)
          (let ((coding-system-for-write 'binary))
            (write-region t3-shell-figures-unit--png nil file nil 'silent))
          (setq t3-shell-figures-image-source-function
                (t3-shell-figures-unit--image-source (list :file file)))
          (t3-shell-figures-unit--show "![shot](img/a.png)\n")
          (should-not (t3-shell-figures-unit--display "🖼 shot"))
          (t3-shell-figures-unit--settle)
          (let ((display (t3-shell-figures-unit--display "🖼 shot")))
            (should (eq 'image (car-safe display)))
            (should (eq 'png (plist-get (cdr display) :type)))
            (should (plist-get (cdr display) :max-height)))
          (should (equal "img/a.png" (get-text-property (t3-shell-figures-unit--at "🖼 shot") 't3-shell-link)))
          ;; No underline across the image; the shown source is underlined again.
          (let* ((at (t3-shell-figures-unit--at "🖼 shot"))
                 (line (lambda () (t3-shell-figures-unit--underline-at at))))
            (should-not (funcall line))
            (t3-shell-figures-toggle at)
            (should-not (get-text-property at 'display))
            (should (funcall line))
            (t3-shell-figures-toggle at)
            (t3-shell-figures-apply (point-min) (point-max))
            (should-not (funcall line))
            (should (= 1 (cl-count '(:underline nil) (get-text-property at 'face) :test #'equal)))))
      (delete-file file))))

(defun t3-shell-figures-unit--messages (&rest texts)
  "Show Markdown TEXTS as the messages m0, m1, ..."
  (t3-shell-ui-update
   (cl-loop for text in texts for i from 0
            for id = (format "m%d" i)
            collect (cons id (propertize (t3-shell-markdown-render text)
                                         't3-shell-row `((item . ((id . ,id)))))))))

(ert-deftest t3-shell-figures-same-path-in-a-later-message-is-read-again ()
  "A regenerated image shows its new contents; the message that grows does not refetch."
  (t3-shell-figures-unit--with (:gui t)
    (let ((contents "old") (fetches 0))
      (setq t3-shell-figures-image-source-function
            (lambda (dest) (cons (list 'file dest) (lambda (callback) (funcall callback dest)))))
      (cl-letf (((symbol-function 't3-shell-figures--fetch)
                 (lambda (_fetcher done) (cl-incf fetches) (funcall done (cons contents 'png))))
                ((symbol-function 'create-image) (lambda (data &rest _) (list 'image :data data))))
        (cl-flet ((shown () (cl-loop with pos = (point-min)
                                     while (setq pos (text-property-not-all pos (point-max) 't3-shell-figure nil))
                                     collect (plist-get (cdr (get-text-property pos 'display)) :data)
                                     do (setq pos (next-single-property-change pos 't3-shell-figure nil (point-max))))))
          (t3-shell-figures-unit--messages "![plot](plot.png)\n")
          (t3-shell-figures-unit--settle)
          (should (equal '("old") (shown)))
          (setq contents "new")
          (t3-shell-figures-unit--messages "![plot](plot.png)\n" "Again: ![plot](plot.png)\n")
          (t3-shell-figures-unit--settle)
          (should (equal '("old" "new") (shown)))
          (t3-shell-figures-unit--messages "![plot](plot.png)\n" "Again: ![plot](plot.png)\n\nMore.\n")
          (t3-shell-figures-unit--settle)
          (should (equal '(2 "old" "new") (cons fetches (shown))))
          ;; An explicit redraw reads every image again.
          (setq contents "newest")
          (t3-shell-ui-invalidate-cache)
          (t3-shell-figures-unit--settle)
          (should (equal '(4 "newest" "newest") (cons fetches (shown)))))))))

(ert-deftest t3-shell-figures-images-need-a-graphic-frame ()
  (t3-shell-figures-unit--with (:gui nil)
    (let ((calls (list 0)))
      (setq t3-shell-figures-image-source-function (t3-shell-figures-unit--image-source nil calls))
      (t3-shell-figures-unit--show "![shot](img/a.png)\n")
      (should (= 0 (car calls)))
      (should (t3-shell-figures-unit--at "🖼 shot")))))

(ert-deftest t3-shell-figures-rejects-fifo-before-reading ()
  (skip-unless (executable-find "mkfifo"))
  (let* ((dir (make-temp-file "t3-figure" t))
         (fifo (expand-file-name "image.png" dir)))
    (unwind-protect
        (progn
          (should (zerop (call-process "mkfifo" nil nil nil fifo)))
          (cl-letf (((symbol-function 'insert-file-contents-literally)
                     (lambda (&rest _) (ert-fail "Tried to read a FIFO"))))
            (should-not (t3-shell-figures--read-file fifo))))
      (delete-directory dir t))))

(ert-deftest t3-shell-figures-download-treats-url-literally ()
  (let ((url "https://example.com/{a,b}/[1-9].png") command)
    (cl-letf (((symbol-function 't3-shell-figures--program) (lambda (_) "curl"))
              ((symbol-function 'make-process)
               (lambda (&rest args)
                 (setq command (plist-get args :command))
                 (error "Stop before network access"))))
      (dolist (web '(nil t))
        (setq command nil)
        (t3-shell-figures--download url web #'ignore)
        (should (member "--globoff" command))
        (should (equal (list "--" url) (last command 2)))))))

(ert-deftest t3-shell-figures-web-images-are-opt-in ()
  (t3-shell-figures-unit--with (:gui t)
    (let ((fetched nil))
      (cl-letf (((symbol-function 't3-shell-figures--download) (lambda (url _web done) (push url fetched) (funcall done nil))))
        (t3-shell-figures-unit--show "![w](https://example.com/a.png)\n")
        (should-not fetched)
        (should (equal "https://example.com/a.png"
                       (get-text-property (t3-shell-figures-unit--at "🖼 w") 't3-shell-link)))
        (let ((t3-shell-figures-web-images t))
          (t3-shell-figures-unit--show "x\n" "![w](https://example.com/a.png)\n")
          (should (equal '("https://example.com/a.png") fetched)))))))

(ert-deftest t3-shell-figures-web-svg-is-refused ()
  (t3-shell-figures-unit--with (:gui t)
    (should-not (t3-shell-figures--image-data t3-shell-figures-unit--svg t))
    (should (eq 'svg (cdr (t3-shell-figures--image-data t3-shell-figures-unit--svg nil))))
    (should (eq 'png (cdr (t3-shell-figures--image-data t3-shell-figures-unit--png t))))
    (let ((t3-shell-figures-max-bytes 10))
      (should-not (t3-shell-figures--image-data t3-shell-figures-unit--png nil)))))

(ert-deftest t3-shell-figures-image-attachment-chip-is-a-figure ()
  (let* ((text (t3-shell-ui--user-block
                '((type . "user_message") (text . "see")
                  (attachments . [((id . "att-1") (name . "shot.png") (type . "image") (mimeType . "image/png"))
                                  ((id . "att-2") (name . "notes.txt") (type . "file"))]))))
         (png (string-search "shot.png" text))
         (txt (string-search "notes.txt" text)))
    (should (equal '(attachment "att-1" "shot.png") (get-text-property png 't3-shell-figure text)))
    (should (equal "att-1" (get-text-property png 't3-shell-attachment text)))
    (should-not (get-text-property txt 't3-shell-figure text))))

(ert-deftest t3-shell-figures-attachment-uses-its-source ()
  (t3-shell-figures-unit--with (:gui t)
    (setq t3-shell-figures-attachment-source-function
          (lambda (id) (cons (list 'att id) (lambda (callback) (funcall callback (list :data id))))))
    (cl-letf (((symbol-function 't3-shell-figures--fetch)
               (lambda (_fetcher done) (funcall done (cons t3-shell-figures-unit--png 'png)))))
      (t3-shell-ui-update
       (list (cons "u" (t3-shell-ui--user-block
                        '((type . "user_message") (text . "see")
                          (attachments . [((id . "att-1") (name . "shot.png") (type . "image"))]))))))
      (t3-shell-figures-unit--settle)
      (should (eq 'image (car-safe (t3-shell-figures-unit--display "shot.png")))))))

(ert-deftest t3-shell-figures-eviction-does-not-refetch-drawn-figures ()
  ;; More figures than the cache holds: settling one must not refetch the others.
  (let ((file (make-temp-file "t3-figure" nil ".png")) (fetches nil))
    (unwind-protect
        (t3-shell-figures-unit--with (:gui t)
          (let ((coding-system-for-write 'binary))
            (write-region t3-shell-figures-unit--png nil file nil 'silent))
          (let ((t3-shell-figures-cache-size 2)
                (doc "![a](a.png)\n\n![b](b.png)\n\n![c](c.png)\n"))
            (setq t3-shell-figures-image-source-function
                  (lambda (dest)
                    (cons (list 'test dest)
                          (lambda (callback) (push (cons dest callback) fetches)))))
            (t3-shell-figures-unit--show doc)
            (should (= 3 (length fetches)))
            (dolist (fetch (reverse fetches))
              (funcall (cdr fetch) (list :file file))
              (t3-shell-figures-unit--settle))
            (dotimes (_ 3) (t3-shell-figures-unit--settle))
            (should (= 3 (length fetches)))
            (should (<= (hash-table-count t3-shell-figures--cache) 2))
            (dolist (label '("🖼 a" "🖼 b" "🖼 c"))
              (should (eq 'image (car-safe (t3-shell-figures-unit--display label)))))))
      (delete-file file))))

;; The real block path: a projection through `t3-shell-ui-blocks', in the shell and
;; in its viewport (where the owner reported missing images).
(ert-deftest t3-shell-figures-shell-and-viewport-pages-draw-figures ()
  (require 't3-shell-viewport)
  (t3-shell-figures-unit--with (:gui t :pele nil :omp t)
    (let* ((env (t3-shell-env--make :url "figures-unit" :id "env-1" :state 'connected))
           (session (t3-shell-make-session env "t1"))
           (keys nil)
           (reply (concat "Here:\n\n" t3-shell-figures-unit--doc "\n![shot](img/a.png)\n"))
           shell viewport)
      (setq t3-shell-figures-image-source-function
            (lambda (dest)
              (let ((session (t3-shell--figure-session)))
                (push (list (buffer-name) (and session (t3-shell-session-thread-id session))
                            t3-shell-figures--source-thread) keys))
              (cons (list 'test dest) (lambda (callback) (funcall callback (list :data dest))))))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env _method _params &optional callback _timeout)
                   (when callback (funcall callback nil nil))))
                ((symbol-function 't3-shell-figures--fetch)
                 (lambda (_fetcher done) (funcall done (cons t3-shell-figures-unit--png 'png)))))
        (setf (t3-shell-session-projection session)
              `((thread . ((id . "t1") (title . "Figures")))
                (visibleTurnItems
                 . (((sourceItemId . "s0")
                     (item . ((id . "u1") (type . "user_message") (text . "draw") (status . "completed"))))
                    ((sourceThreadId . "origin") (sourceItemId . "s1")
                     (item . ((id . "a1") (type . "assistant_message") (text . ,reply) (status . "completed"))))))))
        (t3-shell--emit "projection" session)
        (setq shell (t3-shell--session-buffer session))
        (unwind-protect
            (progn
              (with-current-buffer shell
                (t3-shell-rerender)
                (should (= 1 (length omp-calls)))
                (funcall (cadr (car omp-calls)) "ART")
                (t3-shell-figures-unit--settle)
                (should (equal "ART" (substring-no-properties (t3-shell-figures-unit--display "graph TD"))))
                (should (eq 'image (car-safe (t3-shell-figures-unit--display "🖼 shot")))))
              (setq viewport (with-current-buffer shell (t3-shell-viewport-view)))
              (with-current-buffer viewport
                (should (derived-mode-p 't3-shell-viewport-view-mode))
                ;; Drawn from the cache: no second diagram job.
                (should (= 1 (length omp-calls)))
                (should (equal "ART" (substring-no-properties (t3-shell-figures-unit--display "graph TD"))))
                (should (eq 'image (car-safe (t3-shell-figures-unit--display "🖼 shot")))))
              ;; Both buffers resolved the image against the thread.
              (should (member (list (buffer-name viewport) "t1" "origin") keys))
              (should (member (list (buffer-name shell) "t1" "origin") keys)))
          (when (buffer-live-p viewport) (kill-buffer viewport))
          (kill-buffer shell))))))

(ert-deftest t3-shell-figures-resize-rescales-and-failures-retry-later ()
  (let ((file (make-temp-file "t3-figure" nil ".png")))
    (unwind-protect
        (t3-shell-figures-unit--with (:gui t)
          (let ((coding-system-for-write 'binary))
            (write-region t3-shell-figures-unit--png nil file nil 'silent))
          (let ((width 400) (location nil) (calls (list 0)))
            (cl-letf (((symbol-function 't3-shell-figures--max-width) (lambda () width)))
              (setq t3-shell-figures-image-source-function
                    (lambda (dest)
                      (cons (list 'test dest)
                            (lambda (callback) (cl-incf (car calls)) (funcall callback location)))))
              ;; A failed fetch is retried only after a while, when shown again.
              (t3-shell-figures-unit--show "![shot](img/a.png)\n")
              (t3-shell-figures-unit--settle)
              (should-not (t3-shell-figures-unit--display "🖼 shot"))
              (setq location (list :file file))
              (t3-shell-figures-apply (point-min) (point-max))
              (should (= 1 (car calls)))
              (setf (nth 1 (gethash '(test "img/a.png") t3-shell-figures--cache))
                    (- (float-time) 3600))
              (t3-shell-figures-apply (point-min) (point-max))
              (t3-shell-figures-unit--settle)
              (should (= 2 (car calls)))
              (should (= 400 (plist-get (cdr (t3-shell-figures-unit--display "🖼 shot")) :max-width)))
              ;; A wider window redraws the image at its width.
              (set-window-buffer (selected-window) (current-buffer))
              (setq width 700)
              (t3-shell-figures--resize (selected-window))
              (should (= 700 (plist-get (cdr (t3-shell-figures-unit--display "🖼 shot")) :max-width)))
              (should (= 2 (car calls))))))
      (delete-file file))))

(ert-deftest t3-shell-figures-cache-is-bounded ()
  (let ((t3-shell-figures--cache (make-hash-table :test #'equal))
        (t3-shell-figures--waiters (make-hash-table :test #'equal))
        (t3-shell-figures--order nil)
        (t3-shell-figures--dirty nil)
        (t3-shell-figures--fresh nil)
        (t3-shell-figures--refresh-timer 'timer)
        (t3-shell-figures-cache-size 3))
    (dotimes (i 5)
      (puthash i (list 'pending nil nil) t3-shell-figures--cache)
      (t3-shell-figures--settle i "v"))
    ;; Keys settled since the last refresh wait for it before eviction.
    (should (= 5 (hash-table-count t3-shell-figures--cache)))
    (t3-shell-figures--refresh)
    (should (= 3 (hash-table-count t3-shell-figures--cache)))
    (should (gethash 4 t3-shell-figures--cache))
    (should-not (gethash 0 t3-shell-figures--cache))))

;; Remote image links reuse the helper's existing file-asset-url request.
(ert-deftest t3-shell-figures-remote-image-location ()
  (let* ((env (t3-shell-env--make :url "https://remote.invalid:3773" :name "builder" :id "remote-1"
                                  :state 'connected
                                  :helper-info '((helperProtocol . 3)
                                                 (helperCapabilities . ((remoteFileAccess . t))))))
         (calls nil) (results nil)
         (reply nil)
         (collect (lambda (location) (push location results))))
    (cl-letf (((symbol-function 't3-shell-env-local-p) (lambda (_) nil))
              ((symbol-function 't3-shell-request)
               (lambda (_env method params &optional cb _timeout)
                 (push (list method params) calls)
                 (funcall cb (and reply `((url . ,reply))) (and (not reply) "no preview")))))
      (setq reply "https://remote.invalid:3773/api/assets/tok/a.png")
      (t3-shell-file-image-location "img/a.png" env "remote-1" "th-1" "/ws" nil collect)
      (should (equal '(:url "https://remote.invalid:3773/api/assets/tok/a.png") (car results)))
      (pcase-let ((`(,method ,params) (car calls)))
        (should (equal "file-asset-url" method))
        (should (equal "img/a.png" (alist-get 'path params)))
        (should (eq t (alist-get 'insideWorkspace params)))
        (should (equal "th-1" (alist-get 'threadId params))))
      ;; A forged origin is refused.
      (setq reply "https://evil.invalid/api/assets/tok/a.png")
      (t3-shell-file-image-location "img/a.png" env "remote-1" "th-1" "/ws" nil collect)
      (should-not (car results))
      ;; A stale owner gets nothing.
      (setq reply "https://remote.invalid:3773/api/assets/tok/a.png")
      (t3-shell-file-image-location "img/a.png" env "remote-0" "th-1" "/ws" nil collect)
      (should-not (car results))
      ;; A TRAMP mapping is never read; the asset URL serves the file.
      (let ((t3-shell-remote-file-name-function (lambda (&rest _) "/ssh:host:/ws/img/a.png"))
            (n (length calls)))
        (t3-shell-file-image-location "img/a.png" env "remote-1" "th-1" "/ws" nil collect)
        (should (= (1+ n) (length calls)))
        (should (eq :url (car (car results))))))))

(ert-deftest t3-shell-figures-local-image-resolves-against-shell-directory ()
  (let* ((env (t3-shell-env--make :url "http://127.0.0.1:3773" :id "local-1" :state 'connected))
         (session (t3-shell-session--make :env env :env-id "local-1" :thread-id "th-1"))
         (dir (file-name-as-directory (make-temp-file "t3-figure-dir" t)))
         result)
    (unwind-protect
        (cl-letf (((symbol-function 't3-shell-env-local-p) (lambda (_) t))
                  ((symbol-function 't3-shell--directory) (lambda (_) dir)))
          (with-temp-buffer
            (setq-local t3-shell--session session)
            (let ((source (t3-shell--figure-image-source "img/a.png")))
              (should (equal '(file "local-1" "th-1" "img/a.png") (car source)))
              (funcall (cdr source) (lambda (location) (setq result location)))
              (should (equal (list :file (expand-file-name "img/a.png" dir)) result)))))
      (delete-directory dir t))))

(provide 't3-shell-figures-unit)
;;; t3-shell-figures-unit.el ends here
