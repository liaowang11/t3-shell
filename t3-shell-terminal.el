;;; t3-shell-terminal.el --- Ghostel bridge for T3 server PTYs -*- lexical-binding: t; -*-

;;; Commentary:
;; Bridges Ghostel (`ghostel-make-terminal', `ghostel-write-output',
;; `ghostel-set-size', `ghostel-end-terminal') to T3 Code's server-managed
;; terminal PTYs over the Node helper.  Falls back to Emacs `shell' in
;; `t3-shell-tools.el' when Ghostel or bridge support is unavailable.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell-client)
(require 't3-shell-session)

(declare-function ghostel-make-terminal "ghostel" (buffer-or-name &rest args))
(declare-function ghostel-write-output "ghostel" (bytes &optional no-reply))
(declare-function ghostel-set-size "ghostel" (size))
(declare-function ghostel-end-terminal "ghostel" ())
(declare-function ghostel-window-size "ghostel" ())
(declare-function ghostel-ensure-module "ghostel-module-install" ())

(declare-function t3-shell--settings "t3-shell" (session))
(declare-function t3-shell--context-workspace "t3-shell" (session))
(declare-function t3-shell-tools--directory "t3-shell-tools" (session &optional root))

(defcustom t3-shell-terminal-backend 'auto
  "Terminal backend used by `t3-shell-terminal'.
`auto' bridges Ghostel to T3 Code's server PTY when Ghostel and a live
thread with terminal bridge support are available, falling back to Emacs
`shell'.  `ghostel' requires Ghostel when supported, and `shell' always
uses an Emacs shell buffer."
  :type '(choice (const :tag "Auto (Ghostel bridge, else shell)" auto)
                 (const :tag "Ghostel T3 PTY bridge" ghostel)
                 (const :tag "Emacs shell" shell))
  :group 't3-shell)

(defconst t3-shell-terminal--default-id "term-1"
  "Default T3 terminal identifier matching stock `DEFAULT_TERMINAL_ID'.")

(defvar t3-shell-terminal--views (make-hash-table :test #'equal)
  "Active subscription id -> bridged Ghostel buffer.")

(defvar t3-shell-terminal--counter 0
  "Monotonic counter for terminal bridge subscription identifiers.")

(defvar t3-shell-terminal--in-vt-output nil
  "Non-nil while feeding live server PTY bytes into Ghostel.")

(defvar t3-shell-terminal--applying-server-size nil
  "Non-nil while applying server-reported PTY dimensions to Ghostel.")

(cl-defstruct (t3-shell-terminal--state
               (:constructor t3-shell-terminal--make-state)
               (:copier nil))
  env env-id env-url thread-id terminal-id cwd worktree-path provider-instance-id
  subscription-id sequence generation status label cols rows has-snapshot ended
  title error dir running-subprocess connect-gen
  ;; Non-nil once lost input was told; nil again when input arrives.
  input-lost
  ;; How often a shell that ends before it shows anything is still started again; nil once it has shown something.
  retries)

(defvar-local t3-shell-terminal--state nil
  "Bridged T3 terminal state for the current Ghostel buffer.")
(put 't3-shell-terminal--state 'permanent-local t)

(defun t3-shell-terminal--ghostel-ready-p ()
  "Return non-nil when Ghostel and its native bridged API are usable."
  (when (require 'ghostel nil t)
    (when (and (not (fboundp 'ghostel--new))
               (fboundp 'ghostel-ensure-module))
      (condition-case nil
          (ghostel-ensure-module)
        (user-error nil)
        (error nil)))
    (not (t3-shell-terminal--ghostel-missing))))

(defun t3-shell-terminal--ghostel-missing ()
  "Return the first function the bridge needs that Ghostel lacks, or nil.
An old build, or old compiled files, lack the first four; without its module
Ghostel lacks the last."
  (seq-find (lambda (function) (not (fboundp function)))
            '(ghostel-make-terminal ghostel-write-output ghostel-set-size ghostel-end-terminal ghostel--new)))

(defun t3-shell-terminal--ghostel-problem ()
  "Return why the Ghostel that is installed cannot show a T3 terminal, or nil."
  (when-let* (((featurep 'ghostel)) (missing (t3-shell-terminal--ghostel-missing)))
    (if (eq missing 'ghostel--new) "Ghostel's native module is not loaded"
      (format "This Ghostel has no `%s'; update or recompile it" missing))))

(defun t3-shell-terminal--bridge-supported-p (session)
  "Return non-nil when SESSION and its helper support T3 PTY bridging."
  (let* ((env (t3-shell-session-env session))
         (caps (alist-get 'helperCapabilities (t3-shell-env-helper-info env))))
    (and (t3-shell-string (t3-shell-session-thread-id session))
         (or (null (t3-shell-env-helper-info env))
             (t3-shell-truthy (alist-get 'terminalBridge caps))))))

(defun t3-shell-terminal--decode-base64 (text)
  "Decode TEXT from base64 to a unibyte byte string."
  (if (stringp text) (base64-decode-string text) ""))

(defun t3-shell-terminal--clamp-size (size)
  "Clamp SIZE cons (COLS . ROWS) to T3 terminal protocol bounds."
  (let ((cols (if (consp size) (car size) 80))
        (rows (if (consp size) (cdr size) 24)))
    (cons (max 1 (min 1000 (or cols 80)))
          (max 1 (min 500 (or rows 24))))))

(defun t3-shell-terminal--update-header-line ()
  "Update `header-line-format' in the current bridged terminal buffer."
  (when-let* ((state t3-shell-terminal--state))
    (let* ((env (t3-shell-terminal--state-env state))
           (host (if env (t3-shell-env-label env) "T3"))
           (tid (t3-shell-terminal--state-terminal-id state))
           (label (or (t3-shell-string (t3-shell-terminal--state-label state)) tid))
           (status (cond
                    ((and env (not (eq (t3-shell-env-state env) 'connected)))
                     "disconnected — will resume")
                    ((t3-shell-terminal--state-ended state)
                     (or (t3-shell-terminal--state-status state) "ended"))
                    ((t3-shell-terminal--state-running-subprocess state)
                     "running")
                    (t (or (t3-shell-terminal--state-status state) "connecting"))))
           (err (t3-shell-string (t3-shell-terminal--state-error state))))
      (setq header-line-format
            (string-replace "%" "%%" (format " T3 Terminal · %s · %s (%s) · %s%s"
                                             host
                                             label
                                             tid
                                             status
                                             (if err (concat " — " err) "")))))))

(defun t3-shell-terminal--live-buffers (env-id env-url thread-id)
  "Return live bridged buffers matching ENV-ID, ENV-URL, and THREAD-ID."
  (let (matches)
    (dolist (buf (delete-dups (hash-table-values t3-shell-terminal--views)))
      (when (buffer-live-p buf)
        (when-let* ((state (buffer-local-value 't3-shell-terminal--state buf)))
          (when (and (equal (t3-shell-terminal--state-thread-id state) thread-id)
                     (or (and env-id (equal (t3-shell-terminal--state-env-id state) env-id))
                         (equal (t3-shell-terminal--state-env-url state) env-url)))
            (push buf matches)))))
    (nreverse matches)))

(defun t3-shell-terminal--terminal-number (terminal-id)
  "Extract the positive numeric suffix from TERMINAL-ID, matching stock."
  (when (and (stringp terminal-id)
             (string-match "\\`term\\(?:inal\\)?-\\([0-9]+\\)\\(?:-[[:xdigit:]]+\\)*\\'" terminal-id))
    (string-to-number (match-string 1 terminal-id))))

(defun t3-shell-terminal--allocate-id (used-ids deterministic)
  "Allocate the next unused terminal id not colliding with USED-IDS.
When DETERMINISTIC is non-nil, allocate sequential `term-N' ids."
  (let ((used-nums (delq nil (mapcar #'t3-shell-terminal--terminal-number used-ids)))
        (n 1))
    (while (memq n used-nums)
      (setq n (1+ n)))
    (if deterministic
        (format "term-%d" n)
      (format "term-%d-%06x" n (random #x1000000)))))

(defun t3-shell-terminal--pick-id (env thread-id live-buffers fresh)
  "Choose a terminal id for ENV and THREAD-ID.
Considers server metadata, LIVE-BUFFERS, and whether FRESH is non-nil."
  (let* ((server-ok t)
         (server-rows
          (condition-case nil
              (t3-shell-request-sync env "terminal-list" `((threadId . ,thread-id)) 10)
            (error (setq server-ok nil) nil)))
         (live-ids (mapcar (lambda (buf)
                             (t3-shell-terminal--state-terminal-id
                              (buffer-local-value 't3-shell-terminal--state buf)))
                           live-buffers))
         (server-ids (mapcar (lambda (row) (alist-get 'terminalId row)) server-rows))
         (all-ids (delete-dups (delq nil (append server-ids live-ids)))))
    (cond
     (fresh (t3-shell-terminal--allocate-id all-ids server-ok))
     ((null all-ids) t3-shell-terminal--default-id)
     ((null (cdr all-ids)) (car all-ids))
     (t
      (let* ((new-choice "New terminal…")
             (choices
              (mapcar
               (lambda (tid)
                 (let* ((row (seq-find (lambda (r) (equal (alist-get 'terminalId r) tid)) server-rows))
                        (label (or (t3-shell-string (alist-get 'label row)) tid))
                        (status (or (t3-shell-string (alist-get 'status row))
                                    (if (member tid live-ids) "open" "unknown")))
                        (open-tag (if (member tid live-ids) " · open" "")))
                   (cons (format "%s [%s%s] (%s)" label status open-tag tid) tid)))
               all-ids))
             (picked (t3-shell-read-choice "Terminal: "
                                           (append (mapcar #'car choices) (list new-choice)))))
        (if (equal picked new-choice)
            (t3-shell-terminal--allocate-id all-ids server-ok)
          (cdr (assoc picked choices))))))))

(defun t3-shell-terminal--send-bytes (state bytes)
  "Forward outbound BYTES from Ghostel to STATE's server terminal."
  (when (and state (stringp bytes) (> (length bytes) 0)
             (not (t3-shell-terminal--state-ended state)))
    (let ((env (t3-shell-terminal--state-env state))
          (reply t3-shell-terminal--in-vt-output))
      (if (not (t3-shell-env-ready-p env))
          (unless reply
            (message "T3 terminal is disconnected; waiting to reconnect"))
        (let ((unibyte (if (multibyte-string-p bytes)
                           (encode-coding-string bytes 'utf-8)
                         bytes)))
          (t3-shell-request
           env "terminal-write"
           `((threadId . ,(t3-shell-terminal--state-thread-id state))
             (terminalId . ,(t3-shell-terminal--state-terminal-id state))
             (dataBase64 . ,(base64-encode-string unibyte t))
             ,@(when reply '((reply . t))))
           (lambda (_result failure)
             (cond ((not failure) (setf (t3-shell-terminal--state-input-lost state) nil))
                   ((not (or reply (t3-shell-terminal--state-input-lost state)))
                    (setf (t3-shell-terminal--state-input-lost state) t)
                    (message "T3: %s.  What you typed in the terminal was not sent"
                             (string-remove-suffix "." failure)))))))))))

(defun t3-shell-terminal--on-resize (buf state size)
  "Handle Ghostel window resize SIZE for BUF and STATE without feedback loops."
  (when (and state (not t3-shell-terminal--applying-server-size)
             (not (t3-shell-terminal--state-ended state))
             (buffer-live-p buf))
    (pcase-let* ((`(,cols . ,rows) (t3-shell-terminal--clamp-size size)))
      (unless (and (eql cols (t3-shell-terminal--state-cols state))
                   (eql rows (t3-shell-terminal--state-rows state)))
        (setf (t3-shell-terminal--state-cols state) cols
              (t3-shell-terminal--state-rows state) rows)
        (with-current-buffer buf
          (ghostel-set-size (cons cols rows)))
        (let ((env (t3-shell-terminal--state-env state)))
          (when (and (t3-shell-terminal--state-subscription-id state)
                     (t3-shell-env-ready-p env))
            (t3-shell-request
             env "terminal-resize"
             `((threadId . ,(t3-shell-terminal--state-thread-id state))
               (terminalId . ,(t3-shell-terminal--state-terminal-id state))
               (cols . ,cols)
               (rows . ,rows))
             #'ignore)))))))

(defun t3-shell-terminal--apply-server-size (buf state cols rows)
  "Apply server-reported COLS and ROWS to BUF without echoing `terminal-resize'."
  (when (and (integerp cols) (integerp rows) (> cols 0) (> rows 0))
    (pcase-let* ((`(,c . ,r) (t3-shell-terminal--clamp-size (cons cols rows))))
      (unless (and (eql c (t3-shell-terminal--state-cols state))
                   (eql r (t3-shell-terminal--state-rows state)))
        (setf (t3-shell-terminal--state-cols state) c
              (t3-shell-terminal--state-rows state) r)
        (let ((t3-shell-terminal--applying-server-size t))
          (with-current-buffer buf
            (ghostel-set-size (cons c r))))))))

(defun t3-shell-terminal--on-kill ()
  "Detach from the T3 server terminal stream when its Emacs buffer closes."
  (when-let* ((state t3-shell-terminal--state)
              (sub-id (t3-shell-terminal--state-subscription-id state)))
    (remhash sub-id t3-shell-terminal--views)
    (when-let* ((env (t3-shell-terminal--state-env state)))
      (when (t3-shell-env-ready-p env)
        (t3-shell-request env "terminal-detach" `((subscriptionId . ,sub-id)) #'ignore)))))

(defun t3-shell-terminal--setup-ghostel-buffer (buf state)
  "Initialize or reset Ghostel inside BUF for STATE."
  (let* ((cols (max 1 (min 1000 (or (t3-shell-terminal--state-cols state) 80))))
         (rows (max 1 (min 500 (or (t3-shell-terminal--state-rows state) 24))))
         (send (lambda (bytes) (t3-shell-terminal--send-bytes state bytes)))
         (resize (lambda (size) (t3-shell-terminal--on-resize buf state size))))
    (with-current-buffer buf
      (setq t3-shell-terminal--state state)
      (ghostel-make-terminal buf :size (cons cols rows) :send send :resize resize)
      (setq t3-shell-terminal--state state)
      (when-let* ((dir (t3-shell-terminal--state-dir state)))
        (setq default-directory dir))
      (add-hook 'kill-buffer-hook #'t3-shell-terminal--on-kill nil t)
      (t3-shell-terminal--update-header-line))))

(defun t3-shell-terminal--attach (buf state &optional restart)
  "Subscribe BUF and STATE to the server PTY stream."
  (let* ((env (t3-shell-terminal--state-env state))
         (old-sub (t3-shell-terminal--state-subscription-id state))
         (sub-id (or old-sub (format "term-%d" (cl-incf t3-shell-terminal--counter))))
         (seq (t3-shell-terminal--state-sequence state))
         (gen (t3-shell-terminal--state-generation state))
         (worktree (t3-shell-terminal--state-worktree-path state))
         (provider (t3-shell-terminal--state-provider-instance-id state)))
    (setf (t3-shell-terminal--state-subscription-id state) sub-id
          (t3-shell-terminal--state-connect-gen state) (t3-shell-env-connect-generation env)
          (t3-shell-terminal--state-ended state) nil
          (t3-shell-terminal--state-error state) nil
          (t3-shell-terminal--state-retries state) (and restart 2))
    (puthash sub-id buf t3-shell-terminal--views)
    (with-current-buffer buf
      (t3-shell-terminal--update-header-line))
    (t3-shell-request
     env "terminal-attach"
     `((subscriptionId . ,sub-id)
       (threadId . ,(t3-shell-terminal--state-thread-id state))
       (terminalId . ,(t3-shell-terminal--state-terminal-id state))
       (cwd . ,(t3-shell-terminal--state-cwd state))
       ,@(when worktree `((worktreePath . ,worktree)))
       ,@(when provider `((providerInstanceId . ,provider)))
       (cols . ,(t3-shell-terminal--state-cols state))
       (rows . ,(t3-shell-terminal--state-rows state))
       ,@(if restart '((restartIfNotRunning . t)) '((resume . t)))
       ,@(when (and (not restart) (integerp seq) (t3-shell-string gen))
           `((afterSequence . ,seq) (sessionGeneration . ,gen))))
     (lambda (_res failure)
       (when (and failure (buffer-live-p buf))
         (setf (t3-shell-terminal--state-error state) failure
               (t3-shell-terminal--state-status state) "error")
         (with-current-buffer buf
           (t3-shell-terminal--update-header-line))
         (message "T3 terminal (%s): %s" (t3-shell-terminal--state-terminal-id state) failure))))))

(defun t3-shell-terminal--ended (buf state frame)
  "Show in BUF that the shell of STATE ended, as the server says in FRAME.
Start another if it never got to show a prompt.  T3 asks a terminal's device
for its mode after you type there, and macOS gives that device to the next
shell; when T3 asks late, the new shell loses its terminal and ends at once,
with code 0."
  (let ((code (alist-get 'exitCode frame)) (signal (alist-get 'exitSignal frame))
        (left (t3-shell-terminal--state-retries state)))
    (if (and left (> left 0) (equal "exited" (t3-shell-terminal--state-status state)) (eql code 0) (memql signal '(nil :null 0)))
        (progn (t3-shell-terminal--start-over buf state)
               (setf (t3-shell-terminal--state-retries state) (1- left)))
      (cond ((and (integerp signal) (> signal 0))
             (setf (t3-shell-terminal--state-error state) (format "signal %d" signal)))
            ((and (integerp code) (/= code 0))
             (setf (t3-shell-terminal--state-error state) (format "exit code %d" code))))
      (with-current-buffer buf
        (ghostel-end-terminal)
        (t3-shell-terminal--update-header-line)))))

(defun t3-shell-terminal--on-event (env frame)
  "Handle helper terminal event FRAME for ENV."
  (when (equal (alist-get 'event frame) "terminal")
    (when-let* ((sub-id (alist-get 'subscriptionId frame))
                (buf (gethash sub-id t3-shell-terminal--views))
                ((buffer-live-p buf))
                (state (buffer-local-value 't3-shell-terminal--state buf))
                ((eq env (t3-shell-terminal--state-env state))))
      (let ((type (alist-get 'type frame)))
        (pcase type
          ((or "snapshot" "restarted")
           (let* ((inc (t3-shell-truthy (alist-get 'incremental frame)))
                  (status (or (t3-shell-string (alist-get 'status frame)) "running"))
                  (ended (member status '("exited" "error")))
                  (hist (t3-shell-terminal--decode-base64 (alist-get 'historyBase64 frame))))
             (when (or (equal type "restarted")
                       (and (t3-shell-terminal--state-has-snapshot state) (not inc)))
               (t3-shell-terminal--setup-ghostel-buffer buf state))
             (setf (t3-shell-terminal--state-has-snapshot state) t
                   (t3-shell-terminal--state-status state) status
                   (t3-shell-terminal--state-ended state) ended
                   (t3-shell-terminal--state-label state) (t3-shell-string (alist-get 'label frame))
                   (t3-shell-terminal--state-error state) (t3-shell-string (alist-get 'error frame)))
             (when-let* ((seq (alist-get 'sequence frame)))
               (setf (t3-shell-terminal--state-sequence state) seq))
             (when-let* ((gen (t3-shell-string (alist-get 'sessionGeneration frame))))
               (setf (t3-shell-terminal--state-generation state) gen))
             (t3-shell-terminal--apply-server-size buf state (alist-get 'cols frame) (alist-get 'rows frame))
             (when (> (length hist) 0)
               (with-current-buffer buf
                 (ghostel-write-output hist t)))
             (if ended (t3-shell-terminal--ended buf state frame)
               (with-current-buffer buf
                 (t3-shell-terminal--update-header-line)))))
          ("output"
           (when-let* ((seq (alist-get 'sequence frame)))
             (setf (t3-shell-terminal--state-sequence state) seq))
           (when (member (t3-shell-terminal--state-status state) '("starting" "closed" nil))
             (setf (t3-shell-terminal--state-status state) "running"
                   (t3-shell-terminal--state-ended state) nil
                   (t3-shell-terminal--state-error state) nil))
           (setf (t3-shell-terminal--state-retries state) nil)
           (let ((bytes (t3-shell-terminal--decode-base64 (alist-get 'dataBase64 frame))))
             (when (> (length bytes) 0)
               (with-current-buffer buf
                 (let ((t3-shell-terminal--in-vt-output t))
                   (ghostel-write-output bytes nil))))))
          ("activity"
           (when-let* ((seq (alist-get 'sequence frame)))
             (setf (t3-shell-terminal--state-sequence state) seq))
           (setf (t3-shell-terminal--state-label state) (t3-shell-string (alist-get 'label frame))
                 (t3-shell-terminal--state-running-subprocess state)
                 (t3-shell-truthy (alist-get 'hasRunningSubprocess frame)))
           (t3-shell-terminal--apply-server-size buf state (alist-get 'cols frame) (alist-get 'rows frame))
           (with-current-buffer buf
             (t3-shell-terminal--update-header-line)))
          ("cleared"
           (setf (t3-shell-terminal--state-sequence state) nil
                 (t3-shell-terminal--state-generation state) nil
                 (t3-shell-terminal--state-error state) nil)
           (t3-shell-terminal--setup-ghostel-buffer buf state)
           (let ((ctrl (t3-shell-terminal--decode-base64 (alist-get 'pendingControlSequenceBase64 frame))))
             (when (> (length ctrl) 0)
               (with-current-buffer buf
                 (ghostel-write-output ctrl t)))))
          ((or "exited" "closed")
           (setf (t3-shell-terminal--state-ended state) t
                 (t3-shell-terminal--state-status state) type
                 (t3-shell-terminal--state-running-subprocess state) nil)
           (when (equal type "closed")
             (setf (t3-shell-terminal--state-sequence state) nil
                   (t3-shell-terminal--state-generation state) nil))
           (t3-shell-terminal--ended buf state frame))
          ((or "error" "stream-error")
           (let ((msg (or (t3-shell-string (alist-get 'message frame)) "Terminal error")))
             (setf (t3-shell-terminal--state-status state) "error"
                   (t3-shell-terminal--state-error state) msg)
             (with-current-buffer buf
               (t3-shell-terminal--update-header-line))
             (message "T3 terminal (%s): %s" (t3-shell-terminal--state-terminal-id state) msg))))))))

(defun t3-shell-terminal--on-state (env)
  "Update or resume bridged Ghostel terminals when ENV's connection changes."
  (dolist (buf (delete-dups (hash-table-values t3-shell-terminal--views)))
    (when (buffer-live-p buf)
      (when-let* ((state (buffer-local-value 't3-shell-terminal--state buf))
                  ((eq env (t3-shell-terminal--state-env state))))
        (cond
         ((not (eq (t3-shell-env-state env) 'connected))
          (setf (t3-shell-terminal--state-connect-gen state) nil)
          (with-current-buffer buf
            (t3-shell-terminal--update-header-line)))
         ((t3-shell-env-ready-p env)
          (let ((new-id (t3-shell-env-id env))
                (bound-id (t3-shell-terminal--state-env-id state)))
            (cond
             ((and bound-id new-id (not (equal bound-id new-id)))
              (setf (t3-shell-terminal--state-ended state) t
                    (t3-shell-terminal--state-status state) "error"
                    (t3-shell-terminal--state-error state) "T3 server changed")
              (with-current-buffer buf
                (ghostel-end-terminal)
                (t3-shell-terminal--update-header-line)))
             ((and (not (equal (t3-shell-terminal--state-status state) "closed"))
                   (not (eql (t3-shell-terminal--state-connect-gen state)
                             (t3-shell-env-connect-generation env))))
              (t3-shell-terminal--attach buf state nil))))))))))

(add-hook 't3-shell-client-event-functions #'t3-shell-terminal--on-event)
(add-hook 't3-shell-client-state-functions #'t3-shell-terminal--on-state)

(defun t3-shell-terminal--require-bridged-buffer ()
  "Return (BUFFER . STATE) for current bridged T3 terminal buffer."
  (let ((state (bound-and-true-p t3-shell-terminal--state)))
    (unless state
      (user-error "Not in a bridged T3 terminal buffer"))
    (cons (current-buffer) state)))

(defun t3-shell-terminal--bridged-p (_command buffer)
  "Non-nil when BUFFER is a bridged T3 terminal; offer its commands in \\[execute-extended-command]."
  (buffer-local-value 't3-shell-terminal--state buffer))

(defun t3-shell-terminal-clear ()
  "Clear the current bridged T3 server terminal."
  (declare (completion t3-shell-terminal--bridged-p))
  (interactive)
  (pcase-let* ((`(,_ . ,state) (t3-shell-terminal--require-bridged-buffer))
               (env (t3-shell-terminal--state-env state)))
    (unless (t3-shell-env-ready-p env)
      (user-error "Reconnect to %s first" (t3-shell-env-label env)))
    (t3-shell-request env "terminal-clear"
                      `((threadId . ,(t3-shell-terminal--state-thread-id state))
                        (terminalId . ,(t3-shell-terminal--state-terminal-id state))))))

(defun t3-shell-terminal-restart ()
  "Restart or re-attach the current bridged T3 server terminal."
  (declare (completion t3-shell-terminal--bridged-p))
  (interactive)
  (pcase-let* ((`(,buf . ,state) (t3-shell-terminal--require-bridged-buffer))
               (env (t3-shell-terminal--state-env state)))
    (unless (t3-shell-env-ready-p env)
      (user-error "Reconnect to %s first" (t3-shell-env-label env)))
    (t3-shell-terminal--start-over buf state)))

(defun t3-shell-terminal--start-over (buf state)
  "Attach BUF and STATE as if new; T3 starts the terminal if it has ended."
  (setf (t3-shell-terminal--state-sequence state) nil
        (t3-shell-terminal--state-generation state) nil
        (t3-shell-terminal--state-has-snapshot state) nil)
  (t3-shell-terminal--setup-ghostel-buffer buf state)
  (t3-shell-terminal--attach buf state t))

(defun t3-shell-terminal-close ()
  "Close the server PTY for the current bridged T3 terminal after confirmation."
  (declare (completion t3-shell-terminal--bridged-p))
  (interactive)
  (pcase-let* ((`(,buf . ,state) (t3-shell-terminal--require-bridged-buffer))
               (env (t3-shell-terminal--state-env state))
               (tid (t3-shell-terminal--state-terminal-id state)))
    (unless (t3-shell-env-ready-p env)
      (user-error "Reconnect to %s first" (t3-shell-env-label env)))
    (when (yes-or-no-p "Close this terminal on the server? ")
      (t3-shell-request env "terminal-close"
                        `((threadId . ,(t3-shell-terminal--state-thread-id state))
                          (terminalId . ,tid)
                          (deleteHistory . t)))
      (setf (t3-shell-terminal--state-ended state) t
            (t3-shell-terminal--state-status state) "closed")
      (with-current-buffer buf
        (ghostel-end-terminal)
        (t3-shell-terminal--update-header-line)))))

(defun t3-shell-terminal--open-ghostel (session &optional fresh)
  "Open or reuse a Ghostel buffer bridged to SESSION's T3 server PTY."
  (let* ((env (t3-shell-session-env session))
         (env-id (t3-shell-session-env-id session))
         (env-url (t3-shell-env-url env))
         (thread-id (or (t3-shell-session-thread-id session)
                        (user-error "Thread has not launched yet")))
         (thread (t3-shell-session-thread session))
         (worktree (t3-shell-string (alist-get 'worktreePath thread)))
         (project (t3-shell-project env (t3-shell-session-project-id session)))
         (cwd (or worktree
                  (t3-shell--context-workspace session)
                  (t3-shell-string (alist-get 'workspaceRoot project))
                  (user-error "No checkout yet")))
         (provider (t3-shell-string (alist-get 'instanceId (car (t3-shell--settings session)))))
         (mapped-dir (ignore-errors (t3-shell-tools--directory session)))
         (live (t3-shell-terminal--live-buffers env-id env-url thread-id))
         (terminal-id (t3-shell-terminal--pick-id env thread-id live fresh))
         (existing (unless fresh
                     (seq-find
                      (lambda (buf)
                        (when-let* ((st (buffer-local-value 't3-shell-terminal--state buf)))
                          (and (equal (t3-shell-terminal--state-terminal-id st) terminal-id)
                               ;; An ended one of an earlier server at this URL stays as it is.
                               (or (not (t3-shell-terminal--state-ended st))
                                   (equal (t3-shell-terminal--state-env-id st) env-id)))))
                      live))))
    (if existing
        (progn
          (pop-to-buffer existing)
          (let ((state (buffer-local-value 't3-shell-terminal--state existing)))
            (when (t3-shell-terminal--state-ended state) (t3-shell-terminal--start-over existing state)))
          existing)
      (let* ((title (t3-shell-session-title session))
             (base (format "*T3 Terminal · %s · %s%s*"
                           (t3-shell-env-label env)
                           title
                           (if (equal terminal-id t3-shell-terminal--default-id) ""
                             (format " · %s" terminal-id))))
             (buf (generate-new-buffer base))
             (state (t3-shell-terminal--make-state
                     :env env
                     :env-id env-id
                     :env-url env-url
                     :thread-id thread-id
                     :terminal-id terminal-id
                     :cwd cwd
                     :worktree-path worktree
                     :provider-instance-id provider
                     :cols 80
                     :rows 24
                     :title title
                     :dir mapped-dir)))
        (t3-shell-terminal--setup-ghostel-buffer buf state)
        (pop-to-buffer buf)
        (let* ((raw-size (and (fboundp 'ghostel-window-size)
                              (with-current-buffer buf (ghostel-window-size))))
               (size (t3-shell-terminal--clamp-size raw-size)))
          (setf (t3-shell-terminal--state-cols state) (car size)
                (t3-shell-terminal--state-rows state) (cdr size))
          (let ((t3-shell-terminal--applying-server-size t))
            (with-current-buffer buf
              (ghostel-set-size size))))
        ;; An attach that only resumes never starts an ended terminal.
        (t3-shell-terminal--attach buf state t)
        buf))))

(provide 't3-shell-terminal)
;;; t3-shell-terminal.el ends here
