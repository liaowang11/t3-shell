;;; t3-shell-program-status.el --- Report T3 Shell activity to Rex terminals -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `t3-shell-program-status-mode' reports each open T3 Shell to the Rex
;; terminals Emacs runs in, with OSC 7501 program status reports:
;;
;;   ESC ] 7501 ; state=working:id=SLUG:app=emacs:title=B64:msg=B64 ESC \
;;
;; A port of agent-shell-vertico-program-status that reads the T3 Shell
;; session layer instead of agent-shell:
;;
;; * The record id is a slug of the thread id (the buffer name for a draft),
;;   pinned on first use.
;; * States come from the session status: working and background report
;;   `working', blocked reports `blocked' with kind `permission' or
;;   `question', failed and limited report `error', a finished turn reports
;;   `done' (with the last agent message), anything else `idle'.
;; * While working, the newest running tool's title is the message; changes
;;   within 0.5 s are merged into one report.
;; * Selecting a shell's window acknowledges its `done' or `error' as `idle'.
;;   New work acknowledges every other shell's error.
;; * Killing a shell clears its record; Emacs exiting or a terminal going
;;   away retracts every record; a new Rex terminal gets them all replayed.
;;
;; T3 reports subagents as items inside a thread, not as child sessions, so
;; there are no child records yet.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell-session)

(declare-function t3-shell-buffer-session "t3-shell" (buffer))
(declare-function t3-shell-buffers "t3-shell" ())

