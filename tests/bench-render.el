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
    (setf (alist-get 'text last) tail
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
  "The streaming answer after K chunks."
  (let ((parts '()))
    (dotimes (i k)
      (push (if (zerop (% i 6))
                (format "\n\n- item %d with [link %d](file-%d.el:%d)" i i i i)
              (format " streamed chunk %d with `code` and **bold**" i))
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
  "Fresh frames for the measured updates; decoding is not timed."
  (cl-loop for k from 2 to (1+ t3-bench-updates)
           collect (t3-bench--frame turns per-turn (t3-bench--tail k))))

(defun t3-bench--run (label turns per-turn mode)
  "Measure one case; MODE is shell, latest, earlier or unchanged."
  (save-window-excursion
    (delete-other-windows)
    (t3-bench--with-thread (env session shell turns per-turn)
      (let ((frames (t3-bench--frames turns per-turn))
            (total '()) (t3-bench--viewport-ms nil)
            (lines 0))
        (switch-to-buffer shell)
        (unless (eq mode 'shell)
          (let ((viewport (with-current-buffer shell (t3-shell-viewport-view))))
            (set-window-buffer (split-window nil nil 'below) viewport)
            (with-current-buffer viewport
              (when (eq mode 'earlier) (t3-shell-viewport-first-page)))))
        (advice-add 't3-shell-viewport--on-event :around #'t3-bench--time-viewport)
        (unwind-protect
            (if (eq mode 'unchanged)
                (let ((frame (car frames)))
                  (t3-shell--dispatch env frame)
                  (dotimes (_ t3-bench-updates)
                    (push (t3-bench--update (lambda () (t3-shell--emit "projection" session))) total)))
              (dolist (frame frames)
                (push (t3-bench--update (lambda () (t3-shell--dispatch env frame))) total)))
          (advice-remove 't3-shell-viewport--on-event #'t3-bench--time-viewport))
        (setq lines (with-current-buffer shell (count-lines (point-min) (point-max))))
        (list label (length (alist-get 'visibleTurnItems (t3-shell-session-projection session))) lines
              (t3-bench--stats total)
              (and (not (eq mode 'shell)) (t3-bench--stats t3-bench--viewport-ms)))))))

(defun t3-bench--navigation (turns per-turn)
  "Median/max ms of moving between cached pages and back."
  (save-window-excursion
    (delete-other-windows)
    (t3-bench--with-thread (_env _session shell turns per-turn)
      (let ((viewport (with-current-buffer shell (t3-shell-viewport-view)))
            (samples '()))
        (switch-to-buffer viewport)
        (with-current-buffer viewport
          ;; Warm the page cache once.
          (t3-shell-viewport-first-page)
          (t3-shell-viewport-last-page)
          (dotimes (_ (max 1 (/ t3-bench-updates 2)))
            (push (t3-bench--ms #'t3-shell-viewport-first-page) samples)
            (push (t3-bench--ms #'t3-shell-viewport-last-page) samples)))
        (t3-bench--stats samples)))))

(defun t3-bench--fmt (stats)
  (if stats (format "%7.2f %7.2f" (nth 0 stats) (nth 1 stats)) (format "%7s %7s" "-" "-")))

(defun t3-bench-main ()
  (let ((sizes '(("4 turns" 4 40) ("27 turns" 27 16))))
    (princ (format "Emacs %s, %s, %d updates per case\n"
                   emacs-version (if t3-bench--compiled "byte-compiled" "interpreted (.el)")
                   t3-bench-updates))
    (princ (format "%-10s %-22s %5s %6s | %-15s | %-15s\n"
                   "size" "case" "items" "lines" "update med/max" "viewport med/max"))
    (dolist (size sizes)
      (pcase-let ((`(,name ,turns ,per-turn) size))
        (dolist (mode '((shell . "shell only") (latest . "shell+viewport latest")
                        (earlier . "shell+viewport earlier") (unchanged . "unchanged projection")))
          (pcase-let ((`(,_ ,items ,lines ,total ,viewport)
                       (t3-bench--run (cdr mode) turns per-turn (car mode))))
            (princ (format "%-10s %-22s %5d %6d | %s | %s\n" name (cdr mode) items lines
                           (t3-bench--fmt total) (t3-bench--fmt viewport)))))
        (princ (format "%-10s %-22s %5s %6s | %s |\n" name "page navigation" "" ""
                       (t3-bench--fmt (t3-bench--navigation turns per-turn))))))
    (when t3-bench--compiled (delete-directory t3-bench--compiled t))))

(defvar t3-bench-no-main nil "Non-nil to load the benchmark without running it.")
(unless t3-bench-no-main (t3-bench-main))

;;; bench-render.el ends here
