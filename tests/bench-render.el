;;; bench-render.el --- Per-update render cost of a shell and its viewport -*- lexical-binding: t; -*-

;; Not a unit test: CI runs tests/t3-shell*-unit.el only.  Run from the
;; repository root:
;;
;;   emacs -Q --batch -L . -l tests/bench-render.el
;;
;; With T3_BENCH_COMPILE=1 the sources are byte-compiled into a temporary
;; directory first and loaded from there, so no .elc is left in the tree.
;; T3_BENCH_UPDATES sets the number of measured updates per case (default 40).
;;
;; Each case builds a synthetic thread (Markdown with fenced code, lists and
;; links; command rows grouped under each run), opens its shell (and viewport),
;; then delivers fresh projections through `t3-shell--dispatch', as the helper's
;; frames arrive.  Every update re-decodes JSON and grows only the newest
;; assistant message.  Rendering is synchronous, so each figure is the cost of
;; one redraw.  Times are milliseconds: median and max over the updates.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defvar t3-bench--compiled nil "Non-nil when sources were byte-compiled.")

(when (equal (getenv "T3_BENCH_COMPILE") "1")
  (require 'bytecomp)
  (let* ((root default-directory)
         (out (make-temp-file "t3-bench-elc-" t))
         (byte-compile-dest-file-function
          (lambda (file) (expand-file-name (concat (file-name-nondirectory file) "c") out)))
         (byte-compile-verbose nil)
         (inhibit-message t))
    (setq load-path (cons out (cons root load-path)))
    (dolist (file (directory-files root t "\\`t3-shell.*\\.el\\'"))
      (byte-compile-file file))
    (setq t3-bench--compiled out)))