(defgroup t3-shell-program-status nil
  "Report T3 Shell activity to Rex terminals."
  :group 't3-shell)

(defconst t3-shell-program-status-app "emacs"
  "The `app' every program status report names.")

(defconst t3-shell-program-status--detail-delay 0.5
  "Seconds to collect working detail changes before reporting the latest.")

;;;; Report format (ported unchanged from agent-shell-vertico)

(defun t3-shell-program-status--text (text limit)
  "Return TEXT without control characters, cut to LIMIT UTF-8 bytes.
The cut falls on a character boundary."
  (let ((clean (replace-regexp-in-string (rx (any (0 . 31) (127 . 159))) "" text t t))
        (bytes 0)
        (end 0))
    (while (and (< end (length clean))
                (<= (+ bytes (string-bytes (string (aref clean end)))) limit))
      (setq bytes (+ bytes (string-bytes (string (aref clean end))))
            end (1+ end)))
    (substring clean 0 end)))

(defun t3-shell-program-status--segment (string &optional fallback)
  "Return STRING as an id segment: allowed characters only, at most 32.
Runs of other characters become a single \"-\"; FALLBACK, or \"shell\",
stands in for a STRING with nothing left."
  (let ((segment (replace-regexp-in-string "[^A-Za-z0-9_.+-]+" "-" (or string "") t t)))
    (if (string-empty-p segment)
        (or fallback "shell")
      (substring segment 0 (min 32 (length segment))))))

(cl-defun t3-shell-program-status-format (state &key id kind progress app title msg)
  "Return the OSC 7501 report for STATE, or signal an error.
ID, KIND, PROGRESS, APP, TITLE and MSG are the protocol's keys; omitted
ones are left out of the report.  TITLE and MSG are cleaned and cut to
their limits; anything else the terminal would discard is an error."
  (unless (member state '("idle" "working" "done" "blocked" "error" "clear"))
    (error "Invalid program status state: %S" state))
  (when id
    (let ((segments (split-string id "/")))
      (unless (and (<= (length id) 128)
                   (<= (length segments) 8)
                   (seq-every-p (lambda (segment) (string-match-p "\\`[A-Za-z0-9_.+-]\\{1,32\\}\\'" segment))
                                segments))
        (error "Invalid program status id: %S" id))))
  (when (and kind (not (and (equal state "blocked") (member kind '("permission" "question" "auth")))))
    (error "Invalid program status kind: %S" kind))
  (when (and progress (not (and (natnump progress) (<= progress 100))))
    (error "Invalid program status progress: %S" progress))
  (when (and app (not (string-match-p "\\`[A-Za-z0-9_.+-]\\{1,32\\}\\'" app)))
    (error "Invalid program status app: %S" app))
  (let* ((encode (lambda (text limit)
                   (let ((clean (t3-shell-program-status--text text limit)))
                     (unless (string-empty-p clean)
                       (base64-encode-string (encode-coding-string clean 'utf-8 t) t)))))
         (pairs (seq-filter
                 #'cdr
                 `(("state" . ,state)
                   ("id" . ,id)
                   ("kind" . ,kind)
                   ("progress" . ,(and progress (number-to-string progress)))
                   ("app" . ,app)
                   ("title" . ,(and title (funcall encode title 192)))
                   ("msg" . ,(and msg (funcall encode msg 2048))))))
         (report (concat "\e]7501;" (mapconcat (lambda (pair) (concat (car pair) "=" (cdr pair))) pairs ":") "\e\\")))
    (when (> (string-bytes report) 4096)
      (error "Program status report over 4096 bytes"))
    report))

;;;; State

(defun t3-shell-program-status-state (status previous)
  "The protocol state for session STATUS.
PREVIOUS is the record's last one, or nil."
  (pcase status
    ((or 'working 'background) "working")
    ('blocked "blocked")
    ;; `idle' after a failure means the user has seen it: `t3-shell-program-status--on-event'
    ;; forgets that when a new failure arrives.
    ((or 'failed 'limited) (if (equal previous "idle") "idle" "error"))
    ('done (if (member previous '("working" "blocked")) "done" (or previous "idle")))
    ('stopped "idle")
    (_ (and previous "idle"))))

(cl-defstruct (t3-shell-program-status--record (:constructor t3-shell-program-status--record-make) (:copier nil))
  slug state kind
  detail   ; latest running tool title
  report   ; last report sent, for dedup and replay
  timer)   ; pending detail update

(defvar t3-shell-program-status--records (make-hash-table :test #'eq)
  "Session -> its record.")

(defvar t3-shell-program-status--subscription nil
  "The session-layer subscription token while the mode is on.")

;;;; Terminals

(defun t3-shell-program-status--rex-terminal-p (terminal)
  "Non-nil when TERMINAL is a live text terminal in a Rex pane."
  (and (eq (terminal-live-p terminal) t)
       (when-let* ((type (tty-type terminal)))
         (or (string-prefix-p "xterm-rex" type)
             (seq-some (lambda (frame) (getenv "REX_BLOCK" frame)) (frames-on-display-list terminal))))))

(defun t3-shell-program-status--send (report &optional terminals)
  "Send REPORT to TERMINALS, or to every Rex terminal."
  (dolist (terminal (or terminals (seq-filter #'t3-shell-program-status--rex-terminal-p (terminal-list))))
    (when (terminal-live-p terminal)
      (condition-case nil
          (progn (send-string-to-terminal report terminal)
                 (set-terminal-parameter terminal 't3-shell-program-status t))
        (error nil)))))

;;;; Records

(defun t3-shell-program-status--slug (session)
  "A fresh record id for SESSION, unique among the current records."
  (let* ((base (t3-shell-program-status--segment
                (or (t3-shell-session-thread-id session)
                    (and (t3-shell-session-live-p session) (buffer-name (t3-shell-session-buffer session))))))
         (taken (let (slugs)
                  (maphash (lambda (_s record) (push (t3-shell-program-status--record-slug record) slugs))
                           t3-shell-program-status--records)
                  slugs))
         (slug base)
         (n 1))
    (while (member slug taken)
      (setq n (1+ n)
            slug (let ((suffix (format "-%d" n)))
                   (concat (substring base 0 (min (length base) (- 32 (length suffix)))) suffix))))
    slug))

(defun t3-shell-program-status--record (session)
  "SESSION's record, made on first use."
  (or (gethash session t3-shell-program-status--records)
      (puthash session (t3-shell-program-status--record-make :slug (t3-shell-program-status--slug session))
               t3-shell-program-status--records)))

(defun t3-shell-program-status--last-message (session)
  "SESSION's last agent message, on one line.
It comes from its open transcript, else its row."
  (let* ((items (mapcar (lambda (row) (alist-get 'item row))
                        (alist-get 'visibleTurnItems (t3-shell-session-projection session))))
         (assistant (seq-find (lambda (item) (and (equal (alist-get 'type item) "assistant_message")
                                                  (t3-shell-string (alist-get 'text item))))
                              (reverse items)))
         (message (alist-get 'latestVisibleMessage (t3-shell-session-row session))))
    (when-let* ((text (or (alist-get 'text assistant)
                          (t3-shell-string (if (stringp message) message (alist-get 'text message))))))
      (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " text)))))

(defun t3-shell-program-status--report (session record &optional state)
  "The report for SESSION's RECORD in STATE (default: the record's)."
  (let ((state (or state (t3-shell-program-status--record-state record)))
        (id (t3-shell-program-status--record-slug record)))
    (if (equal state "clear")
        (t3-shell-program-status-format state :id id)
      (t3-shell-program-status-format
       state :id id :app t3-shell-program-status-app
       :kind (and (equal state "blocked") (t3-shell-program-status--record-kind record))
       :title (t3-shell-session-title session)
       :msg (pcase state
              ("working" (or (t3-shell-program-status--record-detail record) "Working"))
              ("done" (t3-shell-program-status--last-message session))
              ("error" (t3-shell-string (alist-get 'lastError (t3-shell-session-row session)))))))))

(defun t3-shell-program-status--cancel-detail (record)
  (when-let* ((timer (t3-shell-program-status--record-timer record)))
    (cancel-timer timer)
    (setf (t3-shell-program-status--record-timer record) nil)))

(defun t3-shell-program-status--send-working (session record)
  "Send SESSION's working report if it changed."
  (let ((report (t3-shell-program-status--report session record "working")))
    (unless (equal report (t3-shell-program-status--record-report record))
      (setf (t3-shell-program-status--record-report record) report)
      (t3-shell-program-status--send report))))

(defun t3-shell-program-status--set (session state &optional kind)
  "Record SESSION as STATE (with blocked KIND) and report it."
  (let ((record (t3-shell-program-status--record session)))
    (setf (t3-shell-program-status--record-state record) state
          (t3-shell-program-status--record-kind record) kind)
    (if (equal state "working")
        (t3-shell-program-status--send-working session record)
      (t3-shell-program-status--cancel-detail record)
      (unless (equal state "blocked") (setf (t3-shell-program-status--record-detail record) nil))
      (let ((report (t3-shell-program-status--report session record)))
        (setf (t3-shell-program-status--record-report record) report)
        (t3-shell-program-status--send report)))))

(defun t3-shell-program-status--clear-errors (running)
  "Acknowledge every error but RUNNING's: new work means the user is back."
  (maphash (lambda (session record)
             (when (and (not (eq session running))
                        (equal (t3-shell-program-status--record-state record) "error"))
               (t3-shell-program-status--set session "idle")))
           t3-shell-program-status--records))

(defun t3-shell-program-status--sync (session)
  "Bring SESSION's record in line with its status."
  (let* ((record (gethash session t3-shell-program-status--records))
         (previous (and record (t3-shell-program-status--record-state record)))
         (status (t3-shell-session-status session))
         (state (t3-shell-program-status-state status previous))
         (kind (and (eq status 'blocked) (symbol-name (or (t3-shell-session-blocked-kind session) 'permission)))))
    (cond
     ((null state))
     ((not (and (equal state previous) (equal kind (t3-shell-program-status--record-kind record))))
      (when (equal state "working") (t3-shell-program-status--clear-errors session))
      (t3-shell-program-status--set session state kind))
     ;; Same state, but the title or the last message may have arrived since: resend if it changed.
     ;; While a detail merge is pending, its timer sends the next working report.
     ((equal state "working")
      (unless (t3-shell-program-status--record-timer record)
        (t3-shell-program-status--send-working session record)))
     (t (let ((report (t3-shell-program-status--report session record)))
          (unless (equal report (t3-shell-program-status--record-report record))
            (setf (t3-shell-program-status--record-report record) report)
            (t3-shell-program-status--send report)))))))

(defun t3-shell-program-status--flush-detail (session record)
  (setf (t3-shell-program-status--record-timer record) nil)
  (when (and (eq (gethash session t3-shell-program-status--records) record)
             (equal (t3-shell-program-status--record-state record) "working"))
    (t3-shell-program-status--send-working session record)))

(defun t3-shell-program-status--tool-detail (session item)
  "Take running tool ITEM's title as SESSION's working detail."
  (let ((title (or (t3-shell-string (alist-get 'title item)) (t3-shell-string (alist-get 'input item)))))
    (when (and title (member (alist-get 'status item) '("running" "pending" "inProgress" "in_progress")))
      (let ((record (t3-shell-program-status--record session)))
        (unless (equal title (t3-shell-program-status--record-detail record))
          (setf (t3-shell-program-status--record-detail record) title)
          (when (and (equal (t3-shell-program-status--record-state record) "working")
                     (not (t3-shell-program-status--record-timer record)))
            (setf (t3-shell-program-status--record-timer record)
                  (run-at-time t3-shell-program-status--detail-delay nil
                               #'t3-shell-program-status--flush-detail session record))))))))

(defun t3-shell-program-status--forget (session)
  "Clear SESSION's record from every Rex terminal and forget it."
  (when-let* ((record (gethash session t3-shell-program-status--records)))
    (t3-shell-program-status--cancel-detail record)
    (remhash session t3-shell-program-status--records)
    (t3-shell-program-status--send (t3-shell-program-status-format "clear" :id (t3-shell-program-status--record-slug record)))))

(defun t3-shell-program-status--on-event (event)
  "Follow one session-layer EVENT."
  (let ((session (plist-get event :session)))
    (when session
      (pcase (plist-get event :event)
        ("clean-up" (t3-shell-program-status--forget session))
        (name
         ;; Reconcile on every event: a launch sets `working' without a state-changed event.
         ;; A killed shell's late events must not bring its cleared record back.
         (when (and (t3-shell-session-thread-id session) (t3-shell-session-live-p session))
           (when-let* (((equal name "state-changed"))
                       ((memq (t3-shell-session-status session) '(failed limited)))
                       (record (gethash session t3-shell-program-status--records)))
             (setf (t3-shell-program-status--record-state record) nil))
           (t3-shell-program-status--sync session)
           (when (equal name "tool-call-update")
             (t3-shell-program-status--tool-detail session (plist-get (plist-get event :data) :item)))))))))

(defun t3-shell-program-status--seen (&rest _)
  "Acknowledge the selected shell's finished record as `idle'."
  (when-let* ((buffer (window-buffer (selected-window)))
              (session (t3-shell-buffer-session buffer))
              (record (gethash session t3-shell-program-status--records)))
    (when (member (t3-shell-program-status--record-state record) '("done" "error"))
      (t3-shell-program-status--set session "idle"))))

(defun t3-shell-program-status--replay ()
  "Send every record to the new terminal, if it is a Rex pane."
  (let ((terminal (frame-terminal)))
    (when (t3-shell-program-status--rex-terminal-p terminal)
      (maphash (lambda (session record)
                 (t3-shell-program-status--send
                  (or (t3-shell-program-status--record-report record)
                      (t3-shell-program-status--report session record))
                  (list terminal)))
               t3-shell-program-status--records))))

(defun t3-shell-program-status--retract (&optional terminal)
  "Clear every record from TERMINAL, or from every terminal that got one."
  (when-let* ((terminals (seq-filter (lambda (term) (terminal-parameter term 't3-shell-program-status))
                                     (if terminal (list terminal) (terminal-list)))))
    (maphash (lambda (_session record)
               (t3-shell-program-status--send
                (t3-shell-program-status-format "clear" :id (t3-shell-program-status--record-slug record))
                terminals))
             t3-shell-program-status--records)))

(defun t3-shell-program-status--retract-all ()
  (t3-shell-program-status--retract))

;;;###autoload
(define-minor-mode t3-shell-program-status-mode
  "Report T3 Shell activity to Rex terminals using OSC 7501."
  :global t
  :group 't3-shell-program-status
  (if t3-shell-program-status-mode
      (progn
        (require 't3-shell)
        (unless t3-shell-program-status--subscription
          (setq t3-shell-program-status--subscription
                (t3-shell-subscribe-to :on-event #'t3-shell-program-status--on-event)))
        (add-hook 'window-selection-change-functions #'t3-shell-program-status--seen)
        (add-hook 'window-buffer-change-functions #'t3-shell-program-status--seen)
        (add-hook 'tty-setup-hook #'t3-shell-program-status--replay)
        (add-hook 'delete-terminal-functions #'t3-shell-program-status--retract)
        (add-hook 'kill-emacs-hook #'t3-shell-program-status--retract-all)
        (dolist (buffer (t3-shell-buffers))
          (let ((session (t3-shell-buffer-session buffer)))
            (when (and session (t3-shell-session-thread-id session))
              (t3-shell-program-status--sync session)))))
    (when t3-shell-program-status--subscription
      (t3-shell-unsubscribe t3-shell-program-status--subscription)
      (setq t3-shell-program-status--subscription nil))
    (remove-hook 'window-selection-change-functions #'t3-shell-program-status--seen)
    (remove-hook 'window-buffer-change-functions #'t3-shell-program-status--seen)
    (remove-hook 'tty-setup-hook #'t3-shell-program-status--replay)
    (remove-hook 'delete-terminal-functions #'t3-shell-program-status--retract)
    (remove-hook 'kill-emacs-hook #'t3-shell-program-status--retract-all)
    (maphash (lambda (session _record) (t3-shell-program-status--forget session))
             (copy-hash-table t3-shell-program-status--records))))

(provide 't3-shell-program-status)
;;; t3-shell-program-status.el ends here