(require 't3-shell)
(require 't3-shell-viewport)
;; Real sessions label thread links through it.
(require 't3-shell-links)

(defvar t3-bench-updates (string-to-number (or (getenv "T3_BENCH_UPDATES") "40")))

;;;; Synthetic threads

(defconst t3-bench--markdown
  "Here is what I found while reading [`t3-shell-ui.el`](t3-shell-ui.el:1102) and
[the viewport](t3-shell-viewport.el:179):

1. **Blocks** are rebuilt for every update.
2. The viewport splits them into pages:
   - one page per prompt,
   - with the queue on the last page.

```elisp
(defun example (x)
  \"Return X doubled.\"
  (* 2 x))
```

See [upstream](https://example.org/t3/issues/42) for the discussion, and
`inline code` with *emphasis*.\n"
  "One assistant answer.")

(defvar t3-bench--answer-start ""
  "What the newest answer already says before the measured chunks.")
(defvar t3-bench--newest-prompt nil "The newest prompt, or nil for a short one.")

(defun t3-bench--long-answer (size)
  "At least SIZE characters of ordinary answer."
  (let ((parts '()) (length 0) (i 0))
    (while (< length size)
      (push (format "## Step %d\n\nParagraph %d.\n\n%s\n" (cl-incf i) i t3-bench--markdown) parts)
      (cl-incf length (length (car parts))))
    (apply #'concat (nreverse parts))))

(defun t3-bench--log (size)
  "At least SIZE characters of colored terminal output, as pasted into a prompt."
  (let ((parts '()) (length 0) (i 0))
    (while (< length size)
      (push (format "\e[32m[%d]\e[0m \e[1mINFO\e[0m request `served in %d ms\n" (cl-incf i) i) parts)
      (cl-incf length (length (car parts))))
    (apply #'concat (nreverse parts))))

(defun t3-bench--time (n)
  (format-time-string "%Y-%m-%dT%H:%M:%SZ" (+ 1797000000 n) t))

(defun t3-bench--turn (n items-per-turn)
  "Items of turn N: a prompt, command rows, progress notes and an answer."
  (let* ((run (format "r%d" n))
         (tools (- items-per-turn 2))
         (items (list `((id . ,(format "u%d" n)) (type . "user_message")
                        (text . ,(format "Prompt %d: please look at the render path." n))
                        (status . "completed") (runId . ,run)))))
    (dotimes (i tools)
      (push (if (zerop (% i 4))
                `((id . ,(format "m%d-%d" n i)) (type . "assistant_message") (runId . ,run)
                  (status . "completed") (updatedAt . ,(t3-bench--time (+ (* n 100) i)))
                  (text . ,(format "Progress %d: checking `file-%d.el` and [notes](notes-%d.md)." i i i)))
              `((id . ,(format "c%d-%d" n i)) (type . "command_execution") (runId . ,run)
                (status . "completed") (input . ,(format "rg -n render file-%d.el" i))
                (output . ,(format "file-%d.el:%d: (t3-shell-ui-blocks ...)\n" i i))
                (startedAt . ,(t3-bench--time (+ (* n 100) i)))
                (completedAt . ,(t3-bench--time (+ (* n 100) i 1)))))
            items))
    (push `((id . ,(format "a%d" n)) (type . "assistant_message") (runId . ,run)
            (status . "completed") (updatedAt . ,(t3-bench--time (+ (* n 100) 99)))
            (text . ,t3-bench--markdown))
          items)
    (nreverse items)))

(defun t3-bench--projection (turns items-per-turn tail)
  "A projection of TURNS turns; the newest answer is TAIL and still streaming."
  (let* ((items (cl-loop for n from 1 to turns append (t3-bench--turn n items-per-turn)))
         (last (car (last items))))
    (when t3-bench--newest-prompt
      (setf (alist-get 'text (nth (- (length items) items-per-turn) items)) t3-bench--newest-prompt))
    (setf (alist-get 'text last) (concat t3-bench--answer-start tail)
          (alist-get 'status last) "running")
    `((thread . ((id . "t1") (title . "Render benchmark")))
      (runs . ,(vconcat
                (cl-loop for n from 1 to turns
                         collect `((id . ,(format "r%d" n))
                                   (status . ,(if (= n turns) "running" "completed"))
                                   (startedAt . ,(t3-bench--time (* n 100)))
                                   ,@(unless (= n turns)
                                       `((completedAt . ,(t3-bench--time (+ (* n 100) 99)))))))))
      (visibleTurnItems . ,(vconcat (cl-loop for item in items for i from 0
                                             collect `((sourceItemId . ,(format "s%d" i)) (item . ,item))))))))

(defun t3-bench--frame (turns items-per-turn tail)
  "The helper frame for a projection, freshly decoded as the client does."
  (let ((json (json-serialize
               `((event . "thread") (threadId . "t1")
                 (projection . ,(t3-bench--projection turns items-per-turn tail))
                 (history . ((hasMoreHistory . :false))))
               :null-object nil :false-object :false)))
    (json-parse-string json :object-type 'alist :array-type 'list
                       :null-object nil :false-object :false)))

(defun t3-bench--tail (k)
  "The streaming answer after K chunks: prose and a list, then a growing fence."
  (let ((parts '()))
    (dotimes (i k)
      (push (cond ((< i 6)
                   (if (zerop (% i 3))
                       (format "\n\n- item %d with [link %d](file-%d.el:%d)" i i i i)
                     (format " streamed chunk %d with `code` and **bold**" i)))
                  ((= i 6) "\n\n```elisp\n")
                  (t (format "(defun chunk-%d (x)\n  \"Chunk %d.\"\n  (list x %d (* x %d) \"%s\"))\n"
                             i i i i (make-string 40 ?x))))
            parts))
    (concat "Working through the change." (apply #'concat (nreverse parts)))))

;;;; Measuring

(defun t3-bench--ms (thunk)
  (let ((start (float-time)))
    (funcall thunk)
    (* 1000 (- (float-time) start))))

(defun t3-bench--stats (samples)
  (let* ((sorted (sort (copy-sequence samples) #'<))
         (n (length sorted)))
    (list (if (cl-oddp n) (nth (/ n 2) sorted)
            (/ (+ (nth (1- (/ n 2)) sorted) (nth (/ n 2) sorted)) 2.0))
          (car (last sorted)))))

(defvar t3-bench--viewport-ms nil "Per-update viewport handler times, newest first.")
(defvar t3-bench--viewport-acc 0 "Viewport handler time within the current update.")

(defun t3-bench--time-viewport (fn &rest args)
  "Add the time of the viewport's event handler FN (called with ARGS)."
  (let (result)
    (cl-incf t3-bench--viewport-acc (t3-bench--ms (lambda () (setq result (apply fn args)))))
    result))

(defun t3-bench--update (thunk)
  "Time THUNK, one update; also record the viewport's share of it."
  (setq t3-bench--viewport-acc 0)
  (prog1 (t3-bench--ms thunk)
    (push t3-bench--viewport-acc t3-bench--viewport-ms)))

(defmacro t3-bench--with-thread (spec &rest body)
  "Bind (ENV SESSION SHELL) from SPEC = (ENV SESSION SHELL TURNS PER-TURN) and run BODY."
  (declare (indent 1))
  (pcase-let ((`(,env ,session ,shell ,turns ,per-turn) spec))
    `(let* ((,env (t3-shell-env--make :url "bench" :state 'connected))
            (,session (t3-shell-make-session ,env "t1"))
            (,shell nil))
       (cl-letf (((symbol-function 't3-shell-request)
                  (lambda (_env _method _params &optional callback _timeout)
                    (when callback (funcall callback nil nil)))))
         (t3-shell--dispatch ,env (t3-bench--frame ,turns ,per-turn (t3-bench--tail 1)))
         (setq ,shell (t3-shell--session-buffer ,session))
         (unwind-protect (progn ,@body)
           (when-let* ((viewport (t3-shell-viewport-buffer ,shell t))) (kill-buffer viewport))
           (kill-buffer ,shell))))))

(defun t3-bench--frames (turns per-turn)
  "Fresh frames: one warm-up, then the measured updates; decoding is not timed."
  (cl-loop for k from 2 to (+ 2 t3-bench-updates)
           collect (t3-bench--frame turns per-turn (t3-bench--tail k))))

(defun t3-bench--layout (shell layout)
  "Show SHELL and its viewport per LAYOUT; return the viewport or nil.
LAYOUT is `shell' (no viewport), `both' (shell above its viewport) or
`viewport' (the viewport replaces the shell, as after \\[t3-shell-viewport-toggle])."
  (delete-other-windows)
  (switch-to-buffer shell)
  (unless (eq layout 'shell)
    (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
      (pcase layout
        ('both (set-window-buffer (selected-window) shell)
               (set-window-buffer (split-window nil nil 'below) viewport))
        ('viewport (set-window-buffer (selected-window) viewport)))
      viewport)))

(defun t3-bench--run (turns per-turn layout page &optional unchanged)
  "Measure streamed updates with LAYOUT and the viewport on PAGE.
PAGE is `latest' or `earlier'.  With UNCHANGED, re-announce one projection."
  (save-window-excursion
    (t3-bench--with-thread (env session shell turns per-turn)
      (let* ((frames (t3-bench--frames turns per-turn))
             (viewport (t3-bench--layout shell layout))
             (total '()) (t3-bench--viewport-ms nil))
        (when (and viewport (eq page 'earlier))
          (with-current-buffer viewport (t3-shell-viewport-first-page)))
        (cl-assert (eq (and (get-buffer-window shell) t) (not (eq layout 'viewport))))
        ;; Displaying changes the table width: warm the caches untimed.
        (t3-shell--dispatch env (pop frames))
        (advice-add 't3-shell-viewport--on-event :around #'t3-bench--time-viewport)
        (unwind-protect
            (if unchanged
                (dotimes (_ t3-bench-updates)
                  (push (t3-bench--update (lambda () (t3-shell--emit "projection" session))) total))
              (dolist (frame frames)
                (push (t3-bench--update (lambda () (t3-shell--dispatch env frame))) total)))
          (advice-remove 't3-shell-viewport--on-event #'t3-bench--time-viewport))
        (list (length (alist-get 'visibleTurnItems (t3-shell-session-projection session)))
              (with-current-buffer shell (count-lines (point-min) (point-max)))
              (t3-bench--stats total)
              (and viewport (t3-bench--stats t3-bench--viewport-ms)))))))

(defun t3-bench--navigation (turns per-turn after-update)
  "Median/max ms of `f'/`b' style moves between the first and last page.
With AFTER-UPDATE, time only the move to the last page that follows a
streamed update to it while the first page is shown."
  (save-window-excursion
    (t3-bench--with-thread (env _session shell turns per-turn)
      (let ((frames (t3-bench--frames turns per-turn))
            (viewport (t3-bench--layout shell 'viewport))
            (samples '()))
        (t3-shell--dispatch env (pop frames))
        (with-current-buffer viewport
          (t3-shell-viewport-first-page)
          (t3-shell-viewport-last-page)
          (dolist (frame (seq-take frames (max 1 (/ t3-bench-updates 2))))
            (let ((ms (t3-bench--ms #'t3-shell-viewport-first-page)))
              (unless after-update (push ms samples)))
            (when after-update (t3-shell--dispatch env frame))
            (push (t3-bench--ms #'t3-shell-viewport-last-page) samples)))
        (t3-bench--stats samples)))))

(defun t3-bench--header (turns per-turn)
  "Median/max ms of the viewport's header line, as redisplay evaluates it.
Return (AFTER-UPDATE . AGAIN): the first evaluation after each streamed
update, and a second one with nothing changed in between."
  (save-window-excursion
    (t3-bench--with-thread (env _session shell turns per-turn)
      (let ((frames (t3-bench--frames turns per-turn))
            (viewport (t3-bench--layout shell 'viewport))
            (after '()) (again '()))
        (t3-shell--dispatch env (pop frames))
        (with-current-buffer viewport
          (let ((form (cadr (car header-line-format))))
            (eval form t)
            (dolist (frame frames)
              (t3-shell--dispatch env frame)
              (push (t3-bench--ms (lambda () (eval form t))) after)
              (push (t3-bench--ms (lambda () (eval form t))) again))))
        (cons (t3-bench--stats after) (t3-bench--stats again))))))

(defun t3-bench--burst (turns per-turn)
  "Redraws of shell and viewport for updates 10 ms apart with coalescing on.
Return (UPDATES SHELL-DRAWS VIEWPORT-DRAWS), or nil before coalescing existed."
  (when (boundp 't3-shell-render-synchronously)
    (save-window-excursion
      (t3-bench--with-thread (env _session shell turns per-turn)
        (let* ((frames (t3-bench--frames turns per-turn))
               (viewport (t3-bench--layout shell 'both))
               (draws (list (cons shell 0) (cons viewport 0)))
               (count (lambda (&rest _)
                        (when-let* ((cell (assq (current-buffer) draws))) (cl-incf (cdr cell)))))
               (t3-shell-render-synchronously nil))
          (t3-shell--dispatch env (pop frames))
          (sleep-for 0.1)
          (advice-add 't3-shell-ui-update :before count)
          (unwind-protect
              (progn
                (dolist (frame frames)
                  (t3-shell--dispatch env frame)
                  (sleep-for 0.01))
                (sleep-for 0.1))
            (advice-remove 't3-shell-ui-update count))
          (list (length frames) (alist-get shell draws) (alist-get viewport draws)))))))

(defun t3-bench--fmt (stats)
  (if stats (format "%7.2f %7.2f" (nth 0 stats) (nth 1 stats)) (format "%7s %7s" "-" "-")))

(defun t3-bench-main ()
  (let ((sizes '(("4 turns" 4 40) ("27 turns" 27 16)))
        (cases '(("shell only" shell latest) ("both, viewport latest" both latest)
                 ("both, viewport earlier" both earlier) ("viewport only, latest" viewport latest)
                 ("viewport only, earlier" viewport earlier)
                 ("unchanged projection" both earlier t))))
    (princ (format "Emacs %s, %s, %d updates per case\n"
                   emacs-version (if t3-bench--compiled "byte-compiled" "interpreted (.el)")
                   t3-bench-updates))
    (princ (format "%-9s %-23s %5s %5s | %-15s | %-15s\n"
                   "size" "case" "items" "lines" "update med/max" "viewport med/max"))
    (dolist (size sizes)
      (pcase-let ((`(,name ,turns ,per-turn) size))
        (dolist (case cases)
          (pcase-let ((`(,items ,lines ,total ,viewport)
                       (apply #'t3-bench--run turns per-turn (cdr case))))
            (princ (format "%-9s %-23s %5d %5d | %s | %s\n" name (car case) items lines
                           (t3-bench--fmt total) (t3-bench--fmt viewport)))))
        (princ (format "%-9s %-23s %5s %5s | %s |\n" name "page moves, cached" "" ""
                       (t3-bench--fmt (t3-bench--navigation turns per-turn nil))))
        (princ (format "%-9s %-23s %5s %5s | %s |\n" name "page moves after update" "" ""
                       (t3-bench--fmt (t3-bench--navigation turns per-turn t))))
        (pcase-let ((`(,after . ,again) (t3-bench--header turns per-turn)))
          (princ (format "%-9s %-23s %5s %5s | %s |\n" name "header after update" "" "" (t3-bench--fmt after)))
          (princ (format "%-9s %-23s %5s %5s | %s |\n" name "header unchanged" "" "" (t3-bench--fmt again))))
        (pcase (t3-bench--burst turns per-turn)
          (`(,updates ,shell ,viewport)
           (princ (format "%-9s %-23s %d updates 10 ms apart: shell drew %d times, viewport %d\n"
                          name "coalesced burst" updates shell viewport))))))
    (dolist (case (list (list "32 KB answer grows" (t3-bench--long-answer 32768) nil)
                        (list "128 KB answer grows" (t3-bench--long-answer 131072) nil)
                        (list "24 KB log as prompt" "" (t3-bench--log 24576))))
      (pcase-let* ((`(,name ,t3-bench--answer-start ,t3-bench--newest-prompt) case)
                   (`(,items ,lines ,total ,_) (t3-bench--run 4 40 'shell 'latest)))
        (princ (format "%-9s %-23s %5d %5d | %s |\n" "4 turns" name items lines (t3-bench--fmt total)))))
    (when t3-bench--compiled (delete-directory t3-bench--compiled t))))

(defvar t3-bench-no-main nil "Non-nil to load the benchmark without running it.")
(unless t3-bench-no-main (t3-bench-main))

;;; bench-render.el ends here
